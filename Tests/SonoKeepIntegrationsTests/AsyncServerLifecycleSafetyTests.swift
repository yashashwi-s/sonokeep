import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepMetadata
@testable import SonoKeepSync

final class AsyncServerLifecycleSafetyTests: XCTestCase {

    #if os(macOS)
    func testOpenSubsonicServerStartStopRaceCompletesWithoutLeakingContinuation() async throws {
        let db = try LibraryDatabase(inMemory: true)
        let server = MacOpenSubsonicServer(database: db)
        defer { server.stop() }

        for iteration in 0..<8 {
            let startTask = Task { () -> UInt16? in
                do {
                    return try await server.start(port: 0, username: "aud", password: "secret-\(iteration)")
                } catch is CancellationError {
                    return nil
                }
            }

            // Immediately race stop() against startup so NWListener may cancel before reaching .ready.
            if iteration.isMultiple(of: 2) {
                server.stop()
            } else {
                await Task.yield()
                server.stop()
            }

            let boundPort = try await startTask.value
            if let boundPort {
                XCTAssertGreaterThan(boundPort, 0)
            }
            server.stop()
            XCTAssertFalse(server.isRunning)
        }
    }

    func testOpenSubsonicServerConcurrentCallbackAccessAndReentrantMutation() async throws {
        let db = try LibraryDatabase(inMemory: true)
        let server = MacOpenSubsonicServer(database: db)
        defer { server.stop() }

        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for step in 0..<150 {
                        if (worker + step).isMultiple(of: 2) {
                            server.onTracksChanged = { _ in }
                            server.onUnexpectedStop = { _ in }
                        } else {
                            server.onTracksChanged = nil
                            server.onUnexpectedStop = nil
                        }
                        _ = server.onTracksChanged
                        _ = server.onUnexpectedStop
                    }
                }
            }
        }

        let invoked = expectation(description: "re-entrant callback update completes without deadlock")
        server.onTracksChanged = { [weak server] _ in
            server?.onTracksChanged = nil
            invoked.fulfill()
        }
        let callback = server.onTracksChanged
        callback?([UUID()])
        await fulfillment(of: [invoked], timeout: 2.0)
        XCTAssertNil(server.onTracksChanged)
    }

    func testRemoteControlServerConcurrentCallbackAccessAndStartupStopSafety() async throws {
        let handlers = MacRemoteControlHandlers(
            fetchStatus: {
                RemoteNowPlayingSnapshot(
                    hostName: "Studio Mac",
                    title: "",
                    artist: "",
                    isPlaying: false,
                    elapsedSeconds: 0,
                    volume: 1
                )
            },
            searchLibrary: { _ in [] },
            executeCommand: { _ in
                RemoteNowPlayingSnapshot(
                    hostName: "Studio Mac",
                    title: "",
                    artist: "",
                    isPlaying: false,
                    elapsedSeconds: 0,
                    volume: 1
                )
            }
        )
        let server = MacRemoteControlServer(handlers: handlers)
        defer { server.stop() }

        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for step in 0..<150 {
                        if (worker + step).isMultiple(of: 2) {
                            server.onUnexpectedStop = { _ in }
                        } else {
                            server.onUnexpectedStop = nil
                        }
                        _ = server.onUnexpectedStop
                    }
                }
            }
        }

        for iteration in 0..<4 {
            let startTask = Task { () -> UInt16? in
                do {
                    return try await server.start(
                        configuration: .init(
                            port: 0,
                            sharedToken: "TEST-TOKEN-\(iteration)",
                            advertiseBonjour: false
                        )
                    )
                } catch is CancellationError {
                    return nil
                }
            }
            server.stop()
            let boundPort = try await startTask.value
            if let boundPort {
                XCTAssertGreaterThan(boundPort, 0)
            }
            server.stop()
            XCTAssertFalse(server.isRunning)
        }
    }
    #endif

    func testSyncPeerBrowserConcurrentCallbackAccess() async {
        let browser = SyncPeerBrowser()
        defer { browser.stop() }

        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for step in 0..<150 {
                        if (worker + step).isMultiple(of: 2) {
                            browser.onPeersChanged = { _ in }
                            browser.onAccessDenied = { _ in }
                        } else {
                            browser.onPeersChanged = nil
                            browser.onAccessDenied = nil
                        }
                        _ = browser.onPeersChanged
                        _ = browser.onAccessDenied
                    }
                }
            }
        }

        browser.onPeersChanged = nil
        browser.onAccessDenied = nil
        XCTAssertNil(browser.onPeersChanged)
        XCTAssertNil(browser.onAccessDenied)
    }

    func testFolderWatcherConcurrentCallbackAccess() async {
        let watcher = FolderWatcher()
        defer { watcher.stopAll() }

        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for step in 0..<150 {
                        if (worker + step).isMultiple(of: 2) {
                            watcher.onEvent = { _ in }
                        } else {
                            watcher.onEvent = nil
                        }
                        _ = watcher.onEvent
                    }
                }
            }
        }

        watcher.onEvent = nil
        XCTAssertNil(watcher.onEvent)
    }
}
