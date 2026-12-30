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
    /// The name an app on the network has to use. Settings shows it again when it is opened later.
    @Published public private(set) var activeUsername: String = ""
    @Published public private(set) var lastStatusMessage: String?

    private var server: MacOpenSubsonicServer?

    public init() {}

    public func startServer(
        database: LibraryDatabase,
        port: UInt16 = MacOpenSubsonicServer.defaultPort,
        username: String,
        password: String,
        onTracksChanged: @escaping @MainActor ([UUID]) -> Void = { _ in },
        onUnexpectedStop: @escaping @MainActor (Error) -> Void = { _ in }
    ) async throws -> UInt16 {
        stopServer()
        let srv = MacOpenSubsonicServer(database: database)
        srv.onTracksChanged = { ids in
            Task { @MainActor in onTracksChanged(ids) }
        }
        srv.onUnexpectedStop = { [weak self, weak srv] error in
            Task { @MainActor in
                guard let self, let srv, self.server === srv else { return }
                self.stopServer()
                onUnexpectedStop(error)
            }
        }
        let bound = try await srv.start(port: port, username: username, password: password)
        self.server = srv
        self.isServerRunning = true
        self.activeUsername = username
        self.activeServerPort = bound
        self.lastStatusMessage = String(localized: "Listening on LAN port \(String(bound)) (OpenSubsonic 1.16.1)")
        return bound
    }

    /// The running server goes on with the library that is open now. The one before is closed and would answer with nothing.
    func use(_ database: LibraryDatabase, insteadOf closed: LibraryDatabase) {
        server?.use(database, insteadOf: closed)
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
                password: password,
                onTracksChanged: { [weak self] ids in
                    Task { await self?.showChangesMadeOutside(to: ids) }
                },
                onUnexpectedStop: { [weak self] error in
                    self?.showToast(String(localized: "OpenSubsonic Server Stopped"), detail: error.plainText, isError: true)
                }
            )
            showToast(String(localized: "OpenSubsonic Server Running"), detail: String(localized: "Port \(String(bound)). Connect a Subsonic app such as Symfonium, Tempo, or Feishin on the same network."))
        } catch {
            showToast(String(localized: "OpenSubsonic Server Error"), detail: error.plainText, isError: true)
        }
    }

    /// Reads songs again that an app on the network loved, rated or played.
    internal func showChangesMadeOutside(to ids: [UUID]) async {
        let generation = activeLibraryGeneration
        guard let tracks = try? await database.fetchTracks(ids: ids), activeLibraryGeneration == generation else { return }
        applyUpsertedTracks(tracks)
    }

    func stopOpenSubsonicLANServer() {
        OpenSubsonicBridgeCoordinator.shared.stopServer()
        showToast(String(localized: "OpenSubsonic Server Stopped"))
    }
}
