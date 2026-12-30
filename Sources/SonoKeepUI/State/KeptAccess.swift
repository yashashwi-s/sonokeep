import Foundation
import SonoKeepCore

/// From the App Store, SonoKeep may only read what somebody chose or dropped, and after the next start only what it has a
/// bookmark of. A music folder keeps its own. These are the others: songs that were dropped or opened one by one, and the
/// folder of songs that stayed in the library when their music folder was removed.
actor KeptAccess {
    private let file: URL
    private var bookmarks: [String: Data]?
    private var opened: [String: URL] = [:]

    /// macOS gives an app only so many of these at a time, and beyond that not even a music folder opens any more.
    static let mostOpened = 1_000

    init(file: URL) { self.file = file }

    var openedPaths: Set<String> { Set(opened.keys) }

    /// Keeps the access to files that are open to SonoKeep now. Not for those in `folders`, which have their own.
    func keep(_ files: [URL], outside folders: [String]) {
        var new: [String: Data] = [:]
        for url in files where !folders.contains(where: { DroppedFiles.isInside(url.path, folder: $0) }) {
            if let bookmark = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
                new[url.path] = bookmark
            }
        }
        save(new)
    }

    /// Takes over the bookmark of a music folder that is being removed.
    func keepFolder(_ path: String, bookmark: Data) {
        save([path: bookmark])
        open()
    }

    /// Opens what is not open yet. Called again when a drive was connected.
    func open() {
        // A folder stands for many songs, so folders come first. Nearly every song has an ending in its name.
        let waiting = saved().filter { opened[$0.key] == nil }
            .sorted { ($0.key as NSString).pathExtension.isEmpty && !($1.key as NSString).pathExtension.isEmpty }
        for (path, bookmark) in waiting {
            guard opened.count < Self.mostOpened else { return }
            var isStale = false
            // A drive that is away must not be asked for with a window.
            guard let url = try? URL(
                resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting], relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ), url.startAccessingSecurityScopedResource() else { continue }
            opened[path] = url
        }
    }

    private func saved() -> [String: Data] {
        if let bookmarks { return bookmarks }
        let read = (try? Data(contentsOf: file)).flatMap { try? PropertyListDecoder().decode([String: Data].self, from: $0) } ?? [:]
        bookmarks = read
        return read
    }

    private func save(_ new: [String: Data]) {
        guard !new.isEmpty else { return }
        let all = saved().merging(new) { $1 }
        bookmarks = all
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        if let data = try? encoder.encode(all) { try? data.write(to: file, options: .atomic) }
    }
}

extension AppState {
    /// For songs that came into the library without a music folder.
    func keepAccess(to files: [URL], isMacAppStore: Bool = AppDistribution.isMacAppStore) async {
        guard isMacAppStore else { return }
        let root = musicRoot
        let folders = root.sources.map { URL(fileURLWithPath: $0.rootPath, isDirectory: true).standardizedFileURL.path }
        await root.keptAccess.keep(files, outside: folders)
    }
}
