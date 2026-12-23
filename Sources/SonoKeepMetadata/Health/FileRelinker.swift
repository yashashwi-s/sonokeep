import Foundation
import SonoKeepCore

public struct RelinkCandidate: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { trackID }
    public var trackID: UUID
    public var originalPath: String
    public var candidatePath: String
    /// The CUE sheet next to the file in its new place.
    public var cueSheetPath: String?
    public var confidence: Double // 0...1
    public var matchReason: String

    public init(
        trackID: UUID,
        originalPath: String,
        candidatePath: String,
        cueSheetPath: String? = nil,
        confidence: Double,
        matchReason: String
    ) {
        self.trackID = trackID
        self.originalPath = originalPath
        self.candidatePath = candidatePath
        self.cueSheetPath = cueSheetPath
        self.confidence = confidence
        self.matchReason = matchReason
    }
}

/// Finds files that were moved, renamed or converted outside SonoKeep.
public enum FileRelinker {
    /// Matches from here on are safe enough to be selected for the user.
    public static let safeConfidence = 0.9
    /// Reading the tags of more files than this takes too long just for a guess.
    private static let maxFilesReadForTags = 5_000
    /// For these an equal size says nothing about the music.
    private static let sameLengthMeansSameSize: Set<AudioFormat> = [.wav, .aiff, .dsf, .dff]

    private struct Details {
        var duration: Double
        var title: String
        var artist: String
        var album: String
    }

    private struct FoundFile {
        let url: URL
        let size: Int64
        let stem: String
        /// Belongs to a song of the library whose file is in place.
        let isInLibrary: Bool
        var details: Details?
        var fingerprint: String?
    }

    /// Songs that share one file, such as the songs of a CUE sheet.
    private struct MissingFile {
        let tracks: [Track]
        var track: Track { tracks[0] }
        var stem: String { FileRelinker.stem(track.filePath) }
        /// A CUE song knows its own length, not the length of the file.
        var duration: Double { track.cueTrackNumber == nil ? track.durationSeconds : 0 }
    }

    /// `libraryPaths` are the canonical paths of songs that are not missing. Such a file is only taken when it is surely the
    /// same recording, for example because a scan already added the moved file as a new song.
    public static func relinkMissingTracks(
        missing: [Track],
        searchRoots: [URL],
        libraryPaths: Set<String> = [],
        fingerprintThreshold: Double = 0.85
    ) async -> [RelinkCandidate] {
        guard !missing.isEmpty, !searchRoots.isEmpty else { return [] }
        var files = collectFiles(under: searchRoots, libraryPaths: libraryPaths)
        guard !files.isEmpty else { return [] }

        var order: [String] = []
        var groups: [String: [Track]] = [:]
        for track in missing {
            if groups[track.filePath] == nil { order.append(track.filePath) }
            groups[track.filePath, default: []].append(track)
        }
        var open = order.map { MissingFile(tracks: groups[$0] ?? []) }
        let bySize = Dictionary(grouping: files.indices, by: { files[$0].size })
        let byStem = Dictionary(grouping: files.indices, by: { files[$0].stem })
        var taken = Set<Int>()
        var results: [RelinkCandidate] = []

        func details(_ index: Int) -> Details {
            if let known = files[index].details { return known }
            let track = try? MetadataIO.readTrack(at: files[index].url).track
            let read = Details(
                duration: track?.durationSeconds ?? 0,
                title: normalized(track?.title ?? ""),
                artist: normalized(track?.artists.first ?? ""),
                album: normalized(track?.album ?? "")
            )
            files[index].details = read
            return read
        }

        /// Runs one kind of comparison over all songs. The sure ones go first, so that a guess never takes their file.
        func match(_ find: (MissingFile) async -> (index: Int, confidence: Double, reason: String)?) async {
            var rest: [MissingFile] = []
            for file in open {
                guard !Task.isCancelled else { return }
                guard let found = await find(file) else {
                    rest.append(file)
                    continue
                }
                taken.insert(found.index)
                let url = files[found.index].url
                for track in file.tracks {
                    results.append(RelinkCandidate(
                        trackID: track.id,
                        originalPath: track.filePath,
                        candidatePath: url.path,
                        cueSheetPath: movedCueSheet(of: track, to: url),
                        confidence: found.confidence,
                        matchReason: found.reason
                    ))
                }
            }
            open = rest
        }

        // 1. The same bytes: equal size, and equal hash or length.
        await match { file in
            guard file.track.fileSize > 0 else { return nil }
            var best: (index: Int, score: Int)?
            var isUnclear = false
            for index in bySize[file.track.fileSize] ?? [] where !taken.contains(index) {
                if let hash = file.track.fileHash, !hash.isEmpty {
                    guard let own = try? MetadataIO.computeFileSHA256(at: files[index].url) else { continue }
                    if own.lowercased() == hash.lowercased() { return (index, 1, String(localized: "Same file")) }
                    continue
                }
                let found = details(index)
                if file.duration > 0, found.duration > 0, abs(found.duration - file.duration) > 1 { continue }
                let hasName = files[index].stem == file.stem
                let hasTitle = !found.title.isEmpty && found.title == normalized(file.track.title)
                if !hasName, !hasTitle, sameLengthMeansSameSize.contains(file.track.format) || file.duration <= 0 { continue }
                let score = (hasName ? 2 : 0) + (hasTitle ? 1 : 0)
                if let current = best, current.score >= score {
                    if current.score == score { isUnclear = true }
                    continue
                }
                (best, isUnclear) = ((index, score), false)
            }
            guard let best, !(isUnclear && best.score == 0) else { return nil }
            return best.score >= 2
                ? (best.index, 0.99, String(localized: "Same name and size"))
                : (best.index, 0.95, String(localized: "Same size and length"))
        }

        // 2. The same sound, when a fingerprint was measured before.
        await match { file in
            guard let wanted = file.track.audioFingerprint, !wanted.isEmpty else { return nil }
            var best: (index: Int, similarity: Double)?
            for index in files.indices where !taken.contains(index) {
                guard !Task.isCancelled else { return nil }
                if file.duration > 0 {
                    let duration = details(index).duration
                    if duration > 0, abs(duration - file.duration) > 3 { continue }
                }
                if files[index].fingerprint == nil {
                    files[index].fingerprint = try? await AudioFingerprinter.fingerprint(for: files[index].url)
                }
                guard let own = files[index].fingerprint else { continue }
                let similarity = AudioFingerprinter.similarity(between: wanted, and: own)
                if similarity >= fingerprintThreshold, similarity > best?.similarity ?? 0 { best = (index, similarity) }
            }
            return best.map {
                ($0.index, $0.similarity, String(localized: "Same sound (\(Int(clamped: ($0.similarity * 100).rounded()))%)"))
            }
        }

        // 3. The same song in another file, such as a FLAC that became an ALAC.
        let newFiles = files.indices.filter { !files[$0].isInLibrary }
        await match { file in
            guard file.track.cueTrackNumber == nil else { return nil }
            let title = normalized(file.track.title)
            let artist = normalized(file.track.artists.first ?? ""), album = normalized(file.track.album)
            var best: (index: Int, confidence: Double, reason: String)?
            for index in newFiles.count <= maxFilesReadForTags ? newFiles : byStem[file.stem] ?? [] {
                guard !Task.isCancelled else { return nil }
                guard !taken.contains(index), !files[index].isInLibrary else { continue }
                let found = details(index)
                guard file.duration > 0, found.duration > 0, abs(found.duration - file.duration) <= 1.5 else { continue }
                let confidence: Double
                let reason: String
                if title.isEmpty || found.title.isEmpty {
                    guard files[index].stem == file.stem else { continue }
                    (confidence, reason) = (0.7, String(localized: "Same name and length"))
                } else {
                    guard found.title == title else { continue }
                    let hasArtist = !artist.isEmpty && found.artist == artist, hasAlbum = !album.isEmpty && found.album == album
                    if hasArtist && hasAlbum {
                        (confidence, reason) = (0.93, String(localized: "Same title, album and length"))
                    } else if hasArtist || hasAlbum {
                        (confidence, reason) = (0.8, String(localized: "Same title and length"))
                    } else {
                        continue
                    }
                }
                if confidence > best?.confidence ?? 0 { best = (index, confidence, reason) }
            }
            return best
        }

        guard !Task.isCancelled else { return [] }
        let position = Dictionary(missing.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        return results.sorted { position[$0.trackID] ?? 0 < position[$1.trackID] ?? 0 }
    }

    private static func movedCueSheet(of track: Track, to url: URL) -> String? {
        guard let sheet = track.cueSheetPath else { return nil }
        if sheet == track.filePath { return url.path }
        let moved = url.deletingLastPathComponent().appendingPathComponent((sheet as NSString).lastPathComponent)
        return FileManager.default.fileExists(atPath: moved.path) ? moved.path : nil
    }

    private static func collectFiles(under roots: [URL], libraryPaths: Set<String>) -> [FoundFile] {
        var files: [FoundFile] = []
        var seen = Set<String>()
        for root in roots {
            guard let enumerator = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]
            ) else { continue }
            for case let url as URL in enumerator {
                if Task.isCancelled { return [] }
                guard AudioFormat.isSupportedInCurrentBuild(fileExtension: url.pathExtension.lowercased()),
                      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true else { continue }
                let key = CanonicalPath.key(url.path)
                guard seen.insert(key).inserted else { continue }
                files.append(FoundFile(
                    // The spelling a scan would store, so the next scan knows this file.
                    url: url.standardizedFileURL, size: Int64(values.fileSize ?? 0), stem: stem(url.path), isInLibrary: libraryPaths.contains(key)
                ))
            }
        }
        return files
    }

    private static func stem(_ path: String) -> String {
        normalized(((path as NSString).lastPathComponent as NSString).deletingPathExtension)
    }

    private static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespaces).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
