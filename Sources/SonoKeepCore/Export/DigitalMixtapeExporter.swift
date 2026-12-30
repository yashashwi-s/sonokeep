import Foundation

// MARK: - Digital Mixtape Models

/// Configuration describing a self-contained Digital Mixtape folder export.
public struct DigitalMixtapeRequest: Sendable, Hashable {
    public var title: String
    public var creator: String
    public var dedicationNote: String
    public var tracks: [Track]
    public var artworkData: Data?
    public var includeM3U8: Bool
    public var includeLinerNotes: Bool
    public var createdAt: Date

    public init(
        title: String,
        creator: String = "",
        dedicationNote: String = "",
        tracks: [Track],
        artworkData: Data? = nil,
        includeM3U8: Bool = true,
        includeLinerNotes: Bool = true,
        createdAt: Date = Date()
    ) {
        self.title = title
        self.creator = creator
        self.dedicationNote = dedicationNote
        self.tracks = tracks
        self.artworkData = artworkData
        self.includeM3U8 = includeM3U8
        self.includeLinerNotes = includeLinerNotes
        self.createdAt = createdAt
    }
}

/// Record of a track skipped during mixtape export (for example, missing or offline audio file).
public struct DigitalMixtapeSkippedTrack: Sendable, Hashable, Identifiable {
    public var id: UUID { trackID }
    public let trackID: UUID
    public let displayTitle: String
    public let artist: String
    public let sourcePath: String
    public let reason: String

    public init(
        trackID: UUID,
        displayTitle: String,
        artist: String,
        sourcePath: String,
        reason: String
    ) {
        self.trackID = trackID
        self.displayTitle = displayTitle
        self.artist = artist
        self.sourcePath = sourcePath
        self.reason = reason
    }
}

/// Record of an audio file copied untouched into the exported mixtape folder.
public struct DigitalMixtapeCopiedTrack: Sendable, Hashable, Identifiable {
    public var id: UUID { track.id }
    public let index: Int
    public let track: Track
    public let exportedFilename: String
    public let destinationURL: URL
    public let byteCount: Int64

    public init(
        index: Int,
        track: Track,
        exportedFilename: String,
        destinationURL: URL,
        byteCount: Int64
    ) {
        self.index = index
        self.track = track
        self.exportedFilename = exportedFilename
        self.destinationURL = destinationURL
        self.byteCount = byteCount
    }
}

/// Summary returned after exporting a Digital Mixtape directory.
public struct DigitalMixtapeResult: Sendable, Hashable {
    public let exportedFolderURL: URL
    public let copiedTrackCount: Int
    public let totalBytes: Int64
    public let skippedMissingFiles: [DigitalMixtapeSkippedTrack]
    public let copiedTracks: [DigitalMixtapeCopiedTrack]
    public let coverURL: URL?
    public let m3u8URL: URL?
    public let linerNotesURL: URL?

    public init(
        exportedFolderURL: URL,
        copiedTrackCount: Int,
        totalBytes: Int64,
        skippedMissingFiles: [DigitalMixtapeSkippedTrack],
        copiedTracks: [DigitalMixtapeCopiedTrack],
        coverURL: URL? = nil,
        m3u8URL: URL? = nil,
        linerNotesURL: URL? = nil
    ) {
        self.exportedFolderURL = exportedFolderURL
        self.copiedTrackCount = copiedTrackCount
        self.totalBytes = totalBytes
        self.skippedMissingFiles = skippedMissingFiles
        self.copiedTracks = copiedTracks
        self.coverURL = coverURL
        self.m3u8URL = m3u8URL
        self.linerNotesURL = linerNotesURL
    }
}

public enum DigitalMixtapeExportError: Error, LocalizedError, Sendable, Equatable {
    case emptyTrackList
    case destinationCreationFailed(String)
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyTrackList:
            return String(localized: "Select at least one track to export a Digital Mixtape.")
        case .destinationCreationFailed(let detail):
            return String(localized: "Could not create mixtape folder: \(detail)")
        case .writeFailed(let detail):
            return String(localized: "Failed to write mixtape file: \(detail)")
        }
    }
}

// MARK: - Digital Mixtape Exporter

/// Exports a playlist or track list into a clean, self-contained Digital Mixtape folder:
/// untouched original audio files (`01 - Artist - Title.<ext>`), optional `cover.jpg`,
/// portable relative-path `playlist.m3u8`, and plain-text `LINER_NOTES.txt`.
public enum DigitalMixtapeExporter {

    /// Exports `request` into a new self-contained subfolder inside `parentDirectory`.
    /// Original audio files are copied byte-for-byte and never modified.
    /// `onProgress` hears the index of each song before it is copied. When it throws, the unfinished folder is removed.
    public static func export(
        _ request: DigitalMixtapeRequest,
        into parentDirectory: URL,
        onProgress: (@Sendable (Int) throws -> Void)? = nil
    ) throws -> DigitalMixtapeResult {
        guard !request.tracks.isEmpty else {
            throw DigitalMixtapeExportError.emptyTrackList
        }

        let fm = FileManager.default
        let cleanTitle = cleanedDisplayTitle(request.title)
        let folderBaseName = shortEnough(sanitizeFilenameComponent(cleanTitle, fallback: "Digital Mixtape", maxLength: 100))

        do {
            try fm.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
        } catch {
            throw DigitalMixtapeExportError.destinationCreationFailed(error.localizedDescription)
        }

        let exportFolderURL = uniqueDirectoryURL(in: parentDirectory, preferredName: folderBaseName, fileManager: fm)
        do {
            try fm.createDirectory(at: exportFolderURL, withIntermediateDirectories: true)
        } catch {
            throw DigitalMixtapeExportError.destinationCreationFailed(error.localizedDescription)
        }
        var isFinished = false
        defer { if !isFinished { try? fm.removeItem(at: exportFolderURL) } }

        let numberWidth = max(2, String(request.tracks.count).count)
        var usedLowerFilenames = Set<String>()
        var copiedTracks: [DigitalMixtapeCopiedTrack] = []
        var skippedMissing: [DigitalMixtapeSkippedTrack] = []
        var totalBytes: Int64 = 0

        for (index, track) in request.tracks.enumerated() {
            try onProgress?(index)
            let sourceURL = URL(fileURLWithPath: track.filePath)
            let displayArtist = resolvedTrackArtist(for: track)
            let displayTitle = resolvedTrackTitle(for: track)

            var isDir: ObjCBool = false
            guard !track.filePath.isEmpty,
                  fm.fileExists(atPath: sourceURL.path, isDirectory: &isDir),
                  !isDir.boolValue else {
                skippedMissing.append(DigitalMixtapeSkippedTrack(
                    trackID: track.id,
                    displayTitle: displayTitle,
                    artist: displayArtist,
                    sourcePath: track.filePath,
                    reason: track.isOffline ? "Track source drive is offline." : "Source audio file not found."
                ))
                continue
            }

            let copiedIndex = copiedTracks.count + 1
            let numberPrefix = paddedTrackNumber(copiedIndex, width: numberWidth)
            let safeArtist = sanitizeFilenameComponent(displayArtist, fallback: "Unknown Artist", maxLength: 72)
            let safeTitle = sanitizeFilenameComponent(displayTitle, fallback: "Untitled", maxLength: 96)
            let rawExt = sourceURL.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
            let fileExtension = rawExt.isEmpty ? track.format.defaultFileExtension : rawExt

            let filename = uniqueFilename(
                stem: shortEnough("\(numberPrefix) - \(safeArtist) - \(safeTitle)"),
                fileExtension: fileExtension,
                usedLowerNames: &usedLowerFilenames
            )
            let destinationURL = exportFolderURL.appendingPathComponent(filename)

            do {
                try fm.copyItem(at: sourceURL, to: destinationURL)
            } catch {
                try? fm.removeItem(at: destinationURL)
                // The songs after it do not fit either. A folder with a part of them must not pass for the mixtape.
                if isOutOfSpace(error) { throw DigitalMixtapeExportError.writeFailed(error.localizedDescription) }
                skippedMissing.append(DigitalMixtapeSkippedTrack(
                    trackID: track.id,
                    displayTitle: displayTitle,
                    artist: displayArtist,
                    sourcePath: track.filePath,
                    reason: "Copy failed: \(error.localizedDescription)"
                ))
                continue
            }

            let copiedSize: Int64
            if let attrs = try? fm.attributesOfItem(atPath: destinationURL.path),
               let sizeNum = attrs[.size] as? NSNumber {
                copiedSize = sizeNum.int64Value
            } else {
                copiedSize = max(0, track.fileSize)
            }

            totalBytes += copiedSize
            copiedTracks.append(DigitalMixtapeCopiedTrack(
                index: copiedIndex,
                track: track,
                exportedFilename: filename,
                destinationURL: destinationURL,
                byteCount: copiedSize
            ))
        }

        // Write cover.jpg when artwork bytes are provided
        var coverURL: URL? = nil
        if let artworkData = request.artworkData, !artworkData.isEmpty {
            let url = exportFolderURL.appendingPathComponent("cover.jpg")
            do {
                try artworkData.write(to: url, options: [.atomic])
                coverURL = url
                totalBytes += Int64(artworkData.count)
            } catch {
                throw DigitalMixtapeExportError.writeFailed("cover.jpg: \(error.localizedDescription)")
            }
        }

        // Write portable relative-path playlist.m3u8
        var m3u8URL: URL? = nil
        if request.includeM3U8 {
            let content = renderM3U8(title: cleanTitle, copiedTracks: copiedTracks)
            let url = exportFolderURL.appendingPathComponent("playlist.m3u8")
            guard let data = content.data(using: .utf8) else {
                throw DigitalMixtapeExportError.writeFailed(String(localized: "playlist.m3u8 UTF-8 encoding failed"))
            }
            do {
                try data.write(to: url, options: [.atomic])
                m3u8URL = url
                totalBytes += Int64(data.count)
            } catch {
                throw DigitalMixtapeExportError.writeFailed("playlist.m3u8: \(error.localizedDescription)")
            }
        }

        // Write warm plain-text LINER_NOTES.txt
        var linerNotesURL: URL? = nil
        if request.includeLinerNotes {
            let content = renderLinerNotes(
                title: cleanTitle,
                creator: request.creator,
                dedicationNote: request.dedicationNote,
                createdAt: request.createdAt,
                copiedTracks: copiedTracks
            )
            let url = exportFolderURL.appendingPathComponent("LINER_NOTES.txt")
            guard let data = content.data(using: .utf8) else {
                throw DigitalMixtapeExportError.writeFailed(String(localized: "LINER_NOTES.txt UTF-8 encoding failed"))
            }
            do {
                try data.write(to: url, options: [.atomic])
                linerNotesURL = url
                totalBytes += Int64(data.count)
            } catch {
                throw DigitalMixtapeExportError.writeFailed("LINER_NOTES.txt: \(error.localizedDescription)")
            }
        }

        isFinished = true
        return DigitalMixtapeResult(
            exportedFolderURL: exportFolderURL,
            copiedTrackCount: copiedTracks.count,
            totalBytes: totalBytes,
            skippedMissingFiles: skippedMissing,
            copiedTracks: copiedTracks,
            coverURL: coverURL,
            m3u8URL: m3u8URL,
            linerNotesURL: linerNotesURL
        )
    }

    private static func isOutOfSpace(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == CocoaError.fileWriteOutOfSpace.rawValue { return true }
        if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOSPC) || error.code == Int(EDQUOT) { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? any Error).map(isOutOfSpace) ?? false
    }

    /// A file name holds 255 bytes, and a Japanese letter takes three. The rest is for a number and the ending.
    private static func shortEnough(_ stem: String) -> String {
        var stem = stem
        while stem.utf8.count > 230 { stem.removeLast() }
        return stem.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Formatting & Filename Helpers

    /// Sanitizes an arbitrary string into a cross-platform safe path component
    /// (macOS, iOS, Windows, Linux, FAT32/exFAT USB drives).
    public static func sanitizeFilenameComponent(
        _ raw: String,
        fallback: String = "Untitled",
        maxLength: Int = 80
    ) -> String {
        let illegalChars = CharacterSet(charactersIn: "/\\:*?\"<>|\0")
            .union(.controlCharacters)
            .union(.newlines)

        var cleanedScalars = String.UnicodeScalarView()
        var lastWasSpace = true
        for scalar in raw.precomposedStringWithCanonicalMapping.unicodeScalars {
            if illegalChars.contains(scalar) {
                if !lastWasSpace {
                    cleanedScalars.append(" ")
                    lastWasSpace = true
                }
            } else if CharacterSet.whitespaces.contains(scalar) {
                if !lastWasSpace {
                    cleanedScalars.append(" ")
                    lastWasSpace = true
                }
            } else {
                cleanedScalars.append(scalar)
                lastWasSpace = false
            }
        }

        var result = String(cleanedScalars)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))

        if result.count > maxLength {
            result = String(result.prefix(maxLength))
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        }

        // Guard against Windows reserved device names on portable USB sticks
        let upper = result.uppercased()
        let reserved: Set<String> = [
            "CON", "PRN", "AUX", "NUL",
            "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
            "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"
        ]
        if reserved.contains(upper) {
            result = "\(result)_"
        }

        return result.isEmpty ? fallback : result
    }

    /// Formats duration in seconds as `m:ss` or `h:mm:ss`.
    public static func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(clamped: seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    // MARK: - Private Builders

    private static func renderM3U8(title: String, copiedTracks: [DigitalMixtapeCopiedTrack]) -> String {
        var lines: [String] = ["#EXTM3U", "#PLAYLIST:\(singleLine(title))"]
        lines.reserveCapacity(2 + copiedTracks.count * 2)
        for item in copiedTracks {
            let durationSec = max(0, Int(clamped: item.track.effectiveDurationSeconds.rounded()))
            let artist = singleLine(resolvedTrackArtist(for: item.track))
            let trackTitle = singleLine(resolvedTrackTitle(for: item.track))
            lines.append("#EXTINF:\(durationSec),\(artist) - \(trackTitle)")
            lines.append(item.exportedFilename)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func renderLinerNotes(
        title: String,
        creator: String,
        dedicationNote: String,
        createdAt: Date,
        copiedTracks: [DigitalMixtapeCopiedTrack]
    ) -> String {
        var lines: [String] = []
        let rule = String(repeating: "=", count: max(24, min(68, title.count)))
        lines.append(title)
        lines.append(rule)

        let cleanCreator = creator.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanCreator.isEmpty {
            lines.append("Curated by: \(cleanCreator)")
        }

        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.timeZone = TimeZone.current
        dateFormatter.dateFormat = "MMMM d, yyyy"
        lines.append("Date: \(dateFormatter.string(from: createdAt))")

        let totalSeconds = copiedTracks.reduce(0.0) { $0 + max(0, $1.track.effectiveDurationSeconds) }
        let trackWord = copiedTracks.count == 1 ? "track" : "tracks"
        lines.append("Length: \(copiedTracks.count) \(trackWord), \(formatDuration(totalSeconds))")

        let cleanNote = dedicationNote.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanNote.isEmpty {
            lines.append("")
            lines.append(cleanNote)
        }

        lines.append("")
        lines.append("TRACKLIST")
        lines.append("---------")

        let width = max(2, String(max(1, copiedTracks.count)).count)
        for item in copiedTracks {
            let num = paddedTrackNumber(item.index, width: width)
            let artist = resolvedTrackArtist(for: item.track)
            let trackTitle = resolvedTrackTitle(for: item.track)
            let duration = formatDuration(item.track.effectiveDurationSeconds)
            let formatLabel = item.track.formatBadge
            lines.append("\(num). \(artist) - \(trackTitle) [\(duration)] (\(formatLabel))")

            let cleanAlbum = item.track.album.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanAlbum.isEmpty {
                let yearSuffix = item.track.year.map { " (\($0))" } ?? ""
                lines.append("    Album: \(cleanAlbum)\(yearSuffix)")
            }
        }

        lines.append("")
        lines.append("Assembled with SonoKeep. Original audio files preserved bit-for-bit.")
        return lines.joined(separator: "\n") + "\n"
    }

    private static func cleanedDisplayTitle(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled Mixtape" : trimmed
    }

    private static func resolvedTrackArtist(for track: Track) -> String {
        let direct = track.artistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
        if !direct.isEmpty { return direct }
        let albumArtist = AlbumGrouper.resolvedAlbumArtist(for: track)
        return albumArtist.isEmpty ? "Unknown Artist" : albumArtist
    }

    private static func resolvedTrackTitle(for track: Track) -> String {
        let direct = track.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return direct.isEmpty ? "Untitled" : direct
    }

    private static func singleLine(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func paddedTrackNumber(_ number: Int, width: Int) -> String {
        let s = String(number)
        if s.count >= width { return s }
        return String(repeating: "0", count: width - s.count) + s
    }

    private static func uniqueDirectoryURL(
        in parent: URL,
        preferredName: String,
        fileManager: FileManager
    ) -> URL {
        let first = parent.appendingPathComponent(preferredName, isDirectory: true)
        if !fileManager.fileExists(atPath: first.path) {
            return first
        }
        var suffix = 2
        while true {
            let candidate = parent.appendingPathComponent("\(preferredName) (\(suffix))", isDirectory: true)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            suffix += 1
        }
    }

    private static func uniqueFilename(
        stem: String,
        fileExtension: String,
        usedLowerNames: inout Set<String>
    ) -> String {
        let cleanExt = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let baseName = cleanExt.isEmpty ? stem : "\(stem).\(cleanExt)"
        if usedLowerNames.insert(baseName.lowercased()).inserted {
            return baseName
        }
        var suffix = 2
        while true {
            let candidate = cleanExt.isEmpty ? "\(stem) (\(suffix))" : "\(stem) (\(suffix)).\(cleanExt)"
            if usedLowerNames.insert(candidate.lowercased()).inserted {
                return candidate
            }
            suffix += 1
        }
    }
}
