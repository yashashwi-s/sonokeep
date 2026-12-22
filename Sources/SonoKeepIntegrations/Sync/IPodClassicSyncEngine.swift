#if os(macOS)
import AppKit
import CryptoKit
import Foundation
import SonoKeepCore
import SonoKeepMetadata

// MARK: - iPod Volume Detection & Eject Abstraction

/// Abstraction over macOS volume ejection so unit tests can verify unmount/eject cleanly without touching mounted disks.
public protocol IPodVolumeEjecting: Sendable {
    func unmountAndEject(volumeURL: URL) throws
}

/// Production `NSWorkspace` volume ejector (100% App Store sandbox compatible).
public struct SystemIPodVolumeEjector: IPodVolumeEjecting {
    public init() {}

    public func unmountAndEject(volumeURL: URL) throws {
        try NSWorkspace.shared.unmountAndEjectDevice(at: volumeURL)
    }
}

/// Metadata describing a mounted iPod Classic volume detected via `iPod_Control/iTunes/iTunesDB`.
public struct IPodVolumeInfo: Codable, Sendable, Hashable, Identifiable {
    public var id: String { volumeURL.standardizedFileURL.path }
    public let volumeURL: URL
    public let name: String
    public let iTunesDBURL: URL
    public let musicDirectoryURL: URL
    public let totalCapacityBytes: Int64
    public let availableCapacityBytes: Int64
    public let existingTrackCount: Int
    public let existingPlaylistCount: Int
    public let isWritable: Bool
    public let securityScopedBookmarkData: Data?

    public init(
        volumeURL: URL,
        name: String,
        iTunesDBURL: URL,
        musicDirectoryURL: URL,
        totalCapacityBytes: Int64,
        availableCapacityBytes: Int64,
        existingTrackCount: Int,
        existingPlaylistCount: Int,
        isWritable: Bool,
        securityScopedBookmarkData: Data? = nil
    ) {
        self.volumeURL = volumeURL.standardizedFileURL
        self.name = name
        self.iTunesDBURL = iTunesDBURL.standardizedFileURL
        self.musicDirectoryURL = musicDirectoryURL.standardizedFileURL
        self.totalCapacityBytes = totalCapacityBytes
        self.availableCapacityBytes = availableCapacityBytes
        self.existingTrackCount = existingTrackCount
        self.existingPlaylistCount = existingPlaylistCount
        self.isWritable = isWritable
        self.securityScopedBookmarkData = securityScopedBookmarkData
    }
}

// MARK: - Binary iTunesDB Models (`mhbd`, `mhsd`, `mhlt`, `mhit`, `mhod`, `mhlp`, `mhyp`, `mhip`)

/// Supported `mhod` string & metadata object types in Apple's `iTunesDB` binary format.
public enum ITunesDBMHODType: UInt32, Codable, CaseIterable, Sendable, Hashable {
    case title = 1
    case location = 2
    case album = 3
    case artist = 4
    case genre = 5
    case fileTypeDescription = 6
    case comment = 8
    case composer = 12
    case grouping = 13
    case albumArtist = 22
    case sortTitle = 27
    case sortAlbum = 28
    case sortArtist = 29
    case sortAlbumArtist = 30
    case sortComposer = 31
    case playlistPosition = 100
}

/// Binary `mhit` track record stored inside an iPod Classic `iTunesDB`.
public struct ITunesDBTrack: Codable, Sendable, Hashable, Identifiable {
    public var id: UInt32 { uniqueID }
    public var uniqueID: UInt32
    public var dbID: UInt64
    public var visible: Bool
    public var fileTypeFourCC: String
    public var isVBR: Bool
    public var isMP3: Bool
    public var isCompilation: Bool
    public var rating: UInt8 // 0...100 (20 per star)
    public var lastModifiedTime: Date
    public var fileSize: UInt32
    public var durationMs: UInt32
    public var trackNumber: UInt32
    public var totalTracks: UInt32
    public var year: UInt32
    public var bitrateKbps: UInt32
    public var sampleRate: UInt32
    public var volumeAdjustment: Int32
    public var startTimeMs: UInt32
    public var stopTimeMs: UInt32
    public var soundCheck: UInt32
    public var playCount: UInt32
    public var lastPlayedTime: Date?
    public var discNumber: UInt32
    public var totalDiscs: UInt32
    public var dateAdded: Date
    public var bpm: UInt16
    public var artworkCount: UInt16
    public var artworkSize: UInt32
    public var hasArtwork: Bool
    public var skipCount: UInt32
    public var isGapless: Bool

    // String MHODs
    public var title: String
    public var ipodLocation: String // e.g. `:iPod_Control:Music:F00:ABCD.m4a`
    public var album: String
    public var artist: String
    public var albumArtist: String?
    public var genre: String?
    public var fileTypeDescription: String?
    public var comment: String?
    public var composer: String?
    public var grouping: String?
    public var sortTitle: String?
    public var sortAlbum: String?
    public var sortArtist: String?
    public var sortAlbumArtist: String?
    public var sortComposer: String?

    public init(
        uniqueID: UInt32,
        dbID: UInt64,
        visible: Bool = true,
        fileTypeFourCC: String = "M4A ",
        isVBR: Bool = false,
        isMP3: Bool = false,
        isCompilation: Bool = false,
        rating: UInt8 = 0,
        lastModifiedTime: Date = Date(),
        fileSize: UInt32 = 0,
        durationMs: UInt32 = 0,
        trackNumber: UInt32 = 0,
        totalTracks: UInt32 = 0,
        year: UInt32 = 0,
        bitrateKbps: UInt32 = 0,
        sampleRate: UInt32 = 44_100,
        volumeAdjustment: Int32 = 0,
        startTimeMs: UInt32 = 0,
        stopTimeMs: UInt32 = 0,
        soundCheck: UInt32 = 0,
        playCount: UInt32 = 0,
        lastPlayedTime: Date? = nil,
        discNumber: UInt32 = 0,
        totalDiscs: UInt32 = 0,
        dateAdded: Date = Date(),
        bpm: UInt16 = 0,
        artworkCount: UInt16 = 0,
        artworkSize: UInt32 = 0,
        hasArtwork: Bool = false,
        skipCount: UInt32 = 0,
        isGapless: Bool = false,
        title: String,
        ipodLocation: String,
        album: String = "",
        artist: String = "",
        albumArtist: String? = nil,
        genre: String? = nil,
        fileTypeDescription: String? = nil,
        comment: String? = nil,
        composer: String? = nil,
        grouping: String? = nil,
        sortTitle: String? = nil,
        sortAlbum: String? = nil,
        sortArtist: String? = nil,
        sortAlbumArtist: String? = nil,
        sortComposer: String? = nil
    ) {
        self.uniqueID = uniqueID
        self.dbID = dbID
        self.visible = visible
        self.fileTypeFourCC = fileTypeFourCC
        self.isVBR = isVBR
        self.isMP3 = isMP3
        self.isCompilation = isCompilation
        self.rating = rating
        self.lastModifiedTime = lastModifiedTime
        self.fileSize = fileSize
        self.durationMs = durationMs
        self.trackNumber = trackNumber
        self.totalTracks = totalTracks
        self.year = year
        self.bitrateKbps = bitrateKbps
        self.sampleRate = sampleRate
        self.volumeAdjustment = volumeAdjustment
        self.startTimeMs = startTimeMs
        self.stopTimeMs = stopTimeMs
        self.soundCheck = soundCheck
        self.playCount = playCount
        self.lastPlayedTime = lastPlayedTime
        self.discNumber = discNumber
        self.totalDiscs = totalDiscs
        self.dateAdded = dateAdded
        self.bpm = bpm
        self.artworkCount = artworkCount
        self.artworkSize = artworkSize
        self.hasArtwork = hasArtwork
        self.skipCount = skipCount
        self.isGapless = isGapless
        self.title = title
        self.ipodLocation = ipodLocation
        self.album = album
        self.artist = artist
        self.albumArtist = albumArtist
        self.genre = genre
        self.fileTypeDescription = fileTypeDescription
        self.comment = comment
        self.composer = composer
        self.grouping = grouping
        self.sortTitle = sortTitle
        self.sortAlbum = sortAlbum
        self.sortArtist = sortArtist
        self.sortAlbumArtist = sortAlbumArtist
        self.sortComposer = sortComposer
    }
}

/// Binary `mhyp` playlist record (including Master Library playlist and user playlists).
public struct ITunesDBPlaylist: Codable, Sendable, Hashable, Identifiable {
    public var id: UInt64 { playlistID }
    public var playlistID: UInt64
    public var name: String
    public var isMaster: Bool
    public var timestamp: Date
    public var sortOrder: UInt32
    public var trackIDs: [UInt32]

    public init(
        playlistID: UInt64,
        name: String,
        isMaster: Bool = false,
        timestamp: Date = Date(),
        sortOrder: UInt32 = 1,
        trackIDs: [UInt32] = []
    ) {
        self.playlistID = playlistID
        self.name = name
        self.isMaster = isMaster
        self.timestamp = timestamp
        self.sortOrder = sortOrder
        self.trackIDs = trackIDs
    }
}

/// Parsed representation of an entire binary `iTunesDB` file.
public struct ITunesDatabase: Codable, Sendable, Hashable {
    public static let defaultVersionNumber: UInt32 = 0x19 // iPod Classic / iTunes 7.5+

    public var versionNumber: UInt32
    public var databaseID: UInt64
    public var libraryPersistentID: UInt64
    public var platform: UInt16 // 1 = Mac, 2 = Windows
    public var language: String
    public var tracks: [ITunesDBTrack]
    public var playlists: [ITunesDBPlaylist]
    public var storedHash58: Data
    public var isHash58Valid: Bool

    public init(
        versionNumber: UInt32 = defaultVersionNumber,
        databaseID: UInt64 = 0x534F_4E4F_4B45_4550,
        libraryPersistentID: UInt64 = 0x4B45_4550_534F_4E4F,
        platform: UInt16 = 1,
        language: String = "en",
        tracks: [ITunesDBTrack] = [],
        playlists: [ITunesDBPlaylist] = [],
        storedHash58: Data = Data(),
        isHash58Valid: Bool = true
    ) {
        self.versionNumber = versionNumber
        self.databaseID = databaseID
        self.libraryPersistentID = libraryPersistentID
        self.platform = platform
        self.language = language
        self.tracks = tracks
        self.playlists = playlists
        self.storedHash58 = storedHash58
        self.isHash58Valid = isHash58Valid
    }
}

/// Structural integrity summary produced by inspecting raw `iTunesDB` binary chunk headers and checksums.
public struct ITunesDBBinaryAudit: Sendable, Hashable {
    public let totalBytes: Int
    public let mhbdHeaderLength: UInt32
    public let mhbdTotalLength: UInt32
    public let mhsdCount: Int
    public let mhitCount: Int
    public let mhodCount: Int
    public let mhypCount: Int
    public let mhipCount: Int
    public let hash58Hex: String
    public let isHash58Valid: Bool
    public let allChunkLengthsValid: Bool
    public let issues: [String]

    public var isValid: Bool {
        allChunkLengthsValid && isHash58Valid && issues.isEmpty
    }
}

// MARK: - Binary iTunesDB Parser & Writer

/// Clean pure-Swift binary parser, serializer, and chunk integrity verifier for Apple's iPod Classic `iTunesDB`.
public enum ITunesDBCodec {
    public static let mhbdHeaderLength: UInt32 = 244 // 0xF4
    public static let mhsdHeaderLength: UInt32 = 96  // 0x60
    public static let mhltHeaderLength: UInt32 = 92  // 0x5C
    public static let mhitHeaderLength: UInt32 = 384 // 0x180
    public static let mhodHeaderLength: UInt32 = 24  // 0x18
    public static let mhlpHeaderLength: UInt32 = 92  // 0x5C
    public static let mhypHeaderLength: UInt32 = 108 // 0x6C
    public static let mhipHeaderLength: UInt32 = 76  // 0x4C

    /// Offset in `mhbd` where the 20-byte SHA-1 integrity checksum (`hash58`) resides.
    public static let hash58Offset: Int = 0x58
    public static let hash58Length: Int = 20

    /// Seconds between Mac HFS+ epoch (1904-01-01 00:00:00 UTC) and Unix epoch (1970-01-01 00:00:00 UTC).
    private static let macHFSPlusEpochDelta: TimeInterval = 2_082_844_800.0

    // MARK: - Serialize

    /// Serializes an `ITunesDatabase` into a spec-compliant binary `iTunesDB` payload with verified `hash58` SHA-1 checksum.
    public static func serialize(_ db: ITunesDatabase) -> Data {
        // Ensure a Master Playlist exists as the first mhyp in mhlp
        var playlistsToWrite = db.playlists
        let allTrackIDs = db.tracks.map(\.uniqueID)
        if let masterIdx = playlistsToWrite.firstIndex(where: \.isMaster) {
            var master = playlistsToWrite.remove(at: masterIdx)
            master.trackIDs = allTrackIDs
            playlistsToWrite.insert(master, at: 0)
        } else {
            let master = ITunesDBPlaylist(
                playlistID: db.libraryPersistentID ^ 0x0000_0000_0000_0001,
                name: "SonoKeep iPod",
                isMaster: true,
                timestamp: Date(),
                sortOrder: 1,
                trackIDs: allTrackIDs
            )
            playlistsToWrite.insert(master, at: 0)
        }

        // Build mhsd(type 1) -> mhlt -> [mhit -> [mhod]]
        let mhltData = serializeMHLT(tracks: db.tracks)
        let mhsdTracks = serializeMHSD(sectionType: 1, childData: mhltData)

        // Build mhsd(type 2) -> mhlp -> [mhyp -> [mhod, mhip -> [mhod(100)]]]
        let mhlpData = serializeMHLP(playlists: playlistsToWrite)
        let mhsdPlaylists = serializeMHSD(sectionType: 2, childData: mhlpData)

        let bodyData = mhsdTracks + mhsdPlaylists
        let totalLength = UInt32(Int(mhbdHeaderLength) + bodyData.count)

        var header = Data(repeating: 0, count: Int(mhbdHeaderLength))
        writeASCII("mhbd", into: &header, at: 0x00)
        writeUInt32LE(mhbdHeaderLength, into: &header, at: 0x04)
        writeUInt32LE(totalLength, into: &header, at: 0x08)
        writeUInt32LE(1, into: &header, at: 0x0C) // unknown1 = 1
        writeUInt32LE(db.versionNumber, into: &header, at: 0x10)
        writeUInt32LE(2, into: &header, at: 0x14) // 2 mhsd children (tracks + playlists)
        writeUInt64LE(db.databaseID, into: &header, at: 0x18)
        writeUInt16LE(db.platform, into: &header, at: 0x20)

        let langBytes = Array(db.language.utf8.prefix(2))
        if langBytes.count >= 2 {
            header[0x46] = langBytes[0]
            header[0x47] = langBytes[1]
        } else {
            header[0x46] = UInt8(ascii: "e")
            header[0x47] = UInt8(ascii: "n")
        }
        writeUInt64LE(db.libraryPersistentID, into: &header, at: 0x48)

        var fullData = Data(capacity: Int(totalLength))
        fullData.append(header)
        fullData.append(bodyData)

        // Compute SHA-1 over full binary with hash58 slot zeroed, then embed at offset 0x58
        let digest = computeHash58(for: fullData)
        fullData.replaceSubrange(hash58Offset ..< (hash58Offset + hash58Length), with: digest)

        return fullData
    }

    /// Parses a binary `iTunesDB` payload into an `ITunesDatabase` and validates chunk framing & `hash58`.
    public static func parse(_ data: Data) throws -> ITunesDatabase {
        guard data.count >= 104 else {
            throw SonoKeepError.tagParseFailure("iTunesDB too small (\(data.count) bytes)")
        }
        let magic = readASCII(data, at: 0, count: 4)
        guard magic == "mhbd" else {
            throw SonoKeepError.tagParseFailure("Invalid iTunesDB magic '\(magic)' (expected 'mhbd')")
        }

        let headerLen = Int(readUInt32LE(data, at: 0x04))
        let totalLen = Int(readUInt32LE(data, at: 0x08))
        guard headerLen >= 104, headerLen <= data.count else {
            throw SonoKeepError.tagParseFailure("Invalid mhbd headerLength \(headerLen)")
        }
        guard totalLen == data.count else {
            throw SonoKeepError.tagParseFailure("mhbd totalLength \(totalLen) does not match file size \(data.count)")
        }

        let version = readUInt32LE(data, at: 0x10)
        let childCount = Int(readUInt32LE(data, at: 0x14))
        let databaseID = readUInt64LE(data, at: 0x18)
        let platform = readUInt16LE(data, at: 0x20)
        let language = headerLen >= 0x48 ? readASCII(data, at: 0x46, count: 2) : "en"
        let libraryPersistentID = headerLen >= 0x50 ? readUInt64LE(data, at: 0x48) : 0

        let storedHash58: Data
        let isHashValid: Bool
        if headerLen >= hash58Offset + hash58Length {
            storedHash58 = Data(data[data.startIndex + hash58Offset ..< data.startIndex + hash58Offset + hash58Length])
            let expected = computeHash58(for: data)
            let isAllZero = storedHash58.allSatisfy { $0 == 0 }
            isHashValid = !isAllZero && (storedHash58 == expected)
        } else {
            storedHash58 = Data()
            isHashValid = false
        }

        var tracks: [ITunesDBTrack] = []
        var playlists: [ITunesDBPlaylist] = []

        var cursor = headerLen
        for _ in 0..<childCount {
            guard cursor + 16 <= data.count else {
                throw SonoKeepError.tagParseFailure("Truncated mhsd header at offset \(cursor)")
            }
            let mhsdMagic = readASCII(data, at: cursor, count: 4)
            guard mhsdMagic == "mhsd" else {
                throw SonoKeepError.tagParseFailure("Expected 'mhsd' at offset \(cursor), got '\(mhsdMagic)'")
            }
            let mhsdHeaderLen = Int(readUInt32LE(data, at: cursor + 4))
            let mhsdTotalLen = Int(readUInt32LE(data, at: cursor + 8))
            let sectionType = readUInt32LE(data, at: cursor + 12)
            let mhsdEnd = cursor + mhsdTotalLen
            guard mhsdHeaderLen >= 16, mhsdTotalLen >= mhsdHeaderLen, mhsdEnd <= data.count else {
                throw SonoKeepError.tagParseFailure("Invalid mhsd bounds at offset \(cursor)")
            }

            let childStart = cursor + mhsdHeaderLen
            if sectionType == 1 {
                tracks = try parseMHLT(data, at: childStart, limit: mhsdEnd)
            } else if sectionType == 2 {
                playlists = try parseMHLP(data, at: childStart, limit: mhsdEnd)
            }

            cursor = mhsdEnd
        }

        return ITunesDatabase(
            versionNumber: version,
            databaseID: databaseID,
            libraryPersistentID: libraryPersistentID,
            platform: platform,
            language: language,
            tracks: tracks,
            playlists: playlists,
            storedHash58: storedHash58,
            isHash58Valid: isHashValid
        )
    }

    /// Walks every binary chunk (`mhbd`/`mhsd`/`mhlt`/`mhit`/`mhod`/`mhlp`/`mhyp`/`mhip`) and verifies all lengths,
    /// child counts, and the `mhbd` SHA-1 checksum (`hash58`).
    public static func auditBinaryIntegrity(_ data: Data) -> ITunesDBBinaryAudit {
        var issues: [String] = []
        guard data.count >= Int(mhbdHeaderLength) else {
            return ITunesDBBinaryAudit(
                totalBytes: data.count,
                mhbdHeaderLength: 0,
                mhbdTotalLength: 0,
                mhsdCount: 0,
                mhitCount: 0,
                mhodCount: 0,
                mhypCount: 0,
                mhipCount: 0,
                hash58Hex: "",
                isHash58Valid: false,
                allChunkLengthsValid: false,
                issues: ["Data shorter than mhbd header"]
            )
        }

        let magic = readASCII(data, at: 0, count: 4)
        let mhbdHead = readUInt32LE(data, at: 4)
        let mhbdTot = readUInt32LE(data, at: 8)
        let declaredMHSDCount = Int(readUInt32LE(data, at: 20))
        if magic != "mhbd" { issues.append("Invalid mhbd magic: \(magic)") }
        if Int(mhbdTot) != data.count { issues.append("mhbd totalLength \(mhbdTot) != data.count \(data.count)") }

        let storedHash = Data(data[data.startIndex + hash58Offset ..< data.startIndex + hash58Offset + hash58Length])
        let expectedHash = computeHash58(for: data)
        let hashValid = !storedHash.allSatisfy({ $0 == 0 }) && storedHash == expectedHash
        if !hashValid { issues.append("mhbd hash58 checksum mismatch") }

        var mhsdCount = 0
        var mhitCount = 0
        var mhodCount = 0
        var mhypCount = 0
        var mhipCount = 0

        var cursor = Int(mhbdHead)
        while cursor < data.count && mhsdCount < declaredMHSDCount {
            guard cursor + 16 <= data.count else {
                issues.append("Truncated mhsd at \(cursor)")
                break
            }
            let mMagic = readASCII(data, at: cursor, count: 4)
            let mHead = Int(readUInt32LE(data, at: cursor + 4))
            let mTot = Int(readUInt32LE(data, at: cursor + 8))
            let sType = readUInt32LE(data, at: cursor + 12)
            let mEnd = cursor + mTot
            if mMagic != "mhsd" || mHead < 16 || mTot < mHead || mEnd > data.count {
                issues.append("Invalid mhsd chunk at \(cursor)")
                break
            }
            mhsdCount += 1

            var sub = cursor + mHead
            if sType == 1 {
                guard sub + 12 <= mEnd, readASCII(data, at: sub, count: 4) == "mhlt" else {
                    issues.append("Missing mhlt inside mhsd(1)")
                    cursor = mEnd
                    continue
                }
                let mhltHead = Int(readUInt32LE(data, at: sub + 4))
                let declaredTracks = Int(readUInt32LE(data, at: sub + 8))
                sub += mhltHead
                for _ in 0..<declaredTracks {
                    guard sub + 16 <= mEnd, readASCII(data, at: sub, count: 4) == "mhit" else {
                        issues.append("Invalid mhit at \(sub)")
                        break
                    }
                    let tHead = Int(readUInt32LE(data, at: sub + 4))
                    let tTot = Int(readUInt32LE(data, at: sub + 8))
                    let tMhods = Int(readUInt32LE(data, at: sub + 12))
                    let tEnd = sub + tTot
                    if tHead < 16 || tTot < tHead || tEnd > mEnd {
                        issues.append("Invalid mhit length at \(sub)")
                        break
                    }
                    mhitCount += 1
                    var mhodPos = sub + tHead
                    for _ in 0..<tMhods {
                        guard mhodPos + 12 <= tEnd, readASCII(data, at: mhodPos, count: 4) == "mhod" else {
                            issues.append("Invalid track mhod at \(mhodPos)")
                            break
                        }
                        let oTot = Int(readUInt32LE(data, at: mhodPos + 8))
                        if oTot < 24 || mhodPos + oTot > tEnd {
                            issues.append("Invalid mhod totalLength at \(mhodPos)")
                            break
                        }
                        mhodCount += 1
                        mhodPos += oTot
                    }
                    if mhodPos != tEnd {
                        issues.append("mhit child mhod lengths (\(mhodPos - sub)) != mhit totalLength (\(tTot))")
                    }
                    sub = tEnd
                }
                if sub != mEnd {
                    issues.append("mhlt end \(sub) != mhsd(1) end \(mEnd)")
                }
            } else if sType == 2 {
                guard sub + 12 <= mEnd, readASCII(data, at: sub, count: 4) == "mhlp" else {
                    issues.append("Missing mhlp inside mhsd(2)")
                    cursor = mEnd
                    continue
                }
                let mhlpHead = Int(readUInt32LE(data, at: sub + 4))
                let declaredPlaylists = Int(readUInt32LE(data, at: sub + 8))
                sub += mhlpHead
                for _ in 0..<declaredPlaylists {
                    guard sub + 20 <= mEnd, readASCII(data, at: sub, count: 4) == "mhyp" else {
                        issues.append("Invalid mhyp at \(sub)")
                        break
                    }
                    let pHead = Int(readUInt32LE(data, at: sub + 4))
                    let pTot = Int(readUInt32LE(data, at: sub + 8))
                    let pMhods = Int(readUInt32LE(data, at: sub + 12))
                    let pMhips = Int(readUInt32LE(data, at: sub + 16))
                    let pEnd = sub + pTot
                    if pHead < 20 || pTot < pHead || pEnd > mEnd {
                        issues.append("Invalid mhyp length at \(sub)")
                        break
                    }
                    mhypCount += 1
                    var childPos = sub + pHead
                    for _ in 0..<pMhods {
                        guard childPos + 12 <= pEnd, readASCII(data, at: childPos, count: 4) == "mhod" else {
                            issues.append("Invalid playlist mhod at \(childPos)")
                            break
                        }
                        let oTot = Int(readUInt32LE(data, at: childPos + 8))
                        if oTot < 24 || childPos + oTot > pEnd {
                            issues.append("Invalid mhod totalLength at \(childPos)")
                            break
                        }
                        mhodCount += 1
                        childPos += oTot
                    }
                    for _ in 0..<pMhips {
                        guard childPos + 16 <= pEnd, readASCII(data, at: childPos, count: 4) == "mhip" else {
                            issues.append("Invalid mhip at \(childPos)")
                            break
                        }
                        let iHead = Int(readUInt32LE(data, at: childPos + 4))
                        let iTot = Int(readUInt32LE(data, at: childPos + 8))
                        let iMhods = Int(readUInt32LE(data, at: childPos + 12))
                        let iEnd = childPos + iTot
                        if iHead < 16 || iTot < iHead || iEnd > pEnd {
                            issues.append("Invalid mhip length at \(childPos)")
                            break
                        }
                        mhipCount += 1
                        var inner = childPos + iHead
                        for _ in 0..<iMhods {
                            guard inner + 12 <= iEnd, readASCII(data, at: inner, count: 4) == "mhod" else {
                                issues.append("Invalid mhip mhod at \(inner)")
                                break
                            }
                            let oTot = Int(readUInt32LE(data, at: inner + 8))
                            if oTot < 24 || inner + oTot > iEnd {
                                issues.append("Invalid mhod totalLength at \(inner)")
                                break
                            }
                            mhodCount += 1
                            inner += oTot
                        }
                        if inner != iEnd {
                            issues.append("mhip inner mhod mismatch at \(childPos)")
                        }
                        childPos = iEnd
                    }
                    if childPos != pEnd {
                        issues.append("mhyp end \(childPos) != declared \(pEnd)")
                    }
                    sub = pEnd
                }
                if sub != mEnd {
                    issues.append("mhlp end \(sub) != mhsd(2) end \(mEnd)")
                }
            }
            cursor = mEnd
        }

        if cursor != data.count {
            issues.append("Trailing unparsed bytes: cursor \(cursor) != total \(data.count)")
        }
        if mhsdCount != declaredMHSDCount {
            issues.append("Parsed mhsdCount \(mhsdCount) != declared \(declaredMHSDCount)")
        }

        let hex = storedHash.map { String(format: "%02x", $0) }.joined()
        return ITunesDBBinaryAudit(
            totalBytes: data.count,
            mhbdHeaderLength: mhbdHead,
            mhbdTotalLength: mhbdTot,
            mhsdCount: mhsdCount,
            mhitCount: mhitCount,
            mhodCount: mhodCount,
            mhypCount: mhypCount,
            mhipCount: mhipCount,
            hash58Hex: hex,
            isHash58Valid: hashValid,
            allChunkLengthsValid: issues.isEmpty,
            issues: issues
        )
    }

    // MARK: - Chunk Serializers

    private static func serializeMHSD(sectionType: UInt32, childData: Data) -> Data {
        var header = Data(repeating: 0, count: Int(mhsdHeaderLength))
        writeASCII("mhsd", into: &header, at: 0x00)
        writeUInt32LE(mhsdHeaderLength, into: &header, at: 0x04)
        writeUInt32LE(UInt32(Int(mhsdHeaderLength) + childData.count), into: &header, at: 0x08)
        writeUInt32LE(sectionType, into: &header, at: 0x0C)
        return header + childData
    }

    private static func serializeMHLT(tracks: [ITunesDBTrack]) -> Data {
        var out = Data(repeating: 0, count: Int(mhltHeaderLength))
        writeASCII("mhlt", into: &out, at: 0x00)
        writeUInt32LE(mhltHeaderLength, into: &out, at: 0x04)
        writeUInt32LE(UInt32(tracks.count), into: &out, at: 0x08)
        for track in tracks {
            out.append(serializeMHIT(track))
        }
        return out
    }

    private static func serializeMHIT(_ track: ITunesDBTrack) -> Data {
        var mhodPayloads: [Data] = []
        mhodPayloads.append(serializeStringMHOD(type: .title, string: track.title))
        mhodPayloads.append(serializeStringMHOD(type: .location, string: track.ipodLocation))
        if !track.album.isEmpty { mhodPayloads.append(serializeStringMHOD(type: .album, string: track.album)) }
        if !track.artist.isEmpty { mhodPayloads.append(serializeStringMHOD(type: .artist, string: track.artist)) }
        if let genre = track.genre, !genre.isEmpty { mhodPayloads.append(serializeStringMHOD(type: .genre, string: genre)) }
        if let ftd = track.fileTypeDescription, !ftd.isEmpty { mhodPayloads.append(serializeStringMHOD(type: .fileTypeDescription, string: ftd)) }
        if let comment = track.comment, !comment.isEmpty { mhodPayloads.append(serializeStringMHOD(type: .comment, string: comment)) }
        if let composer = track.composer, !composer.isEmpty { mhodPayloads.append(serializeStringMHOD(type: .composer, string: composer)) }
        if let grouping = track.grouping, !grouping.isEmpty { mhodPayloads.append(serializeStringMHOD(type: .grouping, string: grouping)) }
        if let albumArtist = track.albumArtist, !albumArtist.isEmpty { mhodPayloads.append(serializeStringMHOD(type: .albumArtist, string: albumArtist)) }
        if let sTitle = track.sortTitle, !sTitle.isEmpty { mhodPayloads.append(serializeStringMHOD(type: .sortTitle, string: sTitle)) }
        if let sAlbum = track.sortAlbum, !sAlbum.isEmpty { mhodPayloads.append(serializeStringMHOD(type: .sortAlbum, string: sAlbum)) }
        if let sArtist = track.sortArtist, !sArtist.isEmpty { mhodPayloads.append(serializeStringMHOD(type: .sortArtist, string: sArtist)) }
        if let sAA = track.sortAlbumArtist, !sAA.isEmpty { mhodPayloads.append(serializeStringMHOD(type: .sortAlbumArtist, string: sAA)) }
        if let sComp = track.sortComposer, !sComp.isEmpty { mhodPayloads.append(serializeStringMHOD(type: .sortComposer, string: sComp)) }

        let mhodTotalBytes = mhodPayloads.reduce(0) { $0 + $1.count }
        let totalLength = UInt32(Int(mhitHeaderLength) + mhodTotalBytes)

        var header = Data(repeating: 0, count: Int(mhitHeaderLength))
        writeASCII("mhit", into: &header, at: 0x00)
        writeUInt32LE(mhitHeaderLength, into: &header, at: 0x04)
        writeUInt32LE(totalLength, into: &header, at: 0x08)
        writeUInt32LE(UInt32(mhodPayloads.count), into: &header, at: 0x0C)
        writeUInt32LE(track.uniqueID, into: &header, at: 0x10)
        writeUInt32LE(track.visible ? 1 : 0, into: &header, at: 0x14)

        let fourCC = track.fileTypeFourCC.padding(toLength: 4, withPad: " ", startingAt: 0)
        writeASCII(String(fourCC.prefix(4)), into: &header, at: 0x18)

        header[0x1C] = track.isVBR ? 1 : 0
        header[0x1D] = track.isMP3 ? 1 : 0
        header[0x1E] = track.isCompilation ? 1 : 0
        header[0x1F] = min(100, track.rating)

        writeUInt32LE(toMacTimestamp(track.lastModifiedTime), into: &header, at: 0x20)
        writeUInt32LE(track.fileSize, into: &header, at: 0x24)
        writeUInt32LE(track.durationMs, into: &header, at: 0x28)
        writeUInt32LE(track.trackNumber, into: &header, at: 0x2C)
        writeUInt32LE(track.totalTracks, into: &header, at: 0x30)
        writeUInt32LE(track.year, into: &header, at: 0x34)
        writeUInt32LE(track.bitrateKbps, into: &header, at: 0x38)
        writeUInt32LE(track.sampleRate &* 0x10000, into: &header, at: 0x3C)
        writeUInt32LE(UInt32(bitPattern: track.volumeAdjustment), into: &header, at: 0x40)
        writeUInt32LE(track.startTimeMs, into: &header, at: 0x44)
        writeUInt32LE(track.stopTimeMs, into: &header, at: 0x48)
        writeUInt32LE(track.soundCheck, into: &header, at: 0x4C)
        writeUInt32LE(track.playCount, into: &header, at: 0x50)
        writeUInt32LE(track.playCount, into: &header, at: 0x54)
        writeUInt32LE(track.lastPlayedTime.map(toMacTimestamp) ?? 0, into: &header, at: 0x58)
        writeUInt32LE(track.discNumber, into: &header, at: 0x5C)
        writeUInt32LE(track.totalDiscs, into: &header, at: 0x60)
        writeUInt32LE(0, into: &header, at: 0x64)
        writeUInt32LE(toMacTimestamp(track.dateAdded), into: &header, at: 0x68)
        writeUInt32LE(0, into: &header, at: 0x6C)
        writeUInt64LE(track.dbID, into: &header, at: 0x70)
        header[0x78] = 0
        header[0x79] = min(100, track.rating)
        writeUInt16LE(track.bpm, into: &header, at: 0x7A)
        writeUInt16LE(track.artworkCount, into: &header, at: 0x7C)
        writeUInt16LE(0, into: &header, at: 0x7E)
        writeUInt32LE(track.artworkSize, into: &header, at: 0x80)
        writeUInt32LE(Float32(track.sampleRate).bitPattern, into: &header, at: 0x88)
        writeUInt32LE(track.skipCount, into: &header, at: 0x9C)
        header[0xA4] = track.hasArtwork ? 1 : 2
        writeUInt32LE(1, into: &header, at: 0xD0) // mediaType = 1 (Audio)
        writeUInt16LE(track.isGapless ? 1 : 0, into: &header, at: 0x100)

        var out = Data(capacity: Int(totalLength))
        out.append(header)
        for mhod in mhodPayloads {
            out.append(mhod)
        }
        return out
    }

    private static func serializeStringMHOD(type: ITunesDBMHODType, string: String) -> Data {
        let utf16Bytes = string.data(using: .utf16LittleEndian) ?? Data()
        let totalLength = UInt32(Int(mhodHeaderLength) + 16 + utf16Bytes.count)

        var out = Data(repeating: 0, count: Int(mhodHeaderLength) + 16)
        writeASCII("mhod", into: &out, at: 0x00)
        writeUInt32LE(mhodHeaderLength, into: &out, at: 0x04)
        writeUInt32LE(totalLength, into: &out, at: 0x08)
        writeUInt32LE(type.rawValue, into: &out, at: 0x0C)
        writeUInt32LE(0, into: &out, at: 0x10)
        writeUInt32LE(0, into: &out, at: 0x14)
        writeUInt32LE(1, into: &out, at: 0x18) // position / UTF-16LE encoding marker
        writeUInt32LE(UInt32(utf16Bytes.count), into: &out, at: 0x1C)
        writeUInt32LE(0, into: &out, at: 0x20)
        writeUInt32LE(0, into: &out, at: 0x24)
        out.append(utf16Bytes)
        return out
    }

    private static func serializePositionMHOD(position: UInt32) -> Data {
        let totalLength: UInt32 = mhodHeaderLength + 20 // 44 bytes
        var out = Data(repeating: 0, count: Int(totalLength))
        writeASCII("mhod", into: &out, at: 0x00)
        writeUInt32LE(mhodHeaderLength, into: &out, at: 0x04)
        writeUInt32LE(totalLength, into: &out, at: 0x08)
        writeUInt32LE(ITunesDBMHODType.playlistPosition.rawValue, into: &out, at: 0x0C)
        writeUInt32LE(position, into: &out, at: 0x18)
        return out
    }

    private static func serializeMHLP(playlists: [ITunesDBPlaylist]) -> Data {
        var out = Data(repeating: 0, count: Int(mhlpHeaderLength))
        writeASCII("mhlp", into: &out, at: 0x00)
        writeUInt32LE(mhlpHeaderLength, into: &out, at: 0x04)
        writeUInt32LE(UInt32(playlists.count), into: &out, at: 0x08)
        for playlist in playlists {
            out.append(serializeMHYP(playlist))
        }
        return out
    }

    private static func serializeMHYP(_ playlist: ITunesDBPlaylist) -> Data {
        let titleMHOD = serializeStringMHOD(type: .title, string: playlist.name)
        var mhipPayloads: [Data] = []
        mhipPayloads.reserveCapacity(playlist.trackIDs.count)

        for (idx, trackID) in playlist.trackIDs.enumerated() {
            mhipPayloads.append(serializeMHIP(
                trackID: trackID,
                groupID: UInt32(idx + 1),
                position: UInt32(idx),
                timestamp: playlist.timestamp
            ))
        }

        let mhipBytes = mhipPayloads.reduce(0) { $0 + $1.count }
        let totalLength = UInt32(Int(mhypHeaderLength) + titleMHOD.count + mhipBytes)

        var header = Data(repeating: 0, count: Int(mhypHeaderLength))
        writeASCII("mhyp", into: &header, at: 0x00)
        writeUInt32LE(mhypHeaderLength, into: &header, at: 0x04)
        writeUInt32LE(totalLength, into: &header, at: 0x08)
        writeUInt32LE(1, into: &header, at: 0x0C) // mhodCount (title)
        writeUInt32LE(UInt32(playlist.trackIDs.count), into: &header, at: 0x10)
        header[0x14] = playlist.isMaster ? 1 : 0
        writeUInt32LE(toMacTimestamp(playlist.timestamp), into: &header, at: 0x18)
        writeUInt64LE(playlist.playlistID, into: &header, at: 0x1C)
        writeUInt16LE(1, into: &header, at: 0x28) // stringMhodCount
        writeUInt16LE(0, into: &header, at: 0x2A) // podcastFlag
        writeUInt32LE(playlist.sortOrder, into: &header, at: 0x2C)

        var out = Data(capacity: Int(totalLength))
        out.append(header)
        out.append(titleMHOD)
        for mhip in mhipPayloads {
            out.append(mhip)
        }
        return out
    }

    private static func serializeMHIP(trackID: UInt32, groupID: UInt32, position: UInt32, timestamp: Date) -> Data {
        let posMHOD = serializePositionMHOD(position: position)
        let totalLength = UInt32(Int(mhipHeaderLength) + posMHOD.count)

        var header = Data(repeating: 0, count: Int(mhipHeaderLength))
        writeASCII("mhip", into: &header, at: 0x00)
        writeUInt32LE(mhipHeaderLength, into: &header, at: 0x04)
        writeUInt32LE(totalLength, into: &header, at: 0x08)
        writeUInt32LE(1, into: &header, at: 0x0C) // mhodCount
        writeUInt32LE(0, into: &header, at: 0x10) // podcastGroupingFlag
        writeUInt32LE(groupID, into: &header, at: 0x14)
        writeUInt32LE(trackID, into: &header, at: 0x18)
        writeUInt32LE(toMacTimestamp(timestamp), into: &header, at: 0x1C)

        return header + posMHOD
    }

    // MARK: - Chunk Parsers

    private static func parseMHLT(_ data: Data, at start: Int, limit: Int) throws -> [ITunesDBTrack] {
        guard start + 12 <= limit else {
            throw SonoKeepError.tagParseFailure("Truncated mhlt at \(start)")
        }
        let magic = readASCII(data, at: start, count: 4)
        guard magic == "mhlt" else {
            throw SonoKeepError.tagParseFailure("Expected 'mhlt' at \(start), got '\(magic)'")
        }
        let headerLen = Int(readUInt32LE(data, at: start + 4))
        let trackCount = Int(readUInt32LE(data, at: start + 8))

        var cursor = start + headerLen
        var tracks: [ITunesDBTrack] = []
        tracks.reserveCapacity(min(trackCount, (limit - start) / 0xA8))

        for _ in 0..<trackCount {
            let (track, nextCursor) = try parseMHIT(data, at: cursor, limit: limit)
            tracks.append(track)
            cursor = nextCursor
        }
        return tracks
    }

    private static func parseMHIT(_ data: Data, at start: Int, limit: Int) throws -> (ITunesDBTrack, Int) {
        guard start + 0xA8 <= limit else {
            throw SonoKeepError.tagParseFailure("Truncated mhit at \(start)")
        }
        let magic = readASCII(data, at: start, count: 4)
        guard magic == "mhit" else {
            throw SonoKeepError.tagParseFailure("Expected 'mhit' at \(start), got '\(magic)'")
        }
        let headerLen = Int(readUInt32LE(data, at: start + 0x04))
        let totalLen = Int(readUInt32LE(data, at: start + 0x08))
        let mhodCount = Int(readUInt32LE(data, at: start + 0x0C))
        let end = start + totalLen
        guard headerLen >= 0xA8, totalLen >= headerLen, end <= limit else {
            throw SonoKeepError.tagParseFailure("Invalid mhit bounds at \(start)")
        }

        let uniqueID = readUInt32LE(data, at: start + 0x10)
        let visible = readUInt32LE(data, at: start + 0x14) != 0
        let fileTypeFourCC = readASCII(data, at: start + 0x18, count: 4)
        let isVBR = data[data.startIndex + start + 0x1C] != 0
        let isMP3 = data[data.startIndex + start + 0x1D] != 0
        let isCompilation = data[data.startIndex + start + 0x1E] != 0
        let rating = data[data.startIndex + start + 0x1F]
        let lastMod = fromMacTimestamp(readUInt32LE(data, at: start + 0x20))
        let fileSize = readUInt32LE(data, at: start + 0x24)
        let durationMs = readUInt32LE(data, at: start + 0x28)
        let trackNumber = readUInt32LE(data, at: start + 0x2C)
        let totalTracks = readUInt32LE(data, at: start + 0x30)
        let year = readUInt32LE(data, at: start + 0x34)
        let bitrateKbps = readUInt32LE(data, at: start + 0x38)
        let sampleRateFixed = readUInt32LE(data, at: start + 0x3C)
        let sampleRate = sampleRateFixed >> 16
        let volume = Int32(bitPattern: readUInt32LE(data, at: start + 0x40))
        let startTimeMs = readUInt32LE(data, at: start + 0x44)
        let stopTimeMs = readUInt32LE(data, at: start + 0x48)
        let soundCheck = readUInt32LE(data, at: start + 0x4C)
        let playCount = readUInt32LE(data, at: start + 0x50)
        let lastPlayedRaw = readUInt32LE(data, at: start + 0x58)
        let lastPlayed = lastPlayedRaw > 0 ? fromMacTimestamp(lastPlayedRaw) : nil
        let discNumber = readUInt32LE(data, at: start + 0x5C)
        let totalDiscs = readUInt32LE(data, at: start + 0x60)
        let dateAdded = fromMacTimestamp(readUInt32LE(data, at: start + 0x68))
        let dbID = readUInt64LE(data, at: start + 0x70)
        let bpm = readUInt16LE(data, at: start + 0x7A)
        let artworkCount = readUInt16LE(data, at: start + 0x7C)
        let artworkSize = readUInt32LE(data, at: start + 0x80)
        let skipCount = readUInt32LE(data, at: start + 0x9C)
        let hasArtworkFlag = data[data.startIndex + start + 0xA4]
        let isGapless = headerLen >= 0x102 ? (readUInt16LE(data, at: start + 0x100) != 0) : false

        var title = ""
        var location = ""
        var album = ""
        var artist = ""
        var albumArtist: String?
        var genre: String?
        var fileTypeDesc: String?
        var comment: String?
        var composer: String?
        var grouping: String?
        var sortTitle: String?
        var sortAlbum: String?
        var sortArtist: String?
        var sortAlbumArtist: String?
        var sortComposer: String?

        var mhodCursor = start + headerLen
        for _ in 0..<mhodCount {
            let (mhodType, stringValue, _, nextCursor) = try parseMHOD(data, at: mhodCursor, limit: end)
            mhodCursor = nextCursor
            guard let text = stringValue else { continue }
            switch mhodType {
            case ITunesDBMHODType.title.rawValue: title = text
            case ITunesDBMHODType.location.rawValue: location = text
            case ITunesDBMHODType.album.rawValue: album = text
            case ITunesDBMHODType.artist.rawValue: artist = text
            case ITunesDBMHODType.genre.rawValue: genre = text
            case ITunesDBMHODType.fileTypeDescription.rawValue: fileTypeDesc = text
            case ITunesDBMHODType.comment.rawValue: comment = text
            case ITunesDBMHODType.composer.rawValue: composer = text
            case ITunesDBMHODType.grouping.rawValue: grouping = text
            case ITunesDBMHODType.albumArtist.rawValue: albumArtist = text
            case ITunesDBMHODType.sortTitle.rawValue: sortTitle = text
            case ITunesDBMHODType.sortAlbum.rawValue: sortAlbum = text
            case ITunesDBMHODType.sortArtist.rawValue: sortArtist = text
            case ITunesDBMHODType.sortAlbumArtist.rawValue: sortAlbumArtist = text
            case ITunesDBMHODType.sortComposer.rawValue: sortComposer = text
            default: break
            }
        }

        let track = ITunesDBTrack(
            uniqueID: uniqueID,
            dbID: dbID,
            visible: visible,
            fileTypeFourCC: fileTypeFourCC,
            isVBR: isVBR,
            isMP3: isMP3,
            isCompilation: isCompilation,
            rating: rating,
            lastModifiedTime: lastMod,
            fileSize: fileSize,
            durationMs: durationMs,
            trackNumber: trackNumber,
            totalTracks: totalTracks,
            year: year,
            bitrateKbps: bitrateKbps,
            sampleRate: sampleRate,
            volumeAdjustment: volume,
            startTimeMs: startTimeMs,
            stopTimeMs: stopTimeMs,
            soundCheck: soundCheck,
            playCount: playCount,
            lastPlayedTime: lastPlayed,
            discNumber: discNumber,
            totalDiscs: totalDiscs,
            dateAdded: dateAdded,
            bpm: bpm,
            artworkCount: artworkCount,
            artworkSize: artworkSize,
            hasArtwork: hasArtworkFlag == 1 || artworkCount > 0,
            skipCount: skipCount,
            isGapless: isGapless,
            title: title,
            ipodLocation: location,
            album: album,
            artist: artist,
            albumArtist: albumArtist,
            genre: genre,
            fileTypeDescription: fileTypeDesc,
            comment: comment,
            composer: composer,
            grouping: grouping,
            sortTitle: sortTitle,
            sortAlbum: sortAlbum,
            sortArtist: sortArtist,
            sortAlbumArtist: sortAlbumArtist,
            sortComposer: sortComposer
        )
        return (track, end)
    }

    private static func parseMHLP(_ data: Data, at start: Int, limit: Int) throws -> [ITunesDBPlaylist] {
        guard start + 12 <= limit else {
            throw SonoKeepError.tagParseFailure("Truncated mhlp at \(start)")
        }
        let magic = readASCII(data, at: start, count: 4)
        guard magic == "mhlp" else {
            throw SonoKeepError.tagParseFailure("Expected 'mhlp' at \(start), got '\(magic)'")
        }
        let headerLen = Int(readUInt32LE(data, at: start + 4))
        let playlistCount = Int(readUInt32LE(data, at: start + 8))

        var cursor = start + headerLen
        var playlists: [ITunesDBPlaylist] = []
        playlists.reserveCapacity(min(playlistCount, (limit - start) / 0x30))

        for _ in 0..<playlistCount {
            let (pl, nextCursor) = try parseMHYP(data, at: cursor, limit: limit)
            playlists.append(pl)
            cursor = nextCursor
        }
        return playlists
    }

    private static func parseMHYP(_ data: Data, at start: Int, limit: Int) throws -> (ITunesDBPlaylist, Int) {
        guard start + 0x30 <= limit else {
            throw SonoKeepError.tagParseFailure("Truncated mhyp at \(start)")
        }
        let magic = readASCII(data, at: start, count: 4)
        guard magic == "mhyp" else {
            throw SonoKeepError.tagParseFailure("Expected 'mhyp' at \(start), got '\(magic)'")
        }
        let headerLen = Int(readUInt32LE(data, at: start + 0x04))
        let totalLen = Int(readUInt32LE(data, at: start + 0x08))
        let mhodCount = Int(readUInt32LE(data, at: start + 0x0C))
        let mhipCount = Int(readUInt32LE(data, at: start + 0x10))
        let end = start + totalLen
        guard headerLen >= 0x30, totalLen >= headerLen, end <= limit else {
            throw SonoKeepError.tagParseFailure("Invalid mhyp bounds at \(start)")
        }

        let isMaster = data[data.startIndex + start + 0x14] != 0
        let timestamp = fromMacTimestamp(readUInt32LE(data, at: start + 0x18))
        let playlistID = readUInt64LE(data, at: start + 0x1C)
        let sortOrder = readUInt32LE(data, at: start + 0x2C)

        var name = isMaster ? "iPod" : "Playlist"
        var cursor = start + headerLen

        for _ in 0..<mhodCount {
            let (mhodType, stringValue, _, nextCursor) = try parseMHOD(data, at: cursor, limit: end)
            cursor = nextCursor
            if mhodType == ITunesDBMHODType.title.rawValue, let text = stringValue {
                name = text
            }
        }

        var items: [(position: UInt32, trackID: UInt32)] = []
        items.reserveCapacity(min(mhipCount, totalLen / 0x20))
        for idx in 0..<mhipCount {
            let (trackID, pos, nextCursor) = try parseMHIP(data, at: cursor, limit: end, defaultPos: UInt32(idx))
            items.append((pos, trackID))
            cursor = nextCursor
        }
        items.sort { $0.position < $1.position }

        let playlist = ITunesDBPlaylist(
            playlistID: playlistID,
            name: name,
            isMaster: isMaster,
            timestamp: timestamp,
            sortOrder: sortOrder,
            trackIDs: items.map(\.trackID)
        )
        return (playlist, end)
    }

    private static func parseMHIP(
        _ data: Data,
        at start: Int,
        limit: Int,
        defaultPos: UInt32
    ) throws -> (trackID: UInt32, position: UInt32, nextOffset: Int) {
        guard start + 0x20 <= limit else {
            throw SonoKeepError.tagParseFailure("Truncated mhip at \(start)")
        }
        let magic = readASCII(data, at: start, count: 4)
        guard magic == "mhip" else {
            throw SonoKeepError.tagParseFailure("Expected 'mhip' at \(start), got '\(magic)'")
        }
        let headerLen = Int(readUInt32LE(data, at: start + 0x04))
        let totalLen = Int(readUInt32LE(data, at: start + 0x08))
        let mhodCount = Int(readUInt32LE(data, at: start + 0x0C))
        let trackID = readUInt32LE(data, at: start + 0x18)
        let end = start + totalLen
        guard headerLen >= 0x20, totalLen >= headerLen, end <= limit else {
            throw SonoKeepError.tagParseFailure("Invalid mhip bounds at \(start)")
        }

        var position = defaultPos
        var cursor = start + headerLen
        for _ in 0..<mhodCount {
            let (mhodType, _, posVal, nextCursor) = try parseMHOD(data, at: cursor, limit: end)
            cursor = nextCursor
            if mhodType == ITunesDBMHODType.playlistPosition.rawValue, let posVal {
                position = posVal
            }
        }
        return (trackID, position, end)
    }

    private static func parseMHOD(
        _ data: Data,
        at start: Int,
        limit: Int
    ) throws -> (type: UInt32, string: String?, position: UInt32?, nextOffset: Int) {
        guard start + 24 <= limit else {
            throw SonoKeepError.tagParseFailure("Truncated mhod at \(start)")
        }
        let magic = readASCII(data, at: start, count: 4)
        guard magic == "mhod" else {
            throw SonoKeepError.tagParseFailure("Expected 'mhod' at \(start), got '\(magic)'")
        }
        let headerLen = Int(readUInt32LE(data, at: start + 0x04))
        let totalLen = Int(readUInt32LE(data, at: start + 0x08))
        let type = readUInt32LE(data, at: start + 0x0C)
        let end = start + totalLen
        guard headerLen >= 24, totalLen >= headerLen, end <= limit else {
            throw SonoKeepError.tagParseFailure("Invalid mhod bounds at \(start)")
        }

        if type == ITunesDBMHODType.playlistPosition.rawValue {
            let pos = (start + headerLen + 4 <= end) ? readUInt32LE(data, at: start + headerLen) : 0
            return (type, nil, pos, end)
        }

        if isStringMHOD(type: type), start + headerLen + 16 <= end {
            let encodingFlag = readUInt32LE(data, at: start + headerLen)
            let byteLen = Int(readUInt32LE(data, at: start + headerLen + 4))
            let strStart = start + headerLen + 16
            guard strStart + byteLen <= end else {
                throw SonoKeepError.tagParseFailure("Truncated mhod string payload at \(start)")
            }
            let slice = data[data.startIndex + strStart ..< data.startIndex + strStart + byteLen]
            let decoded: String?
            if encodingFlag == 2 {
                decoded = String(data: slice, encoding: .utf8)
            } else {
                decoded = String(data: slice, encoding: .utf16LittleEndian)
            }
            return (type, decoded, nil, end)
        }

        return (type, nil, nil, end)
    }

    private static func isStringMHOD(type: UInt32) -> Bool {
        (1...14).contains(type) || (18...31).contains(type)
    }

    // MARK: - Hash58 & Low-Level Helpers

    public static func computeHash58(for data: Data) -> Data {
        var normalized = data
        if normalized.count >= hash58Offset + hash58Length {
            normalized.replaceSubrange(
                hash58Offset ..< (hash58Offset + hash58Length),
                with: Data(repeating: 0, count: hash58Length)
            )
        }
        return Data(Insecure.SHA1.hash(data: normalized))
    }

    public static func toMacTimestamp(_ date: Date) -> UInt32 {
        let secs = date.timeIntervalSince1970 + macHFSPlusEpochDelta
        if secs <= 0 { return 0 }
        if secs >= Double(UInt32.max) { return UInt32.max }
        return UInt32(clamped: secs.rounded(.down))
    }

    public static func fromMacTimestamp(_ timestamp: UInt32) -> Date {
        Date(timeIntervalSince1970: Double(timestamp) - macHFSPlusEpochDelta)
    }

    private static func writeASCII(_ str: String, into data: inout Data, at offset: Int) {
        let bytes = Array(str.utf8)
        for i in 0..<bytes.count {
            data[data.startIndex + offset + i] = bytes[i]
        }
    }

    private static func readASCII(_ data: Data, at offset: Int, count: Int) -> String {
        let slice = data[data.startIndex + offset ..< data.startIndex + offset + count]
        return String(decoding: slice, as: UTF8.self)
    }

    private static func writeUInt16LE(_ value: UInt16, into data: inout Data, at offset: Int) {
        let i = data.startIndex + offset
        data[i] = UInt8(truncatingIfNeeded: value)
        data[i + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }

    private static func writeUInt32LE(_ value: UInt32, into data: inout Data, at offset: Int) {
        let i = data.startIndex + offset
        data[i] = UInt8(truncatingIfNeeded: value)
        data[i + 1] = UInt8(truncatingIfNeeded: value >> 8)
        data[i + 2] = UInt8(truncatingIfNeeded: value >> 16)
        data[i + 3] = UInt8(truncatingIfNeeded: value >> 24)
    }

    private static func writeUInt64LE(_ value: UInt64, into data: inout Data, at offset: Int) {
        writeUInt32LE(UInt32(truncatingIfNeeded: value), into: &data, at: offset)
        writeUInt32LE(UInt32(truncatingIfNeeded: value >> 32), into: &data, at: offset + 4)
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        let i = data.startIndex + offset
        return UInt16(data[i]) | (UInt16(data[i + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return UInt32(data[i])
            | (UInt32(data[i + 1]) << 8)
            | (UInt32(data[i + 2]) << 16)
            | (UInt32(data[i + 3]) << 24)
    }

    private static func readUInt64LE(_ data: Data, at offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(data, at: offset))
        let hi = UInt64(readUInt32LE(data, at: offset + 4))
        return lo | (hi << 32)
    }
}

// MARK: - iPod Classic Sync Plan & Options

public struct IPodSyncOptions: Sendable, Hashable {
    public var iPodName: String
    public var transcodeUnsupportedFormatsTo: AudioFormat // .alac or .aac
    public var transcodeAACBitrateKbps: Int
    public var preserveEmbeddedArtwork: Bool
    public var removeUnselectedTracks: Bool
    public var backupExistingITunesDB: Bool

    public init(
        iPodName: String = "iPod Classic",
        transcodeUnsupportedFormatsTo: AudioFormat = .alac,
        transcodeAACBitrateKbps: Int = 256,
        preserveEmbeddedArtwork: Bool = true,
        removeUnselectedTracks: Bool = true,
        backupExistingITunesDB: Bool = true
    ) {
        self.iPodName = iPodName
        self.transcodeUnsupportedFormatsTo = transcodeUnsupportedFormatsTo
        self.transcodeAACBitrateKbps = transcodeAACBitrateKbps
        self.preserveEmbeddedArtwork = preserveEmbeddedArtwork
        self.removeUnselectedTracks = removeUnselectedTracks
        self.backupExistingITunesDB = backupExistingITunesDB
    }
}

public struct IPodPlannedTrackAction: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { trackID }
    public let trackID: UUID
    public let title: String
    public let artist: String
    public let requiresTranscode: Bool
    public let targetFormat: AudioFormat
    public let estimatedBytes: Int64

    public init(
        trackID: UUID,
        title: String,
        artist: String,
        requiresTranscode: Bool,
        targetFormat: AudioFormat,
        estimatedBytes: Int64
    ) {
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.requiresTranscode = requiresTranscode
        self.targetFormat = targetFormat
        self.estimatedBytes = estimatedBytes
    }
}

/// Incremental preview calculated prior to writing to an iPod Classic volume.
public struct IPodSyncPlan: Codable, Sendable, Hashable {
    public let volumeURL: URL
    public let tracksToAdd: [IPodPlannedTrackAction]
    public let tracksToUpdateMetadata: [IPodPlannedTrackAction]
    public let tracksToRemove: [ITunesDBTrack]
    public let unchangedTrackCount: Int
    public let playlistCountToWrite: Int
    public let estimatedAddedBytes: Int64
    public let estimatedReclaimedBytes: Int64
    public let availableCapacityBytes: Int64

    public var hasSufficientSpace: Bool {
        let netNeeded = max(0, estimatedAddedBytes - estimatedReclaimedBytes)
        return availableCapacityBytes <= 0 || netNeeded <= availableCapacityBytes
    }

    public init(
        volumeURL: URL,
        tracksToAdd: [IPodPlannedTrackAction],
        tracksToUpdateMetadata: [IPodPlannedTrackAction],
        tracksToRemove: [ITunesDBTrack],
        unchangedTrackCount: Int,
        playlistCountToWrite: Int,
        estimatedAddedBytes: Int64,
        estimatedReclaimedBytes: Int64,
        availableCapacityBytes: Int64
    ) {
        self.volumeURL = volumeURL
        self.tracksToAdd = tracksToAdd
        self.tracksToUpdateMetadata = tracksToUpdateMetadata
        self.tracksToRemove = tracksToRemove
        self.unchangedTrackCount = unchangedTrackCount
        self.playlistCountToWrite = playlistCountToWrite
        self.estimatedAddedBytes = estimatedAddedBytes
        self.estimatedReclaimedBytes = estimatedReclaimedBytes
        self.availableCapacityBytes = availableCapacityBytes
    }
}

/// Summary returned after syncing tracks & playlists onto an iPod Classic volume.
public struct IPodSyncReport: Codable, Sendable, Hashable {
    public let volumeURL: URL
    public let iTunesDBURL: URL
    public let backupDBURL: URL?
    public let plan: IPodSyncPlan
    public let tracksAddedCount: Int
    public let tracksUpdatedCount: Int
    public let tracksRemovedCount: Int
    public let tracksUnchangedCount: Int
    public let totalTracksInDatabase: Int
    public let totalPlaylistsInDatabase: Int
    public let copiedFileURLs: [URL]

    public init(
        volumeURL: URL,
        iTunesDBURL: URL,
        backupDBURL: URL?,
        plan: IPodSyncPlan,
        tracksAddedCount: Int,
        tracksUpdatedCount: Int,
        tracksRemovedCount: Int,
        tracksUnchangedCount: Int,
        totalTracksInDatabase: Int,
        totalPlaylistsInDatabase: Int,
        copiedFileURLs: [URL]
    ) {
        self.volumeURL = volumeURL
        self.iTunesDBURL = iTunesDBURL
        self.backupDBURL = backupDBURL
        self.plan = plan
        self.tracksAddedCount = tracksAddedCount
        self.tracksUpdatedCount = tracksUpdatedCount
        self.tracksRemovedCount = tracksRemovedCount
        self.tracksUnchangedCount = tracksUnchangedCount
        self.totalTracksInDatabase = totalTracksInDatabase
        self.totalPlaylistsInDatabase = totalPlaylistsInDatabase
        self.copiedFileURLs = copiedFileURLs
    }
}

// MARK: - iPod Classic Sync Engine

/// App Store sandbox-compatible iPod Classic Sync Engine:
/// - Detects mounted iPod Classic volumes (`iPod_Control/iTunes/iTunesDB`) via standard macOS volumes or folder bookmarks.
/// - Parses and writes real binary `iTunesDB` files (`mhbd`/`mhsd`/`mhlt`/`mhit`/`mhod`/`mhlp`/`mhyp`/`mhip`).
/// - Copies/transcodes audio files into `iPod_Control/Music/F00`..`F49` with safe 4-character filenames.
/// - Preserves/updates embedded artwork & playlists, backs up previous `iTunesDB`, and supports clean unmount/eject.
public final class IPodClassicSyncEngine: Sendable {
    public static let iPodControlRelativePath = "iPod_Control"
    public static let iTunesDBRelativePath = "iPod_Control/iTunes/iTunesDB"
    public static let musicDirectoryRelativePath = "iPod_Control/Music"
    public static let musicSubfolderCount = 50 // F00...F49
    public static let iPodNativeFormats: Set<AudioFormat> = [.mp3, .aac, .alac, .wav, .aiff]

    private let volumeEjector: IPodVolumeEjecting

    public init(volumeEjector: IPodVolumeEjecting = SystemIPodVolumeEjector()) {
        self.volumeEjector = volumeEjector
    }

    // MARK: - Volume Detection & Security-Scoped Bookmark Support

    /// Detects mounted iPod Classic volumes containing `iPod_Control/iTunes/iTunesDB`.
    /// Pass `candidateVolumeURLs` in unit tests or with user-selected sandboxed folder URLs.
    public func detectMountedIPods(candidateVolumeURLs: [URL]? = nil) -> [IPodVolumeInfo] {
        let fm = FileManager.default
        let roots: [URL]
        if let candidateVolumeURLs {
            roots = candidateVolumeURLs
        } else {
            roots = fm.mountedVolumeURLs(
                includingResourceValuesForKeys: [
                    .volumeNameKey,
                    .volumeTotalCapacityKey,
                    .volumeAvailableCapacityKey,
                    .volumeIsRemovableKey
                ],
                options: [.skipHiddenVolumes]
            ) ?? []
        }

        var detected: [IPodVolumeInfo] = []
        for root in roots {
            if let info = inspectIPodVolume(at: root) {
                detected.append(info)
            }
        }
        return detected.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Inspects a single directory/volume URL to verify whether it is a valid iPod Classic root (`iPod_Control/iTunes/iTunesDB`).
    public func inspectIPodVolume(at volumeURL: URL, bookmarkData: Data? = nil) -> IPodVolumeInfo? {
        let fm = FileManager.default
        let root = volumeURL.standardizedFileURL
        let dbURL = root.appendingPathComponent(Self.iTunesDBRelativePath)
        let musicURL = root.appendingPathComponent(Self.musicDirectoryRelativePath, isDirectory: true)

        guard fm.fileExists(atPath: dbURL.path) else {
            return nil
        }

        let values = try? root.resourceValues(forKeys: [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey
        ])
        let volumeName = values?.volumeName ?? root.lastPathComponent
        let totalCapacity = Int64(values?.volumeTotalCapacity ?? 0)
        let availableCapacity = Int64(values?.volumeAvailableCapacity ?? 0)
        let isWritable = fm.isWritableFile(atPath: dbURL.deletingLastPathComponent().path)

        var trackCount = 0
        var playlistCount = 0
        if let data = try? Data(contentsOf: dbURL),
           let parsed = try? ITunesDBCodec.parse(data) {
            trackCount = parsed.tracks.count
            playlistCount = parsed.playlists.count
        }

        return IPodVolumeInfo(
            volumeURL: root,
            name: volumeName,
            iTunesDBURL: dbURL,
            musicDirectoryURL: musicURL,
            totalCapacityBytes: totalCapacity,
            availableCapacityBytes: availableCapacity,
            existingTrackCount: trackCount,
            existingPlaylistCount: playlistCount,
            isWritable: isWritable,
            securityScopedBookmarkData: bookmarkData
        )
    }

    /// Creates a macOS security-scoped bookmark for a user-selected iPod Classic mount folder (App Store sandbox flow).
    public func createSecurityScopedBookmark(for volumeURL: URL) throws -> Data {
        try volumeURL.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    /// Resolves a previously saved security-scoped bookmark back to an `IPodVolumeInfo`.
    public func resolveBookmarkedIPod(bookmarkData: Data) throws -> (info: IPodVolumeInfo?, isStale: Bool) {
        var isStale = false
        let url = try URL(
            resolvingBookmarkData: bookmarkData,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        return (inspectIPodVolume(at: url, bookmarkData: bookmarkData), isStale)
    }

    // MARK: - Incremental Sync Plan Preview

    /// Computes an incremental `IPodSyncPlan` comparing desired library tracks & playlists against the iPod's current `iTunesDB`.
    public func planSync(
        tracks: [Track],
        playlists: [ManualPlaylist] = [],
        volumeURL: URL,
        options: IPodSyncOptions = IPodSyncOptions()
    ) throws -> IPodSyncPlan {
        let root = volumeURL.standardizedFileURL
        let dbURL = root.appendingPathComponent(Self.iTunesDBRelativePath)
        let existingDB: ITunesDatabase
        if FileManager.default.fileExists(atPath: dbURL.path),
           let data = try? Data(contentsOf: dbURL),
           !data.isEmpty {
            existingDB = try ITunesDBCodec.parse(data)
        } else {
            existingDB = ITunesDatabase()
        }

        let existingByDBID = Dictionary(existingDB.tracks.map { ($0.dbID, $0) }, uniquingKeysWith: { first, _ in first })
        var matchedExistingDBIDs: Set<UInt64> = []

        var toAdd: [IPodPlannedTrackAction] = []
        var toUpdate: [IPodPlannedTrackAction] = []
        var unchangedCount = 0
        var addedBytes: Int64 = 0

        for track in tracks {
            let dbID = Self.deterministicDBID(for: track.id)
            let needsTranscode = !Self.iPodNativeFormats.contains(track.format)
            let targetFormat = needsTranscode ? options.transcodeUnsupportedFormatsTo : track.format
            let estimatedSize = track.fileSize > 0 ? track.fileSize : 5_000_000

            if let existing = existingByDBID[dbID] {
                matchedExistingDBIDs.insert(dbID)
                let existingFileURL = Self.resolveIPodLocation(existing.ipodLocation, on: root)
                let fileExists = FileManager.default.fileExists(atPath: existingFileURL.path)

                if !fileExists {
                    toAdd.append(IPodPlannedTrackAction(
                        trackID: track.id,
                        title: track.displayTitle,
                        artist: track.artistDisplay,
                        requiresTranscode: needsTranscode,
                        targetFormat: targetFormat,
                        estimatedBytes: estimatedSize
                    ))
                    addedBytes += estimatedSize
                } else if metadataNeedsUpdate(track: track, existing: existing) {
                    toUpdate.append(IPodPlannedTrackAction(
                        trackID: track.id,
                        title: track.displayTitle,
                        artist: track.artistDisplay,
                        requiresTranscode: false,
                        targetFormat: targetFormat,
                        estimatedBytes: 0
                    ))
                } else {
                    unchangedCount += 1
                }
            } else {
                toAdd.append(IPodPlannedTrackAction(
                    trackID: track.id,
                    title: track.displayTitle,
                    artist: track.artistDisplay,
                    requiresTranscode: needsTranscode,
                    targetFormat: targetFormat,
                    estimatedBytes: estimatedSize
                ))
                addedBytes += estimatedSize
            }
        }

        let toRemove: [ITunesDBTrack]
        if options.removeUnselectedTracks {
            toRemove = existingDB.tracks.filter { !matchedExistingDBIDs.contains($0.dbID) }
        } else {
            toRemove = []
        }
        let reclaimedBytes = toRemove.reduce(Int64(0)) { $0 + Int64($1.fileSize) }

        let availableCap = Int64((try? root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity) ?? 0)

        return IPodSyncPlan(
            volumeURL: root,
            tracksToAdd: toAdd,
            tracksToUpdateMetadata: toUpdate,
            tracksToRemove: toRemove,
            unchangedTrackCount: unchangedCount,
            playlistCountToWrite: playlists.count + 1, // +1 for Master Playlist
            estimatedAddedBytes: addedBytes,
            estimatedReclaimedBytes: reclaimedBytes,
            availableCapacityBytes: availableCap
        )
    }

    // MARK: - Sync Execution

    /// Executes an incremental sync to a mounted iPod Classic volume:
    /// copies/transcodes audio files into `iPod_Control/Music/F00`..`F49` with safe 4-char filenames,
    /// preserves embedded artwork, backs up the previous `iTunesDB`, and atomically writes the updated binary `iTunesDB`.
    public func executeSync(
        tracks: [Track],
        playlists: [ManualPlaylist] = [],
        volumeURL: URL,
        options: IPodSyncOptions = IPodSyncOptions()
    ) async throws -> IPodSyncReport {
        let fm = FileManager.default
        let root = volumeURL.standardizedFileURL
        let iTunesDir = root.appendingPathComponent("iPod_Control/iTunes", isDirectory: true)
        let musicDir = root.appendingPathComponent(Self.musicDirectoryRelativePath, isDirectory: true)
        let dbURL = root.appendingPathComponent(Self.iTunesDBRelativePath)

        try fm.createDirectory(at: iTunesDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: musicDir, withIntermediateDirectories: true)

        let plan = try planSync(tracks: tracks, playlists: playlists, volumeURL: root, options: options)
        guard plan.hasSufficientSpace else {
            throw SonoKeepError.audioEngineError("Insufficient storage space on iPod volume '\(root.lastPathComponent)'")
        }

        let existingDB: ITunesDatabase
        if fm.fileExists(atPath: dbURL.path),
           let data = try? Data(contentsOf: dbURL),
           !data.isEmpty {
            existingDB = try ITunesDBCodec.parse(data)
        } else {
            existingDB = ITunesDatabase()
        }

        // Back up previous iTunesDB before any mutation
        var backupURL: URL?
        if options.backupExistingITunesDB && fm.fileExists(atPath: dbURL.path) {
            let stamp = Self.backupTimestampString()
            let candidateBackup = iTunesDir.appendingPathComponent("iTunesDB.sonokeep-backup-\(stamp)")
            if fm.fileExists(atPath: candidateBackup.path) {
                try? fm.removeItem(at: candidateBackup)
            }
            try fm.copyItem(at: dbURL, to: candidateBackup)
            backupURL = candidateBackup
        }

        // Remove unselected tracks if requested
        var removedCount = 0
        let removedDBIDs = Set(plan.tracksToRemove.map(\.dbID))
        for oldTrack in plan.tracksToRemove {
            let oldFileURL = Self.resolveIPodLocation(oldTrack.ipodLocation, on: root)
            if fm.fileExists(atPath: oldFileURL.path) {
                try? fm.removeItem(at: oldFileURL)
            }
            removedCount += 1
        }

        // Track existing filenames in F00..F49 so newly allocated 4-char names never collide
        var usedRelativeLocations = collectExistingMusicLocations(in: musicDir)
        let existingByDBID = Dictionary(existingDB.tracks.map { ($0.dbID, $0) }, uniquingKeysWith: { first, _ in first })

        var nextUniqueID: UInt32 = (existingDB.tracks.map(\.uniqueID).max() ?? 0) + 1
        var updatedDBTracks: [ITunesDBTrack] = []
        var uniqueIDBySonoKeepTrackID: [UUID: UInt32] = [:]
        var copiedFileURLs: [URL] = []
        var addedCount = 0
        var updatedCount = 0
        var unchangedCount = 0
        var folderCursor = 0

        // Retain non-removed tracks not in desired list when `removeUnselectedTracks == false`
        if !options.removeUnselectedTracks {
            let desiredDBIDs = Set(tracks.map { Self.deterministicDBID(for: $0.id) })
            for kept in existingDB.tracks where !desiredDBIDs.contains(kept.dbID) && !removedDBIDs.contains(kept.dbID) {
                updatedDBTracks.append(kept)
            }
        }

        for track in tracks {
            let sourceURL = URL(fileURLWithPath: track.filePath).standardizedFileURL
            guard fm.fileExists(atPath: sourceURL.path) else {
                throw SonoKeepError.fileNotFound(sourceURL.path)
            }

            let dbID = Self.deterministicDBID(for: track.id)
            let existing = existingByDBID[dbID]

            let assignedUniqueID: UInt32
            let ipodLocation: String
            let destFileURL: URL
            let finalFormat: AudioFormat

            if let existing,
               fm.fileExists(atPath: Self.resolveIPodLocation(existing.ipodLocation, on: root).path) {
                assignedUniqueID = existing.uniqueID
                ipodLocation = existing.ipodLocation
                destFileURL = Self.resolveIPodLocation(existing.ipodLocation, on: root)
                finalFormat = AudioFormat.from(fileExtension: destFileURL.pathExtension)

                if metadataNeedsUpdate(track: track, existing: existing) {
                    updatedCount += 1
                } else {
                    unchangedCount += 1
                }
            } else {
                assignedUniqueID = existing?.uniqueID ?? nextUniqueID
                if existing == nil { nextUniqueID += 1 }

                let needsTranscode = !Self.iPodNativeFormats.contains(track.format)
                finalFormat = needsTranscode ? options.transcodeUnsupportedFormatsTo : track.format
                let ext = needsTranscode
                    ? finalFormat.defaultFileExtension
                    : (sourceURL.pathExtension.isEmpty ? finalFormat.defaultFileExtension : sourceURL.pathExtension.lowercased())

                let allocation = allocateSafeFourCharLocation(
                    musicDirectoryURL: musicDir,
                    extension: ext,
                    folderIndex: folderCursor % Self.musicSubfolderCount,
                    usedLocations: &usedRelativeLocations
                )
                folderCursor += 1

                ipodLocation = allocation.ipodColonPath
                destFileURL = allocation.fileURL
                try fm.createDirectory(at: destFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)

                if needsTranscode {
                    let preset = ConversionPreset(
                        id: "ipod-\(finalFormat.rawValue)",
                        name: "iPod Classic \(finalFormat.displayName)",
                        targetFormat: finalFormat,
                        bitrateKbps: finalFormat == .aac ? options.transcodeAACBitrateKbps : nil,
                        targetSampleRate: min(track.sampleRate, 48_000),
                        preserveTags: true,
                        preserveArtwork: options.preserveEmbeddedArtwork
                    )
                    _ = try await FormatConverter.convert(
                        track: track,
                        outputURL: destFileURL,
                        preset: preset
                    )
                } else {
                    if fm.fileExists(atPath: destFileURL.path) {
                        try fm.removeItem(at: destFileURL)
                    }
                    try fm.copyItem(at: sourceURL, to: destFileURL)
                }

                copiedFileURLs.append(destFileURL)
                addedCount += 1
            }

            // Inspect file size and embedded artwork on the iPod copy
            let attrs = try fm.attributesOfItem(atPath: destFileURL.path)
            let fileSize = UInt32(min(UInt64(UInt32.max), ((attrs[.size] as? NSNumber)?.uint64Value ?? UInt64(max(0, track.fileSize)))))

            var artworkCount: UInt16 = 0
            var artworkSize: UInt32 = 0
            var hasArtwork = false
            if options.preserveEmbeddedArtwork,
               let artworks = try? MetadataIO.extractArtworks(from: destFileURL),
               let cover = artworks.first(where: { $0.kind == .frontCover }) ?? artworks.first {
                artworkCount = UInt16(min(Int(UInt16.max), artworks.count))
                artworkSize = UInt32(min(Int(UInt32.max), cover.data.count))
                hasArtwork = true
            }

            let dbTrack = makeITunesDBTrack(
                from: track,
                uniqueID: assignedUniqueID,
                dbID: dbID,
                ipodLocation: ipodLocation,
                format: finalFormat,
                fileSize: fileSize,
                artworkCount: artworkCount,
                artworkSize: artworkSize,
                hasArtwork: hasArtwork
            )
            updatedDBTracks.append(dbTrack)
            uniqueIDBySonoKeepTrackID[track.id] = assignedUniqueID
        }

        // Build Master Playlist + synced user playlists
        let masterPlaylist = ITunesDBPlaylist(
            playlistID: existingDB.libraryPersistentID ^ 0x0000_0000_0000_0001,
            name: options.iPodName,
            isMaster: true,
            timestamp: Date(),
            sortOrder: 1,
            trackIDs: updatedDBTracks.map(\.uniqueID)
        )

        var dbPlaylists: [ITunesDBPlaylist] = [masterPlaylist]
        for pl in playlists {
            let resolvedIDs = pl.trackIDs.compactMap { uniqueIDBySonoKeepTrackID[$0] }
            dbPlaylists.append(
                ITunesDBPlaylist(
                    playlistID: Self.deterministicDBID(for: pl.id),
                    name: pl.name,
                    isMaster: false,
                    timestamp: pl.dateModified,
                    sortOrder: 1,
                    trackIDs: resolvedIDs
                )
            )
        }

        let newDatabase = ITunesDatabase(
            versionNumber: existingDB.versionNumber,
            databaseID: existingDB.databaseID,
            libraryPersistentID: existingDB.libraryPersistentID,
            platform: 1,
            language: existingDB.language,
            tracks: updatedDBTracks,
            playlists: dbPlaylists
        )

        let binaryPayload = ITunesDBCodec.serialize(newDatabase)
        try binaryPayload.write(to: dbURL, options: [.atomic])

        return IPodSyncReport(
            volumeURL: root,
            iTunesDBURL: dbURL,
            backupDBURL: backupURL,
            plan: plan,
            tracksAddedCount: addedCount,
            tracksUpdatedCount: updatedCount,
            tracksRemovedCount: removedCount,
            tracksUnchangedCount: unchangedCount,
            totalTracksInDatabase: updatedDBTracks.count,
            totalPlaylistsInDatabase: dbPlaylists.count,
            copiedFileURLs: copiedFileURLs
        )
    }

    /// Cleanly unmounts and ejects the iPod Classic volume.
    public func ejectVolume(at volumeURL: URL) throws {
        try volumeEjector.unmountAndEject(volumeURL: volumeURL.standardizedFileURL)
    }

    // MARK: - Path & Filename Helpers

    /// Converts an iPod colon-delimited path (`:iPod_Control:Music:F00:ABCD.m4a`) into a local macOS `URL`.
    public static func resolveIPodLocation(_ ipodLocation: String, on volumeURL: URL) -> URL {
        let trimmed = ipodLocation.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
        let relativePath = trimmed.replacingOccurrences(of: ":", with: "/")
        return volumeURL.standardizedFileURL.appendingPathComponent(relativePath)
    }

    /// Deterministic 64-bit persistent ID derived from a SonoKeep `UUID` (stable across incremental iPod syncs).
    public static func deterministicDBID(for uuid: UUID) -> UInt64 {
        let digest = SHA256.hash(data: Data(uuid.uuidString.utf8))
        var result: UInt64 = 0
        for byte in digest.prefix(8) {
            result = (result << 8) | UInt64(byte)
        }
        return result == 0 ? 1 : result
    }

    /// Allocates a collision-free safe 4-character uppercase ASCII filename inside `iPod_Control/Music/F00`..`F49`.
    public func allocateSafeFourCharLocation(
        musicDirectoryURL: URL,
        extension ext: String,
        folderIndex: Int,
        usedLocations: inout Set<String>
    ) -> (folderName: String, fileName: String, ipodColonPath: String, fileURL: URL) {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        let cleanExt = ext.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        let clampedFolder = abs(folderIndex) % Self.musicSubfolderCount
        let folderName = String(format: "F%02d", clampedFolder)

        var attempt = 0
        while true {
            var chars: [Character] = []
            chars.reserveCapacity(4)
            var seed = UInt64(usedLocations.count + attempt * 7919 + clampedFolder * 131)
            for i in 0..<4 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407 &+ UInt64(i * 31)
                let idx = Int((seed >> 33) % UInt64(alphabet.count))
                chars.append(alphabet[idx])
            }
            let stem = String(chars)
            let fileName = cleanExt.isEmpty ? stem : "\(stem).\(cleanExt)"
            let key = "\(folderName)/\(fileName)".uppercased()
            if !usedLocations.contains(key) {
                usedLocations.insert(key)
                let colonPath = ":iPod_Control:Music:\(folderName):\(fileName)"
                let fileURL = musicDirectoryURL
                    .appendingPathComponent(folderName, isDirectory: true)
                    .appendingPathComponent(fileName)
                return (folderName, fileName, colonPath, fileURL)
            }
            attempt += 1
        }
    }

    private func collectExistingMusicLocations(in musicDir: URL) -> Set<String> {
        let fm = FileManager.default
        var used: Set<String> = []
        for idx in 0..<Self.musicSubfolderCount {
            let folderName = String(format: "F%02d", idx)
            let subURL = musicDir.appendingPathComponent(folderName, isDirectory: true)
            guard let items = try? fm.contentsOfDirectory(atPath: subURL.path) else { continue }
            for item in items {
                used.insert("\(folderName)/\(item)".uppercased())
            }
        }
        return used
    }

    private func metadataNeedsUpdate(track: Track, existing: ITunesDBTrack) -> Bool {
        if existing.title != track.displayTitle { return true }
        if existing.artist != track.artistDisplay { return true }
        if existing.album != track.album { return true }
        if Int(existing.rating) != max(0, min(100, track.rating)) { return true }
        if Int(existing.playCount) != max(0, track.playCount) { return true }
        if Int(existing.trackNumber) != (track.trackNumber ?? 0) { return true }
        if Int(existing.discNumber) != (track.discNumber ?? 0) { return true }
        if Int(existing.year) != (track.year ?? 0) { return true }
        return false
    }

    private func makeITunesDBTrack(
        from track: Track,
        uniqueID: UInt32,
        dbID: UInt64,
        ipodLocation: String,
        format: AudioFormat,
        fileSize: UInt32,
        artworkCount: UInt16,
        artworkSize: UInt32,
        hasArtwork: Bool
    ) -> ITunesDBTrack {
        let (fourCC, desc, isMP3): (String, String, Bool)
        switch format {
        case .mp3:
            (fourCC, desc, isMP3) = ("MP3 ", "MPEG audio file", true)
        case .alac:
            (fourCC, desc, isMP3) = ("M4A ", "Apple Lossless audio file", false)
        case .aac:
            (fourCC, desc, isMP3) = ("M4A ", "AAC audio file", false)
        case .wav:
            (fourCC, desc, isMP3) = ("WAV ", "WAV audio file", false)
        case .aiff:
            (fourCC, desc, isMP3) = ("AIFF", "AIFF audio file", false)
        default:
            (fourCC, desc, isMP3) = ("M4A ", "\(format.displayName) audio file", false)
        }

        return ITunesDBTrack(
            uniqueID: uniqueID,
            dbID: dbID,
            visible: true,
            fileTypeFourCC: fourCC,
            isVBR: false,
            isMP3: isMP3,
            isCompilation: track.isCompilation,
            rating: UInt8(max(0, min(100, track.rating))),
            lastModifiedTime: track.dateModified,
            fileSize: fileSize,
            durationMs: UInt32(clamped: (track.effectiveDurationSeconds * 1000.0).rounded()),
            trackNumber: UInt32(clamping: track.trackNumber ?? 0),
            totalTracks: UInt32(clamping: track.trackTotal ?? 0),
            year: UInt32(clamping: track.year ?? 0),
            bitrateKbps: UInt32(clamping: track.bitrateKbps),
            sampleRate: UInt32(clamping: max(8000, track.sampleRate)),
            playCount: UInt32(clamping: track.playCount),
            lastPlayedTime: track.lastPlayed,
            discNumber: UInt32(clamping: track.discNumber ?? 0),
            totalDiscs: UInt32(clamping: track.discTotal ?? 0),
            dateAdded: track.dateAdded,
            bpm: UInt16(max(0, min(Int(UInt16.max), track.bpm ?? 0))),
            artworkCount: artworkCount,
            artworkSize: artworkSize,
            hasArtwork: hasArtwork,
            skipCount: UInt32(clamping: track.skipCount),
            isGapless: track.isGapless,
            title: track.displayTitle,
            ipodLocation: ipodLocation,
            album: track.album,
            artist: track.artistDisplay,
            albumArtist: track.albumArtistDisplay.isEmpty ? nil : track.albumArtistDisplay,
            genre: track.genreDisplay.isEmpty ? nil : track.genreDisplay,
            fileTypeDescription: desc,
            comment: track.comment,
            composer: track.composerDisplay.isEmpty ? nil : track.composerDisplay,
            grouping: track.grouping,
            sortTitle: track.sortTitle,
            sortAlbum: track.sortAlbum,
            sortArtist: track.sortArtist,
            sortAlbumArtist: track.sortAlbumArtist,
            sortComposer: track.sortComposer
        )
    }

    private static func backupTimestampString(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }
}
#endif
