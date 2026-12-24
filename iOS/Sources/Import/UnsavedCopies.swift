import Foundation

/// Remembers songs on their way into the Music folder that the library does not have yet: one small note per song,
/// written before its copy starts and removed as soon as the song is saved. iOS can end the app in between, and then
/// the note is the only trace of the file.
///
/// Looking for files without a song instead would mean comparing the whole folder at every start. It would also bring
/// back songs the user removed whose file could not be deleted, and files that Mac Sync has not finished with.
struct UnsavedCopies: Sendable {
    let directory: URL

    struct Leftover: Sendable {
        let note: URL
        let file: URL
    }

    static func temporaryCopy(_ id: UUID, in musicDirectory: URL) -> URL {
        musicDirectory.appendingPathComponent(".\(id.uuidString).sktmp")
    }

    /// `id` also names the temporary copy. Without room for a note the import goes on without one.
    func begin(_ id: UUID) -> URL {
        let note = directory.appendingPathComponent(id.uuidString)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data().write(to: note)
        return note
    }

    /// Called right before the finished copy gets its real name.
    func name(_ note: URL, _ fileName: String) {
        try? Data(fileName.utf8).write(to: note, options: .atomic)
    }

    func remove(_ note: URL) {
        try? FileManager.default.removeItem(at: note)
    }

    /// The files an earlier run of the app copied completely. Half copies are deleted. Never call it during an import.
    func leftovers(in musicDirectory: URL) -> [Leftover] {
        let fm = FileManager.default
        let notes = (try? fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        var found: [Leftover] = []
        for note in notes.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let id = UUID(uuidString: note.lastPathComponent) else { continue }
            try? fm.removeItem(at: Self.temporaryCopy(id, in: musicDirectory))
            guard let data = try? Data(contentsOf: note) else { continue }
            let name = String(decoding: data, as: UTF8.self)
            let file = musicDirectory.appendingPathComponent(name, isDirectory: false)
            guard !name.isEmpty, !name.contains("/"), name != "..", fm.fileExists(atPath: file.path) else {
                remove(note)
                continue
            }
            found.append(Leftover(note: note, file: file))
        }
        return found
    }

    static func isSameFile(_ first: String, _ second: String) -> Bool {
        func number(_ path: String) -> Int? {
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            return (attributes?[.systemFileNumber] as? NSNumber)?.intValue
        }
        guard let one = number(first), let other = number(second) else { return false }
        return one == other
    }
}
