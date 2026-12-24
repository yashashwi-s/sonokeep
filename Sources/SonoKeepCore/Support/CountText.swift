import Foundation

/// "1 track", "2 tracks", "12,000 tracks" — used wherever a count is shown to the user.
/// The app's word file holds "1 track" and "%@ tracks", so each language uses its own word forms.
public func countText(_ count: Int, _ singular: String, plural: String? = nil) -> String {
    guard count != 1 else { return NSLocalizedString("1 \(singular)", comment: "") }
    let key = "%@ \(plural ?? singular + "s")"
    return NSLocalizedString(key, comment: "").replacingOccurrences(of: "%@", with: count.formatted())
}

/// A name inside a sentence: "Add artists…". German writes its nouns with a capital everywhere.
public func midSentence(_ name: String) -> String {
    Bundle.main.preferredLocalizations.first?.hasPrefix("de") == true ? name : name.lowercased()
}

/// "0.5 dB", and "0,5 dB" where people write a comma. For text on the screen only: files, exports
/// and tags keep the point.
public func shownNumber(_ format: String, _ values: any CVarArg...) -> String {
    String(format: format, locale: .current, arguments: values)
}

/// "0 bytes", "35.2 MB" — Apple's formatter writes "Zero KB" unless told otherwise.
public func fileSizeText(_ bytes: Int64) -> String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    formatter.allowsNonnumericFormatting = false
    return formatter.string(fromByteCount: max(0, bytes))
}

/// "48.6 MB/s", "48,6 Mo/s" — counted like the file sizes next to it.
public func transferSpeedText(_ bytesPerSecond: Double) -> String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    formatter.allowsNonnumericFormatting = false
    formatter.zeroPadsFractionDigits = true
    return formatter.string(fromByteCount: Int64(clamped: max(0, bytesPerSecond))) + "/s"
}
