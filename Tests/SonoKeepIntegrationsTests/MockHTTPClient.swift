import Foundation
@testable import SonoKeepIntegrations

/// Async-safe scoped locked box for deterministic test state across `@Sendable` closures.
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initial: Value) {
        self.storage = initial
    }

    func withValue<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        try lock.withLock {
            try body(&storage)
        }
    }

    var value: Value {
        lock.withLock { storage }
    }
}

/// Thread-safe mock HTTP transport for offline unit tests.
final class MockHTTPClient: HTTPClientProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) async throws -> HTTPResponse

    private let state: LockedBox<(requests: [URLRequest], handler: Handler)>

    init(handler: @escaping Handler) {
        self.state = LockedBox(([], handler))
    }

    var recordedRequests: [URLRequest] {
        state.withValue { $0.requests }
    }

    func updateHandler(_ newHandler: @escaping Handler) {
        state.withValue { $0.handler = newHandler }
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let activeHandler = state.withValue { s -> Handler in
            s.requests.append(request)
            return s.handler
        }
        return try await activeHandler(request)
    }

    static func jsonResponse(_ json: String, statusCode: Int = 200, url: URL? = nil) -> HTTPResponse {
        HTTPResponse(
            statusCode: statusCode,
            headers: ["Content-Type": "application/json"],
            data: Data(json.utf8),
            url: url
        )
    }
}
