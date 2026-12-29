import Foundation
import SonoKeepCore
@testable import SonoKeepIntegrations
import XCTest

/// Every library has its own list of plays that wait for Last.fm and ListenBrainz.
final class LibrarySwitchScrobbleTests: XCTestCase {
    func testASongThatWaitsIsSentOnceWhenTheLibraryIsChangedAndChangedBack() async throws {
        let first = try LibraryDatabase.inMemory(), second = try LibraryDatabase.inMemory()
        let open = LockedBox(first), isOnline = LockedBox(false)
        let http = MockHTTPClient { request in
            guard isOnline.value else { throw URLError(.notConnectedToInternet) }
            return MockHTTPClient.jsonResponse(#"{"status":"ok"}"#, url: request.url)
        }
        let manager = makeManager(http, open)
        await manager.enqueue(ScrobbleQueueItem(service: .listenBrainz, artist: "A", title: "B", durationSeconds: 200, playedAt: Date()))
        _ = await manager.flushQueue()
        open.withValue { $0 = second }
        try await manager.loadPersistedQueue(insteadOfThoseHere: true)
        let waiting = await manager.pendingItems()
        XCTAssertEqual(waiting.count, 0, "It waits in the library that was closed")
        isOnline.withValue { $0 = true }
        let before = http.recordedRequests.count
        _ = await manager.flushQueue(forceRetry: true)
        open.withValue { $0 = first }
        try await manager.loadPersistedQueue(insteadOfThoseHere: true)
        _ = await manager.flushQueue(forceRetry: true)
        XCTAssertEqual(http.recordedRequests.count - before, 1, "sent more than once")
        let left = try await first.fetchScrobbleQueue(), other = try await second.fetchScrobbleQueue()
        XCTAssertEqual(left.count + other.count, 0)
    }

    /// The library is closed while the service answers, so the answer comes too late to be written down in it.
    func testASongTakenWhileTheLibraryIsClosedIsNotSentAgain() async throws {
        let first = try LibraryDatabase.inMemory(), second = try LibraryDatabase.inMemory()
        let open = LockedBox(first)
        let reload = LockedBox<(@Sendable () async -> Void)?>(nil)
        let http = MockHTTPClient { request in
            await reload.value?()
            return MockHTTPClient.jsonResponse(#"{"status":"ok"}"#, url: request.url)
        }
        let manager = makeManager(http, open)
        reload.withValue { $0 = {
            open.withValue { $0 = second }
            try? await manager.loadPersistedQueue(insteadOfThoseHere: true)
        } }
        await manager.enqueue(ScrobbleQueueItem(service: .listenBrainz, artist: "A", title: "B", durationSeconds: 200, playedAt: Date()))
        _ = await manager.flushQueue()
        reload.withValue { $0 = nil }
        open.withValue { $0 = first }
        try await manager.loadPersistedQueue(insteadOfThoseHere: true)
        _ = await manager.flushQueue(forceRetry: true)
        XCTAssertEqual(http.recordedRequests.count, 1, "sent more than once")
        let left = try await first.fetchScrobbleQueue()
        XCTAssertEqual(left.count, 0)
    }

    private func makeManager(_ http: MockHTTPClient, _ open: LockedBox<LibraryDatabase>) -> ScrobbleManager {
        ScrobbleManager(
            lastFMClient: LastFMClient(httpClient: http), listenBrainzClient: ListenBrainzClient(httpClient: http),
            configuration: ScrobbleConfiguration(listenBrainzEnabled: true, listenBrainzToken: "t"),
            persistence: ScrobbleQueuePersistence(
                loadAll: { try await open.value.fetchScrobbleQueue() },
                save: { try await open.value.enqueueScrobble($0) },
                delete: { for id in $0 { try await open.value.deleteScrobbleItem(id: id) } }
            )
        )
    }
}
