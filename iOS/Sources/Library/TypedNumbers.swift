import Foundation

extension String {
    /// The same text with 0 to 9 in place of the digits of other scripts. The number pad of an iPhone in Arabic types
    /// ٠ to ٩ and a Japanese keyboard can type １; Int and Double understand neither.
    var withPlainDigits: String {
        guard unicodeScalars.contains(where: { !$0.isASCII && $0.properties.generalCategory == .decimalNumber }) else { return self }
        return String(map { character in
            guard !character.isASCII, let scalar = character.unicodeScalars.first,
                  scalar.properties.generalCategory == .decimalNumber,
                  let digit = character.wholeNumberValue else { return character }
            return Character(String(digit))
        })
    }

    /// A number as somebody types it in this region ("120,5"), written the way it is stored ("120.5").
    func asStoredNumber(locale: Locale = .current) -> String {
        let plain = withPlainDigits.replacingOccurrences(of: "\u{066B}", with: ".")
        guard let separator = locale.decimalSeparator, separator != "." else { return plain }
        return plain.replacingOccurrences(of: separator, with: ".")
    }
}
