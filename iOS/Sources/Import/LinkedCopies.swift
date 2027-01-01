import Foundation
import SonoKeepCore

/// Files in linked folders with music that the library has from somewhere else. They get no song of their own, so without
/// this note every look at the folder would read all of them again, from the first byte to the last.
struct LinkedCopies: Sendable {
    struct Copy: Codable, Equatable, Sendable {
        let size: Int64
        let modified: Date
        let contentSHA256: String
    }

    let file: URL

    func copies(inFolder id: UUID) -> [String: Copy] {
        stored()[id.uuidString] ?? [:]
    }

    /// Replaces what is known about the folder. An empty list forgets it.
    func save(_ copies: [String: Copy], folder id: UUID) {
        var all = stored()
        guard (all[id.uuidString] ?? [:]) != copies else { return }
        all[id.uuidString] = copies.isEmpty ? nil : copies
        guard let data = try? JSONEncoder().encode(all) else { return }
        try? data.write(to: file, options: .atomic)
    }

    private func stored() -> [String: [String: Copy]] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decodeStored([String: [String: Copy]].self, from: data)) ?? [:]
    }

    /// Size and date of a file, as they are compared in every scan.
    static func facts(_ url: URL) -> (size: Int64, modified: Date)? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize else { return nil }
        return (Int64(size), values.contentModificationDate ?? .distantPast)
    }
}
