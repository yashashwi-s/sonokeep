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
    ///
    /// `onProgress` hears after every hundredth song, and at the end, how many entries are read and how many there are. The
    /// import ends when it throws; nothing has been changed by then.
    public static func importLibrary(
        from xmlURL: URL,
        sourceID: UUID? = nil,
        pathRemappings: [(from: String, to: String)] = [],
        onProgress: ((_ done: Int, _ total: Int) throws -> Void)? = nil
    ) throws -> ITunesImportResult {
        guard FileManager.default.fileExists(atPath: xmlURL.path) else {
            throw SonoKeepError.fileNotFound(xmlURL.path)
        }
        let data = try Data(contentsOf: xmlURL)
        return try importLibrary(data: data, sourceID: sourceID, pathRemappings: pathRemappings, onProgress: onProgress)
    }

    public static func importLibrary(
        data: Data,
        sourceID: UUID? = nil,
        pathRemappings: [(from: String, to: String)] = [],
        onProgress: ((_ done: Int, _ total: Int) throws -> Void)? = nil
    ) throws -> ITunesImportResult {
        let plistObj: Any
        do {
            plistObj = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw PlaylistFileError(String(localized: "Could not read Library.xml."))
        }
        // Many other files are property lists too.
        guard let root = plistObj as? [String: Any], root["Tracks"] != nil || root["Playlists"] != nil else {
            throw PlaylistFileError(String(localized: "Could not read Library.xml."))
        }

        var result = ITunesImportResult()
        var trackIDMap: [Int: UUID] = [:] // iTunes integer Track ID -> MusicBee Track UUID

        // 1. Parse Tracks
        if let tracksDict = root["Tracks"] as? [String: [String: Any]] {
            // Sort by integer Track ID for deterministic output
            let sortedEntries = tracksDict.sorted { (Int($0.key) ?? 0) < (Int($1.key) ?? 0) }
            var protectedCount = 0, elsewhereCount = 0
            for (index, (keyStr, dict)) in sortedEntries.enumerated() {
                if index > 0, index % 100 == 0 { try onProgress?(index, sortedEntries.count) }
                // Skip pure video/podcast non-music items if marked as Movie/TV Show
                if (dict["Has Video"] as? Bool) == true || (dict["Movie"] as? Bool) == true || (dict["TV Show"] as? Bool) == true {
                    continue
                }
                // The digital booklet of a purchased album stands among its songs.
                if (dict["Location"] as? String)?.lowercased().hasSuffix(".pdf") == true { continue }
                guard let track = parseTrackDict(dict, sourceID: sourceID, pathRemappings: pathRemappings) else {
                    if isCopyProtected(dict, filePath: "") { protectedCount += 1 } else { elsewhereCount += 1 }
                    continue
                }
                if isCopyProtected(dict, filePath: track.filePath) {
                    protectedCount += 1
                    continue
                }
                let itunesID = (dict["Track ID"] as? Int) ?? Int(keyStr) ?? 0
                trackIDMap[itunesID] = track.id
                result.tracks.append(track)
            }
            if !sortedEntries.isEmpty { try onProgress?(sortedEntries.count, sortedEntries.count) }
            if protectedCount > 0 {
                result.warnings.append(String(localized: "Copy-protected songs that only play in Apple Music were left out (\(protectedCount))."))
            }
            if elsewhereCount > 0 {
                result.warnings.append(String(localized: "Songs that are not stored on this Mac were left out (\(elsewhereCount))."))
            }
        }

        // 2. Parse Playlists (Folders, Manual Playlists, Smart Playlists)
        if let playlistsArr = root["Playlists"] as? [[String: Any]] {
            // Pre-pass: assign UUIDs to all playlist folders by their Persistent ID
            var persistentIDToFolderUUID: [String: UUID] = [:]
            // Smart playlists can refer to another playlist by this number.
            var playlistNames: [UInt64: String] = [:]
            var streamingOnlyCount = 0
            for pl in playlistsArr {
                if let pid = (pl["Playlist Persistent ID"] as? String).flatMap({ UInt64($0, radix: 16) }), let name = pl["Name"] as? String {
                    let isWholeLibrary = (pl["Master"] as? Bool) == true || (pl["Distinguished Kind"] as? Int) == 4
                    playlistNames[pid] = isWholeLibrary ? "" : name
                }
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
                        infoData: infoData,
                        playlistNames: playlistNames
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
                    if memberIDs.isEmpty && !items.isEmpty {
                        streamingOnlyCount += 1
                        continue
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
            if streamingOnlyCount > 0 {
                result.warnings.append(String(localized: "Playlists without any songs stored on this Mac were left out (\(streamingOnlyCount))."))
            }
        }

        return result
    }

    /// Songs from the Apple Music subscription and old iTunes Store purchases (.m4p) can't be played by any other app.
    private static func isCopyProtected(_ dict: [String: Any], filePath: String) -> Bool {
        if (dict["Protected"] as? Bool) == true || (dict["Apple Music"] as? Bool) == true { return true }
        let kind = (dict["Kind"] as? String ?? "").lowercased()
        return kind.contains("protected") || kind.contains("apple music")
            || ["m4p", "movpkg"].contains(URL(fileURLWithPath: filePath).pathExtension.lowercased())
    }

    // MARK: - Track Dictionary Mapping

    private static func parseTrackDict(
        _ d: [String: Any],
        sourceID: UUID?,
        pathRemappings: [(from: String, to: String)] = []
    ) -> Track? {
        let rawLocation = d["Location"] as? String ?? ""
        let filePath = ImporterPathRemapper.remap(rawLocation, pathRemappings: pathRemappings).path
        guard !filePath.isEmpty else { return nil }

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
            playCount: TagParseHelpers.believableCount(d["Play Count"] as? Int) ?? 0,
            skipCount: TagParseHelpers.believableCount(d["Skip Count"] as? Int) ?? 0,
            lastPlayed: d["Play Date UTC"] as? Date,
            isLoved: (d["Loved"] as? Bool) == true || (d["Favorited"] as? Bool) == true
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
            let estimated = (Double(bitrateKbps) * 1000.0) / (Double(sampleRate) * 2)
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
        infoData: Data?,
        playlistNames: [UInt64: String] = [:]
    ) -> (playlist: SmartPlaylist, warnings: [String]) {
        var warnings: [String] = []
        var rootGroup: SmartRuleGroup

        // Decode Smart Criteria (`SLst` big-endian binary format, supporting recursive nested sub-groups)
        if let decoded = decodeSLstGroup(
            from: criteriaData,
            startOffset: 0,
            playlistName: name,
            playlistNames: playlistNames,
            warnings: &warnings,
            depth: 0
        ) {
            rootGroup = decoded.group
        } else {
            rootGroup = SmartRuleGroup(matchMode: .all, children: [])
            warnings.append(String(localized: "The rules of the smart playlist “\(name)” couldn’t be read."))
        }

        // Smart Info: byte 2 says whether there is a limit, 3 its unit, 4...7 how songs are picked, 8...11 the amount and
        // 13 the direction. The amount is 25 even when the limit is off, so byte 2 has to be checked first.
        var limit: SmartPlaylistLimit? = nil
        var sortBy: SmartSortField = .dateAdded
        var sortAsc = false

        if let info = infoData, info.count >= 14 {
            let byte = { (offset: Int) in info[info.startIndex + offset] }
            let amount = Int(readUInt32BE(info, at: 8))
            if byte(2) != 0 && amount > 0 {
                switch byte(3) {
                case 0x01: limit = SmartPlaylistLimit(amount: amount, unit: .minutes)
                case 0x02: limit = SmartPlaylistLimit(amount: amount, unit: .megabytes)
                case 0x04: limit = SmartPlaylistLimit(amount: amount * 60, unit: .minutes)
                case 0x05: limit = SmartPlaylistLimit(amount: amount, unit: .gigabytes)
                default: limit = SmartPlaylistLimit(amount: amount, unit: .tracks)
                }
                let leastFirst = byte(13) == 0
                switch readUInt32BE(info, at: 4) {
                case 0x02: sortBy = .random
                case 0x05: (sortBy, sortAsc) = (.title, true)
                case 0x06: (sortBy, sortAsc) = (.album, true)
                case 0x07: (sortBy, sortAsc) = (.artist, true)
                case 0x1C: (sortBy, sortAsc) = (.rating, false)
                case 0x01: (sortBy, sortAsc) = (.rating, true)
                case 0x1A: (sortBy, sortAsc) = (.lastPlayed, leastFirst)
                case 0x19: (sortBy, sortAsc) = (.playCount, leastFirst)
                case 0x15: (sortBy, sortAsc) = (.dateAdded, leastFirst)
                default: break
                }
            }
        }

        // Byte 1 is the switch "Match the following rules". The rules stay in the file when it is off.
        if let info = infoData, info.count >= 14, info[info.startIndex + 1] == 0 {
            rootGroup = SmartRuleGroup(matchMode: .all, children: [])
            warnings = []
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
        playlistNames: [UInt64: String],
        warnings: inout [String],
        depth: Int
    ) -> (group: SmartRuleGroup, bytesConsumed: Int)? {
        guard depth <= 16 else {
            warnings.append(String(localized: "Some rules of the smart playlist “\(playlistName)” don’t exist in SonoKeep and were left out."))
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
                        playlistNames: playlistNames,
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
                              playlistNames: playlistNames,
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

            if alwaysTrueForImportedSongs(fieldID: fieldID, isNegated: isNegated, payload: payload, playlistNames: playlistNames) {
                continue
            }
            if let pred = mapITunesRule(
                fieldID: fieldID,
                isString: isString,
                isNegated: isNegated,
                logicCode: logicCode,
                payload: payload,
                playlistNames: playlistNames
            ) {
                if isNegated && pred.op == .between {
                    group.children.append(.group(SmartRuleGroup(matchMode: .none, children: [.predicate(pred)])))
                } else {
                    group.children.append(.predicate(pred))
                }
            } else {
                let warning = String(localized: "Some rules of the smart playlist “\(playlistName)” don’t exist in SonoKeep and were left out.")
                if !warnings.contains(warning) { warnings.append(warning) }
            }
        }

        return (group, offset - startOffset)
    }

    /// "Media kind is music", "location is this computer" and "playlist is Music" hold for every song that is imported,
    /// so leaving them out changes nothing and needs no warning.
    private static func alwaysTrueForImportedSongs(
        fieldID: UInt32,
        isNegated: Bool,
        payload: Data,
        playlistNames: [UInt64: String]
    ) -> Bool {
        guard payload.count >= 8 else { return false }
        let value = readUInt64BE(payload, at: 0)
        switch fieldID {
        case 0x3C: return (value & 0x01 != 0) != isNegated
        case 0x85: return (value == 0x01) != isNegated
        case 0x28: return playlistNames[value] == "" && !isNegated
        default: return false
        }
    }

    private static func mapITunesRule(
        fieldID: UInt32,
        isString: Bool,
        isNegated: Bool,
        logicCode: UInt32,
        payload: Data,
        playlistNames: [UInt64: String]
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
        case 0x25: field = .hasArtwork
        case 0x27: field = .grouping
        case 0x28: field = .playlist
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

            if field == .playlist {
                guard let name = playlistNames[fromVal], !name.isEmpty else { return nil }
                return SmartRulePredicate(field: .playlist, op: isNegated ? .notEquals : .equals, value: name)
            }
            if field == .isLoved {
                // 2 is loved and 3 is disliked, which SonoKeep doesn't have.
                guard fromVal != 3 else { return nil }
                return SmartRulePredicate(field: field, op: (fromVal == 2) != isNegated ? .isTrue : .isFalse, value: "")
            }
            if field == .isCompilation || field == .hasArtwork {
                let isTrue = (fromVal != 0) != isNegated
                return SmartRulePredicate(field: field, op: isTrue ? .isTrue : .isFalse, value: "")
            }

            // "In the last N days/weeks/months"
            if logicCode == 0x000200 {
                let secondsTotal = Double(fromDate.magnitude) * Double(max(1, fromUnits))
                let days = min(100_000, max(1, Int(clamped: (secondsTotal / 86400.0).rounded())))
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
                guard let from = dayText(fromVal) else { return nil }
                primaryVal = from
                if secondary != nil {
                    guard let to = dayText(toVal) else { return nil }
                    secondary = to
                }
            } else {
                primaryVal = "\(fromVal)"
            }
            return SmartRulePredicate(field: field, op: op, value: primaryVal, secondaryValue: secondary)
        }
    }

    /// iTunes counts seconds from 1904 and lets people pick whole days, so the rule is written as a day that can be read
    /// and changed in the playlist editor.
    private static func dayText(_ macSeconds: UInt64) -> String? {
        guard let seconds = Int64(exactly: macSeconds), seconds > 0, seconds < 10_000_000_000 else { return nil }
        let unix = seconds - 2_082_844_800
        var calendar = Calendar(identifier: .gregorian)
        // Midnight in universal time is a day that was stored without a time zone.
        if [0, 86_399].contains(((unix % 86_400) + 86_400) % 86_400) { calendar.timeZone = TimeZone(identifier: "GMT") ?? .current }
        let day = calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(unix)))
        guard let year = day.year, let month = day.month, let date = day.day else { return nil }
        return String(format: "%04d-%02d-%02d", year, month, date)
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
