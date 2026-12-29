import Foundation
import SonoKeepCore

/// Immutable HTTP response returned by `HTTPClientProtocol`.
public struct HTTPResponse: Sendable, Hashable {
    public let statusCode: Int
    public let headers: [String: String]
    public let data: Data
    public let url: URL?

    public init(
        statusCode: Int,
        headers: [String: String] = [:],
        data: Data = Data(),
        url: URL? = nil
    ) {
        self.statusCode = statusCode
        self.headers = headers
        self.data = data
        self.url = url
    }

    /// Case-insensitive HTTP header lookup.
    public func headerValue(for name: String) -> String? {
        let target = name.lowercased()
        for (key, value) in headers where key.lowercased() == target {
            return value
        }
        return nil
    }

    public var isSuccess: Bool {
        (200...299).contains(statusCode)
    }
}

/// Abstract HTTP transport protocol so all network clients can be unit-tested offline.
public protocol HTTPClientProtocol: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPResponse
}

public extension HTTPClientProtocol {
    func get(url: URL, headers: [String: String] = [:]) async throws -> HTTPResponse {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        return try await send(request)
    }

    func postForm(
        url: URL,
        formItems: [(String, String)],
        headers: [String: String] = [:]
    ) async throws -> HTTPResponse {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let bodyString = HTTPUtilities.encodeFormBody(formItems)
        request.httpBody = bodyString.data(using: .utf8)
        return try await send(request)
    }

    func postJSON(
        url: URL,
        body: Data,
        headers: [String: String] = [:]
    ) async throws -> HTTPResponse {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.httpBody = body
        return try await send(request)
    }
}

/// Canonical SonoKeep User-Agent builder shared by all network integration clients.
public enum SonoKeepUserAgent {
    public static var value: String {
        let isSonoKeepBundle = Bundle.main.bundleIdentifier?.lowercased().contains("sonokeep") == true
        let bundleVersion = isSonoKeepBundle
            ? (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        let version = (bundleVersion?.isEmpty == false) ? bundleVersion! : SonoKeepIntegrationsModule.version
        return "SonoKeep/\(version) (https://sonokeep.com)"
    }
}

/// Follows redirects as usual, but a request with a sign-in or a body stays with the server it was meant for.
final class SignedRequestRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    static func mayFollow(from original: URLRequest, to target: URL) -> Bool {
        let isSigned = original.value(forHTTPHeaderField: "Authorization") != nil
            || !["GET", "HEAD"].contains(original.httpMethod?.uppercased() ?? "GET")
        guard isSigned else { return true }
        return target.scheme?.lowercased() == "https" && target.host?.lowercased() == original.url?.host?.lowercased()
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let original = task.originalRequest, let target = request.url,
              Self.mayFollow(from: original, to: target) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

/// Production `HTTPClientProtocol` backed by an ephemeral, cookieless `URLSession`.
public final class URLSessionHTTPClient: HTTPClientProtocol, @unchecked Sendable {
    private static let sharedEphemeralSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15.0
        config.timeoutIntervalForResource = 30.0
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: SignedRequestRedirectPolicy(), delegateQueue: nil)
    }()

    private let customSession: URLSession?
    private let defaultTimeout: TimeInterval

    private var session: URLSession {
        customSession ?? Self.sharedEphemeralSession
    }

    public init(session: URLSession? = nil, defaultTimeout: TimeInterval = 15.0) {
        self.customSession = session
        self.defaultTimeout = defaultTimeout
    }

    public func send(_ request: URLRequest) async throws -> HTTPResponse {
        var effectiveRequest = request
        if effectiveRequest.timeoutInterval <= 0 || effectiveRequest.timeoutInterval == 60.0 {
            effectiveRequest.timeoutInterval = defaultTimeout
        }
        do {
            let (data, response) = try await session.data(for: effectiveRequest)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw SonoKeepError.networkError("Received non-HTTP response for \(request.url?.absoluteString ?? "unknown URL")")
            }
            var headers: [String: String] = [:]
            for (k, v) in httpResponse.allHeaderFields {
                headers[String(describing: k)] = String(describing: v)
            }
            return HTTPResponse(
                statusCode: httpResponse.statusCode,
                headers: headers,
                data: data,
                url: httpResponse.url
            )
        } catch let error as SonoKeepError {
            throw error
        } catch is CancellationError {
            throw SonoKeepError.operationCancelled
        } catch let error as URLError where error.code == .cancelled {
            throw SonoKeepError.operationCancelled
        } catch {
            throw SonoKeepError.networkError(error.localizedDescription)
        }
    }
}

/// Shared HTTP encoding and parsing helpers for integration clients.
public enum HTTPUtilities {
    /// Strict RFC 3986 unreserved character set for `application/x-www-form-urlencoded` values.
    private static let formAllowedCharacters: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    /// An address with its query. Servers read "+" as a space, so "Florence + The Machine" needs it written out.
    public static func url(_ base: URL, query: [URLQueryItem]) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = query
        let written = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        components.percentEncodedQuery = written
        return components.url
    }

    public static func formURLEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: formAllowedCharacters) ?? value
    }

    public static func encodeFormBody(_ items: [(String, String)]) -> String {
        items
            .map { "\(formURLEncode($0.0))=\(formURLEncode($0.1))" }
            .joined(separator: "&")
    }

    public static func decodeFormBody(_ data: Data) -> [String: String] {
        guard let str = String(data: data, encoding: .utf8) else { return [:] }
        var result: [String: String] = [:]
        for pair in str.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let key = parts[0].replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? parts[0]
            let val = parts[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? parts[1]
            result[key] = val
        }
        return result
    }

    public static func parseYear(from dateString: String?) -> Int? {
        guard let raw = dateString?.trimmingCharacters(in: .whitespacesAndNewlines), raw.count >= 4 else {
            return nil
        }
        let prefix = String(raw.prefix(4))
        guard let year = Int(prefix), (1000...2999).contains(year) else {
            return nil
        }
        return year
    }

    /// A server that asks for days, or for a number no timer can hold, must not block every later lookup.
    private static let longestRetryDelay: TimeInterval = 60 * 60

    /// Parses an HTTP `Retry-After` header value (delta-seconds or RFC 9110 HTTP-date) into a non-negative delay in seconds.
    public static func parseRetryAfter(_ headerValue: String?, now: Date = Date()) -> TimeInterval? {
        guard let trimmed = headerValue?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if let seconds = Double(trimmed), seconds.isFinite {
            return min(longestRetryDelay, max(0.0, seconds))
        }
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy"
        ]
        for fmt in formats {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = fmt
            if let date = formatter.date(from: trimmed) {
                return min(longestRetryDelay, max(0.0, date.timeIntervalSince(now)))
            }
        }
        return nil
    }
}
