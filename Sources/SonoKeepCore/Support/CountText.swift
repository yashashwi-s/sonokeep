import Foundation

/// "1 track", "2 tracks", "12,000 tracks" — used wherever a count is shown to the user.
/// The app's word file holds "1 track" and "%@ tracks", so each language uses its own word forms.
public func countText(_ count: Int, _ singular: String, plural: String? = nil) -> String {
    if count == 1 { return NSLocalizedString("1 \(singular)", comment: "") }
    // French counts nothing as one: "0 piste".
    if count == 0, Bundle.main.preferredLocalizations.first?.hasPrefix("fr") == true {
        return NSLocalizedString("1 \(singular)", comment: "").replacingOccurrences(of: "1", with: "0")
    }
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

/// "1970s", "1970er", "1970年代".
public func decadeText(_ decade: Int) -> String {
    NSLocalizedString("%@s", value: "%@s", comment: "A decade, such as 1970s").replacingOccurrences(of: "%@", with: String(decade))
}

/// "1d 5h", "3h 20m", "42m", "30s" — the two largest units that matter, in the short form each language uses.
public func shortTimeText(_ seconds: Double) -> String {
    let total = max(0, Int(clamped: seconds))
    let units: Set<Duration.UnitsFormatStyle.Unit> = total >= 86_400 ? [.days, .hours]
        : total >= 3_600 ? [.hours, .minutes]
        : total >= 60 ? [.minutes] : [.seconds]
    return shortTimeText(seconds, in: units)
}

/// The same in given units: "5m 30s", or "12d" for a streak of days.
public func shortTimeText(_ seconds: Double, in units: Set<Duration.UnitsFormatStyle.Unit>) -> String {
    Duration.seconds(max(0, Int(clamped: seconds))).formatted(.units(
        allowed: units, width: .narrow, zeroValueUnits: .show(length: 1), fractionalPart: .hide(rounded: .down)
    ))
}

/// "XIV" for 14; the plain number outside 1–99.
public func romanNumeral(_ number: Int) -> String {
    guard (1..<100).contains(number) else { return "\(number)" }
    let ones = ["", "I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX"]
    let tens = ["", "X", "XX", "XXX", "XL", "L", "LX", "LXX", "LXXX", "XC"]
    return tens[number / 10] + ones[number % 10]
}

/// "II. Allegretto" → "Allegretto" where the list already shows movement 2 beside it. A different number stays.
public func movementName(_ name: String, besideNumber number: Int?) -> String {
    guard let number else { return name }
    for own in [romanNumeral(number), String(number)] where name.lowercased().hasPrefix(own.lowercased()) {
        // "I. Allegro", "1.Allegro", "I – Allegro", but not "1.5 Miles" or "1-2-3".
        let rest = String(name.dropFirst(own.count))
        guard let mark = rest.range(of: #"^([.:)](?!\d)\s*|\s+[-–—]\s+)"#, options: .regularExpression) else { continue }
        let title = String(rest[mark.upperBound...])
        if !title.isEmpty { return title }
    }
    return name
}

extension Track {
    /// For the heart of one song. The list of them has the plural in many languages.
    public static var lovedWord: String { String(localized: "song.loved", defaultValue: "Loved") }

    public static func lovedWord(_ isLoved: Bool) -> String { isLoved ? lovedWord : String(localized: "Not loved") }
}
