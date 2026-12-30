import Combine
import Foundation
import Network
import Security
import UIKit
import SonoKeepCore

/// Keep a verified token bound to one endpoint. Selecting another Mac never forwards it.
public struct RemotePairingRecord: Codable, Equatable, Sendable {
    public let host: String
    public let port: UInt16
    public let token: String
    /// The name the Mac announces on the network. Its address can change from day to day.
    public var serviceName: String?

    public init(host: String, port: UInt16, token: String, serviceName: String? = nil) {
        self.host = host
        self.port = port
        self.token = token
        self.serviceName = serviceName
    }
}

/// Persistence abstraction for the paired Mac token so tests can isolate from the live Keychain.
public protocol RemotePairingStoring: Sendable {
    func read() throws -> RemotePairingRecord?
    func save(_ pairing: RemotePairingRecord) throws
    func forget() -> Bool
}

public struct KeychainRemotePairingStore: RemotePairingStoring {
    public init() {}

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "audio.sonokeep.mobile.remote",
         kSecAttrAccount as String: "pairedMac"]
    }

    public func read() throws -> RemotePairingRecord? {
        var request = Self.query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return try JSONDecoder().decode(RemotePairingRecord.self, from: data)
    }

    public func save(_ pairing: RemotePairingRecord) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(pairing),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(Self.query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = Self.query.merging(attributes) { _, value in value }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    public func forget() -> Bool {
        let status = SecItemDelete(Self.query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

/// A LAN server must never redirect the pairing header to another destination.
private final class RemoteRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
public final class MobileRemoteControlClient: ObservableObject {
    /// Shared persistent remote client so active LAN Mac connections stay alive across tab/sheet navigation.
    public static let shared = MobileRemoteControlClient()

    public enum ConnectionState: Equatable {
        case disconnected, connecting, connected, reconnecting, failed(String)
    }

    struct NearbyMac: Identifiable {
        let name: String
        let endpoint: NWEndpoint
        var id: NWEndpoint { endpoint }
    }

    @Published public var hostAddress: String {
        didSet { if oldValue != hostAddress { restoreMatchingToken() } }
    }
    @Published public var portText: String {
        didSet { if oldValue != portText { restoreMatchingToken() } }
    }
    @Published public var pairingToken: String
    @Published public private(set) var connectionState: ConnectionState = .disconnected
    @Published public private(set) var snapshot = RemoteNowPlayingSnapshot()
    @Published public private(set) var searchResults: [RemoteQueueItem] = []
    @Published private(set) var isSearching = false
    /// The search the results belong to, so that finding nothing can be said.
    @Published private(set) var searchedQuery = ""
    @Published public private(set) var lastError: String?
    @Published private(set) var nearbyMacs: [NearbyMac] = []
    @Published private(set) var discoveryMessage: String?
    @Published private(set) var storageMessage: String?

    public var isConnected: Bool { connectionState == .connected }
    var keepsMacOnPage: Bool { Self.keepsMacOnPage(in: connectionState) }

    /// While the Mac is asked again, its music and the search stay in place.
    nonisolated static func keepsMacOnPage(in state: ConnectionState) -> Bool {
        state == .connected || state == .reconnecting
    }

    var canForget: Bool {
        savedPairing != nil || !hostAddress.isEmpty || !pairingToken.isEmpty || storageMessage != nil
    }

    var canDisconnect: Bool {
        switch connectionState {
        case .connecting, .connected, .reconnecting: return true
        case .disconnected, .failed: return false
        }
    }

    private enum Keys {
        static let host = "audio.sonokeep.mobile.remoteHost.v1"
        static let port = "audio.sonokeep.mobile.remotePort.v1"
        static let token = "audio.sonokeep.mobile.remoteToken.v1"
    }

    private let session: URLSession
    private let pairingStore: any RemotePairingStoring
    private let userDefaults: UserDefaults
    private let pollingInterval: Duration
    private let redirectPolicy = RemoteRedirectPolicy()
    private var savedPairing: RemotePairingRecord?
    private var activePairing: RemotePairingRecord?
    /// The Mac last picked in the list, with the address it was found at.
    private var picked: (name: String, host: String)?
    private var browser: NWBrowser?
    private var resolver: NWConnection?
    private var resolveTimeout: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var settlingPollTask: Task<Void, Never>?
    private(set) var isPollingSuspended = false
    /// The windows that show the Remote page now. An iPad can show it in two at a time.
    private var viewers: Set<UUID> = []
    var isLookingForMacs: Bool { browser != nil }
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var generation: UInt64 = 0
    private var commandRevision: UInt64 = 0
    private var searchRevision: UInt64 = 0

    public init(
        pollingInterval: Duration = .milliseconds(1_500),
        pairingStore: any RemotePairingStoring = KeychainRemotePairingStore(),
        userDefaults: UserDefaults = .standard
    ) {
        self.pollingInterval = pollingInterval
        self.pairingStore = pairingStore
        self.userDefaults = userDefaults
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 4
        cfg.timeoutIntervalForResource = 6
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        session = URLSession(configuration: cfg)
        let host = userDefaults.string(forKey: Keys.host) ?? ""
        let port = UInt16(userDefaults.string(forKey: Keys.port) ?? "") ?? RemoteControlConstants.defaultPort
        var stored: RemotePairingRecord?
        var storageError: String?
        do {
            stored = try pairingStore.read()
            if let legacy = userDefaults.string(forKey: Keys.token) {
                if stored == nil, !legacy.isEmpty {
                    let migrated = RemotePairingRecord(host: host, port: port, token: legacy)
                    try pairingStore.save(migrated)
                    stored = migrated
                }
                // Retry migration next time if Keychain is unavailable before first unlock.
                userDefaults.removeObject(forKey: Keys.token)
            }
        } catch {
            storageError = String(localized: "Couldn’t access the saved token. Unlock your device and reopen Mac Remote.")
        }
        savedPairing = stored
        hostAddress = stored?.host ?? host
        portText = String(stored?.port ?? port)
        pairingToken = stored?.token ?? ""
        storageMessage = storageError

        let center = NotificationCenter.default
        lifecycleObservers.append(
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.suspendPollingForBackground()
                }
            }
        )
        lifecycleObservers.append(
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.resumePollingFromBackground()
                }
            }
        )
    }

    deinit {
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func restoreMatchingToken() {
        if let savedPairing, savedPairing.host == hostAddress, savedPairing.port == UInt16(portText.withPlainDigits) {
            pairingToken = savedPairing.token
        } else if pairingToken == savedPairing?.token {
            pairingToken = ""
        }
    }

    public func forgetMac() {
        disconnect()
        savedPairing = nil
        picked = nil
        pairingToken = ""
        hostAddress = ""
        portText = String(RemoteControlConstants.defaultPort)
        for key in [Keys.token, Keys.host, Keys.port] { userDefaults.removeObject(forKey: key) }
        storageMessage = pairingStore.forget() ? nil : String(localized: "Couldn’t remove the saved token. Unlock your device and try Forget Mac again.")
    }

    // MARK: - Discovery only while the Remote screen is visible

    /// The Remote page has appeared in a window, or its window came to the front.
    func beginViewing(viewerID: UUID) {
        viewers.insert(viewerID)
        startDiscovery()
        resumePollingFromBackground()
    }

    /// The page was left, or its window was put away. Another window may still show it.
    /// A page that was only left keeps its connection to the Mac.
    func endViewing(viewerID: UUID, windowIsPutAway: Bool) {
        viewers.remove(viewerID)
        guard viewers.isEmpty else { return }
        stopDiscovery()
        if windowIsPutAway { suspendPollingForBackground() }
    }

    func startDiscovery() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: RemoteControlConstants.bonjourServiceType, domain: "local."), using: .tcp)
        self.browser = browser
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            Task { @MainActor in
                guard let self, let browser, self.browser === browser else { return }
                self.nearbyMacs = results.compactMap { result -> NearbyMac? in
                    guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                    return NearbyMac(name: name, endpoint: result.endpoint)
                }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
        }
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            Task { @MainActor in
                guard let self, let browser, self.browser === browser else { return }
                switch state {
                case .waiting, .failed:
                    self.discoveryMessage = String(localized: "Discovery unavailable. Check Local Network access or enter your Mac manually.")
                case .ready: self.discoveryMessage = nil
                default: break
                }
            }
        }
        browser.start(queue: .main)
    }

    func stopDiscovery() {
        browser?.cancel()
        browser = nil
        nearbyMacs = []
        discoveryMessage = nil
    }

    func select(_ mac: NearbyMac) {
        disconnect()
        connectionState = .connecting
        // Resolve the advertised service and its actual port before constructing an HTTP request.
        let connection = NWConnection(to: mac.endpoint, using: .tcp)
        resolver = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            Task { @MainActor in
                guard let self, let connection, self.resolver === connection else { return }
                switch state {
                case .ready:
                    guard case .hostPort(let host, let port) = connection.currentPath?.remoteEndpoint else {
                        self.fail(String(localized: "SonoKeep couldn’t find the address of this Mac. Enter it yourself."))
                        return
                    }
                    self.disconnect()
                    switch host {
                    case .name(let name, _): self.hostAddress = name
                    case .ipv4(let ip): self.hostAddress = IPv4Address(ip.rawValue)?.debugDescription ?? ip.debugDescription
                    case .ipv6(let ip): self.hostAddress = ip.debugDescription
                    @unknown default: self.fail(String(localized: "Unsupported Mac address.")); return
                    }
                    self.portText = String(port.rawValue)
                    self.picked = (mac.name, self.hostAddress)
                    let sameAddress = self.savedPairing?.host == self.hostAddress && self.savedPairing?.port == port.rawValue
                    if sameAddress || self.savedPairing?.serviceName == mac.name {
                        self.pairingToken = self.savedPairing?.token ?? ""
                        self.connectAndStartPolling()
                    } else {
                        self.pairingToken = ""
                    }
                case .failed: self.fail(String(localized: "Couldn’t reach this Mac. Check that Remote Control is on in SonoKeep on the Mac and that both are on the same Wi-Fi network."))
                default: break
                }
            }
        }
        connection.start(queue: .main)
        resolveTimeout = Task { [weak self, weak connection] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, let self, let connection, self.resolver === connection else { return }
            self.fail(String(localized: "Your Mac didn’t answer in time. Try again, or enter its address yourself."))
        }
    }

    // MARK: - Connection lifecycle

    private func baseURL(for pairing: RemotePairingRecord) -> URL? {
        let host = pairing.host
        guard !host.isEmpty, pairing.port > 0 else { return nil }
        if IPv6Address(host) != nil {
            let escaped = host.replacingOccurrences(of: "%", with: "%25")
            return URL(string: "http://[\(escaped)]:\(pairing.port)")
        }
        guard host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }) else { return nil }
        var parts = URLComponents()
        parts.scheme = "http"
        parts.host = host
        parts.port = Int(pairing.port)
        return parts.url
    }

    private func prepareConnection() -> Bool {
        let host = hostAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = pairingToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = UInt16(portText.withPlainDigits.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        var pairing = RemotePairingRecord(host: host, port: port, token: token)
        if let picked, picked.host == host {
            pairing.serviceName = picked.name
        } else if savedPairing?.host == host {
            pairing.serviceName = savedPairing?.serviceName
        }
        guard baseURL(for: pairing) != nil else {
            fail(String(localized: "Enter a local hostname or IP address and a port between 1 and 65535."))
            return false
        }
        guard !token.isEmpty, !token.contains(where: { $0.isNewline }) else {
            fail(String(localized: "Enter the pairing token shown on your Mac."))
            return false
        }
        activePairing = pairing
        connectionState = .connecting
        return true
    }

    public func connectAndStartPolling() {
        disconnect()
        guard prepareConnection() else { return }
        isPollingSuspended = false
        startPollLoop(ticket: generation)
    }

    public func suspendPollingForBackground() {
        guard !isPollingSuspended else { return }
        isPollingSuspended = true
        if let active = pollTask {
            active.cancel()
            settlingPollTask = active
        }
        pollTask = nil
    }

    /// Awaits completion of any cancelled poll task from `suspendPollingForBackground()`.
    func waitForSuspendedPollToSettle() async {
        await settlingPollTask?.value
        settlingPollTask = nil
    }

    public func resumePollingFromBackground() {
        guard isPollingSuspended else { return }
        isPollingSuspended = false
        guard activePairing != nil, canDisconnect else { return }
        startPollLoop(ticket: generation)
    }

    /// Away from home the Mac stays out of reach for hours. After ten tries in a row it is asked less often.
    nonisolated static func pollPause(afterMisses misses: Int, baseInterval: Duration = .milliseconds(1_500)) -> Duration {
        misses < 10 ? baseInterval : baseInterval * 10
    }

    private func startPollLoop(ticket: UInt64) {
        pollTask?.cancel()
        settlingPollTask = nil
        let interval = pollingInterval
        pollTask = Task { [weak self] in
            var misses = 0
            while !Task.isCancelled, self?.generation == ticket {
                await self?.refreshStatus()
                guard !Task.isCancelled, self?.generation == ticket else { return }
                misses = self?.connectionState == .reconnecting ? misses + 1 : 0
                try? await Task.sleep(for: Self.pollPause(afterMisses: misses, baseInterval: interval))
            }
        }
    }

    public func stopPolling() {
        generation &+= 1
        isPollingSuspended = false
        connectionState = .disconnected
        activePairing = nil
        pollTask?.cancel()
        pollTask = nil
        settlingPollTask = nil
        resolveTimeout?.cancel()
        resolveTimeout = nil
        resolver?.cancel()
        resolver = nil
        snapshot = RemoteNowPlayingSnapshot()
        searchResults = []
        searchedQuery = ""
        isSearching = false
        lastError = nil
    }

    public func disconnect() { stopPolling() }

    private func fail(_ message: String) {
        stopPolling()
        connectionState = .failed(message)
        lastError = message
    }

    private func request(_ endpoint: String, pairing: RemotePairingRecord, query: String? = nil,
                         command: RemoteControlCommandPayload? = nil) async throws -> Data {
        guard let base = baseURL(for: pairing),
              var parts = URLComponents(url: base.appendingPathComponent("api/v1/\(endpoint)"), resolvingAgainstBaseURL: false)
        else { throw URLError(.badURL) }
        if let query { parts.queryItems = [URLQueryItem(name: "q", value: query)] }
        guard let url = parts.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue(pairing.token, forHTTPHeaderField: RemoteControlConstants.tokenHeaderName)
        if let command {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(command)
        }
        let (data, response) = try await session.data(for: request, delegate: redirectPolicy)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 401 { throw URLError(.userAuthenticationRequired) }
        guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    private func decodeSnapshot(_ data: Data) throws -> RemoteNowPlayingSnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(RemoteNowPlayingSnapshot.self, from: data)
    }

    static func plainMessage(_ error: Error) -> String {
        if (error as? URLError)?.code == .notConnectedToInternet { return MobileOpenSubsonicStore.localNetworkMessage }
        return UserFacingErrorFormatter.format(
            error, fallback: String(localized: "Could not reach your Mac. Try again."), nearbyDevice: true)
    }

    private func handleError(_ error: Error, polling: Bool = false) {
        let plain = Self.plainMessage(error)
        if (error as? URLError)?.code == .userAuthenticationRequired {
            fail(String(localized: "Invalid pairing token. Check the token in Mac Settings."))
        } else if connectionState == .connecting {
            fail(plain)
        } else {
            lastError = plain
            if polling { connectionState = .reconnecting }
        }
    }

    public func refreshStatus() async {
        guard resolver == nil else { return }
        if activePairing == nil, !prepareConnection() { return }
        guard let pairing = activePairing else { return }
        let ticket = generation
        let revision = commandRevision
        do {
            let data = try await request("status", pairing: pairing)
            guard generation == ticket, revision == commandRevision, !Task.isCancelled else { return }
            snapshot = try decodeSnapshot(data)
            if connectionState == .connecting, pairing != savedPairing {
                do {
                    try pairingStore.save(pairing)
                    savedPairing = pairing
                    userDefaults.removeObject(forKey: Keys.token)
                    storageMessage = nil
                } catch {
                    storageMessage = String(localized: "Connected, but the pairing token couldn’t be saved to Keychain.")
                }
            }
            connectionState = .connected
            lastError = nil
        } catch {
            guard generation == ticket, revision == commandRevision, !Task.isCancelled else { return }
            handleError(error, polling: true)
        }
    }

    /// The button asks for what it shows. The Mac may have been paused by hand since its last answer, and Play/Pause
    /// would then start the music that somebody wanted to stop.
    nonisolated static func playPauseAction(isPlaying: Bool) -> RemoteControlCommandPayload.Action {
        isPlaying ? .pause : .play
    }

    public func send(_ command: RemoteControlCommandPayload) async {
        guard isConnected, let pairing = activePairing else { return }
        let ticket = generation
        commandRevision &+= 1
        let revision = commandRevision
        do {
            let data = try await request("command", pairing: pairing, command: command)
            guard generation == ticket, commandRevision == revision, !Task.isCancelled else { return }
            snapshot = try decodeSnapshot(data)
            commandRevision &+= 1 // Discard any poll that started during this command.
            lastError = nil
        } catch {
            guard generation == ticket, commandRevision == revision, !Task.isCancelled else { return }
            handleError(error)
        }
    }

    public func searchMacLibrary(query: String) async {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isConnected, !query.isEmpty, let pairing = activePairing else { return }
        let ticket = generation
        searchRevision &+= 1
        let revision = searchRevision
        isSearching = true
        defer { if revision == searchRevision { isSearching = false } }
        do {
            let data = try await request("search", pairing: pairing, query: query)
            guard generation == ticket, revision == searchRevision, !Task.isCancelled else { return }
            searchResults = try JSONDecoder().decode(RemoteSearchResponse.self, from: data).results
            searchedQuery = query
            lastError = nil
        } catch {
            guard generation == ticket, revision == searchRevision, !Task.isCancelled else { return }
            handleError(error)
        }
    }
}
