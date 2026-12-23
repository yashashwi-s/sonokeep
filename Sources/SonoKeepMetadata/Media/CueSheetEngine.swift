import Foundation
import CryptoKit
import SonoKeepCore

public enum TextEncodingDetector {
    /// Reads a text file somebody else's program wrote: a CUE sheet, a playlist, lyrics, an equalizer preset.
    public static func text(of url: URL) throws -> String {
        decode(try Data(contentsOf: url))
    }

    /// Decodes raw text bytes from CUE sheets and playlist files, handling UTF-8 BOM,
    /// UTF-16 LE/BE (with BOM or NUL-byte heuristic), valid UTF-8, Chinese, Korean, Japanese, Windows-1251 (Cyrillic),
    /// Windows-1252, and ISO-8859-1 fallback.
    public static func decode(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }

        // 1. UTF-8 BOM (EF BB BF)
        if data.count >= 3,
           data[data.startIndex] == 0xEF,
           data[data.startIndex + 1] == 0xBB,
           data[data.startIndex + 2] == 0xBF {
            let body = Data(data.dropFirst(3))
            if let s = String(data: body, encoding: .utf8) {
                return s
            }
        }

        // 2. UTF-16 BOM
        if data.count >= 2 {
            let b0 = data[data.startIndex]
            let b1 = data[data.startIndex + 1]
            if b0 == 0xFF && b1 == 0xFE {
                let body = Data(data.dropFirst(2))
                if let s = String(data: body, encoding: .utf16LittleEndian) {
                    return s
                }
            } else if b0 == 0xFE && b1 == 0xFF {
                let body = Data(data.dropFirst(2))
                if let s = String(data: body, encoding: .utf16BigEndian) {
                    return s
                }
            }
        }

        // 3. BOM-less UTF-16 NUL-byte heuristic
        if data.count >= 4 {
            let sampleLen = min(data.count, 512) & ~1
            let pairCount = sampleLen / 2
            if pairCount >= 2 {
                var evenNuls = 0
                var oddNuls = 0
                for p in 0..<pairCount {
                    if data[data.startIndex + p * 2] == 0x00 { evenNuls += 1 }
                    if data[data.startIndex + p * 2 + 1] == 0x00 { oddNuls += 1 }
                }
                let oddRatio = Double(oddNuls) / Double(pairCount)
                let evenRatio = Double(evenNuls) / Double(pairCount)
                if oddRatio >= 0.25 && evenRatio < 0.05,
                   let s = String(data: data, encoding: .utf16LittleEndian) {
                    return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s
                }
                if evenRatio >= 0.25 && oddRatio < 0.05,
                   let s = String(data: data, encoding: .utf16BigEndian) {
                    return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s
                }
            }
        }

        // 4. Valid strict UTF-8
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8.hasPrefix("\u{FEFF}") ? String(utf8.dropFirst()) : utf8
        }

        // 5. Chinese, Korean and Japanese (EUC)
        if let encoding = eastAsianEncoding(of: data), let text = String(data: data, encoding: encoding) {
            return text
        }

        // 6. Shift-JIS (Japanese CUE sheets / playlists)
        if let sjis = String(data: data, encoding: .shiftJIS), looksLikeShiftJIS(data: data, decoded: sjis) {
            return sjis
        }

        // 7. Windows-1251 (Cyrillic)
        if looksLikeCP1251(data: data), let cp1251 = String(data: data, encoding: .windowsCP1251) {
            return cp1251
        }

        // 8. Windows-1252 (Western European)
        if let cp1252 = String(data: data, encoding: .windowsCP1252) {
            return cp1252
        }

        // 9. ISO-8859-1 fallback
        if let latin1 = String(data: data, encoding: .isoLatin1) {
            return latin1
        }

        return String(decoding: data, as: UTF8.self)
    }

    /// The encodings in use before UTF-8 in China, Taiwan, Korea and on Japanese Unix systems. All of them write a
    /// character as two bytes from the same range, so the bytes that come up most tell them apart.
    private static func eastAsianEncoding(of data: Data) -> String.Encoding? {
        var pairs = 0, shiftJISLeads = 0, lowTrails = 0, kana = 0, traditionalLeads = 0
        var letters = 0, frequentLetters = 0, hangulLetters = 0, cyrillicTrails = 0
        let bytes = [UInt8](data)
        var i = 0
        while i < bytes.count {
            let lead = bytes[i]
            guard lead >= 0x80 else { i += 1; continue }
            // An accent before a space, a quote or the end of the line: not a two-byte character.
            guard i + 1 < bytes.count, lead != 0x80, lead != 0xFF, bytes[i + 1] >= 0x40, bytes[i + 1] != 0x7F, bytes[i + 1] != 0xFF else {
                return nil
            }
            let trail = bytes[i + 1]
            pairs += 1
            if lead <= 0xA0 { shiftJISLeads += 1 }
            if trail < 0xA1 { lowTrails += 1 }
            if (0xA4...0xA5).contains(lead), trail >= 0xA1 { kana += 1 }
            if (0xA4...0xC6).contains(lead) { traditionalLeads += 1 }
            if (0xB0...0xF7).contains(lead), trail >= 0xA1 {
                letters += 1
                if lead <= 0xD7 { frequentLetters += 1 }
                if lead <= 0xC8 { hangulLetters += 1 }
                if (0xC0...0xDF).contains(trail) { cyrillicTrails += 1 }
            }
            i += 2
        }
        guard pairs >= 2 else { return nil }
        func share(_ count: Int, of total: Int) -> Double { Double(count) / Double(max(1, total)) }
        guard share(shiftJISLeads, of: pairs) < 0.1 else { return nil }

        if share(lowTrails, of: pairs) >= 0.15 {
            // Western text has a plain letter after nearly every accent.
            guard pairs >= 4, share(lowTrails, of: pairs) <= 0.7, share(traditionalLeads, of: pairs) >= 0.7 else { return nil }
            return encoding(.dosChineseTrad)
        }
        if share(kana, of: pairs) >= 0.15 { return .japaneseEUC }
        guard letters >= 2, share(letters, of: pairs) >= 0.5, share(frequentLetters, of: letters) >= 0.85 else { return nil }
        // Words in Russian capitals keep to one part of the range.
        if letters >= 4, share(cyrillicTrails, of: letters) > 0.75 { return nil }
        if hangulLetters == letters {
            // Chinese uses the characters after that part of the range all the time, but a few words may do without.
            let readsKorean = Locale.preferredLanguages.contains { $0.hasPrefix("ko") }
            if letters >= 8 || readsKorean { return encoding(.dosKorean) }
        }
        return encoding(.GB_18030_2000)
    }

    private static func encoding(_ encoding: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
    }

    private static func looksLikeShiftJIS(data: Data, decoded: String) -> Bool {
        var hasKana = false
        var cjkCount = 0
        for scalar in decoded.unicodeScalars {
            let v = scalar.value
            if (0x3040...0x30FF).contains(v) || (0xFF66...0xFF9F).contains(v) {
                hasKana = true
            }
            if (0x4E00...0x9FFF).contains(v) || (0x3000...0x303F).contains(v) {
                cjkCount += 1
            }
        }
        if hasKana { return true }

        // Check for valid Shift-JIS lead bytes in 0x81...0x9F paired with valid trail bytes (not Cyrillic 0xC0...0xFF)
        var i = data.startIndex
        var validLowLeadPairs = 0
        while i < data.endIndex {
            let b = data[i]
            if (0x81...0x9F).contains(b), data.index(after: i) < data.endIndex {
                let next = data[data.index(after: i)]
                if ((0x40...0x7E).contains(next) || (0x80...0xFC).contains(next)) {
                    validLowLeadPairs += 1
                    i = data.index(i, offsetBy: 2)
                    continue
                }
            }
            i = data.index(after: i)
        }
        return validLowLeadPairs > 0 && cjkCount > 0
    }

    private static func looksLikeCP1251(data: Data) -> Bool {
        var currentRun = 0
        var maxRun = 0
        var cyrillicByteCount = 0
        var highByteCount = 0
        for b in data {
            if b >= 0x80 {
                highByteCount += 1
            }
            if b >= 0xC0 || b == 0xA8 || b == 0xB8 {
                cyrillicByteCount += 1
                currentRun += 1
                if currentRun > maxRun { maxRun = currentRun }
            } else {
                currentRun = 0
            }
        }
        guard highByteCount > 0 else { return false }
        return maxRun >= 3 && Double(cyrillicByteCount) / Double(highByteCount) >= 0.75
    }
}

public enum CueSheetEngine {

    /// Internal `CueTrack.remFields` key storing the audio file name referenced by a multi-file CUE sheet.
    public static let trackFileRemKey = "__FILE"
    private static let trackFileTypeRemKey = "__FILE_TYPE"

    /// Generates a deterministic RFC 4122 v5-style UUID from `(cueSheetPath, cueTrackNumber)` using SHA-256
    /// so rescans match existing CUE rows without duplicating them or wiping play counts/ratings.
    public static func deterministicTrackID(
        cueSheetPath: String?,
        audioFilePath: String = "",
        cueTrackNumber: Int
    ) -> UUID {
        let basePath: String
        if let sheetPath = cueSheetPath, !sheetPath.isEmpty {
            basePath = URL(fileURLWithPath: sheetPath).standardizedFileURL.path
        } else if !audioFilePath.isEmpty {
            basePath = URL(fileURLWithPath: audioFilePath).standardizedFileURL.path
        } else {
            basePath = ""
        }
        let seed = "sonokeep:cue:\(basePath)#\(cueTrackNumber)"
        let digest = SHA256.hash(data: Data(seed.utf8))
        var bytes = Array(digest.prefix(16))
        // Set RFC 4122 version 5 (0101xxxx) and variant (10xxxxxx) bits
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    /// Returns the resolved audio file name for a given track inside a CUE sheet.
    public static func audioFileName(for track: CueTrack, in sheet: CueSheet) -> String {
        if let perTrack = track.remFields[trackFileRemKey], !perTrack.isEmpty {
            return perTrack
        }
        return sheet.audioFileName
    }

    /// Returns all unique audio file names referenced by a CUE sheet in order of appearance.
    public static func referencedAudioFiles(in sheet: CueSheet) -> [String] {
        var seen: Set<String> = []
        var files: [String] = []
        for track in sheet.tracks {
            let name = audioFileName(for: track, in: sheet)
            if !name.isEmpty && seen.insert(name).inserted {
                files.append(name)
            }
        }
        if files.isEmpty && !sheet.audioFileName.isEmpty {
            files.append(sheet.audioFileName)
        }
        return files
    }

    /// The audio files listed by the sheet at `sheetURL` that exist on disk, in sheet order.
    public static func existingAudioFiles(in sheet: CueSheet, sheetURL: URL) -> [URL] {
        let fm = FileManager.default
        let sheetDir = sheetURL.deletingLastPathComponent()
        return referencedAudioFiles(in: sheet).compactMap { name in
            let normalized = name.replacingOccurrences(of: "\\", with: "/")
            let direct = sheetDir.appendingPathComponent(normalized).standardizedFileURL
            if fm.fileExists(atPath: direct.path) { return direct }
            let fallback = sheetDir.appendingPathComponent(URL(fileURLWithPath: normalized).lastPathComponent).standardizedFileURL
            return fm.fileExists(atPath: fallback.path) ? fallback : nil
        }
    }

    /// `true` for a sheet kept beside finished track files: several files, one track in each, with their
    /// own tags. Those files are normal tracks, so the sheet must not take over their tags.
    public static func listsSeparateTrackFiles(_ sheet: CueSheet, audioFiles: [URL]) -> Bool {
        let names = sheet.tracks.map { audioFileName(for: $0, in: sheet).lowercased() }
        guard names.count > 1, Set(names).count == names.count,
              let first = audioFiles.first,
              let (track, _) = try? MetadataIO.readTrack(at: first, sourceID: nil) else { return false }
        return !track.artists.isEmpty || !track.album.isEmpty
    }

    /// Parses CUE sheet text into a structured `CueSheet` (supporting both single-file and multi-file CUE sheets).
    public static func parse(text: String, sheetPath: String? = nil) throws -> CueSheet {
        var sheet = CueSheet(sheetPath: sheetPath, audioFileName: "")
        var tracks: [CueTrack] = []
        var currentTrack: CueTrack?
        var currentFileName: String = ""
        var currentFileType: String = "WAVE"

        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        for rawLine in normalized.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            let (cmd, rest) = splitFirstToken(line)
            let upperCmd = cmd.uppercased()

            switch upperCmd {
            case "REM":
                let (remKey, remValRaw) = splitFirstToken(rest)
                let keyUpper = remKey.uppercased()
                let val = unquote(remValRaw)
                if currentTrack != nil {
                    currentTrack?.remFields[keyUpper] = val
                } else {
                    switch keyUpper {
                    case "GENRE": sheet.genre = val
                    case "DATE": sheet.date = val
                    case "DISCID": sheet.discID = val
                    case "COMMENT": sheet.comment = val
                    default:
                        if !keyUpper.isEmpty { sheet.remFields[keyUpper] = val }
                    }
                }

            case "CATALOG":
                sheet.catalog = unquote(rest)

            case "FILE":
                let (filename, fileType) = parseFileCommand(rest)
                currentFileName = filename
                currentFileType = fileType.isEmpty ? "WAVE" : fileType
                if sheet.audioFileName.isEmpty {
                    sheet.audioFileName = currentFileName
                    sheet.audioFileType = currentFileType
                }

            case "TRACK":
                if let existing = currentTrack {
                    tracks.append(existing)
                }
                let (numStr, _) = splitFirstToken(rest)
                let trackNum = Int(numStr) ?? (tracks.count + 1)
                var newTrack = CueTrack(number: trackNum, title: "", index01Seconds: 0)
                if !currentFileName.isEmpty {
                    newTrack.remFields[trackFileRemKey] = currentFileName
                    if currentFileType != sheet.audioFileType {
                        newTrack.remFields[trackFileTypeRemKey] = currentFileType
                    }
                }
                currentTrack = newTrack

            case "TITLE":
                let val = unquote(rest)
                if currentTrack != nil {
                    currentTrack?.title = val
                } else {
                    sheet.albumTitle = val
                }

            case "PERFORMER":
                let val = unquote(rest)
                if currentTrack != nil {
                    currentTrack?.performer = val
                } else {
                    sheet.albumPerformer = val
                }

            case "SONGWRITER":
                let val = unquote(rest)
                if currentTrack != nil {
                    currentTrack?.songwriter = val
                } else {
                    sheet.remFields["SONGWRITER"] = val
                }

            case "ISRC":
                let val = unquote(rest)
                if currentTrack != nil {
                    currentTrack?.isrc = val
                }

            case "PREGAP":
                if let sec = parseCueTimestamp(rest.trimmingCharacters(in: .whitespaces)) {
                    currentTrack?.pregapSeconds = sec
                }

            case "INDEX":
                let (idxNumStr, timeStr) = splitFirstToken(rest)
                let idxNum = Int(idxNumStr)
                if let sec = parseCueTimestamp(timeStr.trimmingCharacters(in: .whitespaces)) {
                    if idxNum == 0 {
                        currentTrack?.index00Seconds = sec
                    } else if idxNum == 1 {
                        currentTrack?.index01Seconds = sec
                        // Handles EAC non-compliant multi-file CUEs where FILE switches between INDEX 00 and INDEX 01
                        if !currentFileName.isEmpty {
                            currentTrack?.remFields[trackFileRemKey] = currentFileName
                            if currentFileType != sheet.audioFileType {
                                currentTrack?.remFields[trackFileTypeRemKey] = currentFileType
                            }
                        }
                    }
                }

            default:
                break
            }
        }

        if let last = currentTrack {
            tracks.append(last)
        }

        // Compute inter-track durations only between consecutive tracks sharing the SAME audio file
        for i in 0..<max(0, tracks.count - 1) {
            let fileCur = tracks[i].remFields[trackFileRemKey] ?? sheet.audioFileName
            let fileNext = tracks[i + 1].remFields[trackFileRemKey] ?? sheet.audioFileName
            if fileCur == fileNext {
                let nextStart = tracks[i + 1].index01Seconds
                let dur = nextStart - tracks[i].index01Seconds
                if dur >= 0 {
                    tracks[i].durationSeconds = dur
                }
            }
        }

        guard !tracks.isEmpty else {
            throw SonoKeepError.tagParseFailure(String(localized: "CUE sheet contains no TRACK entries"))
        }

        sheet.tracks = tracks
        return sheet
    }

    /// Reads and parses a `.cue` file from disk using automatic text encoding detection
    /// (UTF-8 BOM, UTF-16, UTF-8, Shift-JIS, Windows-1251, Windows-1252, Latin-1).
    public static func parse(url: URL) throws -> CueSheet {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        let data = try Data(contentsOf: url)
        let text = TextEncodingDetector.decode(data)
        return try parse(text: text, sheetPath: url.path)
    }

    /// Serializes a `CueSheet` back into standard EAC/XLD-compatible CUE format.
    public static func serialize(_ sheet: CueSheet) -> String {
        var lines: [String] = []

        if let genre = sheet.genre, !genre.isEmpty {
            lines.append("REM GENRE \(quoteIfNeeded(genre))")
        }
        if let date = sheet.date, !date.isEmpty {
            lines.append("REM DATE \(date)")
        }
        if let discID = sheet.discID, !discID.isEmpty {
            lines.append("REM DISCID \(discID)")
        }
        if let comment = sheet.comment, !comment.isEmpty {
            lines.append("REM COMMENT \(quote(comment))")
        }
        for key in sheet.remFields.keys.sorted() {
            if let val = sheet.remFields[key], !val.isEmpty {
                lines.append("REM \(key) \(quoteIfNeeded(val))")
            }
        }
        if let catalog = sheet.catalog, !catalog.isEmpty {
            lines.append("CATALOG \(catalog)")
        }
        if !sheet.albumPerformer.isEmpty {
            lines.append("PERFORMER \(quote(sheet.albumPerformer))")
        }
        if !sheet.albumTitle.isEmpty {
            lines.append("TITLE \(quote(sheet.albumTitle))")
        }
        let defaultFileType = sheet.audioFileType.isEmpty ? "WAVE" : sheet.audioFileType
        var lastEmittedFile: String? = nil

        if referencedAudioFiles(in: sheet).count <= 1 {
            lines.append("FILE \(quote(sheet.audioFileName)) \(defaultFileType)")
            lastEmittedFile = sheet.audioFileName
        }

        for track in sheet.tracks {
            let trackFile = audioFileName(for: track, in: sheet)
            if !trackFile.isEmpty && trackFile != lastEmittedFile {
                let trackFileType = track.remFields[trackFileTypeRemKey] ?? defaultFileType
                lines.append("FILE \(quote(trackFile)) \(trackFileType)")
                lastEmittedFile = trackFile
            }
            lines.append(String(format: "  TRACK %02d AUDIO", track.number))
            if !track.title.isEmpty {
                lines.append("    TITLE \(quote(track.title))")
            }
            if let perf = track.performer, !perf.isEmpty {
                lines.append("    PERFORMER \(quote(perf))")
            }
            if let sw = track.songwriter, !sw.isEmpty {
                lines.append("    SONGWRITER \(quote(sw))")
            }
            if let isrc = track.isrc, !isrc.isEmpty {
                lines.append("    ISRC \(isrc)")
            }
            for key in track.remFields.keys.sorted() where !key.hasPrefix("__") {
                if let val = track.remFields[key], !val.isEmpty {
                    lines.append("    REM \(key) \(quoteIfNeeded(val))")
                }
            }
            if let pregap = track.pregapSeconds {
                lines.append("    PREGAP \(formatCueTimestamp(pregap))")
            }
            if let idx00 = track.index00Seconds {
                lines.append("    INDEX 00 \(formatCueTimestamp(idx00))")
            }
            lines.append("    INDEX 01 \(formatCueTimestamp(track.index01Seconds))")
        }

        return lines.joined(separator: "\n") + "\n"
    }

    /// Expands a single-file OR multi-file CUE sheet into individual playable virtual `Track` records
    /// with exact per-track audio file URLs and `cueStartSeconds`/`cueEndSeconds` bounds.
    /// `audioURL` may point to the primary audio image file OR to the album directory for multi-file CUE sheets.
    public static func expandToVirtualTracks(
        _ sheet: CueSheet,
        audioURL: URL,
        sourceID: UUID? = nil
    ) throws -> [Track] {
        let fm = FileManager.default
        var isDirObj: ObjCBool = false
        let audioURLExists = fm.fileExists(atPath: audioURL.path, isDirectory: &isDirObj)
        let isAudioURLDirectory = audioURLExists && isDirObj.boolValue

        let primaryDir = isAudioURLDirectory ? audioURL : audioURL.deletingLastPathComponent()
        let sheetDir = sheet.sheetPath.map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
        let uniqueFiles = referencedAudioFiles(in: sheet)
        let isMultiFile = uniqueFiles.count > 1

        func resolveAudioURL(for cueTrack: CueTrack) -> URL {
            let declaredName = audioFileName(for: cueTrack, in: sheet)
            if !isMultiFile && !isAudioURLDirectory {
                return audioURL
            }
            guard !declaredName.isEmpty else { return audioURL }

            let normalizedRel = declaredName.replacingOccurrences(of: "\\", with: "/")
            let candidates: [URL] = [
                primaryDir.appendingPathComponent(normalizedRel),
                primaryDir.appendingPathComponent(URL(fileURLWithPath: normalizedRel).lastPathComponent)
            ] + (sheetDir.map { dir in
                [
                    dir.appendingPathComponent(normalizedRel),
                    dir.appendingPathComponent(URL(fileURLWithPath: normalizedRel).lastPathComponent)
                ]
            } ?? [])

            for candidate in candidates {
                if fm.fileExists(atPath: candidate.path) {
                    return candidate.standardizedFileURL
                }
            }
            return primaryDir.appendingPathComponent(normalizedRel).standardizedFileURL
        }

        let resolvedURLs = sheet.tracks.map { resolveAudioURL(for: $0) }
        var parentCache: [String: Track] = [:]
        for resolved in resolvedURLs {
            if parentCache[resolved.path] == nil {
                let (parentTrack, _) = try MetadataIO.readTrack(at: resolved, sourceID: sourceID)
                parentCache[resolved.path] = parentTrack
            }
        }

        let totalTracks = sheet.tracks.count
        var virtualTracks: [Track] = []
        virtualTracks.reserveCapacity(totalTracks)

        for (idx, cueTrack) in sheet.tracks.enumerated() {
            let trackAudioURL = resolvedURLs[idx]
            guard let parentTrack = parentCache[trackAudioURL.path] else { continue }
            let fileDuration = parentTrack.durationSeconds

            let start = cueTrack.index01Seconds
            guard start >= 0 else { continue }
            if fileDuration > 0 && start >= fileDuration {
                // Out-of-range INDEX 01 timestamp starts at or past the end of the backing audio file; skip to prevent 0s broken track.
                continue
            }

            let rawEnd: Double
            if idx + 1 < totalTracks && resolvedURLs[idx + 1].path == trackAudioURL.path {
                rawEnd = sheet.tracks[idx + 1].index01Seconds
            } else if let explicitDur = cueTrack.durationSeconds, explicitDur > 0 {
                rawEnd = start + explicitDur
            } else {
                rawEnd = fileDuration
            }

            let end = fileDuration > 0 ? min(rawEnd, fileDuration) : rawEnd
            let duration = end - start
            guard duration > 0 else {
                // Reject duplicate, non-monotonic, or zero-duration cue ranges so 0-second tracks are never emitted.
                continue
            }

            var t = parentTrack
            t.id = Self.deterministicTrackID(
                cueSheetPath: sheet.sheetPath,
                audioFilePath: trackAudioURL.path,
                cueTrackNumber: cueTrack.number
            )
            t.filePath = trackAudioURL.path
            t.cueSheetPath = sheet.sheetPath
            t.cueTrackNumber = cueTrack.number
            t.cueStartSeconds = start
            t.cueEndSeconds = end
            t.durationSeconds = duration
            if !t.tagTypes.contains(.cue) {
                t.tagTypes.append(.cue)
            }

            t.title = cueTrack.title.isEmpty ? "Track \(cueTrack.number)" : cueTrack.title
            let artistName = cueTrack.performer ?? sheet.albumPerformer
            t.artists = artistName.isEmpty ? parentTrack.artists : [artistName]
            t.album = sheet.albumTitle.isEmpty ? parentTrack.album : sheet.albumTitle
            if !sheet.albumPerformer.isEmpty {
                t.albumArtists = [sheet.albumPerformer]
            }
            if let genre = sheet.genre, !genre.isEmpty {
                t.genres = [genre]
            }
            if let date = sheet.date, !date.isEmpty {
                t.releaseDate = date
                t.year = TagParseHelpers.parseYear(from: date)
            }
            if let sw = cueTrack.songwriter, !sw.isEmpty {
                t.composers = [sw]
            }
            if let isrc = cueTrack.isrc, !isrc.isEmpty {
                t.isrc = isrc
            }
            if let comment = sheet.comment, !comment.isEmpty {
                t.comment = comment
            }
            t.trackNumber = cueTrack.number
            t.trackTotal = totalTracks
            t.discNumber = t.discNumber ?? 1

            virtualTracks.append(t)
        }

        guard !virtualTracks.isEmpty else {
            throw SonoKeepError.tagParseFailure(
                String(localized: "CUE sheet '\(sheet.sheetPath ?? sheet.audioFileName)' contains no tracks with valid timestamps within the backing audio duration")
            )
        }

        if virtualTracks.count != totalTracks {
            for idx in virtualTracks.indices {
                virtualTracks[idx].trackTotal = virtualTracks.count
            }
        }

        return virtualTracks
    }

    /// Validates all `INDEX 01` timestamps in `sheet` against backing audio file durations,
    /// returning human-readable diagnostics for any out-of-range, non-monotonic, or zero-duration tracks.
    public static func validateTimestamps(
        _ sheet: CueSheet,
        audioDurationsByFile: [String: Double]
    ) -> [String] {
        var issues: [String] = []
        for (idx, cueTrack) in sheet.tracks.enumerated() {
            let fileName = audioFileName(for: cueTrack, in: sheet)
            let fileDuration = audioDurationsByFile[fileName]
                ?? audioDurationsByFile[URL(fileURLWithPath: fileName).lastPathComponent]
            let start = cueTrack.index01Seconds
            if start < 0 {
                issues.append("Track \(cueTrack.number) has negative INDEX 01 timestamp (\(start)s)")
                continue
            }
            if let dur = fileDuration, dur > 0, start >= dur {
                issues.append("Track \(cueTrack.number) INDEX 01 (\(formatCueTimestamp(start))) exceeds audio duration (\(String(format: "%.2f", dur))s)")
                continue
            }
            if idx + 1 < sheet.tracks.count {
                let nextTrack = sheet.tracks[idx + 1]
                if audioFileName(for: nextTrack, in: sheet) == fileName {
                    let nextStart = nextTrack.index01Seconds
                    if nextStart <= start {
                        issues.append("Track \(cueTrack.number) has non-positive duration (next track \(nextTrack.number) starts at \(formatCueTimestamp(nextStart)) <= \(formatCueTimestamp(start)))")
                    } else if let dur = fileDuration, dur > 0, nextStart > dur {
                        issues.append("Track \(cueTrack.number) end (\(formatCueTimestamp(nextStart))) exceeds audio duration (\(String(format: "%.2f", dur))s) and will be clamped")
                    }
                }
            }
        }
        return issues
    }

    /// Splits a single-file album + CUE sheet into individual properly tagged audio files via `FormatConverter`.
    public static func splitCueSheet(
        _ sheet: CueSheet,
        audioURL: URL,
        outputDirectory: URL,
        preset: ConversionPreset,
        preserveArtwork: Data? = nil
    ) async throws -> [URL] {
        let virtualTracks = try expandToVirtualTracks(sheet, audioURL: audioURL)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        var artworksOverride: [EmbeddedArtwork]? = nil
        if let artData = preserveArtwork, !artData.isEmpty {
            let info = ImageInspectHelper.dimensionsAndMime(for: artData)
            artworksOverride = [
                EmbeddedArtwork(
                    kind: .frontCover,
                    mimeType: info.mime,
                    width: info.width,
                    height: info.height,
                    data: artData
                )
            ]
        }

        var outputURLs: [URL] = []
        let ext = preset.targetFormat.defaultFileExtension

        for track in virtualTracks {
            let numStr = String(format: "%02d", track.trackNumber ?? 0)
            let safeTitle = FileOrganizer.sanitizePathComponent(track.title)
            var destURL = outputDirectory.appendingPathComponent("\(numStr) - \(safeTitle).\(ext)")
            var copyNumber = 2
            while FileManager.default.fileExists(atPath: destURL.path) {
                destURL = outputDirectory.appendingPathComponent("\(numStr) - \(safeTitle) (\(copyNumber)).\(ext)")
                copyNumber += 1
            }

            var cleanTagTrack = track
            // Output files are standalone tracks, not virtual CUE sub-tracks
            cleanTagTrack.cueSheetPath = nil
            cleanTagTrack.cueTrackNumber = nil
            cleanTagTrack.cueStartSeconds = nil
            cleanTagTrack.cueEndSeconds = nil

            let result = try await FormatConverter.convert(
                track: cleanTagTrack,
                outputURL: destURL,
                preset: preset,
                artworksOverride: artworksOverride,
                trimStartSeconds: track.cueStartSeconds,
                trimEndSeconds: track.cueEndSeconds
            )
            outputURLs.append(URL(fileURLWithPath: result.outputPath))
        }

        return outputURLs
    }

    // MARK: - Timestamp & Quoting Helpers

    /// Parses CUE `MM:SS:FF` (75 CD frames/sec) into seconds.
    public static func parseCueTimestamp(_ raw: String) -> Double? {
        let parts = raw.split(separator: ":")
        guard parts.count == 3,
              let mins = Double(parts[0]),
              let secs = Double(parts[1]),
              let frames = Double(parts[2]),
              mins >= 0,
              secs >= 0 && secs < 60,
              frames >= 0 && frames < 75 else {
            return nil
        }
        return mins * 60.0 + secs + (frames / 75.0)
    }

    /// Formats seconds into standard CUE `MM:SS:FF` (75 frames/sec).
    public static func formatCueTimestamp(_ seconds: Double) -> String {
        let totalFrames = max(0, Int(clamped: (seconds * 75.0).rounded()))
        let frames = totalFrames % 75
        let totalSecs = totalFrames / 75
        let secs = totalSecs % 60
        let mins = totalSecs / 60
        return String(format: "%02d:%02d:%02d", mins, secs, frames)
    }

    private static func splitFirstToken(_ line: String) -> (String, String) {
        if let idx = line.firstIndex(where: { $0 == " " || $0 == "\t" }) {
            let first = String(line[..<idx])
            let rest = String(line[idx...]).trimmingCharacters(in: .whitespaces)
            return (first, rest)
        }
        return (line, "")
    }

    private static func unquote(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("\"") && s.hasSuffix("\"") && s.count >= 2 {
            s.removeFirst()
            s.removeLast()
        }
        return s
    }

    private static func quote(_ s: String) -> String {
        let escaped = s.replacingOccurrences(of: "\"", with: "'")
        return "\"\(escaped)\""
    }

    private static func quoteIfNeeded(_ s: String) -> String {
        s.contains(" ") ? quote(s) : s
    }

    private static func parseFileCommand(_ rest: String) -> (String, String) {
        let trimmed = rest.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("\""), let endQuote = trimmed.dropFirst().firstIndex(of: "\"") {
            let name = String(trimmed[trimmed.index(after: trimmed.startIndex)..<endQuote])
            let type = String(trimmed[trimmed.index(after: endQuote)...]).trimmingCharacters(in: .whitespaces)
            return (name, type)
        }
        return splitFirstToken(trimmed)
    }
}
