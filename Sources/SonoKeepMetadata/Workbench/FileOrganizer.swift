import Foundation
import SonoKeepCore

public struct OrganizePlanItem: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { trackID }
    public var trackID: UUID
    public var sourcePath: String
    public var destinationPath: String
    public var willChange: Bool
    public var collisionResolved: Bool

    public init(
        trackID: UUID,
        sourcePath: String,
        destinationPath: String,
        willChange: Bool,
        collisionResolved: Bool
    ) {
        self.trackID = trackID
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
        self.willChange = willChange
        self.collisionResolved = collisionResolved
    }

    public var moveRecord: FileMoveRecord {
        FileMoveRecord(trackID: trackID, sourcePath: sourcePath, destinationPath: destinationPath)
    }
}

/// Error thrown when `FileOrganizer.executeMoves` fails AND one or more completed moves
/// could not be restored during best-effort reverse rollback.
public struct FileOrganizerRollbackError: Error, LocalizedError, Sendable {
    public let primaryErrorDescription: String
    public let rollbackFailures: [String]

    public init(primaryErrorDescription: String, rollbackFailures: [String]) {
        self.primaryErrorDescription = primaryErrorDescription
        self.rollbackFailures = rollbackFailures
    }

    public var errorDescription: String? {
        String(localized: "File organization failed (\(primaryErrorDescription)); rollback encountered \(rollbackFailures.count) error(s): \(rollbackFailures.joined(separator: "; "))")
    }
}

public enum FileOrganizer {

    private static let windowsReservedNames: Set<String> = [
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"
    ]

    /// Sanitizes a single path component (folder or filename stem) to be safe on macOS APFS/HFS+ and optionally FAT32/exFAT/SMB.
    public static func sanitizePathComponent(_ raw: String, fat32Safe: Bool = true) -> String {
        // Only 230 bytes of it are used in the end. A damaged tag can hold megabytes, which held up the scan.
        let raw = raw.utf8.count > 8_000 ? String(String.UnicodeScalarView(raw.unicodeScalars.prefix(2_000))) : raw
        var result = ""
        let macUnsafe: Set<Character> = ["/", ":", "\0"]
        let fatUnsafe: Set<Character> = ["\\", "*", "?", "\"", "<", ">", "|"]

        for ch in raw {
            if let scalar = ch.unicodeScalars.first, scalar.value < 0x20 {
                continue
            }
            // With an accent on it a slash is another character, but the system still takes it for the end of a folder's name.
            let base = ch.unicodeScalars.first.map(Character.init) ?? ch
            if macUnsafe.contains(base) || (fat32Safe && fatUnsafe.contains(base)) {
                result.append("_")
            } else {
                result.append(ch)
            }
        }

        // Collapse whitespace and trim edges
        result = result.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // FAT32/Windows forbids trailing dots or spaces
        if fat32Safe {
            while result.hasSuffix(".") || result.hasSuffix(" ") {
                result.removeLast()
            }
            while result.hasPrefix(".") {
                result.removeFirst()
            }
        }

        if result.isEmpty || result == "." || result == ".." {
            result = "Unknown"
        }

        if fat32Safe {
            let stemBeforeDot = result.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? result
            let normalizedStem = stemBeforeDot.trimmingCharacters(in: .whitespaces).uppercased()
            if windowsReservedNames.contains(normalizedStem) {
                result = "_\(result)"
            }
        }

        // Keep well within 255-byte filesystem component limit
        if result.utf8.count > 230 {
            var truncated = ""
            var byteCount = 0
            for ch in result {
                let len = String(ch).utf8.count
                if byteCount + len > 230 { break }
                truncated.append(ch)
                byteCount += len
            }
            result = truncated.trimmingCharacters(in: .whitespacesAndNewlines)
            if fat32Safe {
                while result.hasSuffix(".") || result.hasSuffix(" ") {
                    result.removeLast()
                }
            }
        }

        if result.isEmpty || result == "." || result == ".." {
            return "Unknown"
        }
        return result
    }

    /// Generates a dry-run preview of file moves/renames according to `pattern` under `rootDirectory`.
    /// Tracks that share one audio file (CUE tracks) get one plan item, named after the first of them.
    /// The files in `albumImages` (paths in small letters) belong to a CUE sheet too, but have no rows for its tracks yet.
    /// Example pattern: `"%albumartist%/%year% - %album%/%disc%-%track:02d% %title%"`
    public static func previewOrganizePlan(
        tracks: [Track],
        rootDirectory: URL,
        pattern: String,
        fat32Safe: Bool = true,
        takenLowerPaths: Set<String> = [],
        albumImages: Set<String> = []
    ) -> [OrganizePlanItem] {
        let fm = FileManager.default
        let patternComponents = pattern
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        guard !patternComponents.isEmpty else { return [] }

        var reservedDestinations = takenLowerPaths
        var plannedSources: Set<String> = []
        var plan: [OrganizePlanItem] = []

        for track in tracks {
            let srcURL = URL(fileURLWithPath: track.filePath).standardizedFileURL
            guard plannedSources.insert(srcURL.path).inserted else { continue }
            let ext = srcURL.pathExtension

            var destURL = rootDirectory.standardizedFileURL
            for (idx, compPattern) in patternComponents.enumerated() {
                var formatted = TagWorkbench.formatTemplate(compPattern, for: track, evaluateConditionalBlocks: true)
                // Clean dangling separators when optional fields (like year or disc) are missing: e.g. " - Album" -> "Album"
                formatted = cleanEmptyTemplateSeparators(formatted)
                let sanitized = sanitizePathComponent(formatted, fat32Safe: fat32Safe)
                if idx == patternComponents.count - 1 {
                    // A CUE sheet finds its audio by file name, so an album image only changes folder. A song without a
                    // title keeps its name too: that is all that says what it is, and it would become "Unknown". Classical
                    // music can have a movement instead of a title.
                    let asked = compPattern.lowercased()
                    let isUntitled = asked.contains("%title")
                        && track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        && !(asked.contains("%movement%")
                            && track.movement?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                    let stem = isUntitled
                        ? sanitizePathComponent(srcURL.deletingPathExtension().lastPathComponent, fat32Safe: fat32Safe) : sanitized
                    let filename = track.cueSheetPath != nil || albumImages.contains(srcURL.path.lowercased())
                        ? srcURL.lastPathComponent
                        : (ext.isEmpty ? stem : "\(stem).\(ext)")
                    destURL.appendPathComponent(filename, isDirectory: false)
                } else {
                    destURL.appendPathComponent(sanitized, isDirectory: true)
                }
            }

            var candidateURL = destURL
            var collisionResolved = false
            let sourceLower = srcURL.path.lowercased()

            // Resolve collisions against previously claimed destinations or unrelated existing files on disk
            var suffix = 2
            while true {
                let candLower = candidateURL.path.lowercased()
                let isSameSource = (candLower == sourceLower)
                let alreadyClaimed = reservedDestinations.contains(candLower)
                let existsOnDiskElsewhere = !isSameSource && fm.fileExists(atPath: candidateURL.path)

                if !alreadyClaimed && !existsOnDiskElsewhere {
                    break
                }
                collisionResolved = true
                let stem = destURL.deletingPathExtension().lastPathComponent
                let dir = destURL.deletingLastPathComponent()
                let renamed = ext.isEmpty ? "\(stem) (\(suffix))" : "\(stem) (\(suffix)).\(ext)"
                candidateURL = dir.appendingPathComponent(renamed, isDirectory: false)
                suffix += 1
            }

            reservedDestinations.insert(candidateURL.path.lowercased())
            let willChange = srcURL.path != candidateURL.path
            plan.append(OrganizePlanItem(
                trackID: track.id,
                sourcePath: srcURL.path,
                destinationPath: candidateURL.path,
                willChange: willChange,
                collisionResolved: collisionResolved
            ))
        }

        return plan
    }

    /// Convenience preview returning only changed `FileMoveRecord` entries.
    public static func previewOrganize(
        tracks: [Track],
        rootDirectory: URL,
        pattern: String,
        fat32Safe: Bool = true
    ) -> [FileMoveRecord] {
        previewOrganizePlan(tracks: tracks, rootDirectory: rootDirectory, pattern: pattern, fat32Safe: fat32Safe)
            .filter(\.willChange)
            .map(\.moveRecord)
    }

    /// Sibling album sidecar extensions carried along when the last track leaves an album directory.
    public static let albumSidecarExtensions: Set<String> = [
        "jpg", "jpeg", "png", "webp", "pdf", "cue", "log", "lrc"
    ]

    /// Previews exact sibling album sidecar moves that `executeMoves(..., preserveAlbumSidecars: true)`
    /// will perform for `plan`, skipping directories with remaining audio tracks, ambiguous multi-destination
    /// splits, symlinks, or existing destination files.
    public static func previewSidecarMoves(for plan: [OrganizePlanItem]) -> [FileMoveRecord] {
        let fm = FileManager.default
        var sourceDirOrder: [String] = []
        var sourceDirCanonicalSrc: [String: URL] = [:]
        var sourceDirDestinations: [String: Set<String>] = [:]
        var sourceDirCanonicalDest: [String: URL] = [:]
        var movedAudioPathsBySourceDir: [String: Set<String>] = [:]
        var stayingSourceDirs: Set<String> = []

        for item in plan {
            let srcURL = URL(fileURLWithPath: item.sourcePath).standardizedFileURL
            let dstURL = URL(fileURLWithPath: item.destinationPath).standardizedFileURL
            let srcDir = srcURL.deletingLastPathComponent().standardizedFileURL
            let dstDir = dstURL.deletingLastPathComponent().standardizedFileURL
            let srcDirLower = srcDir.path.lowercased()
            let dstDirLower = dstDir.path.lowercased()

            if !item.willChange || srcDirLower == dstDirLower {
                stayingSourceDirs.insert(srcDirLower)
                continue
            }

            if sourceDirDestinations[srcDirLower] == nil {
                sourceDirOrder.append(srcDirLower)
                sourceDirCanonicalSrc[srcDirLower] = srcDir
            }
            sourceDirDestinations[srcDirLower, default: []].insert(dstDirLower)
            if sourceDirCanonicalDest[srcDirLower] == nil {
                sourceDirCanonicalDest[srcDirLower] = dstDir
            }
            movedAudioPathsBySourceDir[srcDirLower, default: []].insert(srcURL.path.lowercased())
        }

        var plannedSidecars: [FileMoveRecord] = []
        var claimedDestinations: Set<String> = []
        let movingSources = Set(plan.filter(\.willChange).map { $0.sourcePath.lowercased() })
        for item in plan where item.willChange {
            for lyrics in lyricsMoves(with: item.moveRecord, leaving: movingSources)
            where claimedDestinations.insert(lyrics.destinationPath.lowercased()).inserted {
                plannedSidecars.append(lyrics)
            }
        }
        let lyricsSources = Set(plannedSidecars.map { $0.sourcePath.lowercased() })

        for srcDirKey in sourceDirOrder {
            guard !stayingSourceDirs.contains(srcDirKey),
                  let srcDir = sourceDirCanonicalSrc[srcDirKey],
                  let destSet = sourceDirDestinations[srcDirKey],
                  destSet.count == 1,
                  let dstDir = sourceDirCanonicalDest[srcDirKey] else {
                continue
            }
            let movedPaths = movedAudioPathsBySourceDir[srcDirKey] ?? []
            guard let allEntries = try? fm.contentsOfDirectory(
                at: srcDir,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: []
            ) else {
                continue
            }

            // Skip if any audio file (including hidden files or symlinks) in srcDir will remain behind.
            var hasRemainingAudio = false
            for entry in allEntries {
                if Self.isAudioFileEntry(entry) {
                    let standardizedLower = entry.standardizedFileURL.path.lowercased()
                    if !movedPaths.contains(standardizedLower) {
                        hasRemainingAudio = true
                        break
                    }
                }
            }
            guard !hasRemainingAudio else { continue }

            for sidecarURL in allEntries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                guard !sidecarURL.lastPathComponent.hasPrefix(".") else { continue }
                let vals = try? sidecarURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard vals?.isRegularFile == true, vals?.isSymbolicLink != true else { continue }
                let ext = sidecarURL.pathExtension.lowercased()
                guard albumSidecarExtensions.contains(ext),
                      !lyricsSources.contains(sidecarURL.standardizedFileURL.path.lowercased()) else { continue }
                let targetURL = dstDir.appendingPathComponent(sidecarURL.lastPathComponent, isDirectory: false)
                let targetLower = targetURL.standardizedFileURL.path.lowercased()
                guard !fm.fileExists(atPath: targetURL.path), !claimedDestinations.contains(targetLower) else {
                    continue
                }
                claimedDestinations.insert(targetLower)
                plannedSidecars.append(FileMoveRecord(
                    trackID: UUID(),
                    sourcePath: sidecarURL.standardizedFileURL.path,
                    destinationPath: targetURL.standardizedFileURL.path
                ))
            }
        }

        return plannedSidecars
    }

    /// `moves` and those of the lyrics that `executeMoves` takes along, to write down before the first file moves.
    public static func withLyrics(_ moves: [FileMoveRecord]) -> [FileMoveRecord] {
        let leaving = Set(moves.map { $0.sourcePath.lowercased() })
        return moves + moves.flatMap { lyricsMoves(with: $0, leaving: leaving) }
    }

    /// `moves` and those of the CUE sheets in `sheets` whose album goes to another folder. A sheet finds its audio beside it, so
    /// it goes along when all its files go to one place, also from a folder where other albums stay or go elsewhere.
    public static func withSheets(_ moves: [FileMoveRecord], sheets: Set<String>) -> [FileMoveRecord] {
        let destinations = Dictionary(moves.map { (CanonicalPath.key($0.sourcePath), $0.destinationPath) }, uniquingKeysWith: { first, _ in first })
        var claimed: Set<String> = []
        let sheetMoves = sheets.sorted().compactMap { path -> FileMoveRecord? in
            let sheetURL = URL(fileURLWithPath: path).standardizedFileURL
            guard destinations[CanonicalPath.key(path)] == nil, let sheet = try? CueSheetEngine.parse(url: sheetURL) else { return nil }
            let folder = sheetURL.deletingLastPathComponent()
            var target: URL?
            for audio in CueSheetEngine.existingAudioFiles(in: sheet, sheetURL: sheetURL) {
                guard CanonicalPath.key(audio.deletingLastPathComponent().path) == CanonicalPath.key(folder.path),
                      let place = destinations[CanonicalPath.key(audio.path)].map({ URL(fileURLWithPath: $0) }),
                      place.lastPathComponent == audio.lastPathComponent,
                      target == nil || target == place.deletingLastPathComponent() else { return nil }
                target = place.deletingLastPathComponent()
            }
            guard let destination = target?.appendingPathComponent(sheetURL.lastPathComponent, isDirectory: false),
                  !FileManager.default.fileExists(atPath: destination.path),
                  claimed.insert(destination.path.lowercased()).inserted else { return nil }
            return FileMoveRecord(trackID: UUID(), sourcePath: sheetURL.path, destinationPath: destination.path)
        }
        return moves + sheetMoves
    }

    /// Lyrics are found by the name of their song (`Song.flac`, `Song.lrc`), so they are renamed and moved with it.
    /// They stay when another file of that name, like an MP3 copy, still needs them.
    private static func lyricsMoves(with move: FileMoveRecord, leaving movingSources: Set<String> = []) -> [FileMoveRecord] {
        let source = URL(fileURLWithPath: move.sourcePath)
        let destination = URL(fileURLWithPath: move.destinationPath)
        let songFormats = AudioFormat.directDistributionSupportedExtensions
        guard songFormats.contains(source.pathExtension.lowercased()),
              source.deletingPathExtension().path.lowercased() != destination.deletingPathExtension().path.lowercased() else { return [] }
        let fm = FileManager.default
        let base = source.deletingPathExtension()
        let newBase = destination.deletingPathExtension()
        var moves: [FileMoveRecord] = []
        for ext in ["lrc", "txt"] {
            let from = base.appendingPathExtension(ext)
            let to = newBase.appendingPathExtension(ext)
            guard fm.fileExists(atPath: from.path), !fm.fileExists(atPath: to.path) else { continue }
            moves.append(FileMoveRecord(trackID: UUID(), sourcePath: from.path, destinationPath: to.path))
        }
        guard !moves.isEmpty else { return [] }
        let isStillNeeded = songFormats.contains { ext in
            let other = base.appendingPathExtension(ext).path
            return other.lowercased() != move.sourcePath.lowercased()
                && !movingSources.contains(other.lowercased())
                && fm.fileExists(atPath: other)
        }
        return isStillNeeded ? [] : moves
    }

    /// Executes planned file moves, returning the actually completed `FileMoveRecord` list
    /// (including every moved sibling album sidecar so `FileOrganizer.undoMoves` cleanly restores both).
    /// Automatically handles case-only renames on case-insensitive macOS APFS volumes!
    /// When `preserveAlbumSidecars` is `true`, moving the last audio track(s) out of a source directory
    /// into ONE unambiguous destination directory carries sibling artwork/booklet/cue/log/lrc sidecars
    /// without ever overwriting existing destination files.
    /// Refuses immediately with `SonoKeepError.readOnlyPolicyViolation` when `policy == .neverModifyFiles`.
    ///
    /// `onProgress` hears after each song how many are done and how many there are. When it throws, the moves stop, every
    /// file goes back to where it was, and the same error is thrown.
    @discardableResult
    public static func executeMoves(
        _ moves: [FileMoveRecord],
        createDirectories: Bool = true,
        removeEmptySourceDirs: Bool = false,
        policy: TagWritePolicy = .canWriteTags,
        preserveAlbumSidecars: Bool = true,
        onProgress: ((_ done: Int, _ total: Int) throws -> Void)? = nil
    ) throws -> [FileMoveRecord] {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation(String(localized: "Refused to move or organize \(moves.count) file(s) while in read-only mode"))
        }

        let fm = FileManager.default
        var completed: [FileMoveRecord] = []
        var sourceDirDestinations: [String: Set<String>] = [:]
        var sourceDirCanonicalDest: [String: URL] = [:]
        var sourceDirCanonicalSrc: [String: URL] = [:]
        var sourceDirOrder: [String] = []
        var stayingSourceDirs: Set<String> = []
        var newDirs: [URL] = []

        do {
            for (index, move) in moves.enumerated() {
                let srcURL = URL(fileURLWithPath: move.sourcePath)
                let dstURL = URL(fileURLWithPath: move.destinationPath)
                guard srcURL.path != dstURL.path else {
                    try onProgress?(index + 1, moves.count)
                    continue
                }
                guard fm.fileExists(atPath: srcURL.path) else {
                    throw SonoKeepError.fileNotFound(srcURL.path)
                }

                if createDirectories {
                    newDirs += missingDirectories(upTo: dstURL.deletingLastPathComponent(), fileManager: fm)
                    try fm.createDirectory(at: dstURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                }

                // Case-only rename on APFS requires a two-step temporary rename.
                // Move back to srcURL if the second rename fails so the file is never left hidden.
                if srcURL.path.lowercased() == dstURL.path.lowercased() {
                    let intermediate = SafeTagWriter.renameStepURL(for: srcURL, marker: "mb-case")
                    try fm.moveItem(at: srcURL, to: intermediate)
                    do {
                        try fm.moveItem(at: intermediate, to: dstURL)
                    } catch {
                        try? fm.moveItem(at: intermediate, to: srcURL)
                        throw error
                    }
                } else {
                    try Self.moveItemSafely(from: srcURL, to: dstURL, fileManager: fm)
                }

                completed.append(move)
                for lyrics in lyricsMoves(with: move) {
                    let from = URL(fileURLWithPath: lyrics.sourcePath)
                    let to = URL(fileURLWithPath: lyrics.destinationPath)
                    if (try? Self.moveItemSafely(from: from, to: to, fileManager: fm)) != nil { completed.append(lyrics) }
                }

                let srcDir = srcURL.deletingLastPathComponent().standardizedFileURL
                let dstDir = dstURL.deletingLastPathComponent().standardizedFileURL
                let srcDirLower = srcDir.path.lowercased()
                let dstDirLower = dstDir.path.lowercased()
                if srcDirLower == dstDirLower {
                    stayingSourceDirs.insert(srcDirLower)
                } else {
                    if sourceDirDestinations[srcDirLower] == nil {
                        sourceDirOrder.append(srcDirLower)
                        sourceDirCanonicalSrc[srcDirLower] = srcDir
                    }
                    sourceDirDestinations[srcDirLower, default: []].insert(dstDirLower)
                    if sourceDirCanonicalDest[srcDirLower] == nil {
                        sourceDirCanonicalDest[srcDirLower] = dstDir
                    }
                }
                try onProgress?(index + 1, moves.count)
            }

            if preserveAlbumSidecars {
                for srcDirKey in sourceDirOrder {
                    // Only move shared folder sidecars when ALL moved tracks from srcDir targeted ONE unambiguous destination directory.
                    guard !stayingSourceDirs.contains(srcDirKey),
                          let srcDir = sourceDirCanonicalSrc[srcDirKey],
                          let destSet = sourceDirDestinations[srcDirKey],
                          destSet.count == 1,
                          let dstDir = sourceDirCanonicalDest[srcDirKey] else {
                        continue
                    }
                    guard !directoryContainsRemainingAudioFiles(srcDir, fileManager: fm) else { continue }
                    if createDirectories {
                        try fm.createDirectory(at: dstDir, withIntermediateDirectories: true)
                    }
                    let entries = (try? fm.contentsOfDirectory(
                        at: srcDir,
                        includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                        options: [.skipsHiddenFiles]
                    )) ?? []
                    for sidecarURL in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                        let vals = try? sidecarURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                        guard vals?.isRegularFile == true, vals?.isSymbolicLink != true else { continue }
                        let ext = sidecarURL.pathExtension.lowercased()
                        guard albumSidecarExtensions.contains(ext) else { continue }
                        let targetURL = dstDir.appendingPathComponent(sidecarURL.lastPathComponent, isDirectory: false)
                        // Never overwrite existing destination sidecars
                        guard !fm.fileExists(atPath: targetURL.path) else { continue }
                        try Self.moveItemSafely(from: sidecarURL, to: targetURL, fileManager: fm)
                        completed.append(FileMoveRecord(
                            trackID: UUID(),
                            sourcePath: sidecarURL.standardizedFileURL.path,
                            destinationPath: targetURL.standardizedFileURL.path
                        ))
                    }
                }
            }

            if removeEmptySourceDirs {
                for srcDirKey in sourceDirOrder {
                    if let srcDir = sourceDirCanonicalSrc[srcDirKey] {
                        pruneEmptyDirectory(srcDir)
                    }
                }
            }
        } catch let primaryError {
            // Best-effort resilient rollback: iterate EVERY completed move in reverse order,
            // continuing past individual rollback failures so earlier moves are still restored.
            throw puttingBack(completed, newDirs: newDirs, after: primaryError)
        }

        takeOverCapitalsOfFolders(moves, fileManager: fm)
        return completed
    }

    /// A drive that takes "Beatles" and "beatles" for one folder keeps the old name when songs move from one to the other.
    /// So once they are there, the folder itself gets the new name, in one step: whatever happens, every song is found
    /// under both names. A folder that also holds songs that were not moved keeps its name.
    private static func takeOverCapitalsOfFolders(_ moves: [FileMoveRecord], fileManager fm: FileManager) {
        var seen: Set<String> = []
        var movedSongs: Set<String>?
        for move in moves {
            let old = URL(fileURLWithPath: move.sourcePath).deletingLastPathComponent().pathComponents
            let new = URL(fileURLWithPath: move.destinationPath).deletingLastPathComponent().pathComponents
            for index in old.indices.dropFirst() {
                guard index < new.count, old[index].lowercased() == new[index].lowercased() else { break }
                guard old[index] != new[index] else { continue }
                let parent = NSString.path(withComponents: Array(new[..<index]))
                let folder = NSString.path(withComponents: Array(new[...index]))
                guard seen.insert(folder.lowercased()).inserted,
                      let names = try? fm.contentsOfDirectory(atPath: parent),
                      names.contains(old[index]), !names.contains(new[index]),
                      fm.fileExists(atPath: folder) else { continue } // Otherwise this drive keeps the two apart.
                let moved = movedSongs ?? Set(moves.map { $0.destinationPath.lowercased() })
                movedSongs = moved
                let songFormats = AudioFormat.directDistributionSupportedExtensions
                let holdsOtherSongs = fm.enumerator(atPath: folder)?.contains { entry in
                    guard let inside = entry as? String else { return false }
                    let path = (folder as NSString).appendingPathComponent(inside)
                    return songFormats.contains((inside as NSString).pathExtension.lowercased()) && !moved.contains(path.lowercased())
                }
                guard holdsOtherSongs == false else { continue }
                _ = rename((parent as NSString).appendingPathComponent(old[index]), folder)
            }
        }
    }

    /// Moves everything in `completed` back after `error` and returns what to throw: `error` itself when all files are back.
    static func puttingBack(_ completed: [FileMoveRecord], newDirs: [URL], after error: Error) -> Error {
        let failures = rollbackCompletedMoves(completed)
        // The folders made for them go too, the innermost first.
        for dir in newDirs.reversed() { pruneEmptyDirectory(dir) }
        guard !failures.isEmpty else { return error }
        return FileOrganizerRollbackError(primaryErrorDescription: error.localizedDescription, rollbackFailures: failures)
    }

    /// The folders of `dir` that do not exist yet, the outermost first.
    static func missingDirectories(upTo dir: URL, fileManager fm: FileManager = .default) -> [URL] {
        var missing: [URL] = []
        var current = dir
        while current.path != "/", !fm.fileExists(atPath: current.path) {
            missing.insert(current, at: 0)
            current.deleteLastPathComponent()
        }
        return missing
    }

    /// Resiliently rolls back `completed` moves in reverse order, continuing past individual item failures
    /// and returning human-readable failure diagnostics for any items that could not be restored.
    internal static func rollbackCompletedMoves(
        _ completed: [FileMoveRecord],
        fileManager fm: FileManager = .default
    ) -> [String] {
        var failures: [String] = []
        for move in completed.reversed() {
            let currentURL = URL(fileURLWithPath: move.destinationPath)
            let originalURL = URL(fileURLWithPath: move.sourcePath)
            guard currentURL.path != originalURL.path else { continue }
            do {
                guard fm.fileExists(atPath: currentURL.path) else {
                    throw SonoKeepError.fileNotFound(currentURL.path)
                }
                try fm.createDirectory(at: originalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                if currentURL.path.lowercased() == originalURL.path.lowercased() {
                    let intermediate = SafeTagWriter.renameStepURL(for: currentURL, marker: "mb-undo")
                    try fm.moveItem(at: currentURL, to: intermediate)
                    do {
                        try fm.moveItem(at: intermediate, to: originalURL)
                    } catch {
                        try? fm.moveItem(at: intermediate, to: currentURL)
                        throw error
                    }
                } else {
                    try Self.moveItemSafely(from: currentURL, to: originalURL, fileManager: fm)
                }
                pruneEmptyDirectory(currentURL.deletingLastPathComponent())
            } catch {
                failures.append(String(localized: "Failed to restore '\(currentURL.path)' to '\(originalURL.path)': \(error.localizedDescription)"))
            }
        }
        return failures
    }

    /// Overload accepting `policy` before `createDirectories` / `removeEmptySourceDirs`.
    @discardableResult
    public static func executeMoves(
        _ moves: [FileMoveRecord],
        policy: TagWritePolicy,
        createDirectories: Bool,
        removeEmptySourceDirs: Bool = false,
        preserveAlbumSidecars: Bool = true,
        onProgress: ((_ done: Int, _ total: Int) throws -> Void)? = nil
    ) throws -> [FileMoveRecord] {
        try executeMoves(
            moves,
            createDirectories: createDirectories,
            removeEmptySourceDirs: removeEmptySourceDirs,
            policy: policy,
            preserveAlbumSidecars: preserveAlbumSidecars,
            onProgress: onProgress
        )
    }

    private static func isAudioFileEntry(_ entry: URL) -> Bool {
        let vals = try? entry.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        if vals?.isSymbolicLink == true {
            let resolved = entry.resolvingSymlinksInPath()
            let targetVals = try? resolved.resourceValues(forKeys: [.isDirectoryKey])
            if targetVals?.isDirectory == true {
                return false
            }
            let linkExt = entry.pathExtension.lowercased()
            let targetExt = resolved.pathExtension.lowercased()
            return AudioFormat.directDistributionSupportedExtensions.contains(linkExt)
                || AudioFormat.directDistributionSupportedExtensions.contains(targetExt)
        }
        guard vals?.isRegularFile == true else { return false }
        let ext = entry.pathExtension.lowercased()
        return AudioFormat.directDistributionSupportedExtensions.contains(ext)
    }

    private static func directoryContainsRemainingAudioFiles(_ dir: URL, fileManager fm: FileManager) -> Bool {
        guard let entries = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return false
        }
        for entry in entries {
            if isAudioFileEntry(entry) {
                return true
            }
        }
        return false
    }

    /// Undoes a list of `FileMoveRecord` entries in reverse order. A file that cannot go back does not keep the others
    /// from it: the first problem is thrown at the end. Files that are back already count as undone, so that it can be
    /// tried again.
    /// Refuses immediately with `SonoKeepError.readOnlyPolicyViolation` when `policy == .neverModifyFiles`.
    ///
    /// `onProgress` hears after each file how many are done and how many there are. When it throws, the undo stops there:
    /// each file is at one of its two places, and calling this again with the same list finishes it.
    @discardableResult
    public static func undoMoves(
        _ moves: [FileMoveRecord],
        policy: TagWritePolicy = .canWriteTags,
        onProgress: ((_ done: Int, _ total: Int) throws -> Void)? = nil
    ) throws -> [FileMoveRecord] {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation(String(localized: "Refused to undo \(moves.count) file move(s) while in read-only mode"))
        }

        let fm = FileManager.default
        var undone: [FileMoveRecord] = []

        var firstProblem: Error?

        for (index, move) in moves.reversed().enumerated() {
            if index > 0 { try onProgress?(index, moves.count) }
            let currentURL = URL(fileURLWithPath: move.destinationPath)
            let originalURL = URL(fileURLWithPath: move.sourcePath)
            guard currentURL.path != originalURL.path else { continue }
            do {
                if !fm.fileExists(atPath: currentURL.path) {
                    if fm.fileExists(atPath: originalURL.path) { continue }
                    throw SonoKeepError.fileNotFound(currentURL.path)
                }
                try fm.createDirectory(at: originalURL.deletingLastPathComponent(), withIntermediateDirectories: true)

                if currentURL.path.lowercased() == originalURL.path.lowercased() {
                    let intermediate = SafeTagWriter.renameStepURL(for: currentURL, marker: "mb-undo")
                    try fm.moveItem(at: currentURL, to: intermediate)
                    do {
                        try fm.moveItem(at: intermediate, to: originalURL)
                    } catch {
                        try? fm.moveItem(at: intermediate, to: currentURL)
                        throw error
                    }
                } else {
                    try Self.moveItemSafely(from: currentURL, to: originalURL, fileManager: fm)
                }
            } catch {
                firstProblem = firstProblem ?? error
                continue
            }

            undone.append(FileMoveRecord(
                trackID: move.trackID,
                sourcePath: move.destinationPath,
                destinationPath: move.sourcePath
            ))
            pruneEmptyDirectory(currentURL.deletingLastPathComponent())
        }
        takeOverCapitalsOfFolders(
            moves.map { FileMoveRecord(trackID: $0.trackID, sourcePath: $0.destinationPath, destinationPath: $0.sourcePath) },
            fileManager: fm
        )

        if let firstProblem { throw firstProblem }
        // Nothing is left to stop.
        if !moves.isEmpty { try? onProgress?(moves.count, moves.count) }
        return undone
    }

    /// P2-6: Same-volume moves use atomic rename; cross-volume moves copy to a `.sktmp` sibling first,
    /// rename atomically into place, and remove the source so a force-quit never leaves a partial destination file blocking retries.
    /// `acrossDrives` is for tests, which have one drive only.
    static func moveItemSafely(from srcURL: URL, to dstURL: URL, fileManager fm: FileManager, acrossDrives: Bool = false) throws {
        let srcVol = (try? srcURL.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier) as? NSObject
        let dstVol = (try? dstURL.deletingLastPathComponent().resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier) as? NSObject
        let sameVolume = (srcVol != nil && dstVol != nil && srcVol!.isEqual(dstVol!))
        if sameVolume && !acrossDrives {
            try fm.moveItem(at: srcURL, to: dstURL)
            return
        }
        let tmpSibling = SafeTagWriter.temporarySiblingURL(for: dstURL)
        var movedToDestination = false
        do {
            try fm.copyItem(at: srcURL, to: tmpSibling)
            try fm.moveItem(at: tmpSibling, to: dstURL)
            movedToDestination = true
            DriveFlush.waitUntilStored(dstURL)
            try fm.removeItem(at: srcURL)
        } catch {
            // The copy of a song that is locked in the Finder is locked too.
            SafeTagWriter.unlock(tmpSibling)
            try? fm.removeItem(at: tmpSibling)
            // P2-5: If deleting the source failed after placing dstURL, remove the orphaned copy before rethrowing.
            if movedToDestination {
                // The source is gone, taken away by another app or with its drive. The copy is the song now.
                guard fm.fileExists(atPath: srcURL.path) else { return }
                try? fm.removeItem(at: dstURL)
            }
            throw error
        }
    }

    private static func cleanEmptyTemplateSeparators(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip leading dangling separators like "- Title", " - Album", "-01 Title"
        // A dash right before a word belongs to the name, as in the artist "-M-".
        while s == "-" || s.hasPrefix("- ") || (s.hasPrefix("-") && s.dropFirst().first?.isNumber == true) {
            s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        while s.hasSuffix(" -") {
            s = String(s.dropLast(2)).trimmingCharacters(in: .whitespaces)
        }
        return s.isEmpty ? "Unknown" : s
    }

    static func pruneEmptyDirectory(_ dir: URL) {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        let meaningful = contents.filter { $0 != ".DS_Store" }
        if meaningful.isEmpty {
            try? fm.removeItem(at: dir)
        }
    }
}
