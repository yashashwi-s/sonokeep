import Foundation
import SonoKeepCore

/// Copies of a library that does not open, for somebody who wants to keep them before the app is deleted.
/// The library itself stays as it is. Nothing is read from it either, because that is what failed.
enum LibraryFileCopy {
    static var folder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("LibraryCopy", isDirectory: true)
    }

    /// The library, its latest changes, which stand in a file of their own, and what an update saved before it changed anything.
    static func files(of library: URL) -> [URL] {
        var files: [URL] = ["", "-wal", "-journal"].map { URL(fileURLWithPath: library.path + $0) }
        for version in 5...LibraryDatabase.currentSchemaVersion {
            files.append(LibraryDatabase.preMigrationBackupURL(for: library, targetVersion: version))
        }
        return files.filter { file in
            let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize
            return (size ?? 0) > 0
        }
    }

    /// Each old file that was kept when its rows went into a new one: rows that fitted nowhere are only there.
    static func filesKeptAtRepairs(of library: URL) -> [URL] {
        let folder = library.deletingLastPathComponent(), old = library.deletingPathExtension().lastPathComponent + ".before-repair"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix(old) && $0.hasSuffix(".sqlite") }.sorted().map { folder.appendingPathComponent($0) }
    }

    /// Makes the copies and returns them. Empty when there is no library, or not enough room for all of it: half a library
    /// would only look like a whole one.
    static func make(of library: URL, in folder: URL) -> [URL] {
        let fm = FileManager.default
        // The copies of the last time. The library can have changed since.
        try? fm.removeItem(at: folder)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            var copies: [URL] = []
            for file in files(of: library) {
                let copy = folder.appendingPathComponent(file.lastPathComponent)
                try fm.copyItem(at: file, to: copy)
                copies.append(copy)
            }
            // One of these that can't be read, or has no room, must not take the library away.
            for file in filesKeptAtRepairs(of: library) {
                let copy = folder.appendingPathComponent(file.lastPathComponent)
                if (try? fm.copyItem(at: file, to: copy)) != nil { copies.append(copy) } else { try? fm.removeItem(at: copy) }
            }
            return copies
        } catch {
            try? fm.removeItem(at: folder)
            return []
        }
    }
}
