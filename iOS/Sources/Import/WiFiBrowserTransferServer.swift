import Foundation
import Network
import Darwin
import Security
import SonoKeepCore

/// Outcome returned by the host import pipeline for a single file streamed over Browser Wi-Fi Transfer.
public enum WiFiUploadImportOutcome: Sendable, Equatable {
    case imported(title: String, artist: String)
    case duplicate(existingTitle: String)
    case refused(reason: String)
    case failed(reason: String)
    case outOfSpace(reason: String)
}

/// Live transfer log entry surfaced in `WiFiBrowserTransferView` as files arrive from a browser.
public struct WiFiTransferRecord: Identifiable, Sendable, Equatable {
    public enum Status: Sendable, Equatable {
        case imported
        case duplicate
        case refused(String)
        case failed(String)

        public var label: String {
            switch self {
            case .imported:
                return String(localized: "Added")
            case .duplicate:
                return String(localized: "Already in library")
            case .refused(let reason):
                return reason
            case .failed(let reason):
                return reason
            }
        }
    }

    public let id: UUID
    public let filename: String
    public let displayTitle: String
    public let byteCount: Int64
    public let status: Status
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        filename: String,
        displayTitle: String,
        byteCount: Int64,
        status: Status,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.filename = filename
        self.displayTitle = displayTitle
        self.byteCount = byteCount
        self.status = status
        self.timestamp = timestamp
    }
}

/// A file that is arriving from a browser right now.
struct WiFiIncomingFile: Sendable, Equatable {
    let filename: String
    let received: Int64
    let total: Int64
}

/// Resolves the device's local Wi-Fi address (`en0` IPv4 preferred, IPv6 fallback) via `getifaddrs`.
public enum WiFiAddressResolver {
    public struct ResolvedAddress: Sendable, Equatable {
        public let ipAddress: String
        public let interfaceName: String?
        public let isLocalWiFi: Bool
        public let isIPv6: Bool

        public init(
            ipAddress: String,
            interfaceName: String?,
            isLocalWiFi: Bool,
            isIPv6: Bool = false
        ) {
            self.ipAddress = ipAddress
            self.interfaceName = interfaceName
            self.isLocalWiFi = isLocalWiFi
            self.isIPv6 = isIPv6
        }

        func webAddress(port: UInt16) -> String {
            let host = ipAddress.contains(":") ? "[\(ipAddress)]" : ipAddress
            return "http://\(host):\(port)"
        }
    }

    private static let excludedInterfacePrefixes: [String] = [
        "pdp_ip", "utun", "awdl", "llw", "ipsec", "anpi"
    ]

    private static func isExcludedInterface(_ name: String) -> Bool {
        excludedInterfacePrefixes.contains { name.hasPrefix($0) }
    }

    public static func currentIPv4Address() -> ResolvedAddress {
        resolveAddress(allowIPv6Fallback: false)
    }

    public static func currentLocalAddress() -> ResolvedAddress {
        resolveAddress(allowIPv6Fallback: true)
    }

    private static func resolveAddress(allowIPv6Fallback: Bool) -> ResolvedAddress {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            return ResolvedAddress(ipAddress: "127.0.0.1", interfaceName: nil, isLocalWiFi: false)
        }
        defer { freeifaddrs(ifaddrPointer) }

        var en0Match: ResolvedAddress?
        var otherEnMatch: ResolvedAddress?
        var fallbackLANMatch: ResolvedAddress?

        var en0IPv6Match: ResolvedAddress?
        var otherEnIPv6Match: ResolvedAddress?
        var fallbackIPv6Match: ResolvedAddress?

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let ptr = cursor {
            let interface = ptr.pointee
            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && isRunning && !isLoopback,
               let addr = interface.ifa_addr {
                let family = addr.pointee.sa_family
                let name = String(cString: interface.ifa_name)
                if !isExcludedInterface(name),
                   (family == UInt8(AF_INET) || (allowIPv6Fallback && family == UInt8(AF_INET6))) {
                    var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let rc = getnameinfo(
                        addr,
                        socklen_t(addr.pointee.sa_len),
                        &hostBuffer,
                        socklen_t(hostBuffer.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                    if rc == 0 {
                        let rawIP = String(cString: hostBuffer)
                        if family == UInt8(AF_INET) {
                            if !rawIP.isEmpty && !rawIP.hasPrefix("169.254.") {
                                if name == "en0" {
                                    en0Match = ResolvedAddress(ipAddress: rawIP, interfaceName: name, isLocalWiFi: true)
                                } else if name.hasPrefix("en") && otherEnMatch == nil {
                                    otherEnMatch = ResolvedAddress(ipAddress: rawIP, interfaceName: name, isLocalWiFi: true)
                                } else if fallbackLANMatch == nil {
                                    fallbackLANMatch = ResolvedAddress(ipAddress: rawIP, interfaceName: name, isLocalWiFi: true)
                                }
                            }
                        } else if allowIPv6Fallback && family == UInt8(AF_INET6) {
                            let ip = String(rawIP.split(separator: "%", maxSplits: 1).first ?? "")
                            let lower = ip.lowercased()
                            if !ip.isEmpty && !lower.hasPrefix("fe80:") && lower != "::1" {
                                if name == "en0" && en0IPv6Match == nil {
                                    en0IPv6Match = ResolvedAddress(ipAddress: ip, interfaceName: name, isLocalWiFi: true, isIPv6: true)
                                } else if name.hasPrefix("en") && otherEnIPv6Match == nil {
                                    otherEnIPv6Match = ResolvedAddress(ipAddress: ip, interfaceName: name, isLocalWiFi: true, isIPv6: true)
                                } else if fallbackIPv6Match == nil {
                                    fallbackIPv6Match = ResolvedAddress(ipAddress: ip, interfaceName: name, isLocalWiFi: true, isIPv6: true)
                                }
                            }
                        }
                    }
                }
            }
            cursor = interface.ifa_next
        }

        if let en0Match { return en0Match }
        if let otherEnMatch { return otherEnMatch }
        if let fallbackLANMatch { return fallbackLANMatch }
        if allowIPv6Fallback {
            if let en0IPv6Match { return en0IPv6Match }
            if let otherEnIPv6Match { return otherEnIPv6Match }
            if let fallbackIPv6Match { return fallbackIPv6Match }
        }
        return ResolvedAddress(ipAddress: "127.0.0.1", interfaceName: nil, isLocalWiFi: false)
    }
}

/// Zero-dependency HTTP/1.1 streaming upload server built directly on `Network.framework` (`NWListener`).
/// Streams browser uploads straight to disk without buffering whole files in memory, rejects unsupported formats (WMA) with HTTP 415,
/// and supports both `POST /upload?filename=...` raw streaming and `multipart/form-data` uploads.
public final class WiFiBrowserTransferServer: @unchecked Sendable {
    public static let defaultPort: UInt16 = 8765

    public struct StartInfo: Sendable, Equatable {
        public let displayURL: String
        public let loopbackURL: String
        public let host: String
        public let port: UInt16
        public let isLocalWiFi: Bool
        public let sessionPIN: String
    }

    public typealias FileHandler = @Sendable (_ stagedFileURL: URL, _ originalFilename: String) async -> WiFiUploadImportOutcome
    public typealias TransferObserver = @Sendable (WiFiTransferRecord) -> Void

    private enum WiFiTransferStreamError: Error {
        case truncatedUpload(expected: Int64, received: Int64)
        case storageLimitExceeded(maxBytes: Int64)
    }

    private enum AuthDecision {
        case authorized(setCookie: String?)
        case unauthorized
        case lockedOut(retryAfterSeconds: Int)
    }

    private struct IPFailureState {
        var failedCount: Int
        var lockedUntil: Date?
    }

    private static let sessionCookieName = "sk_wifi_session"
    private static let storageSafetyReserveBytes: Int64 = 1_073_741_824 // 1 GiB
    private static let maxFailuresBeforeLockout = 5
    private static let maxConcurrentConnections = 16
    private static let maxChunkSizeLineBytes = 4_096
    private static let defaultHeaderIdleTimeoutSeconds: TimeInterval = 30
    private static let defaultBodyIdleTimeoutSeconds: TimeInterval = 60

    private let stagingDirectory: URL
    private let onFileReceived: FileHandler
    private let onTransferRecorded: TransferObserver?
    /// Called a few times a second for a file that takes a while, and with nil when it is there or was given up.
    private let onReceiving: (@Sendable (WiFiIncomingFile?) -> Void)?
    private let availableBytesProvider: @Sendable () -> Int64?
    private let headerIdleTimeoutSeconds: TimeInterval
    private let bodyIdleTimeoutSeconds: TimeInterval
    private let queue = DispatchQueue(label: "audio.sonokeep.mobile.wifi-transfer", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()
    private var listener: NWListener?
    private var pendingListener: NWListener?
    private var pendingReadyGate: ReadyGate?
    private var startEpoch: UInt64 = 0
    private var activeConnections: [ObjectIdentifier: NWConnection] = [:]
    private var inFlightFileHandlers = 0
    private var pendingStagingCleanup = false
    private var recentRecords: [WiFiTransferRecord] = []
    private var _port: UInt16?
    private var _sessionPIN: String?
    private var _sessionTokens: Set<String> = []
    private var _ipFailures: [String: IPFailureState] = [:]
    private var _isRunning = false

    private var _onBeforeListenerStartForTesting: (@Sendable () -> Void)?
    private var _onBeforeListenerStartAsyncForTesting: (@Sendable () async -> Void)?

    /// Test-only hook invoked after registering an in-flight `NWListener` and before readiness arrives.
    internal var onBeforeListenerStartForTesting: (@Sendable () -> Void)? {
        get { lock.withLock { _onBeforeListenerStartForTesting } }
        set { lock.withLock { _onBeforeListenerStartForTesting = newValue } }
    }

    /// Test-only async hook invoked without blocking Swift's cooperative executor before calling `newListener.start`.
    internal var onBeforeListenerStartAsyncForTesting: (@Sendable () async -> Void)? {
        get { lock.withLock { _onBeforeListenerStartAsyncForTesting } }
        set { lock.withLock { _onBeforeListenerStartAsyncForTesting = newValue } }
    }

    public var isRunning: Bool {
        lock.withLock { _isRunning }
    }

    public var listeningPort: UInt16? {
        lock.withLock { _port }
    }

    public var sessionPIN: String? {
        lock.withLock { _sessionPIN }
    }

    init(
        stagingDirectory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepWiFiStaging", isDirectory: true),
        availableBytesProvider: (@Sendable () -> Int64?)? = nil,
        ioIdleTimeoutSeconds: TimeInterval? = nil,
        onFileReceived: @escaping FileHandler,
        onTransferRecorded: TransferObserver? = nil,
        onReceiving: (@Sendable (WiFiIncomingFile?) -> Void)? = nil
    ) {
        self.stagingDirectory = stagingDirectory
        if let overrideTimeout = ioIdleTimeoutSeconds {
            let clamped = max(0.05, overrideTimeout)
            self.headerIdleTimeoutSeconds = clamped
            self.bodyIdleTimeoutSeconds = clamped
        } else {
            self.headerIdleTimeoutSeconds = Self.defaultHeaderIdleTimeoutSeconds
            self.bodyIdleTimeoutSeconds = Self.defaultBodyIdleTimeoutSeconds
        }
        self.availableBytesProvider = availableBytesProvider ?? {
            let dir = stagingDirectory
            let values = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
            return Self.resolveAvailableVolumeBytes(
                important: values?.volumeAvailableCapacityForImportantUsage,
                regular: values?.volumeAvailableCapacity.map(Int64.init)
            )
        }
        self.onFileReceived = onFileReceived
        self.onTransferRecorded = onTransferRecorded
        self.onReceiving = onReceiving
    }

    internal static func resolveAvailableVolumeBytes(important: Int64?, regular: Int64?) -> Int64? {
        if let important, important > 0 { return important }
        if let regular, regular >= 0 { return regular }
        if let important, important == 0 { return 0 }
        return nil
    }

    deinit {
        stop()
    }

    /// Starts the local HTTP transfer server on `preferredPort` (falling back to an OS-assigned ephemeral port if busy).
    public func start(preferredPort: UInt16 = WiFiBrowserTransferServer.defaultPort) async throws -> StartInfo {
        let epoch = teardownAndBumpEpoch()
        lock.withLock { pendingStagingCleanup = false }
        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)

        let startedListener: NWListener
        let boundPort: UInt16

        if preferredPort > 0 {
            do {
                let (preferred, port) = try await startListener(onPort: preferredPort, epoch: epoch)
                startedListener = preferred
                boundPort = port
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Never retry on an ephemeral port if stop() or Task cancellation superseded startup.
                let stillCurrent = !Task.isCancelled && lock.withLock { self.startEpoch == epoch }
                guard stillCurrent else {
                    throw CancellationError()
                }
                let (ephemeral, port) = try await startListener(onPort: nil, epoch: epoch)
                startedListener = ephemeral
                boundPort = port
            }
        } else {
            let (ephemeral, port) = try await startListener(onPort: nil, epoch: epoch)
            startedListener = ephemeral
            boundPort = port
        }

        let generatedPIN = Self.generateSessionPIN()
        let committed = lock.withLock { () -> Bool in
            guard self.startEpoch == epoch, !Task.isCancelled else { return false }
            if self.pendingListener === startedListener {
                self.pendingListener = nil
            }
            self.pendingReadyGate = nil
            self.listener = startedListener
            self._port = boundPort
            self._sessionPIN = generatedPIN
            self._isRunning = true
            return true
        }
        guard committed else {
            startedListener.stateUpdateHandler = nil
            startedListener.newConnectionHandler = nil
            startedListener.cancel()
            throw CancellationError()
        }

        let resolved = WiFiAddressResolver.currentLocalAddress()
        let displayURL = resolved.webAddress(port: boundPort)
        let loopbackURL = "http://127.0.0.1:\(boundPort)"
        return StartInfo(
            displayURL: displayURL,
            loopbackURL: loopbackURL,
            host: resolved.ipAddress,
            port: boundPort,
            isLocalWiFi: resolved.isLocalWiFi,
            sessionPIN: generatedPIN
        )
    }

    private static func generateSessionPIN() -> String {
        var bytes = [UInt8](repeating: 0, count: 4)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let raw = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
        return String(format: "%06u", raw % 1_000_000)
    }

    private static func generateSessionToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        guard aBytes.count == bBytes.count, !aBytes.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<aBytes.count {
            diff |= (aBytes[i] ^ bBytes[i])
        }
        return diff == 0
    }

    private static func clientIPAddress(for connection: NWConnection) -> String {
        switch connection.endpoint {
        case .hostPort(let host, _):
            // One device can use any number of addresses in its IPv6 network, so that network counts as one client.
            if case .ipv6(let address) = host, address.asIPv4 == nil {
                return address.rawValue.prefix(8).map { String(format: "%02x", $0) }.joined()
            }
            return "\(host)"
        default:
            return "unknown"
        }
    }

    private static func extractSessionCookie(from head: ParsedHTTPRequestHead) -> String? {
        guard let cookieHeader = head.headers["cookie"] else { return nil }
        for part in cookieHeader.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            let prefix = "\(sessionCookieName)="
            if trimmed.hasPrefix(prefix) {
                let value = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    /// Accounts for 2× temporary disk amplification while an uploaded file is staged in `stagingDirectory`
    /// and subsequently copied into the App Group music container.
    private func maxUploadBytes() -> Int64? {
        guard let avail = availableBytesProvider() else { return nil }
        return max(0, avail - Self.storageSafetyReserveBytes) / 2
    }

    /// Cookie-only authorization check for read-only `/status` polling.
    /// Never evaluates `X-SonoKeep-PIN` and never issues `Set-Cookie`, preventing unthrottled PIN guessing via `/status`.
    private func hasValidSessionCookie(head: ParsedHTTPRequestHead) -> Bool {
        guard let cookieToken = Self.extractSessionCookie(from: head) else { return false }
        return lock.withLock {
            _sessionTokens.contains(where: { Self.constantTimeEqual($0, cookieToken) })
        }
    }

    private func authorizeRequest(head: ParsedHTTPRequestHead, clientIP: String, recordFailures: Bool) -> AuthDecision {
        let now = Date()
        return lock.withLock {
            guard let expected = _sessionPIN, !expected.isEmpty else {
                return .unauthorized
            }
            // Accept a previously issued HttpOnly session cookie without resending the PIN. It comes first: devices on one
            // network can count as one client, and wrong PINs typed on another one must not stop an upload that goes on.
            if let cookieToken = Self.extractSessionCookie(from: head),
               _sessionTokens.contains(where: { Self.constantTimeEqual($0, cookieToken) }) {
                return .authorized(setCookie: nil)
            }
            if let existing = _ipFailures[clientIP], let lockedUntil = existing.lockedUntil, lockedUntil > now {
                let retryAfter = max(1, Int(ceil(lockedUntil.timeIntervalSince(now))))
                return .lockedOut(retryAfterSeconds: retryAfter)
            }
            // Only accept the PIN in the `X-SonoKeep-PIN` header (never in URL query strings).
            let provided = (head.headers["x-sonokeep-pin"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.constantTimeEqual(expected, provided) {
                _ipFailures.removeValue(forKey: clientIP)
                let token = Self.generateSessionToken()
                if _sessionTokens.count >= 32 {
                    _sessionTokens.removeFirst()
                }
                _sessionTokens.insert(token)
                return .authorized(setCookie: "\(Self.sessionCookieName)=\(token); HttpOnly; SameSite=Strict; Path=/")
            }
            if recordFailures {
                var state = _ipFailures[clientIP] ?? IPFailureState(failedCount: 0, lockedUntil: nil)
                state.failedCount += 1
                if state.failedCount >= Self.maxFailuresBeforeLockout {
                    let exponent = min(5, state.failedCount - Self.maxFailuresBeforeLockout)
                    let delay = TimeInterval(min(300, 15 * (1 << exponent)))
                    state.lockedUntil = now.addingTimeInterval(delay)
                    _ipFailures[clientIP] = state
                    return .lockedOut(retryAfterSeconds: Int(delay))
                }
                _ipFailures[clientIP] = state
            }
            return .unauthorized
        }
    }

    /// Stops any active or in-flight listener, resumes pending startup with `CancellationError`,
    /// cancels all active client sockets immediately, and removes transient staging files once
    /// any in-flight `onFileReceived` imports have finished reading their staged files.
    public func stop() {
        _ = teardownAndBumpEpoch()
        let shouldRemoveNow = lock.withLock { () -> Bool in
            if inFlightFileHandlers == 0 {
                pendingStagingCleanup = false
                return true
            }
            pendingStagingCleanup = true
            return false
        }
        if shouldRemoveNow {
            try? FileManager.default.removeItem(at: stagingDirectory)
        }
    }

    private func invokeFileHandler(stagedURL: URL, originalFilename: String) async -> WiFiUploadImportOutcome {
        lock.withLock { inFlightFileHandlers += 1 }
        defer {
            let shouldCleanupStaging = lock.withLock { () -> Bool in
                inFlightFileHandlers = max(0, inFlightFileHandlers - 1)
                guard pendingStagingCleanup,
                      inFlightFileHandlers == 0,
                      !_isRunning,
                      pendingListener == nil else {
                    return false
                }
                pendingStagingCleanup = false
                return true
            }
            if shouldCleanupStaging {
                try? FileManager.default.removeItem(at: stagingDirectory)
            }
        }
        return await onFileReceived(stagedURL, originalFilename)
    }

    private static func isOutOfSpaceError(_ error: Error) -> Bool {
        if let cocoa = error as? CocoaError, cocoa.code == .fileWriteOutOfSpace {
            return true
        }
        if let posix = error as? POSIXError, posix.code == .ENOSPC {
            return true
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(POSIXErrorCode.ENOSPC.rawValue) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isOutOfSpaceError(underlying)
        }
        return false
    }

    /// Atomically tears down all active/pending listener state and allocates a new `startEpoch`
    /// inside a single critical section so concurrent `start()` / `stop()` calls can never interleave
    /// between teardown and epoch allocation or overwrite a pending listener without cancelling its gate.
    private func teardownAndBumpEpoch() -> UInt64 {
        let (oldListener, pendingL, pendingGate, conns, newEpoch) = lock.withLock { () -> (NWListener?, NWListener?, ReadyGate?, [NWConnection], UInt64) in
            startEpoch &+= 1
            let epoch = startEpoch
            let l = listener
            listener = nil
            let pl = pendingListener
            pendingListener = nil
            let pg = pendingReadyGate
            pendingReadyGate = nil
            let c = Array(activeConnections.values)
            activeConnections.removeAll()
            _port = nil
            _sessionPIN = nil
            _sessionTokens.removeAll()
            _ipFailures.removeAll()
            _isRunning = false
            return (l, pl, pg, c, epoch)
        }
        oldListener?.stateUpdateHandler = nil
        oldListener?.newConnectionHandler = nil
        oldListener?.cancel()
        pendingL?.stateUpdateHandler = nil
        pendingL?.newConnectionHandler = nil
        pendingL?.cancel()
        pendingGate?.finish(.failure(CancellationError()))
        for conn in conns {
            conn.cancel()
        }
        return newEpoch
    }

    // MARK: - Listener Startup

    private final class ReadyGate: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private let continuation: CheckedContinuation<UInt16, Error>

        init(continuation: CheckedContinuation<UInt16, Error>) {
            self.continuation = continuation
        }

        func finish(_ result: Result<UInt16, Error>) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            finished = true
            lock.unlock()
            continuation.resume(with: result)
        }
    }

    private func startListener(onPort port: UInt16?, epoch: UInt64) async throws -> (NWListener, UInt16) {
        let stillValidBeforeCreate = !Task.isCancelled && lock.withLock { self.startEpoch == epoch }
        guard stillValidBeforeCreate else {
            throw CancellationError()
        }

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 15
        tcpOptions.keepaliveInterval = 5
        tcpOptions.keepaliveCount = 3
        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.allowLocalEndpointReuse = true
        let newListener: NWListener
        if let port, let nwPort = NWEndpoint.Port(rawValue: port) {
            newListener = try NWListener(using: params, on: nwPort)
        } else {
            newListener = try NWListener(using: params)
        }

        newListener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }

        let boundPort: UInt16 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let gate = ReadyGate(continuation: continuation)
                let shouldStart = lock.withLock { () -> Bool in
                    guard self.startEpoch == epoch, !Task.isCancelled, self.pendingListener == nil else { return false }
                    self.pendingListener = newListener
                    self.pendingReadyGate = gate
                    return true
                }
                guard shouldStart else {
                    newListener.stateUpdateHandler = nil
                    newListener.newConnectionHandler = nil
                    newListener.cancel()
                    gate.finish(.failure(CancellationError()))
                    return
                }

                newListener.stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .ready:
                        if let self {
                            self.lock.withLock {
                                if self.pendingReadyGate === gate { self.pendingReadyGate = nil }
                            }
                        }
                        if let assigned = newListener.port?.rawValue, assigned > 0 {
                            gate.finish(.success(assigned))
                        } else {
                            gate.finish(.failure(SonoKeepError.corruptFile("Wi-Fi server bound without a valid port")))
                        }
                    case .failed(let error):
                        if let self {
                            self.lock.withLock {
                                if self.pendingListener === newListener { self.pendingListener = nil }
                                if self.pendingReadyGate === gate { self.pendingReadyGate = nil }
                            }
                        }
                        newListener.cancel()
                        gate.finish(.failure(error))
                    case .cancelled:
                        if let self {
                            self.lock.withLock {
                                if self.pendingListener === newListener { self.pendingListener = nil }
                                if self.pendingReadyGate === gate { self.pendingReadyGate = nil }
                            }
                        }
                        gate.finish(.failure(CancellationError()))
                    default:
                        break
                    }
                }

                if let asyncHook = lock.withLock({ self._onBeforeListenerStartAsyncForTesting }) {
                    Task { [weak self, weak newListener] in
                        await asyncHook()
                        guard let self, let newListener else { return }
                        let stillRegistered = self.lock.withLock {
                            self.startEpoch == epoch && self.pendingListener === newListener
                        }
                        guard stillRegistered else { return }
                        newListener.start(queue: self.queue)
                    }
                    return
                }

                if let hook = lock.withLock({ self._onBeforeListenerStartForTesting }) {
                    hook()
                    let stillRegistered = lock.withLock {
                        self.startEpoch == epoch && self.pendingListener === newListener
                    }
                    guard stillRegistered else { return }
                }

                newListener.start(queue: queue)
            }
        } onCancel: { [weak self] in
            let cancelledGate = self?.lock.withLock { () -> ReadyGate? in
                guard let self, self.pendingListener === newListener else { return nil }
                self.pendingListener = nil
                let g = self.pendingReadyGate
                self.pendingReadyGate = nil
                return g
            }
            if let cancelledGate {
                newListener.stateUpdateHandler = nil
                newListener.newConnectionHandler = nil
                newListener.cancel()
                cancelledGate.finish(.failure(CancellationError()))
            }
        }

        return (newListener, boundPort)
    }

    // MARK: - Per-Connection HTTP/1.1 Handling

    private func accept(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        let accepted = lock.withLock { () -> Bool in
            guard activeConnections.count < Self.maxConcurrentConnections else {
                return false
            }
            activeConnections[key] = connection
            return true
        }
        guard accepted else {
            connection.cancel()
            return
        }

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.removeConnection(key: key)
            default:
                break
            }
        }
        connection.start(queue: queue)

        Task { [weak self] in
            guard let self else {
                connection.cancel()
                return
            }
            await self.handleConnection(connection)
            self.removeConnection(key: key)
            connection.cancel()
        }
    }

    private func removeConnection(key: ObjectIdentifier) {
        lock.withLock {
            _ = activeConnections.removeValue(forKey: key)
        }
    }

    private struct ParsedHTTPRequestHead {
        let method: String
        let path: String
        let queryItems: [String: String]
        let headers: [String: String]
        let leftoverBody: Data

        /// The body size the client announced. A negative or unreadable value counts as missing.
        var declaredContentLength: Int64? {
            headers["content-length"].flatMap { Int64($0) }.flatMap { $0 >= 0 ? $0 : nil }
        }
    }

    private func handleConnection(_ connection: NWConnection) async {
        do {
            guard let head = try await readRequestHead(from: connection) else {
                return
            }

            if head.headers["expect"]?.lowercased().contains("100-continue") == true {
                try await sendRaw(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), on: connection)
            }

            switch (head.method.uppercased(), head.path) {
            case ("GET", "/"), ("GET", "/index.html"):
                try await sendResponse(
                    statusCode: 200,
                    reasonPhrase: "OK",
                    contentType: "text/html; charset=utf-8",
                    body: Data(Self.uploadPageHTML.utf8),
                    on: connection
                )

            case ("GET", "/status"):
                let authorized = hasValidSessionCookie(head: head)
                let items: [[String: Any]]
                if authorized {
                    let snapshot = lock.withLock { recentRecords.prefix(50).map { $0 } }
                    items = snapshot.map { rec in
                        [
                            "filename": rec.filename,
                            "title": rec.displayTitle,
                            "bytes": rec.byteCount,
                            "status": rec.status.label
                        ]
                    }
                } else {
                    items = []
                }
                let jsonObj: [String: Any] = [
                    "ready": true,
                    "requiresPIN": true,
                    "recentUploads": items
                ]
                let data = (try? JSONSerialization.data(withJSONObject: jsonObj)) ?? Data("{\"ready\":true}".utf8)
                try await sendResponse(
                    statusCode: 200,
                    reasonPhrase: "OK",
                    contentType: "application/json; charset=utf-8",
                    body: data,
                    on: connection
                )

            case ("OPTIONS", "/upload"):
                try await sendResponse(
                    statusCode: 204,
                    reasonPhrase: "No Content",
                    contentType: "text/plain; charset=utf-8",
                    body: Data(),
                    on: connection
                )

            case ("POST", "/check"):
                await handleUploadCheck(head: head, connection: connection)

            case ("POST", "/upload"):
                await handleUpload(head: head, connection: connection)

            default:
                let body = Data("{\"status\":\"not_found\",\"reason\":\"Not found\"}".utf8)
                try await sendResponse(
                    statusCode: 404,
                    reasonPhrase: "Not Found",
                    contentType: "application/json; charset=utf-8",
                    body: body,
                    on: connection
                )
            }
        } catch {
            // Connection closed or malformed request; exit cleanly.
        }
    }

    /// Says what is wrong with a file before it is sent. An answer in the middle of a large upload resets the
    /// connection, and the browser then only knows "Connection lost": no PIN prompt, no reason.
    private func handleUploadCheck(head: ParsedHTTPRequestHead, connection: NWConnection) async {
        switch authorizeRequest(head: head, clientIP: Self.clientIPAddress(for: connection), recordFailures: true) {
        case .lockedOut(let retryAfter):
            await sendLockedOut(retryAfter: retryAfter, on: connection)
        case .unauthorized:
            await sendWrongPIN(on: connection)
        case .authorized(let cookie):
            let headers: [(String, String)] = cookie.map { [("Set-Cookie", $0)] } ?? []
            let size = Int64(head.queryItems["size"] ?? "") ?? 0
            if let limit = maxUploadBytes(), size > limit {
                await sendStorageFull(extraHeaders: headers, on: connection)
                return
            }
            let filename = Self.sanitizeFilename(head.queryItems["filename"] ?? "")
            if await refuseUnsupportedFormat(filename: filename, byteCount: size, extraHeaders: headers, on: connection) { return }
            await sendJSONOutcome(statusCode: 200, reasonPhrase: "OK", payload: ["status": "ok"], extraHeaders: headers, on: connection)
        }
    }

    private func sendLockedOut(retryAfter: Int, on connection: NWConnection) async {
        await sendJSONOutcome(
            statusCode: 429,
            reasonPhrase: "Too Many Requests",
            payload: [
                "status": "locked_out",
                "reason": String(localized: "Too many wrong PIN attempts. Wait \(retryAfter) seconds before trying again.")
            ],
            extraHeaders: [("Retry-After", "\(retryAfter)")],
            on: connection
        )
    }

    private func sendWrongPIN(on connection: NWConnection) async {
        await sendJSONOutcome(
            statusCode: 401,
            reasonPhrase: "Unauthorized",
            payload: [
                "status": "unauthorized",
                "reason": String(localized: "Enter the 6-digit PIN shown on your iPhone or iPad.")
            ],
            on: connection
        )
    }

    private func sendStorageFull(extraHeaders: [(String, String)], on connection: NWConnection) async {
        await sendJSONOutcome(
            statusCode: 507,
            reasonPhrase: "Insufficient Storage",
            payload: [
                "status": "failed",
                "reason": String(localized: "Not enough free storage on this device (SonoKeep keeps at least 1 GB free).")
            ],
            extraHeaders: extraHeaders,
            on: connection
        )
    }

    /// Answers and lists a file whose name already says it can't be played here, such as WMA.
    private func refuseUnsupportedFormat(
        filename: String, byteCount: Int64, extraHeaders: [(String, String)], on connection: NWConnection
    ) async -> Bool {
        let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
        guard !ext.isEmpty, SupportedMobileFormats.refusedExtensions.contains(ext) else { return false }
        let reason = SupportedMobileFormats.evaluate(fileExtension: ext).refusalReason
            ?? SupportedMobileFormats.unknownRefusalReason
        recordTransfer(WiFiTransferRecord(
            filename: filename, displayTitle: filename, byteCount: byteCount, status: .refused(reason)
        ))
        await sendJSONOutcome(
            statusCode: 415,
            reasonPhrase: "Unsupported Media Type",
            payload: ["status": "refused", "filename": filename, "reason": reason],
            extraHeaders: extraHeaders,
            on: connection
        )
        return true
    }

    /// Reads a small request body to its end, so the client gets the answer instead of a reset connection.
    private func drainSmallBody(of head: ParsedHTTPRequestHead, on connection: NWConnection) async {
        guard let length = head.declaredContentLength, length <= 262_144 else { return }
        await drainBytes(max(Int64(0), length - Int64(head.leftoverBody.count)), on: connection)
    }

    private func handleUpload(head: ParsedHTTPRequestHead, connection: NWConnection) async {
        let clientIP = Self.clientIPAddress(for: connection)
        let sessionCookieHeader: String?
        switch authorizeRequest(head: head, clientIP: clientIP, recordFailures: true) {
        case .authorized(let cookie):
            sessionCookieHeader = cookie
        case .lockedOut(let retryAfter):
            await drainSmallBody(of: head, on: connection)
            await sendLockedOut(retryAfter: retryAfter, on: connection)
            return
        case .unauthorized:
            await drainSmallBody(of: head, on: connection)
            await sendWrongPIN(on: connection)
            return
        }

        let authHeaders: [(String, String)] = sessionCookieHeader.map { [("Set-Cookie", $0)] } ?? []
        let uploadLimitBytes = maxUploadBytes()
        if let maxBytes = uploadLimitBytes,
           let declaredLen = head.declaredContentLength,
           declaredLen > maxBytes {
            await sendStorageFull(extraHeaders: authHeaders, on: connection)
            return
        }

        let contentType = head.headers["content-type"] ?? ""
        if contentType.lowercased().contains("multipart/form-data"),
           let boundary = Self.extractMultipartBoundary(from: contentType) {
            if head.headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
                await sendJSONOutcome(
                    statusCode: 501,
                    reasonPhrase: "Not Implemented",
                    payload: [
                        "status": "failed",
                        "reason": String(localized: "Chunked multipart uploads are not supported. Use Content-Length or raw streaming upload.")
                    ],
                    extraHeaders: authHeaders,
                    on: connection
                )
                return
            }
            await handleMultipartUpload(head: head, boundary: boundary, maxBytes: uploadLimitBytes, extraHeaders: authHeaders, connection: connection)
            return
        }

        await handleRawStreamingUpload(head: head, maxBytes: uploadLimitBytes, extraHeaders: authHeaders, connection: connection)
    }

    // MARK: - Raw Streaming Upload (`POST /upload?filename=...`)

    private func handleRawStreamingUpload(
        head: ParsedHTTPRequestHead,
        maxBytes: Int64?,
        extraHeaders: [(String, String)],
        connection: NWConnection
    ) async {
        let rawFilename = head.queryItems["filename"]
            ?? head.headers["x-filename"].map { $0.removingPercentEncoding ?? $0 }
            ?? "upload.audio"
        let sanitizedFilename = Self.sanitizeFilename(rawFilename)
        let ext = URL(fileURLWithPath: sanitizedFilename).pathExtension.lowercased()
        let contentLength = head.declaredContentLength
        let isChunked = head.headers["transfer-encoding"]?.lowercased().contains("chunked") == true

        if !isChunked && contentLength == nil {
            if head.headers["content-length"] != nil {
                await sendJSONOutcome(
                    statusCode: 400,
                    reasonPhrase: "Bad Request",
                    payload: [
                        "status": "failed",
                        "filename": sanitizedFilename,
                        "reason": "Invalid Content-Length header."
                    ],
                    extraHeaders: extraHeaders,
                    on: connection
                )
            } else {
                await sendJSONOutcome(
                    statusCode: 411,
                    reasonPhrase: "Length Required",
                    payload: [
                        "status": "failed",
                        "filename": sanitizedFilename,
                        "reason": "Content-Length or Transfer-Encoding: chunked is required."
                    ],
                    extraHeaders: extraHeaders,
                    on: connection
                )
            }
            return
        }

        // Early extension refusal for unsupported formats (e.g. WMA) before writing to disk.
        if !ext.isEmpty && SupportedMobileFormats.refusedExtensions.contains(ext) {
            await drainSmallBody(of: head, on: connection)
            _ = await refuseUnsupportedFormat(
                filename: sanitizedFilename, byteCount: contentLength ?? Int64(head.leftoverBody.count),
                extraHeaders: extraHeaders, on: connection
            )
            return
        }

        let stagingName = ext.isEmpty ? UUID().uuidString : "\(UUID().uuidString).\(ext)"
        let stagedURL = stagingDirectory.appendingPathComponent(stagingName)
        FileManager.default.createFile(atPath: stagedURL.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: stagedURL) }

        var bytesWritten: Int64 = 0
        do {
            let handle = try FileHandle(forWritingTo: stagedURL)
            do {
                if isChunked {
                    bytesWritten = try await streamChunkedBody(
                        initialBuffer: head.leftoverBody,
                        maxBytes: maxBytes,
                        into: handle,
                        from: connection
                    )
                } else if let expectedLength = contentLength {
                    bytesWritten = try await streamFixedLengthBody(
                        initialBuffer: head.leftoverBody,
                        expectedLength: expectedLength,
                        maxBytes: maxBytes,
                        into: handle,
                        from: connection,
                        filename: sanitizedFilename
                    )
                }
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
        } catch WiFiTransferStreamError.storageLimitExceeded {
            let reason = String(localized: "Not enough free storage on this device for \(sanitizedFilename) (keeps 1 GB free).")
            recordTransfer(WiFiTransferRecord(
                filename: sanitizedFilename,
                displayTitle: sanitizedFilename,
                byteCount: bytesWritten,
                status: .failed(reason)
            ))
            await sendJSONOutcome(
                statusCode: 507,
                reasonPhrase: "Insufficient Storage",
                payload: [
                    "status": "failed",
                    "filename": sanitizedFilename,
                    "reason": reason
                ],
                extraHeaders: extraHeaders,
                on: connection
            )
            return
        } catch WiFiTransferStreamError.truncatedUpload(let expected, let received) {
            let reason = String(localized: "Upload interrupted for \(sanitizedFilename) (\(received) of \(expected) bytes received). Re-upload to import.")
            recordTransfer(WiFiTransferRecord(
                filename: sanitizedFilename,
                displayTitle: sanitizedFilename,
                byteCount: received,
                status: .failed(reason)
            ))
            await sendJSONOutcome(
                statusCode: 400,
                reasonPhrase: "Bad Request",
                payload: [
                    "status": "failed",
                    "filename": sanitizedFilename,
                    "reason": reason
                ],
                extraHeaders: extraHeaders,
                on: connection
            )
            return
        } catch {
            if Self.isOutOfSpaceError(error) {
                let reason = String(localized: "Not enough free storage on this device for \(sanitizedFilename) (keeps 1 GB free).")
                recordTransfer(WiFiTransferRecord(
                    filename: sanitizedFilename,
                    displayTitle: sanitizedFilename,
                    byteCount: bytesWritten,
                    status: .failed(reason)
                ))
                await sendJSONOutcome(
                    statusCode: 507,
                    reasonPhrase: "Insufficient Storage",
                    payload: [
                        "status": "failed",
                        "filename": sanitizedFilename,
                        "reason": reason
                    ],
                    extraHeaders: extraHeaders,
                    on: connection
                )
                return
            }
            let reason = String(localized: "Transfer interrupted while saving \(sanitizedFilename).")
            recordTransfer(WiFiTransferRecord(
                filename: sanitizedFilename,
                displayTitle: sanitizedFilename,
                byteCount: bytesWritten,
                status: .failed(reason)
            ))
            let statusCode = (error is SonoKeepError) ? 400 : 500
            let reasonPhrase = statusCode == 400 ? "Bad Request" : "Internal Server Error"
            await sendJSONOutcome(
                statusCode: statusCode,
                reasonPhrase: reasonPhrase,
                payload: [
                    "status": "failed",
                    "filename": sanitizedFilename,
                    "reason": reason
                ],
                extraHeaders: extraHeaders,
                on: connection
            )
            return
        }

        let outcome = await invokeFileHandler(stagedURL: stagedURL, originalFilename: sanitizedFilename)
        await respondToSingleOutcome(
            outcome: outcome,
            filename: sanitizedFilename,
            byteCount: bytesWritten,
            extraHeaders: extraHeaders,
            on: connection
        )
    }

    // MARK: - Streaming `multipart/form-data` Upload

    private func handleMultipartUpload(
        head: ParsedHTTPRequestHead,
        boundary: String,
        maxBytes: Int64?,
        extraHeaders: [(String, String)],
        connection: NWConnection
    ) async {
        let contentLength = head.declaredContentLength
        var totalBytesRead = Int64(head.leftoverBody.count)
        var buffer = head.leftoverBody

        let initialBoundary = Data("--\(boundary)".utf8)
        let partBoundary = Data("\r\n--\(boundary)".utf8)
        let headerTerminator = Data("\r\n\r\n".utf8)
        let crlf = Data("\r\n".utf8)
        let doubleDash = Data("--".utf8)

        func ensureBytes(_ minCount: Int) async throws -> Bool {
            while buffer.count < minCount {
                if let expected = contentLength, totalBytesRead >= expected {
                    return false
                }
                guard let chunk = try await receiveChunk(from: connection, timeoutSeconds: bodyIdleTimeoutSeconds), !chunk.isEmpty else {
                    return false
                }
                if let expected = contentLength {
                    let allowed = Int(min(Int64(chunk.count), max(0, expected - totalBytesRead)))
                    if allowed > 0 {
                        buffer.append(chunk.prefix(allowed))
                        totalBytesRead += Int64(allowed)
                    }
                    if let maxBytes, totalBytesRead > maxBytes {
                        throw WiFiTransferStreamError.storageLimitExceeded(maxBytes: maxBytes)
                    }
                    if totalBytesRead >= expected {
                        break
                    }
                } else {
                    buffer.append(chunk)
                    totalBytesRead += Int64(chunk.count)
                    if let maxBytes, totalBytesRead > maxBytes {
                        throw WiFiTransferStreamError.storageLimitExceeded(maxBytes: maxBytes)
                    }
                }
            }
            return buffer.count >= minCount
        }

        var outcomes: [(filename: String, bytes: Int64, outcome: WiFiUploadImportOutcome)] = []

        do {
            // Advance past preamble to initial "--<boundary>"
            while true {
                if let range = buffer.range(of: initialBoundary) {
                    buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                    break
                }
                if buffer.count > initialBoundary.count {
                    buffer.removeFirst(buffer.count - initialBoundary.count)
                }
                guard try await ensureBytes(buffer.count + 1) else {
                    await sendJSONOutcome(
                        statusCode: 400,
                        reasonPhrase: "Bad Request",
                        payload: ["status": "failed", "reason": String(localized: "The file arrived damaged. Send it again.")],
                        on: connection
                    )
                    return
                }
            }

            while true {
                guard try await ensureBytes(2) else { break }
                if buffer.prefix(2) == doubleDash {
                    break // Reached "--<boundary>--"
                }
                if buffer.prefix(2) == crlf {
                    buffer.removeFirst(2)
                }

                // Read part headers until "\r\n\r\n"
                var partHeaderRange: Range<Data.Index>?
                while partHeaderRange == nil {
                    if let found = buffer.range(of: headerTerminator) {
                        partHeaderRange = found
                        break
                    }
                    guard buffer.count < 32_768 else {
                        throw SonoKeepError.corruptFile("Multipart part headers exceeded limit")
                    }
                    guard try await ensureBytes(buffer.count + 1) else { break }
                }
                guard let headerRange = partHeaderRange else { break }
                let headerBytes = Data(buffer[buffer.startIndex..<headerRange.lowerBound])
                buffer.removeSubrange(buffer.startIndex..<headerRange.upperBound)

                let partFilename = Self.extractMultipartFilename(from: headerBytes)
                let sanitized = partFilename.map(Self.sanitizeFilename)
                let ext = sanitized.map { URL(fileURLWithPath: $0).pathExtension.lowercased() } ?? ""

                var refusedEarlyReason: String?
                var tempFileURL: URL?
                var fileHandle: FileHandle?
                var partBytesWritten: Int64 = 0
                defer {
                    if let fh = fileHandle {
                        try? fh.close()
                        fileHandle = nil
                    }
                    if let url = tempFileURL {
                        try? FileManager.default.removeItem(at: url)
                        tempFileURL = nil
                    }
                }

                if sanitized != nil {
                    if !ext.isEmpty && SupportedMobileFormats.refusedExtensions.contains(ext) {
                        refusedEarlyReason = SupportedMobileFormats.evaluate(fileExtension: ext).refusalReason
                            ?? SupportedMobileFormats.unknownRefusalReason
                    } else {
                        let tmpName = ext.isEmpty ? UUID().uuidString : "\(UUID().uuidString).\(ext)"
                        let url = stagingDirectory.appendingPathComponent(tmpName)
                        FileManager.default.createFile(atPath: url.path, contents: nil)
                        tempFileURL = url
                        fileHandle = try FileHandle(forWritingTo: url)
                    }
                }

                // Stream part body directly to disk while holding only a tiny lookahead window for "\r\n--<boundary>"
                var reachedBoundary = false
                while !reachedBoundary {
                    if let bRange = buffer.range(of: partBoundary) {
                        let tailChunk = buffer[buffer.startIndex..<bRange.lowerBound]
                        if !tailChunk.isEmpty {
                            partBytesWritten += Int64(tailChunk.count)
                            if let fh = fileHandle {
                                try fh.write(contentsOf: tailChunk)
                            }
                        }
                        buffer.removeSubrange(buffer.startIndex..<bRange.upperBound)
                        reachedBoundary = true
                    } else {
                        let keepCount = partBoundary.count
                        if buffer.count > keepCount {
                            let flushCount = buffer.count - keepCount
                            let chunkToWrite = buffer.prefix(flushCount)
                            partBytesWritten += Int64(chunkToWrite.count)
                            if let fh = fileHandle {
                                try fh.write(contentsOf: chunkToWrite)
                            }
                            buffer.removeFirst(flushCount)
                        }
                        let hadMore = try await ensureBytes(buffer.count + 1)
                        if !hadMore {
                            break
                        }
                    }
                }

                if let fh = fileHandle {
                    try? fh.synchronize()
                    try? fh.close()
                    fileHandle = nil
                }

                if !reachedBoundary {
                    if let sanitized {
                        let reason = String(localized: "Upload interrupted before finishing \(sanitized).")
                        recordTransfer(WiFiTransferRecord(
                            filename: sanitized,
                            displayTitle: sanitized,
                            byteCount: partBytesWritten,
                            status: .failed(reason)
                        ))
                    }
                    throw WiFiTransferStreamError.truncatedUpload(expected: contentLength ?? (partBytesWritten + 1), received: totalBytesRead)
                }

                if let sanitized {
                    if let refusedEarlyReason {
                        let outcome = WiFiUploadImportOutcome.refused(reason: refusedEarlyReason)
                        outcomes.append((sanitized, partBytesWritten, outcome))
                        recordTransfer(WiFiTransferRecord(
                            filename: sanitized,
                            displayTitle: sanitized,
                            byteCount: partBytesWritten,
                            status: .refused(refusedEarlyReason)
                        ))
                    } else if let stagedPartURL = tempFileURL {
                        let outcome = await invokeFileHandler(stagedURL: stagedPartURL, originalFilename: sanitized)
                        outcomes.append((sanitized, partBytesWritten, outcome))
                        recordOutcome(outcome, filename: sanitized, byteCount: partBytesWritten)
                    }
                }
            }
        } catch WiFiTransferStreamError.storageLimitExceeded {
            await sendJSONOutcome(
                statusCode: 507,
                reasonPhrase: "Insufficient Storage",
                payload: ["status": "failed", "reason": String(localized: "Not enough free storage on this device (keeps 1 GB free).")],
                extraHeaders: extraHeaders,
                on: connection
            )
            return
        } catch WiFiTransferStreamError.truncatedUpload {
            await sendJSONOutcome(
                statusCode: 400,
                reasonPhrase: "Bad Request",
                payload: ["status": "failed", "reason": String(localized: "The transfer was interrupted. Send the files again.")],
                extraHeaders: extraHeaders,
                on: connection
            )
            return
        } catch {
            if Self.isOutOfSpaceError(error) {
                await sendJSONOutcome(
                    statusCode: 507,
                    reasonPhrase: "Insufficient Storage",
                    payload: ["status": "failed", "reason": String(localized: "Not enough free storage on this device (keeps 1 GB free).")],
                    extraHeaders: extraHeaders,
                    on: connection
                )
                return
            }
            await sendJSONOutcome(
                statusCode: 400,
                reasonPhrase: "Bad Request",
                payload: ["status": "failed", "reason": String(localized: "The file could not be received. Send it again.")],
                extraHeaders: extraHeaders,
                on: connection
            )
            return
        }

        guard !outcomes.isEmpty else {
            await sendJSONOutcome(
                statusCode: 400,
                reasonPhrase: "Bad Request",
                payload: ["status": "failed", "reason": String(localized: "No audio files were included in the upload.")],
                extraHeaders: extraHeaders,
                on: connection
            )
            return
        }

        if outcomes.count == 1, let only = outcomes.first {
            await respondToSingleOutcome(
                outcome: only.outcome,
                filename: only.filename,
                byteCount: only.bytes,
                alreadyRecorded: true,
                extraHeaders: extraHeaders,
                on: connection
            )
            return
        }

        let refusedItems = outcomes.compactMap { item -> String? in
            if case .refused(let reason) = item.outcome { return reason }
            return nil
        }
        let outOfSpaceItems = outcomes.compactMap { item -> String? in
            if case .outOfSpace(let reason) = item.outcome { return reason }
            return nil
        }
        let importedCount = outcomes.filter {
            if case .imported = $0.outcome { return true }
            return false
        }.count
        let statusCode: Int
        let reasonPhrase: String
        let statusString: String
        if !outOfSpaceItems.isEmpty && importedCount == 0 {
            statusCode = 507
            reasonPhrase = "Insufficient Storage"
            statusString = "failed"
        } else if !refusedItems.isEmpty && importedCount == 0 {
            statusCode = 415
            reasonPhrase = "Unsupported Media Type"
            statusString = "refused"
        } else {
            statusCode = 200
            reasonPhrase = "OK"
            statusString = "completed"
        }
        var payload: [String: Any] = [
            "status": statusString,
            "imported": importedCount,
            "total": outcomes.count
        ]
        if let firstSpace = outOfSpaceItems.first, statusCode == 507 {
            payload["reason"] = firstSpace
        } else if let firstRefusal = refusedItems.first {
            payload["reason"] = firstRefusal
        }
        await sendJSONOutcome(
            statusCode: statusCode,
            reasonPhrase: reasonPhrase,
            payload: payload,
            extraHeaders: extraHeaders,
            on: connection
        )
    }

    private func respondToSingleOutcome(
        outcome: WiFiUploadImportOutcome,
        filename: String,
        byteCount: Int64,
        alreadyRecorded: Bool = false,
        extraHeaders: [(String, String)] = [],
        on connection: NWConnection
    ) async {
        if !alreadyRecorded {
            recordOutcome(outcome, filename: filename, byteCount: byteCount)
        }

        switch outcome {
        case .imported(let title, let artist):
            await sendJSONOutcome(
                statusCode: 200,
                reasonPhrase: "OK",
                payload: [
                    "status": "imported",
                    "filename": filename,
                    "title": title,
                    "artist": artist,
                    "message": "Added to library"
                ],
                extraHeaders: extraHeaders,
                on: connection
            )
        case .duplicate(let existingTitle):
            await sendJSONOutcome(
                statusCode: 200,
                reasonPhrase: "OK",
                payload: [
                    "status": "duplicate",
                    "filename": filename,
                    "title": existingTitle,
                    "message": "Already in library (identical audio)"
                ],
                extraHeaders: extraHeaders,
                on: connection
            )
        case .refused(let reason):
            await sendJSONOutcome(
                statusCode: 415,
                reasonPhrase: "Unsupported Media Type",
                payload: [
                    "status": "refused",
                    "filename": filename,
                    "reason": reason
                ],
                extraHeaders: extraHeaders,
                on: connection
            )
        case .failed(let reason):
            await sendJSONOutcome(
                statusCode: 422,
                reasonPhrase: "Unprocessable Entity",
                payload: [
                    "status": "failed",
                    "filename": filename,
                    "reason": reason
                ],
                extraHeaders: extraHeaders,
                on: connection
            )
        case .outOfSpace(let reason):
            await sendJSONOutcome(
                statusCode: 507,
                reasonPhrase: "Insufficient Storage",
                payload: [
                    "status": "failed",
                    "filename": filename,
                    "reason": reason
                ],
                extraHeaders: extraHeaders,
                on: connection
            )
        }
    }

    private func recordOutcome(_ outcome: WiFiUploadImportOutcome, filename: String, byteCount: Int64) {
        let record: WiFiTransferRecord
        switch outcome {
        case .imported(let title, _):
            record = WiFiTransferRecord(filename: filename, displayTitle: title.isEmpty ? filename : title, byteCount: byteCount, status: .imported)
        case .duplicate(let existingTitle):
            record = WiFiTransferRecord(filename: filename, displayTitle: existingTitle.isEmpty ? filename : existingTitle, byteCount: byteCount, status: .duplicate)
        case .refused(let reason):
            record = WiFiTransferRecord(filename: filename, displayTitle: filename, byteCount: byteCount, status: .refused(reason))
        case .failed(let reason), .outOfSpace(let reason):
            record = WiFiTransferRecord(filename: filename, displayTitle: filename, byteCount: byteCount, status: .failed(reason))
        }
        recordTransfer(record)
    }

    private func recordTransfer(_ record: WiFiTransferRecord) {
        lock.withLock {
            recentRecords.insert(record, at: 0)
            if recentRecords.count > 200 {
                recentRecords.removeLast(recentRecords.count - 200)
            }
        }
        onTransferRecorded?(record)
    }

    // MARK: - Low-Level Streaming I/O Helpers

    private func readRequestHead(from connection: NWConnection) async throws -> ParsedHTTPRequestHead? {
        let delimiter = Data("\r\n\r\n".utf8)
        var buffer = Data()

        while true {
            if let range = buffer.range(of: delimiter) {
                let headerData = Data(buffer[buffer.startIndex..<range.lowerBound])
                let leftover = Data(buffer[range.upperBound..<buffer.endIndex])
                return Self.parseHTTPHead(headerData: headerData, leftover: leftover)
            }
            if buffer.count > 65_536 {
                throw SonoKeepError.corruptFile("HTTP request header exceeded 64 KB limit")
            }
            guard let chunk = try await receiveChunk(from: connection, timeoutSeconds: headerIdleTimeoutSeconds), !chunk.isEmpty else {
                return nil
            }
            buffer.append(chunk)
        }
    }

    private static func parseHTTPHead(headerData: Data, leftover: Data) -> ParsedHTTPRequestHead? {
        guard let text = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0])
        let rawTarget = String(parts[1])

        var path = rawTarget
        var queryItems: [String: String] = [:]
        if let components = URLComponents(string: "http://localhost" + rawTarget) {
            path = components.path.isEmpty ? "/" : components.path
            for item in components.queryItems ?? [] {
                if let value = item.value {
                    queryItems[item.name.lowercased()] = value
                }
            }
        } else if let qIdx = rawTarget.firstIndex(of: "?") {
            path = String(rawTarget[..<qIdx])
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = val
        }

        return ParsedHTTPRequestHead(
            method: method,
            path: path,
            queryItems: queryItems,
            headers: headers,
            leftoverBody: leftover
        )
    }

    private func streamFixedLengthBody(
        initialBuffer: Data,
        expectedLength: Int64,
        maxBytes: Int64?,
        into handle: FileHandle,
        from connection: NWConnection,
        filename: String
    ) async throws -> Int64 {
        if let maxBytes, expectedLength > maxBytes {
            throw WiFiTransferStreamError.storageLimitExceeded(maxBytes: maxBytes)
        }
        var written: Int64 = 0
        if !initialBuffer.isEmpty && expectedLength > 0 {
            let take = Int(min(Int64(initialBuffer.count), expectedLength))
            try handle.write(contentsOf: initialBuffer.prefix(take))
            written += Int64(take)
        }
        // A song that is there within 0.3 seconds shows nothing but its result.
        var nextReport = ContinuousClock.now + .milliseconds(300)
        var hasReported = false
        defer { if hasReported { onReceiving?(nil) } }
        while written < expectedLength {
            if let onReceiving, ContinuousClock.now >= nextReport {
                nextReport = ContinuousClock.now + .milliseconds(200)
                hasReported = true
                onReceiving(WiFiIncomingFile(filename: filename, received: written, total: expectedLength))
            }
            guard let chunk = try await receiveChunk(from: connection, timeoutSeconds: bodyIdleTimeoutSeconds), !chunk.isEmpty else {
                break
            }
            let remaining = expectedLength - written
            let take = Int(min(Int64(chunk.count), remaining))
            if take > 0 {
                if let maxBytes, written + Int64(take) > maxBytes {
                    throw WiFiTransferStreamError.storageLimitExceeded(maxBytes: maxBytes)
                }
                try handle.write(contentsOf: chunk.prefix(take))
                written += Int64(take)
            }
        }
        guard written == expectedLength else {
            throw WiFiTransferStreamError.truncatedUpload(expected: expectedLength, received: written)
        }
        return written
    }

    private func streamChunkedBody(
        initialBuffer: Data,
        maxBytes: Int64?,
        into handle: FileHandle,
        from connection: NWConnection
    ) async throws -> Int64 {
        var buffer = initialBuffer
        var totalWritten: Int64 = 0
        let crlf = Data("\r\n".utf8)

        func readMore() async throws -> Bool {
            guard let chunk = try await receiveChunk(from: connection, timeoutSeconds: bodyIdleTimeoutSeconds), !chunk.isEmpty else {
                return false
            }
            buffer.append(chunk)
            return true
        }

        while true {
            var lineRange: Range<Data.Index>?
            while lineRange == nil {
                if let r = buffer.range(of: crlf) {
                    lineRange = r
                    break
                }
                guard buffer.count <= Self.maxChunkSizeLineBytes else {
                    throw SonoKeepError.corruptFile("HTTP chunk size line exceeded limit")
                }
                guard try await readMore() else {
                    throw WiFiTransferStreamError.truncatedUpload(expected: totalWritten + 1, received: totalWritten)
                }
            }
            guard let r = lineRange else { break }
            guard r.lowerBound - buffer.startIndex <= Self.maxChunkSizeLineBytes else {
                throw SonoKeepError.corruptFile("HTTP chunk size line exceeded limit")
            }
            let sizeLine = String(decoding: buffer[buffer.startIndex..<r.lowerBound], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex..<r.upperBound)

            let hexToken = sizeLine.split(separator: ";", maxSplits: 1).first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // Any size up to the largest number would overflow once it is added to what is already here.
            guard !hexToken.isEmpty,
                  hexToken.allSatisfy(\.isHexDigit),
                  let chunkSize = Int(hexToken, radix: 16),
                  (0...(1 << 50)).contains(chunkSize) else {
                throw SonoKeepError.corruptFile("Invalid HTTP chunked transfer size")
            }
            if chunkSize == 0 {
                break
            }

            var remainingInChunk = chunkSize
            while remainingInChunk > 0 {
                if buffer.isEmpty {
                    guard try await readMore() else {
                        throw WiFiTransferStreamError.truncatedUpload(expected: totalWritten + Int64(remainingInChunk), received: totalWritten)
                    }
                }
                let take = min(buffer.count, remainingInChunk)
                if take > 0 {
                    if let maxBytes, totalWritten + Int64(take) > maxBytes {
                        throw WiFiTransferStreamError.storageLimitExceeded(maxBytes: maxBytes)
                    }
                    try handle.write(contentsOf: buffer.prefix(take))
                    buffer.removeFirst(take)
                    remainingInChunk -= take
                    totalWritten += Int64(take)
                }
            }

            // Consume trailing "\r\n" after chunk payload
            while buffer.count < 2 {
                guard try await readMore() else { break }
            }
            if buffer.prefix(2) == crlf {
                buffer.removeFirst(2)
            }
        }
        return totalWritten
    }

    private final class OneShotContinuation<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var resumed = false
        private let continuation: CheckedContinuation<T, Error>
        private var timeoutItem: DispatchWorkItem?

        init(continuation: CheckedContinuation<T, Error>) {
            self.continuation = continuation
        }

        func armTimeout(seconds: TimeInterval, on queue: DispatchQueue, onTimeout: @escaping @Sendable () -> Void) {
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let didWin = self.lock.withLock { () -> Bool in
                    guard !self.resumed else { return false }
                    self.resumed = true
                    self.timeoutItem = nil
                    return true
                }
                guard didWin else { return }
                onTimeout()
                self.continuation.resume(throwing: URLError(.timedOut))
            }
            let shouldSchedule = lock.withLock { () -> Bool in
                guard !resumed else { return false }
                timeoutItem = item
                return true
            }
            if shouldSchedule {
                queue.asyncAfter(deadline: .now() + seconds, execute: item)
            }
        }

        func resume(with result: Result<T, Error>) {
            let (didWin, item) = lock.withLock { () -> (Bool, DispatchWorkItem?) in
                guard !resumed else { return (false, nil) }
                resumed = true
                let pending = timeoutItem
                timeoutItem = nil
                return (true, pending)
            }
            item?.cancel()
            if didWin {
                continuation.resume(with: result)
            }
        }
    }

    private func drainBytes(_ count: Int64, on connection: NWConnection) async {
        var remaining = count
        while remaining > 0 {
            guard let chunk = try? await receiveChunk(from: connection, timeoutSeconds: headerIdleTimeoutSeconds), !chunk.isEmpty else {
                break
            }
            remaining -= Int64(chunk.count)
        }
    }

    private func receiveChunk(from connection: NWConnection, timeoutSeconds: TimeInterval? = nil) async throws -> Data? {
        let timeout = timeoutSeconds ?? bodyIdleTimeoutSeconds
        return try await withCheckedThrowingContinuation { continuation in
            let oneShot = OneShotContinuation(continuation: continuation)
            oneShot.armTimeout(seconds: timeout, on: queue) {
                connection.cancel()
            }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { content, _, isComplete, error in
                if let error {
                    oneShot.resume(with: .failure(error))
                } else if let content, !content.isEmpty {
                    oneShot.resume(with: .success(content))
                } else if isComplete {
                    oneShot.resume(with: .success(nil))
                } else {
                    oneShot.resume(with: .success(nil))
                }
            }
        }
    }

    private func sendJSONOutcome(
        statusCode: Int,
        reasonPhrase: String,
        payload: [String: Any],
        extraHeaders: [(String, String)] = [],
        on connection: NWConnection
    ) async {
        let body = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        try? await sendResponse(
            statusCode: statusCode,
            reasonPhrase: reasonPhrase,
            contentType: "application/json; charset=utf-8",
            body: body,
            extraHeaders: extraHeaders,
            on: connection
        )
    }

    private func sendResponse(
        statusCode: Int,
        reasonPhrase: String,
        contentType: String,
        body: Data,
        extraHeaders: [(String, String)] = [],
        on connection: NWConnection
    ) async throws {
        var header = "HTTP/1.1 \(statusCode) \(reasonPhrase)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Cache-Control: no-store\r\n"
        for (name, value) in extraHeaders {
            header += "\(name): \(value)\r\n"
        }
        header += "Connection: close\r\n\r\n"

        var packet = Data(header.utf8)
        packet.append(body)
        try await sendRaw(packet, on: connection)
    }

    private func sendRaw(_ data: Data, on connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let oneShot = OneShotContinuation(continuation: continuation)
            oneShot.armTimeout(seconds: headerIdleTimeoutSeconds, on: queue) {
                connection.cancel()
            }
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    oneShot.resume(with: .failure(error))
                } else {
                    oneShot.resume(with: .success(()))
                }
            })
        }
    }

    // MARK: - Header & Filename Parsing Helpers

    public static func sanitizeFilename(_ raw: String) -> String {
        let stripped = raw
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else {
            return "upload.audio"
        }
        let normalizedSlashes = stripped.replacingOccurrences(of: "\\", with: "/")
        let base = URL(fileURLWithPath: normalizedSlashes).lastPathComponent
        let cleaned = base
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." || cleaned == "/" || cleaned.contains("/") {
            return "upload.audio"
        }
        return cleaned
    }

    private static func extractMultipartBoundary(from contentType: String) -> String? {
        for part in splitHeaderParameters(contentType) {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("boundary=") {
                var val = String(trimmed.dropFirst("boundary=".count))
                if val.hasPrefix("\"") && val.hasSuffix("\"") && val.count >= 2 {
                    val = String(val.dropFirst().dropLast())
                }
                return val.isEmpty ? nil : val
            }
        }
        return nil
    }

    internal static func splitHeaderParameters(_ headerLine: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false
        for ch in headerLine {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" && inQuotes {
                escaped = true
                current.append(ch)
                continue
            }
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if ch == ";" && !inQuotes {
                result.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }

    internal static func extractMultipartFilename(from headerData: Data) -> String? {
        guard let text = String(data: headerData, encoding: .utf8) else { return nil }
        for line in text.components(separatedBy: "\r\n") {
            guard line.lowercased().hasPrefix("content-disposition:") else { continue }
            var extendedFilename: String?
            var basicFilename: String?
            for segment in splitHeaderParameters(line) {
                let trimmed = segment.trimmingCharacters(in: .whitespaces)
                let lower = trimmed.lowercased()
                if lower.hasPrefix("filename*=") {
                    var raw = String(trimmed.dropFirst("filename*=".count)).trimmingCharacters(in: .whitespaces)
                    if raw.hasPrefix("\"") && raw.hasSuffix("\"") && raw.count >= 2 {
                        raw = String(raw.dropFirst().dropLast())
                    }
                    if let range = raw.range(of: "''") {
                        let encoded = String(raw[range.upperBound...])
                        let decoded = encoded.removingPercentEncoding ?? encoded
                        if !decoded.isEmpty { extendedFilename = decoded }
                    }
                } else if lower.hasPrefix("filename=") {
                    var val = String(trimmed.dropFirst("filename=".count)).trimmingCharacters(in: .whitespaces)
                    if val.hasPrefix("\"") && val.hasSuffix("\"") && val.count >= 2 {
                        val = String(val.dropFirst().dropLast())
                            .replacingOccurrences(of: "\\\"", with: "\"")
                            .replacingOccurrences(of: "\\\\", with: "\\")
                    }
                    if !val.isEmpty { basicFilename = val }
                }
            }
            if let resolved = extendedFilename ?? basicFilename {
                return resolved
            }
        }
        return nil
    }

    // MARK: - Minimalist Zero-External-Resource Browser Upload Page

    private static func scriptText(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
    }

    public static let uploadPageHTML: String = """
    <!doctype html>
    <html lang="en">
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <title>SonoKeep Wi-Fi Transfer</title>
      <style>
        :root {
          color-scheme: light dark;
          --bg: #f5f5f7;
          --card: #ffffff;
          --border: rgba(0, 0, 0, 0.12);
          --text: #1d1d1f;
          --muted: #6e6e73;
          --accent: #0071e3;
          --ok: #1b7f4b;
          --warn: #b25a00;
          --err: #c9342a;
        }
        @media (prefers-color-scheme: dark) {
          :root {
            --bg: #111113;
            --card: #1c1c1e;
            --border: rgba(255, 255, 255, 0.14);
            --text: #f5f5f7;
            --muted: #98989d;
            --accent: #0a84ff;
            --ok: #30d158;
            --warn: #ff9f0a;
            --err: #ff453a;
          }
        }
        * { box-sizing: border-box; }
        body {
          margin: 0;
          font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
          background: var(--bg);
          color: var(--text);
          line-height: 1.45;
        }
        main {
          max-width: 680px;
          margin: 0 auto;
          padding: 32px 20px 48px;
        }
        h1 {
          margin: 0 0 6px;
          font-size: 26px;
          font-weight: 600;
          letter-spacing: -0.02em;
        }
        p.sub {
          margin: 0 0 24px;
          color: var(--muted);
          font-size: 15px;
        }
        .dropzone {
          background: var(--card);
          border: 1.5px dashed var(--border);
          border-radius: 14px;
          padding: 36px 24px;
          text-align: center;
          transition: border-color 0.15s ease, background-color 0.15s ease;
        }
        .dropzone.active {
          border-color: var(--accent);
        }
        .dropzone p {
          margin: 0 0 18px;
          font-size: 16px;
          font-weight: 500;
        }
        .actions {
          display: flex;
          flex-wrap: wrap;
          gap: 10px;
          justify-content: center;
        }
        button {
          appearance: none;
          border: 1px solid var(--border);
          background: var(--card);
          color: var(--text);
          border-radius: 10px;
          padding: 10px 16px;
          font-size: 14px;
          font-weight: 500;
          cursor: pointer;
        }
        button.primary {
          background: var(--accent);
          border-color: var(--accent);
          color: #ffffff;
        }
        .formats {
          margin-top: 16px;
          font-size: 13px;
          color: var(--muted);
        }
        .summary {
          margin-top: 20px;
          font-size: 14px;
          color: var(--muted);
          min-height: 20px;
        }
        .list {
          margin-top: 12px;
          background: var(--card);
          border: 1px solid var(--border);
          border-radius: 12px;
          overflow: hidden;
          display: none;
        }
        .list.visible { display: block; }
        .row {
          display: flex;
          justify-content: space-between;
          align-items: baseline;
          gap: 12px;
          padding: 11px 14px;
          border-bottom: 1px solid var(--border);
          font-size: 14px;
        }
        .row:last-child { border-bottom: none; }
        .name {
          overflow: hidden;
          text-overflow: ellipsis;
          white-space: nowrap;
          font-weight: 500;
        }
        .status {
          flex-shrink: 0;
          max-width: 65%;
          overflow-wrap: anywhere;
          font-size: 13px;
          color: var(--muted);
          text-align: right;
        }
        .status.ok { color: var(--ok); }
        .status.warn { color: var(--warn); }
        .status.err { color: var(--err); }
      </style>
    </head>
    <body>
      <main>
        <h1>SonoKeep Wi-Fi Transfer</h1>
        <p class="sub">\(String(localized: "Send audio files or folders directly to your iPhone or iPad over local Wi-Fi."))</p>
        <div style="margin:0 0 14px;display:flex;align-items:center;gap:10px;flex-wrap:wrap;">
          <label for="pinInput" style="font-size:14px;font-weight:600;">\(String(localized: "6-Digit PIN"))</label>
          <input id="pinInput" type="text" inputmode="numeric" maxlength="6" placeholder="000000" autocomplete="one-time-code" style="width:118px;padding:8px 10px;border-radius:8px;border:1px solid var(--border);background:var(--bg);color:var(--text);font:600 16px/1 ui-monospace,SFMono-Regular,Menlo,monospace;letter-spacing:0.16em;text-align:center;">
          <span style="font-size:13px;color:var(--muted);">\(String(localized: "Shown on your iPhone or iPad"))</span>
        </div>
        <section id="dropzone" class="dropzone">
          <p>\(String(localized: "Drop audio files or folders here"))</p>
          <div class="actions">
            <button id="pickFiles" class="primary" type="button">\(String(localized: "Choose Files"))</button>
            <button id="pickFolder" type="button">\(String(localized: "Choose Folder"))</button>
          </div>
          <input id="fileInput" type="file" multiple hidden>
          <input id="folderInput" type="file" webkitdirectory directory multiple hidden>
          <div class="formats">
            \(String(localized: "Supported: FLAC, ALAC, AAC, MP3, WAV, AIFF, Ogg Vorbis, Opus, WavPack, APE, and DSD (.dsf, .dff decoded to PCM on device)."))
            \(String(localized: "WMA (.wma) is not supported on iPhone and iPad."))
          </div>
        </section>
        <div id="summary" class="summary" aria-live="polite"></div>
        <button id="stop" type="button" style="display:none;margin-top:10px;">\(String(localized: "Stop"))</button>
        <section id="list" class="list" aria-label="\(String(localized: "Uploaded files"))"></section>
      </main>
      <script>
        (function () {
          const dropzone = document.getElementById('dropzone');
          const pinInput = document.getElementById('pinInput');
          const fileInput = document.getElementById('fileInput');
          const folderInput = document.getElementById('folderInput');
          const pickFiles = document.getElementById('pickFiles');
          const pickFolder = document.getElementById('pickFolder');
          const summary = document.getElementById('summary');
          const list = document.getElementById('list');
          const stopButton = document.getElementById('stop');
          const stoppedText = '\(scriptText(String(localized: "Stopped")))';

          let activeQueue = [];
          let running = false;
          let pausedForAuth = false;
          let completed = 0;
          let total = 0;
          let stopped = false;
          let currentUpload = null;

          stopButton.addEventListener('click', () => {
            stopped = true;
            for (const job of activeQueue) job.statusEl.textContent = stoppedText;
            activeQueue = [];
            if (currentUpload) currentUpload.abort();
          });

          // fetch() cannot say how much of a file was sent.
          function upload(url, pin, file, onPercent) {
            return new Promise((resolve, reject) => {
              const request = new XMLHttpRequest();
              currentUpload = request;
              request.open('POST', url);
              request.setRequestHeader('Content-Type', 'application/octet-stream');
              request.setRequestHeader('X-SonoKeep-PIN', pin);
              request.upload.onprogress = (e) => {
                if (e.lengthComputable && e.total > 0) onPercent(Math.floor(e.loaded * 100 / e.total));
              };
              request.onload = () => resolve({
                ok: request.status >= 200 && request.status < 300,
                status: request.status,
                json: async () => JSON.parse(request.responseText)
              });
              request.onerror = () => reject(new Error('connection'));
              request.onabort = () => reject(new Error('stopped'));
              request.onloadend = () => { currentUpload = null; };
              request.send(file);
            });
          }

          if (pinInput) {
            pinInput.addEventListener('input', () => {
              const val = (pinInput.value || '').trim();
              if (pausedForAuth && val.length === 6 && !running && activeQueue.length > 0) {
                pausedForAuth = false;
                processQueue();
              }
            });
            pinInput.addEventListener('keydown', (e) => {
              if (e.key === 'Enter' && pausedForAuth && !running && activeQueue.length > 0) {
                pausedForAuth = false;
                processQueue();
              }
            });
          }

          pickFiles.addEventListener('click', () => fileInput.click());
          pickFolder.addEventListener('click', () => folderInput.click());

          fileInput.addEventListener('change', () => {
            enqueueFiles(Array.from(fileInput.files || []));
            fileInput.value = '';
          });

          folderInput.addEventListener('change', () => {
            enqueueFiles(Array.from(folderInput.files || []));
            folderInput.value = '';
          });

          // On the whole page: beside the box, the browser would open the file in place of this page and end the transfer.
          ['dragenter', 'dragover'].forEach((ev) => {
            document.addEventListener(ev, (e) => {
              e.preventDefault();
              dropzone.classList.add('active');
            });
          });

          ['dragleave', 'drop'].forEach((ev) => {
            document.addEventListener(ev, (e) => {
              e.preventDefault();
              dropzone.classList.remove('active');
            });
          });

          document.addEventListener('drop', async (e) => {
            // The browser empties the drop at the first await, so everything is taken out of it before.
            const files = Array.from(e.dataTransfer.files || []);
            const dropped = Array.from(e.dataTransfer.items || []).map((item) => (
              (item.webkitGetAsEntry && item.webkitGetAsEntry()) || (item.getAsFile && item.getAsFile())
            ));
            const collected = [];
            for (const entry of dropped) {
              if (entry instanceof File) {
                collected.push(entry);
              } else if (entry) {
                await collectEntry(entry, collected);
              }
            }
            if (collected.length === 0) {
              enqueueFiles(files);
            } else {
              enqueueFiles(collected);
            }
          });

          function collectEntry(entry, out) {
            return new Promise((resolve) => {
              if (entry.isFile) {
                entry.file((file) => {
                  if (!file.name.startsWith('.')) out.push(file);
                  resolve();
                }, () => resolve());
              } else if (entry.isDirectory) {
                const reader = entry.createReader();
                const readBatch = () => {
                  reader.readEntries(async (entries) => {
                    if (!entries.length) {
                      resolve();
                      return;
                    }
                    for (const child of entries) {
                      await collectEntry(child, out);
                    }
                    readBatch();
                  }, () => resolve());
                };
                readBatch();
              } else {
                resolve();
              }
            });
          }

          function enqueueFiles(files) {
            const filtered = files.filter((f) => f && f.name && !f.name.startsWith('.'));
            if (!filtered.length) return;
            list.classList.add('visible');
            for (const file of filtered) {
              const row = document.createElement('div');
              row.className = 'row';
              const nameEl = document.createElement('span');
              nameEl.className = 'name';
              nameEl.textContent = file.name;
              const statusEl = document.createElement('span');
              statusEl.className = 'status';
              statusEl.textContent = '\(scriptText(String(localized: "Queued")))';
              row.appendChild(nameEl);
              row.appendChild(statusEl);
              list.prepend(row);
              activeQueue.push({ file, statusEl });
              total += 1;
            }
            updateSummary();
            if (!running && !pausedForAuth) processQueue();
          }

          function updateSummary() {
            if (pausedForAuth) {
              summary.textContent = '\(scriptText(String(localized: "Paused: enter the 6-digit PIN shown on your device (\("{waiting}") waiting)")))'.replace('{waiting}', activeQueue.length);
              return;
            }
            summary.textContent = running
              ? '\(scriptText(String(localized: "Transferring \("{done}") of \("{total}") files")))'.replace('{done}', completed).replace('{total}', total)
              : '\(scriptText(String(localized: "Finished \("{done}") of \("{total}") files")))'.replace('{done}', completed).replace('{total}', total);
          }

          async function processQueue() {
            running = true;
            stopped = false;
            pausedForAuth = false;
            stopButton.style.display = '';
            while (activeQueue.length > 0) {
              const job = activeQueue.shift();
              job.statusEl.className = 'status';
              job.statusEl.textContent = '\(scriptText(String(localized: "Uploading")))';
              updateSummary();
              try {
                // Japanese keyboards type full-width digits, which no request can carry.
                const pin = (pinInput && pinInput.value ? pinInput.value.normalize('NFKC').replace(/[^0-9]/g, '') : '');
                const query = '?filename=' + encodeURIComponent(job.file.name);
                // Ask first, without the file: an answer in the middle of a large upload would only show as a lost connection.
                let response = await fetch('/check' + query + '&size=' + job.file.size, {
                  method: 'POST',
                  credentials: 'same-origin',
                  headers: { 'X-SonoKeep-PIN': pin }
                });
                if (stopped) throw new Error('stopped');
                if (response.ok) {
                  response = await upload('/upload' + query, pin, job.file, (percent) => {
                    job.statusEl.textContent = '\(scriptText(String(localized: "Uploading"))) ' + percent + '%';
                  });
                }
                let data = {};
                try { data = await response.json(); } catch (_) {}
                if (response.status === 429 || data.status === 'locked_out') {
                  job.statusEl.className = 'status err';
                  job.statusEl.textContent = data.reason || '\(scriptText(String(localized: "Too many wrong PIN attempts. Wait and try again.")))';
                  activeQueue.unshift(job);
                  pausedForAuth = true;
                  if (pinInput) { pinInput.focus(); pinInput.select(); }
                  break;
                } else if (response.status === 401 || data.status === 'unauthorized') {
                  job.statusEl.className = 'status err';
                  job.statusEl.textContent = data.reason || '\(scriptText(String(localized: "Invalid PIN. Enter the 6-digit PIN shown on your device.")))';
                  activeQueue.unshift(job);
                  pausedForAuth = true;
                  if (pinInput) { pinInput.focus(); pinInput.select(); }
                  break;
                } else if (response.status === 507) {
                  job.statusEl.className = 'status err';
                  job.statusEl.textContent = data.reason || '\(scriptText(String(localized: "Not enough free storage on device.")))';
                } else if (response.status === 415 || data.status === 'refused') {
                  job.statusEl.className = 'status err';
                  job.statusEl.textContent = data.reason || '\(scriptText(String(localized: "Format not supported on iPhone and iPad.")))';
                } else if (data.status === 'duplicate') {
                  job.statusEl.className = 'status warn';
                  job.statusEl.textContent = '\(scriptText(String(localized: "Already in library")))';
                } else if (response.ok) {
                  job.statusEl.className = 'status ok';
                  job.statusEl.textContent = '\(scriptText(String(localized: "Added")))';
                } else {
                  job.statusEl.className = 'status err';
                  job.statusEl.textContent = data.reason || '\(scriptText(String(localized: "Transfer failed")))';
                }
              } catch (_) {
                job.statusEl.className = 'status err';
                job.statusEl.textContent = stopped ? stoppedText : '\(scriptText(String(localized: "Connection lost")))';
              }
              completed += 1;
              updateSummary();
            }
            running = false;
            stopButton.style.display = 'none';
            updateSummary();
          }
        })();
      </script>
    </body>
    </html>
    """
}
