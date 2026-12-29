import Foundation
import os

/// Converts Foundation, POSIX, SQLite, network, and domain errors into calm,
/// plain-English messages suitable for user-facing banners and alerts.
public enum UserFacingErrorFormatter {
    private static let technicalMarkers: [String] = [
        "NSCocoaErrorDomain",
        "NSPOSIXErrorDomain",
        "NSURLErrorDomain",
        "NSOSStatusErrorDomain",
        "AVFoundationErrorDomain",
        "SQLITE_",
        "PRAGMA",
        "Error Domain=",
        "Code=",
        "/Users/",
        "/var/",
        "/private/",
        "0x",
        "OSStatus",
        "SKS2", "PSK", "TLS", "SHA-256", "errno", "opcode", "byte offset", "chunk offset", "message type"
    ]

    /// Names of system parts that say nothing to a listener. A detail with one of them is not shown.
    private static let systemPartNames: [String] = [
        "CoreAudio", "AVAudio", "ExtAudioFile", "FFmpeg", "Float32", "render context", "NativeSandbox",
        "sqlite", "CRC32", "mdat", "moov", "command-line"
    ]

    /// - Parameter nearbyDevice: The request went to the listener's own Mac, iPhone or iPad, not to the internet.
    public static func format(_ error: Error, fallback: String, nearbyDevice: Bool = false) -> String {
        if error is CancellationError {
            return String(localized: "Cancelled.")
        }

        if let skError = error as? SonoKeepError {
            return formatSonoKeepError(skError, fallback: fallback)
        }

        if let mixtapeError = error as? DigitalMixtapeExportError {
            return sanitizeOrFallback(mixtapeError.localizedDescription, fallback: fallback)
        }

        if let cocoaError = error as? CocoaError {
            return formatCocoaError(cocoaError, fallback: fallback)
        }

        if let urlError = error as? URLError {
            return formatURLError(urlError, fallback: fallback, nearbyDevice: nearbyDevice)
        }

        if let posixError = error as? POSIXError {
            return formatPOSIXCode(posixError.code.rawValue, fallback: fallback, nearbyDevice: nearbyDevice)
        }

        let nsError = error as NSError
        switch nsError.domain {
        case NSCocoaErrorDomain:
            return formatCocoaError(CocoaError(CocoaError.Code(rawValue: nsError.code)), fallback: fallback)
        case NSURLErrorDomain:
            return formatURLError(URLError(URLError.Code(rawValue: nsError.code)), fallback: fallback, nearbyDevice: nearbyDevice)
        case NSPOSIXErrorDomain:
            return formatPOSIXCode(Int32(truncatingIfNeeded: nsError.code), fallback: fallback, nearbyDevice: nearbyDevice)
        case NSOSStatusErrorDomain:
            return fallback
        default:
            break
        }

        // The system's own text for an error without a description names its domain and number, in every language.
        let message = error.localizedDescription
        if message.contains(nsError.domain) || message.hasPrefix("[") { return fallback }
        return sanitizeOrFallback(message, fallback: fallback)
    }

    /// Details written for people are full sentences. Fragments, file system paths and system names are not shown.
    private static func plainSentence(_ detail: String) -> String? {
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last, ".!。！".contains(last), trimmed.count >= 12 else { return nil }
        guard !systemPartNames.contains(where: { trimmed.localizedCaseInsensitiveContains($0) }) else { return nil }
        let shown = sanitizeOrFallback(trimmed, fallback: "")
        return shown.isEmpty ? nil : shown
    }

    private static func formatNetworkDetail(_ detail: String) -> String {
        let status = detail.firstMatch(of: #/HTTP (\d{3})/#).flatMap { Int($0.1) }
        switch status {
        case 401?, 403?:
            return String(localized: "The service didn’t accept the key or sign-in. Check it in Settings.")
        case 429?, 503?:
            return String(localized: "The service is busy. Wait a moment, then try again.")
        case let code? where code >= 500:
            return String(localized: "The service has a problem right now. Try again later.")
        case .some:
            return String(localized: "The service couldn’t answer this request. Try again later.")
        case nil:
            if detail.localizedCaseInsensitiveContains("api key") || detail.localizedCaseInsensitiveContains("api_key") {
                return String(localized: "The service didn’t accept the key or sign-in. Check it in Settings.")
            }
            if detail.localizedCaseInsensitiveContains("decode") {
                return String(localized: "The service couldn’t answer this request. Try again later.")
            }
            return String(localized: "The service couldn't be reached. Check your internet connection, then try again.")
        }
    }

    private static func formatSonoKeepError(_ error: SonoKeepError, fallback: String) -> String {
        switch error {
        case .readOnlyPolicyViolation(let detail):
            return plainSentence(detail) ?? String(localized: "Library Only mode is on. Changes are saved in SonoKeep without modifying audio files.")
        case .fileNotFound(let detail):
            return plainSentence(detail) ?? String(localized: "The audio file couldn't be found. Check that its folder or drive is available.")
        case .unsupportedFormat(let detail):
            return plainSentence(detail) ?? String(localized: "This audio format isn't supported.")
        case .corruptFile(let detail):
            return plainSentence(detail) ?? String(localized: "This audio file appears to be damaged and couldn't be read.")
        case .tagParseFailure:
            return String(localized: "Couldn't read the tags from this file.")
        case .tagWriteFailure(let detail):
            return plainSentence(detail) ?? String(localized: "Couldn't save tags to this file. Check file permissions and available storage.")
        case .databaseError(let detail):
            if let sentence = plainSentence(detail) { return sentence }
            let lower = detail.lowercased()
            if lower.contains("busy") || lower.contains("locked") {
                return String(localized: "Your library is busy right now. Try again in a moment.")
            }
            // Before the test for "disk": SQLite says "database disk image is malformed" and "disk I/O error" here.
            if lower.contains("corrupt") || lower.contains("malformed") || lower.contains("not a database") || lower.contains("i/o error") {
                return String(localized: "The library database couldn't be read.")
            }
            if lower.contains("full") || lower.contains("disk") || lower.contains("space") || lower.contains("nospc") {
                return String(localized: "There isn't enough storage space to save this change.")
            }
            if lower.contains("readonly") || lower.contains("read-only") || lower.contains("permission") {
                return String(localized: "SonoKeep doesn't have permission to update the library file.")
            }
            return fallback
        case .audioEngineError(let detail):
            return plainSentence(detail) ?? String(localized: "Playback couldn't start on the current audio output. Try again.")
        case .networkError(let detail):
            return formatNetworkDetail(detail)
        case .invalidQuery:
            return String(localized: "Couldn't understand that search query.")
        case .invalidExpression:
            return String(localized: "Couldn't evaluate that rule expression.")
        case .operationCancelled:
            return String(localized: "Cancelled.")
        }
    }

    private static func formatCocoaError(_ error: CocoaError, fallback: String) -> String {
        switch error.code {
        case .userCancelled:
            return String(localized: "Cancelled.")
        case .fileNoSuchFile, .fileReadNoSuchFile:
            return String(localized: "The file couldn't be found.")
        case .fileReadNoPermission, .fileWriteNoPermission, .fileWriteVolumeReadOnly:
            return String(localized: "SonoKeep doesn't have permission to access this file.")
        case .fileWriteOutOfSpace:
            return String(localized: "There isn't enough storage space available.")
        case .fileWriteFileExists:
            return String(localized: "A file with that name already exists.")
        case .fileReadCorruptFile, .propertyListReadCorrupt, .coderReadCorrupt, .coderValueNotFound, .coderInvalidValue:
            return String(localized: "The file couldn't be read because its data appears damaged.")
        default:
            return fallback
        }
    }

    private static func formatURLError(_ error: URLError, fallback: String, nearbyDevice: Bool) -> String {
        switch error.code {
        case .cancelled:
            return String(localized: "Cancelled.")
        case .timedOut:
            return String(localized: "The connection timed out. Try again.")
        case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return nearbyDevice
                ? String(localized: "Couldn't reach the other device. Check that both devices are on the same Wi-Fi network.")
                : String(localized: "The service couldn't be reached. Check your internet connection, then try again.")
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
            return String(localized: "Couldn't verify a secure connection.")
        default:
            return fallback
        }
    }

    private static func formatPOSIXCode(_ code: Int32, fallback: String, nearbyDevice: Bool) -> String {
        switch code {
        case ENOSPC:
            return String(localized: "There isn't enough storage space available.")
        case EACCES, EPERM, EROFS:
            return String(localized: "SonoKeep doesn't have permission to access this location.")
        case ENOENT:
            return String(localized: "The file or folder couldn't be found.")
        case ETIMEDOUT, ECONNREFUSED, EHOSTUNREACH, ENETUNREACH, ECONNRESET:
            return nearbyDevice
                ? String(localized: "Couldn't connect over the local network. Try again.")
                : String(localized: "The service couldn't be reached. Check your internet connection, then try again.")
        case EBUSY, EAGAIN:
            return String(localized: "This resource is currently busy. Try again in a moment.")
        default:
            return fallback
        }
    }

    private static func sanitizeOrFallback(_ message: String, fallback: String) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 240 else { return fallback }
        for marker in technicalMarkers {
            if trimmed.localizedCaseInsensitiveContains(marker) {
                return fallback
            }
        }
        return trimmed
    }
}

public extension Error {
    /// What went wrong in words a listener can use. The technical text goes to the system log.
    var plainText: String {
        let shown = UserFacingErrorFormatter.format(
            self, fallback: String(localized: "Something went wrong. Please try again."))
        let raw = String(describing: self)
        if !(self is CancellationError) {
            Logger(subsystem: "audio.sonokeep", category: "errors").error("\(raw, privacy: .private)")
        }
        return shown
    }
}
