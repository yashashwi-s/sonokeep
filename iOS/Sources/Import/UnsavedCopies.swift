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
        var seen = Set<String>()
        for note in notes.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let id = UUID(uuidString: note.lastPathComponent) else { continue }
            try? fm.removeItem(at: Self.temporaryCopy(id, in: musicDirectory))
            guard let data = try? Data(contentsOf: note) else { continue }
            let name = String(decoding: data, as: UTF8.self)
            let file = musicDirectory.appendingPathComponent(name, isDirectory: false)
            var isFolder: ObjCBool = false
            // Two notes can name one file. The second one would make the file look like a spare copy of itself.
            guard !name.isEmpty, !name.contains("/"), fm.fileExists(atPath: file.path, isDirectory: &isFolder),
                  !isFolder.boolValue, seen.insert(name).inserted else {
                remove(note)
                continue
            }
            found.append(Leftover(note: note, file: file))
        }
        return found
    }

    /// True only when `other` is certainly a different file with exactly the same bytes. In doubt the copy stays.
    static func isSpare(_ copy: URL, of other: String) -> Bool {
        func facts(_ path: String) -> (number: Int, size: Int)? {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let number = (attributes[.systemFileNumber] as? NSNumber)?.intValue,
                  let size = (attributes[.size] as? NSNumber)?.intValue else { return nil }
            return (number, size)
        }
        let first = copy.resolvingSymlinksInPath().path
        let second = URL(fileURLWithPath: other).resolvingSymlinksInPath().path
        guard let one = facts(first), let two = facts(second), one.number != two.number, one.size == two.size else {
            return false
        }
        return FileManager.default.contentsEqual(atPath: first, andPath: second)
    }
}
