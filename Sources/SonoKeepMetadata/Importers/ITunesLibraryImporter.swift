import Foundation
import SonoKeepCore

public struct ITunesImportResult: Codable, Sendable, Hashable {
    public var tracks: [Track]
    public var manualPlaylists: [ManualPlaylist]
    public var smartPlaylists: [SmartPlaylist]
    public var folders: [PlaylistFolder]
    public var warnings: [String]

    public init(
        tracks: [Track] = [],
        manualPlaylists: [ManualPlaylist] = [],
        smartPlaylists: [SmartPlaylist] = [],
        folders: [PlaylistFolder] = [],
        warnings: [String] = []
    ) {
        self.tracks = tracks
        self.manualPlaylists = manualPlaylists
        self.smartPlaylists = smartPlaylists
        self.folders = folders
        self.warnings = warnings
    }
}

public enum ITunesLibraryImporter {

    /// Imports tracks, manual playlists, playlist folders, and Smart Playlists (including decoded binary
    /// `Smart Criteria` / `Smart Info`) from a macOS Music.app or iTunes `Library.xml` file.
    public static func importLibrary(
        from xmlURL: URL,
        sourceID: UUID? = nil,
        pathRemappings: [(from: String, to: String)] = []
    ) throws -> ITunesImportResult {
        guard FileManager.default.fileExists(atPath: xmlURL.path) else {
            throw SonoKeepError.fileNotFound(xmlURL.path)
        }
        let data = try Data(contentsOf: xmlURL)
        return try importLibrary(data: data, sourceID: sourceID, pathRemappings: pathRemappings)
    }

    public static func importLibrary(
        data: Data,
        sourceID: UUID? = nil,
        pathRemappings: [(from: String, to: String)] = []
    ) throws -> ITunesImportResult {
        let plistObj: Any
        do {
            plistObj = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw SonoKeepError.tagParseFailure("Invalid iTunes Library.xml plist: \(error.localizedDescription)")
        }
        guard let root = plistObj as? [String: Any] else {
            throw SonoKeepError.tagParseFailure("iTunes Library.xml root is not a dictionary")
        }

        var result = ITunesImportResult()
        var trackIDMap: [Int: UUID] = [:] // iTunes integer Track ID -> MusicBee Track UUID

        // 1. Parse Tracks
        if let tracksDict = root["Tracks"] as? [String: [String: Any]] {
            // Sort by integer Track ID for deterministic output
            let sortedEntries = tracksDict.sorted { (Int($0.key) ?? 0) < (Int($1.key) ?? 0) }
            for (keyStr, dict) in sortedEntries {
                // Skip pure video/podcast non-music items if marked as Movie/TV Show
                if (dict["Has Video"] as? Bool) == true || (dict["Movie"] as? Bool) == true || (dict["TV Show"] as? Bool) == true {
                    continue
                }
                guard let track = parseTrackDict(dict, sourceID: sourceID, pathRemappings: pathRemappings) else { continue }
                let itunesID = (dict["Track ID"] as? Int) ?? Int(keyStr) ?? 0
                trackIDMap[itunesID] = track.id
                result.tracks.append(track)
            }
        }

        // 2. Parse Playlists (Folders, Manual Playlists, Smart Playlists)
        if let playlistsArr = root["Playlists"] as? [[String: Any]] {
            // Pre-pass: assign UUIDs to all playlist folders by their Persistent ID
            var persistentIDToFolderUUID: [String: UUID] = [:]
            for pl in playlistsArr {
                if (pl["Folder"] as? Bool) == true, let pid = pl["Playlist Persistent ID"] as? String {
                    persistentIDToFolderUUID[pid] = UUID()
                }
            }

            var folderOrder = 0
            for pl in playlistsArr {
                guard let name = pl["Name"] as? String, !name.isEmpty else { continue }

                // Skip built-in iTunes master/library system views
                if (pl["Master"] as? Bool) == true { continue }
                if let distKind = pl["Distinguished Kind"] as? Int {
                    // Keep user-created playlists (nil) and standard smart lists like Recently Added/Top Rated if smart criteria exist,
                    // skip pure category buckets (Music=4, Movies=2, TV=3, Podcasts=10, Audiobooks=5, Genius=26, Downloaded=65)
                    let skipKinds: Set<Int> = [2, 3, 4, 5, 10, 19, 26, 32, 65]
                    if skipKinds.contains(distKind) && pl["Smart Criteria"] == nil {
                        continue
                    }
                }

                let parentPID = pl["Parent Persistent ID"] as? String
                let parentFolderID = parentPID.flatMap { persistentIDToFolderUUID[$0] }

                // Folder
                if (pl["Folder"] as? Bool) == true {
                    let pid = pl["Playlist Persistent ID"] as? String
                    let folderUUID = pid.flatMap { persistentIDToFolderUUID[$0] } ?? UUID()
                    result.folders.append(PlaylistFolder(
                        id: folderUUID,
                        name: name,
                        parentFolderID: parentFolderID,
                        sortOrder: folderOrder
                    ))
                    folderOrder += 1
                    continue
                }

                // Smart Playlist
                if let criteriaData = pl["Smart Criteria"] as? Data {
                    let infoData = pl["Smart Info"] as? Data
                    let (smart, decodeWarnings) = decodeSmartPlaylist(
                        name: name,
                        folderID: parentFolderID,
                        criteriaData: criteriaData,
                        infoData: infoData
                    )
                    result.smartPlaylists.append(smart)
                    result.warnings.append(contentsOf: decodeWarnings)
                    continue
                }

                // Manual Playlist
                var memberIDs: [UUID] = []
                if let items = pl["Playlist Items"] as? [[String: Any]] {
                    for item in items {
                        if let tid = item["Track ID"] as? Int, let uuid = trackIDMap[tid] {
                            memberIDs.append(uuid)
                        }
                    }
                }
                let desc = (pl["Description"] as? String) ?? ""
                result.manualPlaylists.append(ManualPlaylist(
                    name: name,
                    folderID: parentFolderID,
                    trackIDs: memberIDs,
                    description: desc
                ))
            }
        }

        return result
    }

    // MARK: - Track Dictionary Mapping

    private static func parseTrackDict(
        _ d: [String: Any],
        sourceID: UUID?,
        pathRemappings: [(from: String, to: String)] = []
    ) -> Track? {
        let rawLocation = d["Location"] as? String ?? ""
        var filePath: String
        if let url = URL(string: rawLocation), url.isFileURL {
            filePath = url.path
        } else if !rawLocation.isEmpty {
            var decoded = rawLocation.removingPercentEncoding ?? rawLocation
            let lower = decoded.lowercased()
            if lower.hasPrefix("file://localhost") {
                decoded = String(decoded.dropFirst("file://localhost".count))
            } else if lower.hasPrefix("file://") {
                decoded = String(decoded.dropFirst("file://".count))
            }
            filePath = decoded
        } else {
            return nil
        }

        // Normalize macOS HFS+/APFS NFD paths to canonical NFC
        filePath = filePath.precomposedStringWithCanonicalMapping
        for mapping in pathRemappings where !mapping.from.isEmpty {
            let normFrom = mapping.from.precomposedStringWithCanonicalMapping
            if filePath.hasPrefix(normFrom) {
                let normTo = mapping.to.precomposedStringWithCanonicalMapping
                filePath = normTo + String(filePath.dropFirst(normFrom.count))
                break
            }
        }

        let ext = URL(fileURLWithPath: filePath).pathExtension.lowercased()
        let kindStr = (d["Kind"] as? String ?? "").lowercased()
        let format: AudioFormat
        if kindStr.contains("apple lossless") {
            format = .alac
        } else if kindStr.contains("mpeg") || ext == "mp3" {
            format = .mp3
        } else if kindStr.contains("aac") || ext == "m4a" || ext == "aac" {
            format = .aac
        } else {
            format = AudioFormat.from(fileExtension: ext)
        }

        let totalTimeMs = (d["Total Time"] as? Int) ?? 0
        let sampleRate = (d["Sample Rate"] as? Int) ?? 44100
        let bitrate = (d["Bit Rate"] as? Int) ?? 0
        let fileSize = Int64((d["Size"] as? Int) ?? 0)
        let isLossless = format.isLossless || kindStr.contains("lossless") || kindStr.contains("wav") || kindStr.contains("aiff")
        let bitDepth = inferBitDepth(
            dict: d,
            format: format,
            kindLower: kindStr,
            bitrateKbps: bitrate,
            sampleRate: sampleRate,
            isLossless: isLossless
        )

        let title = (d["Name"] as? String) ?? ""
        let artists = (d["Artist"] as? String).map { TagParseHelpers.splitMultiValues($0) } ?? []
        let album = (d["Album"] as? String) ?? ""
        let albumArtists = (d["Album Artist"] as? String).map { TagParseHelpers.splitMultiValues($0) } ?? []
        let genres = (d["Genre"] as? String).map { TagParseHelpers.splitMultiValues($0) } ?? []
        let composers = (d["Composer"] as? String).map { TagParseHelpers.splitMultiValues($0) } ?? []

        // iTunes stores Rating as 0..100; ignore album-derived computed ratings ("Rating Computed" == true)
        let isRatingComputed = (d["Rating Computed"] as? Bool) == true
        let rawRating = isRatingComputed ? 0 : ((d["Rating"] as? Int) ?? 0)
        let rating = max(0, min(100, rawRating))

        return Track(
            sourceID: sourceID,
            filePath: filePath,
            fileSize: fileSize,
            dateAdded: (d["Date Added"] as? Date) ?? Date(),
            dateModified: (d["Date Modified"] as? Date) ?? Date(),
            format: format,
            codecName: format.displayName,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            channels: 2,
            bitrateKbps: bitrate,
            durationSeconds: Double(totalTimeMs) / 1000.0,
            isLossless: isLossless,
            isHiRes: isLossless && (sampleRate > 48000 || bitDepth > 16),
            title: title,
            artists: artists,
            album: album,
            albumArtists: albumArtists,
            genres: genres,
            trackNumber: d["Track Number"] as? Int,
            trackTotal: d["Track Count"] as? Int,
            discNumber: d["Disc Number"] as? Int,
            discTotal: d["Disc Count"] as? Int,
            year: d["Year"] as? Int,
            comment: d["Comments"] as? String,
            grouping: d["Grouping"] as? String,
            bpm: d["BPM"] as? Int,
            isCompilation: (d["Compilation"] as? Bool) ?? false,
            isGapless: (d["Part Of Gapless Album"] as? Bool) ?? false,
            sortTitle: d["Sort Name"] as? String,
            sortArtist: d["Sort Artist"] as? String,
            sortAlbum: d["Sort Album"] as? String,
            sortAlbumArtist: d["Sort Album Artist"] as? String,
            sortComposer: d["Sort Composer"] as? String,
            composers: composers,
            work: d["Work"] as? String,
            movement: d["Movement Name"] as? String,
            movementNumber: d["Movement Number"] as? Int,
            movementTotal: d["Movement Count"] as? Int,
            rating: rating,
            playCount: (d["Play Count"] as? Int) ?? 0,
            skipCount: (d["Skip Count"] as? Int) ?? 0,
            lastPlayed: d["Play Date UTC"] as? Date,
            isLoved: (d["Loved"] as? Bool) ?? false
        )
    }

    private static func inferBitDepth(
        dict: [String: Any],
        format: AudioFormat,
        kindLower: String,
        bitrateKbps: Int,
        sampleRate: Int,
        isLossless: Bool
    ) -> Int {
        if let explicit = (dict["Bit Depth"] as? Int) ?? (dict["Sample Size"] as? Int), explicit > 0 {
            return explicit
        }
        if kindLower.contains("32-bit") || kindLower.contains("32 bit") {
            return 32
        }
        if kindLower.contains("24-bit") || kindLower.contains("24 bit") {
            return 24
        }
        guard isLossless else { return 16 }

        // Uncompressed stereo PCM (WAV / AIFF): exact bit depth = bitrate / (sampleRate * 2)
        if (format == .wav || format == .aiff), bitrateKbps > 0, sampleRate > 0 {
            let estimated = (Double(bitrateKbps) * 1000.0) / Double(sampleRate * 2)
            if estimated >= 28.0 { return 32 }
            if estimated >= 20.0 { return 24 }
            if estimated <= 10.0 { return 8 }
            return 16
        }

        // Lossless compressed (ALAC / FLAC): 16-bit 44.1/48 kHz ALAC peaks well below ~1411 kbps,
        // whereas 24-bit ALAC (even at 44.1/48 kHz, and especially 96/192 kHz) exceeds 1500 kbps.
        if format == .alac || format == .flac || kindLower.contains("lossless") {
            if bitrateKbps > 1500 {
                return 24
            }
        }
        return 16
    }

    // MARK: - Binary Smart Criteria (SLst) & Smart Info Decoder

    public static func decodeSmartPlaylist(
        name: String,
        folderID: UUID? = nil,
        criteriaData: Data,
        infoData: Data?
    ) -> (playlist: SmartPlaylist, warnings: [String]) {
        var warnings: [String] = []
        let rootGroup: SmartRuleGroup

        // Decode Smart Criteria (`SLst` big-endian binary format, supporting recursive nested sub-groups)
        if let decoded = decodeSLstGroup(
            from: criteriaData,
            startOffset: 0,
            playlistName: name,
            warnings: &warnings,
            depth: 0
        ) {
            rootGroup = decoded.group
        } else {
            rootGroup = SmartRuleGroup(matchMode: .all, children: [])
            warnings.append("Smart Playlist '\(name)': unrecognized Smart Criteria binary header")
        }

        // Decode Smart Info (limit, limit unit, sort field, sort direction)
        var limit: SmartPlaylistLimit? = nil
        var sortBy: SmartSortField = .dateAdded
        var sortAsc = false

        if let info = infoData, info.count >= 16 {
            let hasLimit = info[1] != 0
            let limitUnitCode = info[2]
            let sortCode = info[3]
            let limitAmount = Int(readUInt32BE(info, at: 8))
            let sortDescFlag = info.count >= 24 ? info[23] : 0

            if hasLimit && limitAmount > 0 {
                let unit: SmartLimitUnit
                switch limitUnitCode {
                case 0x01: unit = .minutes
                case 0x02: unit = .megabytes
                case 0x03: unit = .tracks
                case 0x04: unit = .minutes // hours -> converted below
                case 0x05: unit = .gigabytes
                default: unit = .tracks
                }
                let normalizedAmt = (limitUnitCode == 0x04) ? (limitAmount * 60) : limitAmount
                limit = SmartPlaylistLimit(amount: normalizedAmt, unit: unit)
            }

            switch sortCode {
            case 0x02: sortBy = .random
            case 0x05: sortBy = .title
            case 0x06: sortBy = .album
            case 0x07: sortBy = .artist
            case 0x15: sortBy = .dateAdded
            case 0x17: sortBy = .playCount
            case 0x18: sortBy = .lastPlayed
            case 0x19: sortBy = .rating
            default: sortBy = .dateAdded
            }
            sortAsc = (sortDescFlag == 0)
        }

        let playlist = SmartPlaylist(
            name: name,
            folderID: folderID,
            rootGroup: rootGroup,
            sortBy: sortBy,
            sortAscending: sortAsc,
            limit: limit
        )
        return (playlist, warnings)
    }

    private static let slstMagic = Data("SLst".utf8)

    /// Recursively decodes an Apple iTunes / Music.app `SLst` binary criteria block and any nested
    /// sub-expression `SLst` rule groups (encoded as `fieldID == 0` sub-rules).
    private static func decodeSLstGroup(
        from data: Data,
        startOffset: Int,
        playlistName: String,
        warnings: inout [String],
        depth: Int
    ) -> (group: SmartRuleGroup, bytesConsumed: Int)? {
        guard depth <= 16 else {
            warnings.append("Smart Playlist '\(playlistName)': exceeded maximum nested group depth")
            return nil
        }
        guard startOffset >= 0,
              startOffset + 136 <= data.count,
              data[(data.startIndex + startOffset)..<(data.startIndex + startOffset + 4)] == slstMagic else {
            return nil
        }

        let ruleCount = Int(readUInt32BE(data, at: startOffset + 8))
        let matchRaw = readUInt32BE(data, at: startOffset + 12)
        var group = SmartRuleGroup(matchMode: (matchRaw == 1) ? .any : .all, children: [])

        var offset = startOffset + 136
        for _ in 0..<min(ruleCount, 200) {
            guard offset + 56 <= data.count else { break }
            let fieldID = readUInt32BE(data, at: offset)
            let logicByte0 = data[data.startIndex + offset + 4] // bit 0: string vs int; bit 1: negated
            let logicCode = (UInt32(data[data.startIndex + offset + 5]) << 16)
                | (UInt32(data[data.startIndex + offset + 6]) << 8)
                | UInt32(data[data.startIndex + offset + 7])
            let dataLen = Int(readUInt32BE(data, at: offset + 52))
            offset += 56
            guard dataLen >= 0 && offset + dataLen <= data.count else { break }

            let payloadStart = offset
            let payload = Data(data[(data.startIndex + payloadStart)..<(data.startIndex + payloadStart + dataLen)])
            offset += dataLen

            // Nested SLst sub-expression (iTunes/Music.app marks nested rule groups with fieldID == 0)
            if fieldID == 0 {
                if let magicRange = payload.range(of: slstMagic) {
                    let relativeStart = payload.distance(from: payload.startIndex, to: magicRange.lowerBound)
                    if let nested = decodeSLstGroup(
                        from: payload,
                        startOffset: relativeStart,
                        playlistName: playlistName,
                        warnings: &warnings,
                        depth: depth + 1
                    ) {
                        group.children.append(.group(nested.group))
                        continue
                    }
                } else if offset + 136 <= data.count,
                          data[(data.startIndex + offset)..<(data.startIndex + offset + 4)] == slstMagic,
                          let nested = decodeSLstGroup(
                              from: data,
                              startOffset: offset,
                              playlistName: playlistName,
                              warnings: &warnings,
                              depth: depth + 1
                          ) {
                    offset += nested.bytesConsumed
                    group.children.append(.group(nested.group))
                    continue
                }
            }

            let isString = (logicByte0 & 0x01) != 0
            let isNegated = (logicByte0 & 0x02) != 0

            if let pred = mapITunesRule(
                fieldID: fieldID,
                isString: isString,
                isNegated: isNegated,
                logicCode: logicCode,
                payload: payload
            ) {
                group.children.append(.predicate(pred))
            } else {
                warnings.append("Smart Playlist '\(playlistName)': skipped unsupported iTunes rule field 0x\(String(fieldID, radix: 16))")
            }
        }

        return (group, offset - startOffset)
    }

    private static func mapITunesRule(
        fieldID: UInt32,
        isString: Bool,
        isNegated: Bool,
        logicCode: UInt32,
        payload: Data
    ) -> SmartRulePredicate? {
        let field: SmartRuleField
        switch fieldID {
        case 0x02: field = .title
        case 0x03: field = .album
        case 0x04: field = .artist
        case 0x05: field = .bitrate
        case 0x06: field = .sampleRate
        case 0x07: field = .year
        case 0x08: field = .genre
        case 0x0A: field = .dateModified
        case 0x0B: field = .trackNumber
        case 0x0D: field = .duration
        case 0x0E: field = .comment
        case 0x10: field = .dateAdded
        case 0x12: field = .composer
        case 0x16: field = .playCount
        case 0x17: field = .lastPlayed
        case 0x18: field = .discNumber
        case 0x19: field = .rating
        case 0x1F: field = .isCompilation
        case 0x23: field = .bpm
        case 0x27: field = .grouping
        case 0x44: field = .skipCount
        case 0x47: field = .albumArtist
        case 0x9A: field = .isLoved
        default: return nil
        }

        if isString {
            let text = String(data: payload, encoding: .utf16BigEndian)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0")) ?? ""
            let op: SmartRuleOperator
            switch logicCode {
            case 0x000001: op = isNegated ? .notEquals : .equals
            case 0x000002: op = isNegated ? .notContains : .contains
            case 0x000004: op = .startsWith
            case 0x000008: op = .endsWith
            default: op = isNegated ? .notContains : .contains
            }
            return SmartRulePredicate(field: field, op: op, value: text)
        } else {
            // Numeric / boolean / date rule (typically 68-byte payload)
            let fromVal: UInt64 = payload.count >= 8 ? readUInt64BE(payload, at: 0) : 0
            let fromDate: Int64 = payload.count >= 16 ? Int64(bitPattern: readUInt64BE(payload, at: 8)) : 0
            let fromUnits: UInt64 = payload.count >= 24 ? readUInt64BE(payload, at: 16) : 1
            let toVal: UInt64 = payload.count >= 32 ? readUInt64BE(payload, at: 24) : 0

            if field == .isCompilation || field == .isLoved {
                let isTrue = (fromVal != 0) != isNegated
                return SmartRulePredicate(field: field, op: isTrue ? .isTrue : .isFalse, value: "")
            }

            // "In the last N days/weeks/months"
            if logicCode == 0x000200 {
                let rawCount = abs(fromDate)
                let secondsTotal = rawCount * Int64(max(1, fromUnits))
                let days = max(1, Int((Double(secondsTotal) / 86400.0).rounded()))
                return SmartRulePredicate(
                    field: field,
                    op: isNegated ? .notInLastDays : .inLastDays,
                    value: "\(days)"
                )
            }

            let op: SmartRuleOperator
            var secondary: String? = nil
            switch logicCode {
            case 0x000001: op = isNegated ? .notEquals : .equals
            case 0x000010: op = isNegated ? .lessThanOrEqual : .greaterThan
            case 0x000040: op = isNegated ? .greaterThanOrEqual : .lessThan
            case 0x000100:
                op = .between
                secondary = "\(toVal)"
            default:
                op = isNegated ? .notEquals : .equals
            }

            let primaryVal: String
            let isDateField = (field == .dateAdded || field == .dateModified || field == .lastPlayed)
            if field == .duration {
                primaryVal = "\(fromVal / 1000)" // ms -> seconds
                if secondary != nil { secondary = "\(toVal / 1000)" }
            } else if isDateField {
                // Convert Mac HFS+ epoch (1904-01-01) timestamps to Unix epoch (1970-01-01)
                let hfsToUnixOffset: Int64 = 2_082_844_800
                let fromUnix = Int64(bitPattern: fromVal) - hfsToUnixOffset
                primaryVal = "\(fromUnix)"
                if secondary != nil {
                    let toUnix = Int64(bitPattern: toVal) - hfsToUnixOffset
                    secondary = "\(toUnix)"
                }
            } else {
                primaryVal = "\(fromVal)"
            }
            return SmartRulePredicate(field: field, op: op, value: primaryVal, secondaryValue: secondary)
        }
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return (UInt32(data[i]) << 24)
            | (UInt32(data[i + 1]) << 16)
            | (UInt32(data[i + 2]) << 8)
            | UInt32(data[i + 3])
    }

    private static func readUInt64BE(_ data: Data, at offset: Int) -> UInt64 {
        let hi = UInt64(readUInt32BE(data, at: offset))
        let lo = UInt64(readUInt32BE(data, at: offset + 4))
        return (hi << 32) | lo
    }
}
