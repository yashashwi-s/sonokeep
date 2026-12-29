#if os(macOS)
import Foundation
import Network
import SonoKeepCore

/// Callback bridge connecting the LAN `MacRemoteControlServer` to `AppState` on `@MainActor`.
public struct MacRemoteControlHandlers: Sendable {
    public var fetchStatus: @Sendable () async -> RemoteNowPlayingSnapshot
    public var searchLibrary: @Sendable (_ query: String) async -> [RemoteQueueItem]
    public var executeCommand: @Sendable (_ command: RemoteControlCommandPayload) async -> RemoteNowPlayingSnapshot
    public var fetchCurrentArtwork: (@Sendable () async -> (data: Data, mimeType: String, etag: String)?)?
    public var onDisplayActivity: (@Sendable () async -> Void)?

    public init(
        fetchStatus: @escaping @Sendable () async -> RemoteNowPlayingSnapshot,
        searchLibrary: @escaping @Sendable (_ query: String) async -> [RemoteQueueItem],
        executeCommand: @escaping @Sendable (_ command: RemoteControlCommandPayload) async -> RemoteNowPlayingSnapshot,
        fetchCurrentArtwork: (@Sendable () async -> (data: Data, mimeType: String, etag: String)?)? = nil,
        onDisplayActivity: (@Sendable () async -> Void)? = nil
    ) {
        self.fetchStatus = fetchStatus
        self.searchLibrary = searchLibrary
        self.executeCommand = executeCommand
        self.fetchCurrentArtwork = fetchCurrentArtwork
        self.onDisplayActivity = onDisplayActivity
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
        /// Independent read-only credential strictly scoped to `/display*` routes.
        /// Must be non-empty and distinct from `sharedToken`; if empty or equal to `sharedToken`, `/display*` rejects all requests.
        public var displayToken: String
        public var advertiseBonjour: Bool
        public var serviceName: String

        public init(
            port: UInt16 = RemoteControlConstants.defaultPort,
            sharedToken: String,
            displayToken: String = "",
            advertiseBonjour: Bool = true,
            serviceName: String = Host.current().localizedName ?? "SonoKeep Mac"
        ) {
            self.port = port
            self.sharedToken = sharedToken
            self.displayToken = displayToken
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
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var controlAuthThrottle = LoginThrottle()
    private var displayAuthThrottle = LoginThrottle()
    /// A phone or a display needs one or two at a time; more than this is another device misbehaving.
    private static let maxConnections = 64
    /// Each connection serves one request.
    private static let connectionLifetimeSeconds = 30.0
    private var _onUnexpectedStop: (@Sendable (Error) -> Void)?
    /// Called when macOS ends a running server, for example because the network went away.
    public var onUnexpectedStop: (@Sendable (Error) -> Void)? {
        get { lock.withLock { _onUnexpectedStop } }
        set { lock.withLock { _onUnexpectedStop = newValue } }
    }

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
                    } else {
                        let callback = self?.onUnexpectedStop
                        callback?(error)
                    }
                case .cancelled:
                    if gate.claim() {
                        continuation.resume(throwing: CancellationError())
                    }
                default:
                    break
                }
            }
            lock.withLock {
                self.listener = nwListener
                self.activeConfig = configuration
            }
            nwListener.start(queue: queue)
        }
    }

    public func stop() {
        let (old, open) = lock.withLock { () -> (NWListener?, [NWConnection]) in
            let ended = (listener, Array(connections.values))
            listener = nil
            boundPort = 0
            connections = [:]
            controlAuthThrottle = LoginThrottle()
            displayAuthThrottle = LoginThrottle()
            return ended
        }
        old?.cancel()
        open.forEach { $0.cancel() }
    }

    private func handleConnection(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        let accepted = lock.withLock {
            guard listener != nil, connections.count < Self.maxConnections else { return false }
            connections[id] = connection
            return true
        }
        guard accepted else {
            connection.cancel()
            return
        }
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            switch state {
            case .failed:
                connection?.cancel()
            case .cancelled:
                self?.lock.withLock { self?.connections[id] = nil }
            default:
                break
            }
        }
        queue.asyncAfter(deadline: .now() + Self.connectionLifetimeSeconds) { [weak connection] in
            connection?.cancel()
        }
        connection.start(queue: queue)
        receiveHTTPRequest(on: connection, buffer: Data())
    }

    private static let maxRequestBytes = 262_144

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
                // Checked before the token and before any arithmetic: the value comes from any device on the network.
                guard contentLength <= Self.maxRequestBytes else {
                    self.sendHTTPResponse(
                        HTTPResponse(status: 413, contentType: "application/json; charset=utf-8", body: Data(#"{"error":"Request too large"}"#.utf8)),
                        on: connection
                    )
                    return
                }
                let bodyAvailable = accumulated.count - bodyStart
                if bodyAvailable >= contentLength || isComplete {
                    let bodyData = Data(accumulated[bodyStart..<(bodyStart + min(contentLength, bodyAvailable))])
                    let client = LoginThrottle.client(for: connection.endpoint)
                    Task {
                        let response = await self.routeRequest(headerText: headerText, body: bodyData, client: client)
                        self.sendHTTPResponse(response, on: connection)
                    }
                    return
                }
            }

            if isComplete || accumulated.count > Self.maxRequestBytes {
                connection.cancel()
            } else {
                self.receiveHTTPRequest(on: connection, buffer: accumulated)
            }
        }
    }

    internal struct HTTPResponse: Sendable {
        var status: Int
        var contentType: String?
        var body: Data
        var extraHeaders: [(String, String)] = []
    }

    private static let displayAuthCookieName = "sk_display_auth"

    internal func routeRequest(headerText: String, body: Data, client: String, now: Date = Date()) async -> HTTPResponse {
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            return HTTPResponse(status: 400, contentType: "application/json; charset=utf-8", body: Data(#"{"error":"Malformed request"}"#.utf8))
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            return HTTPResponse(status: 400, contentType: "application/json; charset=utf-8", body: Data(#"{"error":"Malformed request line"}"#.utf8))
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

        let (expectedControlToken, expectedDisplayToken, controlRetryAfter, displayRetryAfter) = lock.withLock {
            (
                activeConfig?.sharedToken ?? "",
                activeConfig?.displayToken ?? "",
                controlAuthThrottle.retryAfterSeconds(client, now: now),
                displayAuthThrottle.retryAfterSeconds(client, now: now)
            )
        }
        let comps = URLComponents(string: "http://localhost" + rawTarget)
        let path = comps?.path ?? rawTarget

        if path == "/display" || path == "/display/state" || path == "/display/artwork" {
            // Strictly enforce separation: display routes require a non-empty displayToken distinct from sharedToken.
            guard !expectedDisplayToken.isEmpty,
                  !RemoteTokenVerifier.matches(expectedDisplayToken, expected: expectedControlToken) else {
                return Self.displayUnauthorizedResponse()
            }
            return await routeDisplayRequest(
                method: method,
                path: path,
                comps: comps,
                headers: headers,
                expectedDisplayToken: expectedDisplayToken,
                client: client,
                retryAfter: displayRetryAfter,
                now: now
            )
        }

        if let controlRetryAfter {
            return Self.tooManyRequestsResponse(retryAfter: controlRetryAfter, isDisplayRoute: false)
        }

        // Authenticate constant-time bearer token for /api/* endpoints (strictly sharedToken, never displayToken)
        let provided = headers[RemoteControlConstants.tokenHeaderName.lowercased()]
        let isAuthorized = RemoteTokenVerifier.matches(provided, expected: expectedControlToken)
        lock.withLock {
            if isAuthorized {
                controlAuthThrottle.recordSuccess(client)
            } else {
                controlAuthThrottle.recordFailure(client, credential: provided ?? "", now: now)
            }
        }
        guard isAuthorized else {
            return HTTPResponse(status: 401, contentType: "application/json; charset=utf-8", body: Data(#"{"error":"Unauthorized remote token"}"#.utf8))
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        switch (method, path) {
        case ("GET", "/api/v1/status"):
            let snapshot = await handlers.fetchStatus()
            let data = (try? encoder.encode(snapshot)) ?? Data("{}".utf8)
            return HTTPResponse(status: 200, contentType: "application/json; charset=utf-8", body: data)

        case ("GET", "/api/v1/search"):
            let q = comps?.queryItems?.first(where: { $0.name == "q" })?.value ?? ""
            let results = await handlers.searchLibrary(q)
            let payload = RemoteSearchResponse(query: q, results: results)
            let data = (try? encoder.encode(payload)) ?? Data("{}".utf8)
            return HTTPResponse(status: 200, contentType: "application/json; charset=utf-8", body: data)

        case ("POST", "/api/v1/command"):
            let decoder = JSONDecoder()
            guard let cmd = try? decoder.decode(RemoteControlCommandPayload.self, from: body) else {
                return HTTPResponse(status: 400, contentType: "application/json; charset=utf-8", body: Data(#"{"error":"Invalid command JSON"}"#.utf8))
            }
            let snapshot = await handlers.executeCommand(cmd)
            let data = (try? encoder.encode(snapshot)) ?? Data("{}".utf8)
            return HTTPResponse(status: 200, contentType: "application/json; charset=utf-8", body: data)

        default:
            return HTTPResponse(status: 404, contentType: "application/json; charset=utf-8", body: Data(#"{"error":"Not found"}"#.utf8))
        }
    }

    private func routeDisplayRequest(
        method: String,
        path: String,
        comps: URLComponents?,
        headers: [String: String],
        expectedDisplayToken: String,
        client: String,
        retryAfter: Int?,
        now: Date
    ) async -> HTTPResponse {
        guard method == "GET" else {
            return HTTPResponse(
                status: 405,
                contentType: "text/plain; charset=utf-8",
                body: Data("Method Not Allowed".utf8),
                extraHeaders: [
                    ("Allow", "GET"),
                    ("Cache-Control", "no-store"),
                    ("X-Content-Type-Options", "nosniff"),
                    ("Referrer-Policy", "no-referrer")
                ]
            )
        }

        if let retryAfter {
            return Self.tooManyRequestsResponse(retryAfter: retryAfter, isDisplayRoute: true)
        }

        if path == "/display",
           let queryToken = comps?.queryItems?.first(where: { $0.name == "token" })?.value {
            let isQueryAuthorized = RemoteTokenVerifier.matches(queryToken, expected: expectedDisplayToken)
            lock.withLock {
                if isQueryAuthorized {
                    displayAuthThrottle.recordSuccess(client)
                } else {
                    displayAuthThrottle.recordFailure(client, credential: queryToken, now: now)
                }
            }
            guard isQueryAuthorized else {
                return Self.displayUnauthorizedResponse()
            }
            let safeToken = Self.sanitizeHeaderValue(expectedDisplayToken).replacingOccurrences(of: ";", with: "")
            return HTTPResponse(
                status: 302,
                contentType: "text/plain; charset=utf-8",
                body: Data(),
                extraHeaders: [
                    ("Location", "/display"),
                    ("Set-Cookie", "\(Self.displayAuthCookieName)=\(safeToken); HttpOnly; SameSite=Strict; Path=/display"),
                    ("Cache-Control", "no-store"),
                    ("X-Content-Type-Options", "nosniff"),
                    ("Referrer-Policy", "no-referrer")
                ]
            )
        }

        let headerToken = headers[RemoteControlConstants.tokenHeaderName.lowercased()]
        let cookieToken = Self.cookieValue(named: Self.displayAuthCookieName, from: headers["cookie"])
        let isAuthorized = RemoteTokenVerifier.matches(headerToken, expected: expectedDisplayToken)
            || RemoteTokenVerifier.matches(cookieToken, expected: expectedDisplayToken)
        lock.withLock {
            if isAuthorized {
                displayAuthThrottle.recordSuccess(client)
            } else {
                let presented = "\(headerToken ?? "")\0\(cookieToken ?? "")"
                displayAuthThrottle.recordFailure(client, credential: presented, now: now)
            }
        }
        guard isAuthorized else {
            return Self.displayUnauthorizedResponse()
        }

        switch path {
        case "/display":
            await handlers.onDisplayActivity?()
            return HTTPResponse(
                status: 200,
                contentType: "text/html; charset=utf-8",
                body: LivingRoomDisplayPage.renderStaticHTMLData(),
                extraHeaders: [
                    ("Cache-Control", "no-store"),
                    ("Content-Security-Policy", "default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'"),
                    ("X-Content-Type-Options", "nosniff"),
                    ("X-Frame-Options", "DENY"),
                    ("Referrer-Policy", "no-referrer")
                ]
            )

        case "/display/state":
            await handlers.onDisplayActivity?()
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let snapshot = await handlers.fetchStatus()
            let data = (try? encoder.encode(snapshot)) ?? Data("{}".utf8)
            return HTTPResponse(
                status: 200,
                contentType: "application/json; charset=utf-8",
                body: data,
                extraHeaders: [
                    ("Cache-Control", "no-store"),
                    ("X-Content-Type-Options", "nosniff"),
                    ("Referrer-Policy", "no-referrer")
                ]
            )

        case "/display/artwork":
            guard let art = await handlers.fetchCurrentArtwork?(), !art.data.isEmpty else {
                return HTTPResponse(
                    status: 404,
                    contentType: "text/plain; charset=utf-8",
                    body: Data("Not Found".utf8),
                    extraHeaders: [
                        ("Cache-Control", "no-store"),
                        ("X-Content-Type-Options", "nosniff"),
                        ("Referrer-Policy", "no-referrer")
                    ]
                )
            }
            let cleanETag = Self.sanitizeHeaderValue(art.etag).replacingOccurrences(of: "\"", with: "")
            let quotedETag = "\"\(cleanETag)\""
            if !cleanETag.isEmpty, Self.ifNoneMatchMatches(headers["if-none-match"], etag: cleanETag) {
                return HTTPResponse(
                    status: 304,
                    contentType: nil,
                    body: Data(),
                    extraHeaders: [
                        ("ETag", quotedETag),
                        ("Cache-Control", "private, no-cache"),
                        ("X-Content-Type-Options", "nosniff"),
                        ("Referrer-Policy", "no-referrer")
                    ]
                )
            }
            return HTTPResponse(
                status: 200,
                contentType: Self.sanitizedImageMimeType(art.mimeType),
                body: art.data,
                extraHeaders: [
                    ("ETag", quotedETag),
                    ("Cache-Control", "private, no-cache"),
                    ("X-Content-Type-Options", "nosniff"),
                    ("Referrer-Policy", "no-referrer")
                ]
            )

        default:
            return HTTPResponse(status: 404, contentType: "text/plain; charset=utf-8", body: Data("Not Found".utf8))
        }
    }

    private static func displayUnauthorizedResponse() -> HTTPResponse {
        HTTPResponse(
            status: 401,
            contentType: "text/plain; charset=utf-8",
            body: Data("Unauthorized".utf8),
            extraHeaders: [
                ("Cache-Control", "no-store"),
                ("X-Content-Type-Options", "nosniff"),
                ("Referrer-Policy", "no-referrer")
            ]
        )
    }

    private static func tooManyRequestsResponse(retryAfter: Int, isDisplayRoute: Bool) -> HTTPResponse {
        let retryHeader = ("Retry-After", "\(max(1, retryAfter))")
        if isDisplayRoute {
            return HTTPResponse(
                status: 429,
                contentType: "text/plain; charset=utf-8",
                body: Data("Too Many Requests".utf8),
                extraHeaders: [
                    retryHeader,
                    ("Cache-Control", "no-store"),
                    ("X-Content-Type-Options", "nosniff"),
                    ("Referrer-Policy", "no-referrer")
                ]
            )
        }
        return HTTPResponse(
            status: 429,
            contentType: "application/json; charset=utf-8",
            body: Data(#"{"error":"Too many failed authentication attempts"}"#.utf8),
            extraHeaders: [
                retryHeader,
                ("Cache-Control", "no-store")
            ]
        )
    }

    private static func cookieValue(named name: String, from cookieHeader: String?) -> String? {
        guard let cookieHeader, !cookieHeader.isEmpty else { return nil }
        for part in cookieHeader.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            if key == name {
                var val = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                if val.hasPrefix("\""), val.hasSuffix("\""), val.count >= 2 {
                    val = String(val.dropFirst().dropLast())
                }
                return val
            }
        }
        return nil
    }

    private static func ifNoneMatchMatches(_ header: String?, etag: String) -> Bool {
        guard let header, !header.isEmpty else { return false }
        for candidate in header.split(separator: ",") {
            var token = candidate.trimmingCharacters(in: .whitespaces)
            if token == "*" { return true }
            if token.hasPrefix("W/") {
                token = String(token.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            if token.hasPrefix("\""), token.hasSuffix("\""), token.count >= 2 {
                token = String(token.dropFirst().dropLast())
            }
            if token == etag { return true }
        }
        return false
    }

    private static func sanitizeHeaderValue(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
    }

    private static func sanitizedImageMimeType(_ raw: String) -> String {
        let lower = sanitizeHeaderValue(raw).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "image/jpeg", "image/jpg": return "image/jpeg"
        case "image/png": return "image/png"
        case "image/webp": return "image/webp"
        case "image/gif": return "image/gif"
        case "image/bmp": return "image/bmp"
        case "image/tiff": return "image/tiff"
        case "image/heic": return "image/heic"
        default: return "application/octet-stream"
        }
    }

    private func sendHTTPResponse(_ res: HTTPResponse, on connection: NWConnection) {
        let statusText: String
        switch res.status {
        case 200: statusText = "OK"
        case 302: statusText = "Found"
        case 304: statusText = "Not Modified"
        case 400: statusText = "Bad Request"
        case 401: statusText = "Unauthorized"
        case 405: statusText = "Method Not Allowed"
        case 413: statusText = "Content Too Large"
        case 429: statusText = "Too Many Requests"
        default: statusText = "Not Found"
        }
        var headerLines: [String] = ["HTTP/1.1 \(res.status) \(statusText)"]
        if let contentType = res.contentType {
            headerLines.append("Content-Type: \(Self.sanitizeHeaderValue(contentType))")
        }
        if res.status != 304 {
            headerLines.append("Content-Length: \(res.body.count)")
        }
        for (k, v) in res.extraHeaders {
            headerLines.append("\(Self.sanitizeHeaderValue(k)): \(Self.sanitizeHeaderValue(v))")
        }
        headerLines.append("Connection: close")
        headerLines.append("")
        headerLines.append("")

        var wire = Data(headerLines.joined(separator: "\r\n").utf8)
        if res.status != 304 && !res.body.isEmpty {
            wire.append(res.body)
        }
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
