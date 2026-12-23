import Foundation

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
        "OSStatus"
    ]

    public static func format(_ error: Error, fallback: String) -> String {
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
            return formatURLError(urlError, fallback: fallback)
        }

        if let posixError = error as? POSIXError {
            return formatPOSIXCode(posixError.code.rawValue, fallback: fallback)
        }

        let nsError = error as NSError
        switch nsError.domain {
        case NSCocoaErrorDomain:
            return formatCocoaError(CocoaError(CocoaError.Code(rawValue: nsError.code)), fallback: fallback)
        case NSURLErrorDomain:
            return formatURLError(URLError(URLError.Code(rawValue: nsError.code)), fallback: fallback)
        case NSPOSIXErrorDomain:
            return formatPOSIXCode(Int32(nsError.code), fallback: fallback)
        case NSOSStatusErrorDomain:
            return fallback
        default:
            break
        }

        return sanitizeOrFallback(error.localizedDescription, fallback: fallback)
    }

    private static func formatSonoKeepError(_ error: SonoKeepError, fallback: String) -> String {
        switch error {
        case .readOnlyPolicyViolation:
            return String(localized: "Library Only mode is on. Changes are saved in SonoKeep without modifying audio files.")
        case .fileNotFound:
            return String(localized: "The audio file couldn't be found. Check that its folder or drive is available.")
        case .unsupportedFormat:
            return String(localized: "This audio format isn't supported.")
        case .corruptFile:
            return String(localized: "This audio file appears to be damaged and couldn't be read.")
        case .tagParseFailure:
            return String(localized: "Couldn't read the tags from this file.")
        case .tagWriteFailure:
            return String(localized: "Couldn't save tags to this file. Check file permissions and available storage.")
        case .databaseError(let detail):
            let lower = detail.lowercased()
            if lower.contains("busy") || lower.contains("locked") {
                return String(localized: "Your library is busy right now. Try again in a moment.")
            }
            if lower.contains("full") || lower.contains("disk") || lower.contains("space") || lower.contains("nospc") {
                return String(localized: "There isn't enough storage space to save this change.")
            }
            if lower.contains("readonly") || lower.contains("read-only") || lower.contains("permission") {
                return String(localized: "SonoKeep doesn't have permission to update the library file.")
            }
            if lower.contains("corrupt") || lower.contains("malformed") || lower.contains("not a database") {
                return String(localized: "The library database couldn't be read.")
            }
            return fallback
        case .audioEngineError:
            return String(localized: "Playback couldn't start on the current audio output. Try again.")
        case .networkError:
            return String(localized: "Couldn't connect over the local network. Make sure both devices are on the same Wi-Fi network.")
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

    private static func formatURLError(_ error: URLError, fallback: String) -> String {
        switch error.code {
        case .cancelled:
            return String(localized: "Cancelled.")
        case .timedOut:
            return String(localized: "The connection timed out. Try again.")
        case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return String(localized: "Couldn't reach the other device. Check that both devices are on the same Wi-Fi network.")
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
            return String(localized: "Couldn't verify a secure connection.")
        default:
            return fallback
        }
    }

    private static func formatPOSIXCode(_ code: Int32, fallback: String) -> String {
        switch code {
        case ENOSPC:
            return String(localized: "There isn't enough storage space available.")
        case EACCES, EPERM, EROFS:
            return String(localized: "SonoKeep doesn't have permission to access this location.")
        case ENOENT:
            return String(localized: "The file or folder couldn't be found.")
        case ETIMEDOUT, ECONNREFUSED, EHOSTUNREACH, ENETUNREACH, ECONNRESET:
            return String(localized: "Couldn't connect over the local network. Try again.")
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
