import Foundation

public enum CanonicalPath: Sendable {
    public static func key(_ path: String) -> String {
        URL(fileURLWithPath: path)
            .standardizedFileURL
            .path
            .precomposedStringWithCanonicalMapping
            .lowercased()
    }
}
