import Foundation

/// Finds text that an earlier version read with the wrong encoding, such as "ÖÜ½ÜÂ×" for "周杰伦".
public struct MisreadTagText {
    private let reader: LegacyTagText
    public let isFound: Bool

    /// The texts of one song.
    public init(_ texts: [String]) {
        let fields = texts.compactMap { $0.data(using: .isoLatin1) }.filter(LegacyTagText.holdsHighBytes)
        let reader = LegacyTagText(fields: fields)
        self.reader = reader
        isFound = fields.contains { reader.text($0) != String(data: $0, encoding: .isoLatin1) }
    }

    public func includes(_ text: String) -> Bool {
        guard isFound, let bytes = text.data(using: .isoLatin1), LegacyTagText.holdsHighBytes(bytes) else { return false }
        return reader.text(bytes) != text
    }
}

/// Reads tag text that carries no word about its encoding. ID3 and RIFF INFO only know Western letters there, but
/// programs in China, Taiwan, Japan, Korea and Russia wrote the encoding of their own system, and some wrote UTF-8.
struct LegacyTagText {
    /// Nil when the fields are in a Western language.
    let encoding: String.Encoding?

    /// All fields of one tag together: a title of two characters alone says too little.
    init(fields: [Data]) {
        let unclear = fields.filter { field in
            Self.holdsHighBytes(field) && String(data: field, encoding: .utf8) == nil && !Self.isWestern(field)
        }
        encoding = unclear.isEmpty ? nil : TextEncodingDetector.nonWesternEncoding(of: Data(unclear.joined(separator: [0x0A])))
    }

    func text(_ bytes: Data) -> String {
        guard Self.holdsHighBytes(bytes) else { return String(decoding: bytes, as: UTF8.self) }
        if let text = String(data: bytes, encoding: .utf8) { return text }
        if let encoding, !Self.isWestern(bytes), let text = String(data: bytes, encoding: encoding) { return text }
        return Self.western(bytes)
    }

    /// Text from a field of fixed length, which may end in the middle of a character.
    func cutText(_ bytes: Data) -> String {
        let whole = Self.withoutCutCharacter(bytes)
        if Self.holdsHighBytes(whole), let text = String(data: whole, encoding: .utf8) { return text }
        guard let encoding, encoding != .windowsCP1251 else { return text(bytes) }
        return String(data: bytes, encoding: encoding) == nil ? text(whole) : text(bytes)
    }

    static func withoutCutCharacter(_ bytes: Data) -> Data {
        guard let last = bytes.last, last >= 0x80 else { return bytes }
        for count in 0...3 where String(data: bytes.dropLast(count), encoding: .utf8) != nil {
            return Data(bytes.dropLast(count))
        }
        let run = bytes.reversed().prefix { $0 >= 0x80 }.count
        return run % 2 == 1 ? Data(bytes.dropLast()) : bytes
    }

    static func holdsHighBytes(_ bytes: Data) -> Bool {
        bytes.contains { $0 >= 0x80 }
    }

    /// Windows programs put curly quotes and dashes where Latin-1 has control characters.
    static func western(_ bytes: Data) -> String {
        if bytes.contains(where: { (0x80...0x9F).contains($0) }), let text = String(data: bytes, encoding: .windowsCP1252) {
            return text
        }
        return String(data: bytes, encoding: .isoLatin1) ?? String(decoding: bytes, as: UTF8.self)
    }

    /// A field that is Western beyond doubt. In Shift-JIS and Big5 up to half of the bytes look like plain letters.
    private static func isWestern(_ bytes: Data) -> Bool {
        let words = TextEncodingDetector.accentedWords(in: bytes)
        return words.plain > words.high
    }
}
