import Foundation

extension JSONDecoder {
    /// For what stands in the library or in a file of its own. A broken name in half-written JSON does not make the system's decoder throw, it ends the app
    /// ("try!" in Foundation), and that at every start. Such JSON is refused here like any other that can't be read.
    public func decodeStored<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        guard Self.hasReadableTexts(data) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "A text in the JSON is broken."))
        }
        return try decode(type, from: data)
    }

    /// Whether each text has only signs and escapes that JSON knows, and all of it is UTF-8.
    static func hasReadableTexts(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            func number(at start: Int) -> UInt32? {
                guard start + 4 <= bytes.count else { return nil }
                var value: UInt32 = 0
                for byte in bytes[start..<(start + 4)] {
                    guard let digit = Character(UnicodeScalar(byte)).hexDigitValue else { return nil }
                    value = value << 4 | UInt32(digit)
                }
                return value
            }
            var index = 0, isInText = false, isASCII = true
            while index < bytes.count {
                let byte = bytes[index]
                index += 1
                if byte >= 0x80 { isASCII = false }
                guard isInText else {
                    isInText = byte == UInt8(ascii: "\"")
                    continue
                }
                if byte == UInt8(ascii: "\"") {
                    isInText = false
                } else if byte < 0x20 {
                    return false
                } else if byte == UInt8(ascii: "\\") {
                    guard index < bytes.count else { return false }
                    let sign = bytes[index]
                    index += 1
                    guard sign == UInt8(ascii: "u") else {
                        guard "\"\\/bfnrt".utf8.contains(sign) else { return false }
                        continue
                    }
                    guard let first = number(at: index) else { return false }
                    index += 4
                    guard 0xD800...0xDFFF ~= first else { continue }
                    // Two halves make one sign.
                    guard first < 0xDC00, index + 6 <= bytes.count, bytes[index] == UInt8(ascii: "\\"), bytes[index + 1] == UInt8(ascii: "u"),
                          let second = number(at: index + 2), 0xDC00...0xDFFF ~= second else { return false }
                    index += 6
                }
            }
            return !isInText && (isASCII || String(bytes: bytes, encoding: .utf8) != nil)
        }
    }
}
