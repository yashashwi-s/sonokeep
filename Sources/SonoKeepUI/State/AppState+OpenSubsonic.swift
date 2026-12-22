import Foundation
import SonoKeepCore
import SonoKeepIntegrations

/// Opt-in OpenSubsonic LAN server & remote Navidrome/Jellyfin/Gonic client bridge on `AppState`.
/// Strictly off by default so SonoKeep opens zero sockets unless explicitly enabled by the user.
@MainActor
public final class OpenSubsonicBridgeCoordinator: ObservableObject {
    public static let shared = OpenSubsonicBridgeCoordinator()

    @Published public private(set) var isServerRunning: Bool = false
    @Published public private(set) var activeServerPort: UInt16 = 0
    @Published public private(set) var lastStatusMessage: String?

    private var server: MacOpenSubsonicServer?

    public init() {}

    public func startServer(
        database: LibraryDatabase,
        port: UInt16 = MacOpenSubsonicServer.defaultPort,
        username: String,
        password: String
    ) async throws -> UInt16 {
        stopServer()
        let srv = MacOpenSubsonicServer(database: database)
        let bound = try await srv.start(port: port, username: username, password: password)
        self.server = srv
        self.isServerRunning = true
        self.activeServerPort = bound
        self.lastStatusMessage = "Listening on LAN port \(bound) (OpenSubsonic 1.16.1)"
        return bound
    }

    public func stopServer() {
        server?.stop()
        server = nil
        isServerRunning = false
        activeServerPort = 0
        lastStatusMessage = nil
    }

    public func testRemoteServer(urlString: String, username: String, password: String) async throws -> OpenSubsonicPingResponse {
        let client = try OpenSubsonicClient(serverURLString: urlString, username: username, password: password)
        return try await client.ping()
    }
}

@MainActor
public extension AppState {
    var openSubsonicBridge: OpenSubsonicBridgeCoordinator {
        OpenSubsonicBridgeCoordinator.shared
    }

    func startOpenSubsonicLANServer(
        port: UInt16 = MacOpenSubsonicServer.defaultPort,
        username: String,
        password: String
    ) async {
        do {
            let bound = try await OpenSubsonicBridgeCoordinator.shared.startServer(
                database: database,
                port: port,
                username: username,
                password: password
            )
            showToast("OpenSubsonic Server Running", detail: "Port \(bound). Connect a Subsonic app such as Symfonium, Tempo, or Feishin on the same network.")
        } catch {
            showToast("OpenSubsonic Server Error", detail: error.localizedDescription, isError: true)
        }
    }

    func stopOpenSubsonicLANServer() {
        OpenSubsonicBridgeCoordinator.shared.stopServer()
        showToast("OpenSubsonic Server Stopped")
    }
}
