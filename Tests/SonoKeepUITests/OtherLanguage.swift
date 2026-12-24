import Foundation
import XCTest

/// The words of another language in a running test. The test's own bundle has no words, so SwiftUI and `String(localized:)`
/// find nothing and show the English keys; here the main bundle answers from the compiled catalogue instead.
final class OtherLanguageBundle: Bundle, @unchecked Sendable {
    nonisolated(unsafe) static var words: Bundle?

    override func localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        guard let words = Self.words else { return super.localizedString(forKey: key, value: value, table: tableName) }
        return words.localizedString(forKey: key, value: value, table: tableName)
    }
}

@MainActor
enum OtherLanguage {
    /// Does `work` with the words of `language` ("de") and goes back to English afterwards.
    static func show(_ language: String, _ work: () async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("words-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        compiler.arguments = [
            "xcstringstool", "compile",
            repository.appendingPathComponent("Sources/SonoKeepApp/Resources/Localizable.xcstrings").path,
            "--output-directory", folder.path
        ]
        try compiler.run()
        compiler.waitUntilExit()
        let words = try XCTUnwrap(Bundle(path: folder.appendingPathComponent("\(language).lproj").path))
        let before: AnyClass = try XCTUnwrap(object_getClass(Bundle.main))
        OtherLanguageBundle.words = words
        object_setClass(Bundle.main, OtherLanguageBundle.self)
        defer {
            object_setClass(Bundle.main, before)
            OtherLanguageBundle.words = nil
        }
        try await work()
    }
}
