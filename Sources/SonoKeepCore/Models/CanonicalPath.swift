import Foundation

public enum CanonicalPath: Sendable {
    /// One spelling for paths that name the same file on a volume that ignores letter case.
    public static func key(_ path: String) -> String {
        spelling(path).lowercased()
    }

    /// One spelling for a path, keeping its letter case. The answer does not depend on whether the file exists:
    /// `standardizedFileURL` drops "/private" only for files that are still there.
    public static func spelling(_ path: String) -> String {
        if hasOneSpelling(path) { return path }
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path.precomposedStringWithCanonicalMapping
        for folder in ["/var", "/tmp", "/etc"] where standardized.hasPrefix("/private\(folder)/") {
            return String(standardized.dropFirst("/private".count))
        }
        return standardized
    }

    /// Most paths are plain letters from "/" on, without "//" or "/.". Nothing changes in them, and
    /// asking `URL` looks at the disk each time, which takes seconds for a whole library.
    private static func hasOneSpelling(_ path: String) -> Bool {
        var last: UInt8 = 0
        for byte in path.utf8 {
            guard byte >= 0x20, byte < 0x7F else { return false }
            if last == 0 ? byte != 0x2F : last == 0x2F && (byte == 0x2F || byte == 0x2E) { return false }
            last = byte
        }
        // The beginnings that macOS shortens or may shorten.
        return last != 0 && last != 0x2F && !["/private", "/var/automount", "/System/Volumes"].contains(where: path.hasPrefix)
    }
}
