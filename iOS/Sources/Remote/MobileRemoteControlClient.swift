import Foundation
import SonoKeepCore

/// Local Wi-Fi HTTP/JSON client allowing SonoKeep on iPhone & iPad to control SonoKeep on Mac.
@MainActor
public final class MobileRemoteControlClient: ObservableObject {
    @Published public var hostAddress: String {
        didSet { UserDefaults.standard.set(hostAddress, forKey: Keys.host) }
    }
    @Published public var portText: String {
        didSet { UserDefaults.standard.set(portText, forKey: Keys.port) }
    }
    @Published public var pairingToken: String {
        didSet { UserDefaults.standard.set(pairingToken, forKey: Keys.token) }
    }

    @Published public private(set) var isConnected: Bool = false
    @Published public private(set) var snapshot: RemoteNowPlayingSnapshot = RemoteNowPlayingSnapshot()
    @Published public private(set) var searchResults: [RemoteQueueItem] = []
    @Published public private(set) var lastError: String? = nil

    private let session: URLSession
    private var pollTask: Task<Void, Never>? = nil

    private enum Keys {
        static let host = "audio.sonokeep.mobile.remoteHost.v1"
        static let port = "audio.sonokeep.mobile.remotePort.v1"
        static let token = "audio.sonokeep.mobile.remoteToken.v1"
    }

    public init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 4.0
        cfg.timeoutIntervalForResource = 6.0
        self.session = URLSession(configuration: cfg)
        self.hostAddress = UserDefaults.standard.string(forKey: Keys.host) ?? ""
        self.portText = UserDefaults.standard.string(forKey: Keys.port) ?? "\(RemoteControlConstants.defaultPort)"
        self.pairingToken = UserDefaults.standard.string(forKey: Keys.token) ?? ""
    }

    private var baseURL: URL? {
        let trimmedHost = hostAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else { return nil }
        let port = UInt16(portText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? RemoteControlConstants.defaultPort
        return URL(string: "http://\(trimmedHost):\(port)")
    }

    public func connectAndStartPolling() {
        stopPolling()
        pollTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                await self.refreshStatus()
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    public func refreshStatus() async {
        guard let base = baseURL else {
            isConnected = false
            lastError = "Enter your Mac's local IP or hostname (e.g. MyMac.local)."
            return
        }
        var req = URLRequest(url: base.appendingPathComponent("api/v1/status"))
        req.setValue(pairingToken.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: RemoteControlConstants.tokenHeaderName)
        do {
            let (data, response) = try await session.data(for: req)
            if let http = response as? HTTPURLResponse, http.statusCode == 401 {
                isConnected = false
                lastError = "Invalid Remote Pairing Token."
                return
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            snapshot = try decoder.decode(RemoteNowPlayingSnapshot.self, from: data)
            isConnected = true
            lastError = nil
        } catch {
            isConnected = false
            lastError = error.localizedDescription
        }
    }

    public func send(_ command: RemoteControlCommandPayload) async {
        guard let base = baseURL else { return }
        var req = URLRequest(url: base.appendingPathComponent("api/v1/command"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(pairingToken.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: RemoteControlConstants.tokenHeaderName)
        req.httpBody = try? JSONEncoder().encode(command)
        do {
            let (data, response) = try await session.data(for: req)
            if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                snapshot = try decoder.decode(RemoteNowPlayingSnapshot.self, from: data)
                isConnected = true
                lastError = nil
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func searchMacLibrary(query: String) async {
        guard let base = baseURL else { return }
        var comps = URLComponents(url: base.appendingPathComponent("api/v1/search"), resolvingAgainstBaseURL: false)
        comps?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = comps?.url else { return }
        var req = URLRequest(url: url)
        req.setValue(pairingToken.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: RemoteControlConstants.tokenHeaderName)
        do {
            let (data, response) = try await session.data(for: req)
            if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                let decoded = try JSONDecoder().decode(RemoteSearchResponse.self, from: data)
                searchResults = decoded.results
            }
        } catch {
            lastError = error.localizedDescription
        }
    }
}
