#if os(macOS)
import Foundation
import Network
import SonoKeepCore

/// Callback bridge connecting the LAN `MacRemoteControlServer` to `AppState` on `@MainActor`.
public struct MacRemoteControlHandlers: Sendable {
    public var fetchStatus: @Sendable () async -> RemoteNowPlayingSnapshot
    public var searchLibrary: @Sendable (_ query: String) async -> [RemoteQueueItem]
    public var executeCommand: @Sendable (_ command: RemoteControlCommandPayload) async -> RemoteNowPlayingSnapshot

    public init(
        fetchStatus: @escaping @Sendable () async -> RemoteNowPlayingSnapshot,
        searchLibrary: @escaping @Sendable (_ query: String) async -> [RemoteQueueItem],
        executeCommand: @escaping @Sendable (_ command: RemoteControlCommandPayload) async -> RemoteNowPlayingSnapshot
    ) {
        self.fetchStatus = fetchStatus
        self.searchLibrary = searchLibrary
        self.executeCommand = executeCommand
    }
}

/// Opt-in Local LAN Remote Control Server for iPhone/iPad ("SonoKeep Remote").
///
/// Security & Privacy guarantees:
/// - Strictly **OFF by default** — zero open sockets and zero Bonjour advertisements until enabled by the user.
/// - Every request requires constant-time bearer token authentication (`X-SonoKeep-Remote-Token`).
/// - Advertises `_sonokeep-remote._tcp` on local Wi-Fi when running so SonoKeep iOS discovers the Mac automatically.
public final class MacRemoteControlServer: @unchecked Sendable {
    public struct Configuration: Sendable, Equatable {
        public var port: UInt16
        public var sharedToken: String
        public var advertiseBonjour: Bool
        public var serviceName: String

        public init(
            port: UInt16 = RemoteControlConstants.defaultPort,
            sharedToken: String,
            advertiseBonjour: Bool = true,
            serviceName: String = Host.current().localizedName ?? "SonoKeep Mac"
        ) {
            self.port = port
            self.sharedToken = sharedToken
            self.advertiseBonjour = advertiseBonjour
            self.serviceName = serviceName
        }
    }

    private final class ResumeGate: @unchecked Sendable {
        private let lock = NSLock()
        private var resumed = false
        func claim() -> Bool {
            lock.withLock {
                if resumed { return false }
                resumed = true
                return true
            }
        }
    }

    private let handlers: MacRemoteControlHandlers
    private let queue = DispatchQueue(label: "audio.sonokeep.remote.server", qos: .userInitiated)
    private let lock = NSLock()
    private var listener: NWListener?
    private var activeConfig: Configuration?
    private var boundPort: UInt16 = 0

    public init(handlers: MacRemoteControlHandlers) {
        self.handlers = handlers
    }

    public var isRunning: Bool {
        lock.withLock { listener != nil }
    }

    public var listeningPort: UInt16 {
        lock.withLock { boundPort }
    }

    @discardableResult
    public func start(configuration: Configuration) async throws -> UInt16 {
        stop()
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let nwListener: NWListener
        if configuration.port == 0 {
            nwListener = try NWListener(using: params)
        } else if let nwPort = NWEndpoint.Port(rawValue: configuration.port) {
            nwListener = try NWListener(using: params, on: nwPort)
        } else {
            nwListener = try NWListener(using: params)
        }

        if configuration.advertiseBonjour {
            nwListener.service = NWListener.Service(
                name: configuration.serviceName,
                type: RemoteControlConstants.bonjourServiceType
            )
        }

        lock.withLock {
            self.listener = nwListener
            self.activeConfig = configuration
        }

        nwListener.newConnectionHandler = { [weak self] connection in
            self?.handleConnection(connection)
        }

        let gate = ResumeGate()
        return try await withCheckedThrowingContinuation { continuation in
            nwListener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    let actualPort = nwListener.port?.rawValue ?? configuration.port
                    self?.lock.withLock { self?.boundPort = actualPort }
                    if gate.claim() {
                        continuation.resume(returning: actualPort)
                    }
                case .failed(let error):
                    self?.stop()
                    if gate.claim() {
                        continuation.resume(throwing: error)
                    }
                case .cancelled:
                    if gate.claim() {
                        continuation.resume(throwing: CancellationError())
                    }
                default:
                    break
                }
            }
            nwListener.start(queue: queue)
        }
    }

    public func stop() {
        let old = lock.withLock { () -> NWListener? in
            let l = listener
            listener = nil
            boundPort = 0
            return l
        }
        old?.cancel()
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTPRequest(on: connection, buffer: Data())
    }

    private func receiveHTTPRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let data { accumulated.append(data) }

            let headerDelimiter = Data("\r\n\r\n".utf8)
            if let headerRange = accumulated.range(of: headerDelimiter) {
                let headerData = accumulated[..<headerRange.lowerBound]
                let bodyStart = headerRange.upperBound
                let headerText = String(decoding: headerData, as: UTF8.self)
                let contentLength = Self.parseContentLength(headerText: headerText)
                let bodyAvailable = accumulated.count - bodyStart
                if bodyAvailable >= contentLength || isComplete {
                    let bodyData = Data(accumulated[bodyStart..<min(accumulated.count, bodyStart + max(0, contentLength))])
                    Task {
                        let response = await self.routeRequest(headerText: headerText, body: bodyData)
                        self.sendHTTPResponse(response, on: connection)
                    }
                    return
                }
            }

            if isComplete || accumulated.count > 262_144 {
                connection.cancel()
            } else {
                self.receiveHTTPRequest(on: connection, buffer: accumulated)
            }
        }
    }

    private func routeRequest(headerText: String, body: Data) async -> (status: Int, body: Data) {
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            return (400, Data(#"{"error":"Malformed request"}"#.utf8))
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            return (400, Data(#"{"error":"Malformed request line"}"#.utf8))
        }
        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        // Parse headers case-insensitively
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let k = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            let v = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            headers[k] = v
        }

        // Authenticate constant-time bearer token
        let expectedToken = lock.withLock { activeConfig?.sharedToken ?? "" }
        let provided = headers[RemoteControlConstants.tokenHeaderName.lowercased()]
        guard RemoteTokenVerifier.matches(provided, expected: expectedToken) else {
            return (401, Data(#"{"error":"Unauthorized remote token"}"#.utf8))
        }

        let comps = URLComponents(string: "http://localhost" + rawTarget)
        let path = comps?.path ?? rawTarget

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        switch (method, path) {
        case ("GET", "/api/v1/status"):
            let snapshot = await handlers.fetchStatus()
            let data = (try? encoder.encode(snapshot)) ?? Data("{}".utf8)
            return (200, data)

        case ("GET", "/api/v1/search"):
            let q = comps?.queryItems?.first(where: { $0.name == "q" })?.value ?? ""
            let results = await handlers.searchLibrary(q)
            let payload = RemoteSearchResponse(query: q, results: results)
            let data = (try? encoder.encode(payload)) ?? Data("{}".utf8)
            return (200, data)

        case ("POST", "/api/v1/command"):
            let decoder = JSONDecoder()
            guard let cmd = try? decoder.decode(RemoteControlCommandPayload.self, from: body) else {
                return (400, Data(#"{"error":"Invalid command JSON"}"#.utf8))
            }
            let snapshot = await handlers.executeCommand(cmd)
            let data = (try? encoder.encode(snapshot)) ?? Data("{}".utf8)
            return (200, data)

        default:
            return (404, Data(#"{"error":"Not found"}"#.utf8))
        }
    }

    private func sendHTTPResponse(_ res: (status: Int, body: Data), on connection: NWConnection) {
        let statusText: String
        switch res.status {
        case 200: statusText = "OK"
        case 400: statusText = "Bad Request"
        case 401: statusText = "Unauthorized"
        default: statusText = "Not Found"
        }
        let header = [
            "HTTP/1.1 \(res.status) \(statusText)",
            "Content-Type: application/json; charset=utf-8",
            "Content-Length: \(res.body.count)",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        var wire = Data(header.utf8)
        wire.append(res.body)
        connection.send(content: wire, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func parseContentLength(headerText: String) -> Int {
        for line in headerText.components(separatedBy: "\r\n").dropFirst() {
            let lower = line.lowercased()
            if lower.hasPrefix("content-length:") {
                let raw = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                return max(0, Int(raw) ?? 0)
            }
        }
        return 0
    }
}
#endif
