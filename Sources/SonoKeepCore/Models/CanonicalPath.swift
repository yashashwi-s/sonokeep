import Foundation

public enum CanonicalPath: Sendable {
    /// One spelling for paths that name the same file on a volume that ignores letter case.
    public static func key(_ path: String) -> String {
        spelling(path).lowercased()
    }

    /// One spelling for a path, keeping its letter case. The answer does not depend on whether the file exists:
    /// `standardizedFileURL` drops "/private" only for files that are still there.
    public static func spelling(_ path: String) -> String {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path.precomposedStringWithCanonicalMapping
        for folder in ["/var", "/tmp", "/etc"] where standardized.hasPrefix("/private\(folder)/") {
            return String(standardized.dropFirst("/private".count))
        }
        return standardized
    }
}
