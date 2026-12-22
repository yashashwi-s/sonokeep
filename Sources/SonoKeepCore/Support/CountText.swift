import Foundation

/// "1 track", "2 tracks", "12,000 tracks" — used wherever a count is shown to the user.
public func countText(_ count: Int, _ singular: String, plural: String? = nil) -> String {
    count == 1 ? "1 \(singular)" : "\(count.formatted()) \(plural ?? singular + "s")"
}
