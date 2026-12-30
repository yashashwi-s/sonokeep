import Foundation

/// The common name of a DSD rate: how many times the CD rate it is, or the 48 kHz rate for the few files of that family.
public enum DSDRate {
    public static func multiple(_ hz: Int) -> Int { max(64, hz / (hz % 48_000 == 0 ? 48_000 : 44_100)) }
    public static func name(_ hz: Int) -> String { "DSD\(multiple(hz))" }
}

public enum AudioFormat: String, Codable, CaseIterable, Sendable, Hashable {
    case flac
    case alac
    case mp3
    case aac
    case wav
    case aiff
    case ogg
    case opus
    case wavpack
    case ape
    case wma
    case dsf
    case dff
    case unknown

    public var displayName: String {
        switch self {
        case .flac: return "FLAC"
        case .alac: return "ALAC"
        case .mp3: return "MP3"
        case .aac: return "AAC"
        case .wav: return "WAV"
        case .aiff: return "AIFF"
        case .ogg: return "Ogg Vorbis"
        case .opus: return "Opus"
        case .wavpack: return "WavPack"
        case .ape: return "Monkey's Audio"
        case .wma: return "WMA"
        case .dsf: return "DSD (DSF)"
        case .dff: return "DSD (DFF)"
        case .unknown: return "Unknown"
        }
    }

    public var isLossless: Bool {
        switch self {
        case .flac, .alac, .wav, .aiff, .wavpack, .ape, .dsf, .dff:
            return true
        case .mp3, .aac, .ogg, .opus, .wma, .unknown:
            return false
        }
    }

    public var isDSD: Bool {
        self == .dsf || self == .dff
    }

    /// Formats eligible for optional "Save space" AAC 256 kbps Wi-Fi sync transcoding.
    /// DSD (`.dsf`, `.dff`) and already-lossy formats are transferred as originals.
    public var isEligibleForAAC256SyncTranscode: Bool {
        switch self {
        case .flac, .alac, .wav, .aiff, .wavpack, .ape:
            return true
        case .dsf, .dff, .mp3, .aac, .ogg, .opus, .wma, .unknown:
            return false
        }
    }

    public var defaultFileExtension: String {
        switch self {
        case .flac: return "flac"
        case .alac, .aac: return "m4a"
        case .mp3: return "mp3"
        case .wav: return "wav"
        case .aiff: return "aiff"
        case .ogg: return "ogg"
        case .opus: return "opus"
        case .wavpack: return "wv"
        case .ape: return "ape"
        case .wma: return "wma"
        case .dsf: return "dsf"
        case .dff: return "dff"
        case .unknown: return "dat"
        }
    }

    public static func from(fileExtension ext: String) -> AudioFormat {
        switch ext.lowercased() {
        case "flac": return .flac
        case "alac": return .alac
        case "m4a", "mp4", "aac": return .aac
        case "mp3": return .mp3
        case "wav", "wave": return .wav
        case "aif", "aiff", "aifc": return .aiff
        case "ogg", "oga": return .ogg
        case "opus": return .opus
        case "wv": return .wavpack
        case "ape": return .ape
        case "wma": return .wma
        case "dsf": return .dsf
        case "dff": return .dff
        default: return .unknown
        }
    }

    public static let macAppStoreUnsupportedExtensions: Set<String> = ["wma"]

    public static let macAppStoreSupportedExtensions: Set<String> = [
        "flac", "alac", "mp3", "aac", "m4a", "wav", "wave", "aiff", "aif", "aifc",
        "dsf", "dff", "ogg", "oga", "opus", "wv", "ape"
    ]

    public static let directDistributionSupportedExtensions: Set<String> = [
        "flac", "alac", "m4a", "mp4", "aac", "mp3", "wav", "wave",
        "aif", "aiff", "aifc", "ogg", "oga", "opus", "wv", "ape",
        "wma", "dsf", "dff"
    ]

    #if MAC_APP_STORE
    public static let supportedExtensions: Set<String> = macAppStoreSupportedExtensions
    #else
    public static let supportedExtensions: Set<String> = directDistributionSupportedExtensions
    #endif

    public static func supportedExtensions(isMacAppStore: Bool) -> Set<String> {
        isMacAppStore ? macAppStoreSupportedExtensions : directDistributionSupportedExtensions
    }

    public static func isSupportedInCurrentBuild(
        fileExtension ext: String,
        isMacAppStore: Bool = AppDistribution.isMacAppStore
    ) -> Bool {
        supportedExtensions(isMacAppStore: isMacAppStore).contains(ext.lowercased())
    }

    /// The formats this build can play, for lists to choose from. WMA has no box in the App Store, where it could never be scanned.
    public static func selectable(isMacAppStore: Bool = AppDistribution.isMacAppStore) -> [AudioFormat] {
        allCases.filter {
            $0 != .unknown && isSupportedInCurrentBuild(fileExtension: $0.defaultFileExtension, isMacAppStore: isMacAppStore)
        }
    }

    public static func isUnsupportedInMacAppStore(
        fileExtension ext: String,
        isMacAppStore: Bool = AppDistribution.isMacAppStore
    ) -> Bool {
        guard isMacAppStore else { return false }
        return macAppStoreUnsupportedExtensions.contains(ext.lowercased())
    }

    /// Plain-language notice explaining skipped WMA files in Mac App Store builds.
    public static func macAppStoreSkippedWMAMessage(count: Int) -> String? {
        guard count > 0 else { return nil }
        return String(localized: "Skipped \(countText(count, "WMA file")). WMA playback is not supported in the Mac App Store build.")
    }
}

public enum TagContainerType: String, Codable, CaseIterable, Sendable, Hashable {
    case id3v1
    case id3v23
    case id3v24
    case vorbis
    case mp4
    case apev2
    case riffInfo
    case asf
    case dsfId3
    case dff
    case cue
    case none
}

public enum ArtworkKind: String, Codable, CaseIterable, Sendable, Hashable {
    case frontCover
    case backCover
    case booklet
    case media
    case artist
    case other

    public var id3PictureType: UInt8 {
        switch self {
        case .frontCover: return 3
        case .backCover: return 4
        case .booklet: return 5
        case .media: return 6
        case .artist: return 8
        case .other: return 0
        }
    }

    public static func from(id3PictureType code: UInt8) -> ArtworkKind {
        switch code {
        case 3: return .frontCover
        case 4: return .backCover
        case 5: return .booklet
        case 6: return .media
        case 8: return .artist
        default: return .other
        }
    }
}

public struct EmbeddedArtwork: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(kind.rawValue)-\(mimeType)-\(data.count)-\(hashValue)" }
    public var kind: ArtworkKind
    public var mimeType: String
    public var description: String
    public var width: Int
    public var height: Int
    public var data: Data

    public init(
        kind: ArtworkKind = .frontCover,
        mimeType: String = "image/jpeg",
        description: String = "",
        width: Int = 0,
        height: Int = 0,
        data: Data
    ) {
        self.kind = kind
        self.mimeType = mimeType
        self.description = description
        self.width = width
        self.height = height
        self.data = data
    }
}

public struct SyncedLyricWord: Codable, Sendable, Hashable, Identifiable {
    public var id: Double { timestampSeconds }
    public var timestampSeconds: Double
    public var text: String

    public init(timestampSeconds: Double, text: String) {
        self.timestampSeconds = timestampSeconds
        self.text = text
    }
}

public struct SyncedLyricLine: Codable, Sendable, Hashable, Identifiable {
    public var id: Double { timestampSeconds }
    public var timestampSeconds: Double
    public var text: String
    /// Optional Enhanced LRC word-level timestamps (`<mm:ss.xx>word`), empty for standard line-level LRC.
    public var words: [SyncedLyricWord]

    public init(timestampSeconds: Double, text: String, words: [SyncedLyricWord] = []) {
        self.timestampSeconds = timestampSeconds
        self.text = text
        self.words = words
    }

    private enum CodingKeys: String, CodingKey {
        case timestampSeconds
        case text
        case words
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.timestampSeconds = try c.decode(Double.self, forKey: .timestampSeconds)
        self.text = try c.decode(String.self, forKey: .text)
        self.words = try c.decodeIfPresent([SyncedLyricWord].self, forKey: .words) ?? []
    }

    /// Parses Enhanced LRC inline word timestamps (`<mm:ss.xx>word`) into plain readable text and timed words.
    public static func parseEnhancedWords(
        from rawText: String,
        lineTimestamp: Double,
        offsetSeconds: Double = 0.0
    ) -> (plainText: String, words: [SyncedLyricWord]) {
        guard rawText.contains("<"),
              let regex = try? NSRegularExpression(pattern: #"<(\d{1,3}):(\d{2})(?:[\.:](\d{1,3}))?>"#) else {
            return (rawText, [])
        }
        let ns = rawText as NSString
        let matches = regex.matches(in: rawText, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return (rawText, []) }

        var words: [SyncedLyricWord] = []
        var plainParts: [String] = []

        // Any prefix text before the first inline `<...>` tag inherits the line's timestamp.
        let firstLoc = matches[0].range.location
        if firstLoc > 0 {
            let leading = ns.substring(to: firstLoc)
            if !leading.trimmingCharacters(in: .whitespaces).isEmpty {
                words.append(SyncedLyricWord(timestampSeconds: max(0.0, lineTimestamp), text: leading))
                plainParts.append(leading)
            }
        }

        for (i, match) in matches.enumerated() {
            let mins = Double(ns.substring(with: match.range(at: 1))) ?? 0
            let secs = Double(ns.substring(with: match.range(at: 2))) ?? 0
            var frac: Double = 0
            if match.range(at: 3).location != NSNotFound {
                let fStr = ns.substring(with: match.range(at: 3))
                frac = (Double(fStr) ?? 0) / pow(10.0, Double(fStr.count))
            }
            let ts = max(0.0, mins * 60.0 + secs + frac + offsetSeconds)
            let segStart = match.range.location + match.range.length
            let segEnd = (i + 1 < matches.count) ? matches[i + 1].range.location : ns.length
            let chunk = segEnd > segStart ? ns.substring(with: NSRange(location: segStart, length: segEnd - segStart)) : ""
            if !chunk.isEmpty {
                words.append(SyncedLyricWord(timestampSeconds: ts, text: chunk))
                plainParts.append(chunk)
            }
        }
        let plain = plainParts.joined().trimmingCharacters(in: .whitespaces)
        return (plain, words)
    }
}

public struct LyricsData: Codable, Sendable, Hashable {
    public var plainText: String?
    public var syncedLRC: String?
    public var language: String
    public var source: String?

    public init(
        plainText: String? = nil,
        syncedLRC: String? = nil,
        language: String = "eng",
        source: String? = nil
    ) {
        self.plainText = plainText
        self.syncedLRC = syncedLRC
        self.language = language
        self.source = source
    }

    public var isEmpty: Bool {
        (plainText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) &&
        (syncedLRC?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    public var parsedSyncedLines: [SyncedLyricLine] {
        guard let syncedLRC, !syncedLRC.isEmpty else { return [] }
        let metaRegex = try? NSRegularExpression(pattern: #"^\[([a-zA-Z]+):(.*)\]$"#)
        guard let timeRegex = try? NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[\.:](\d{1,3}))?\]"#) else {
            return []
        }

        let rawLines = syncedLRC.components(separatedBy: .newlines)
        var offsetSec: Double = 0.0

        // First pass: collect [offset:ms] header tag (positive offset shifts lyrics earlier).
        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let nsLine = trimmed as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            if !timeRegex.matches(in: trimmed, range: fullRange).isEmpty {
                continue
            }
            if let metaMatch = metaRegex?.firstMatch(in: trimmed, range: fullRange) {
                let key = nsLine.substring(with: metaMatch.range(at: 1)).lowercased()
                if key == "offset" {
                    let val = nsLine.substring(with: metaMatch.range(at: 2)).trimmingCharacters(in: .whitespaces)
                    if let ms = Double(val), ms.isFinite {
                        offsetSec = -ms / 1000.0
                    }
                }
            }
        }

        // Second pass: collect timestamped lyric lines with explicit insertion index for stable ordering.
        var indexedLines: [(index: Int, line: SyncedLyricLine)] = []
        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let nsLine = trimmed as NSString
            let matches = timeRegex.matches(in: trimmed, range: NSRange(location: 0, length: nsLine.length))
            guard !matches.isEmpty else { continue }
            let lastEnd = matches.last!.range.location + matches.last!.range.length
            let rawText = nsLine.substring(from: lastEnd).trimmingCharacters(in: .whitespaces)
            for match in matches {
                let min = Double(nsLine.substring(with: match.range(at: 1))) ?? 0
                let sec = Double(nsLine.substring(with: match.range(at: 2))) ?? 0
                var frac: Double = 0
                if match.range(at: 3).location != NSNotFound {
                    let fracStr = nsLine.substring(with: match.range(at: 3))
                    let divisor = pow(10.0, Double(fracStr.count))
                    frac = (Double(fracStr) ?? 0) / divisor
                }
                let lineTS = max(0.0, min * 60.0 + sec + frac + offsetSec)
                let parsed = SyncedLyricLine.parseEnhancedWords(
                    from: rawText,
                    lineTimestamp: lineTS,
                    offsetSeconds: offsetSec
                )
                indexedLines.append((
                    indexedLines.count,
                    SyncedLyricLine(timestampSeconds: lineTS, text: parsed.plainText, words: parsed.words)
                ))
            }
        }

        return indexedLines.sorted { lhs, rhs in
            if lhs.line.timestampSeconds != rhs.line.timestampSeconds {
                return lhs.line.timestampSeconds < rhs.line.timestampSeconds
            }
            return lhs.index < rhs.index
        }.map(\.line)
    }
}

/// Canonical user-editable metadata fields tracked in `Track.userEditedFields`
/// so read-only (library-only) edits survive rescans and watcher updates.
public enum TrackMetadataField: String, Codable, Sendable, CaseIterable, Hashable {
    case title
    case artist
    case albumArtist
    case album
    case composer
    case conductor
    case orchestra
    case work
    case movement
    case movementNumber
    case movementTotal
    case genre
    case genres
    case artists
    case albumArtists
    case year
    case trackNumber
    case trackTotal
    case discNumber
    case discTotal
    case comment
    case bpm
    case grouping
    case lyrics
    case artwork
    case customTags
    // Additional editable tag fields supported by Inspector / Tag Workbench
    case originalYear
    case releaseDate
    case copyright
    case isrc
    case barcode
    case catalogNumber
    case recordLabel
    case musicalKey
    case isCompilation
    case isGapless
    case sortTitle
    case sortArtist
    case sortAlbum
    case sortAlbumArtist
    case sortComposer
    case performers
    case moods
    case styles
    case musicBrainzTrackID
    case musicBrainzRecordingID
    case musicBrainzReleaseID
    case musicBrainzArtistID
    case discogsReleaseID
    case albumType

    /// All editable metadata field raw values excluding `.artwork`.
    public static let nonArtworkRawValues: Set<String> = Set(
        allCases.filter { $0 != .artwork }.map(\.rawValue)
    )
}

public struct Track: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var sourceID: UUID?
    public var filePath: String
    public var volumeUUID: String?
    public var relativePath: String?
    public var isOffline: Bool

    // File & integrity
    public var fileSize: Int64
    public var fileHash: String?
    public var audioFingerprint: String?
    public var dateAdded: Date
    public var dateModified: Date
    public var isCorrupt: Bool
    public var corruptionReason: String?

    // Audio technical properties
    public var format: AudioFormat
    public var tagTypes: [TagContainerType]
    public var codecName: String
    public var sampleRate: Int
    public var bitDepth: Int
    public var channels: Int
    public var bitrateKbps: Int
    public var durationSeconds: Double
    public var isLossless: Bool
    public var isHiRes: Bool

    // CUE sub-track info
    public var cueSheetPath: String?
    public var cueTrackNumber: Int?
    public var cueStartSeconds: Double?
    public var cueEndSeconds: Double?

    // ReplayGain, Dynamic Range (DR14/PLR) & Waveform
    public var replayGainTrackDb: Double?
    public var replayGainTrackPeak: Double?
    public var replayGainAlbumDb: Double?
    public var replayGainAlbumPeak: Double?
    public var dynamicRangeDR: Int?
    public var peakToLoudnessRatio: Double?
    public var waveformPeaks: [Float]

    // Artwork & Lyrics summary
    public var artworkHash: String?
    public var artworkWidth: Int
    public var artworkHeight: Int
    public var hasFrontCover: Bool
    public var hasBackCover: Bool
    public var hasBooklet: Bool
    public var lyricsPlain: String?
    public var lyricsSyncedLRC: String?
    /// Optional lightweight lyrics-presence hint populated by bulk list queries that omit full lyrics blobs.
    public var hasLyricsFlag: Bool?

    // Core tags
    public var title: String
    public var artists: [String]
    public var album: String
    public var albumArtists: [String]
    public var genres: [String]
    public var trackNumber: Int?
    public var trackTotal: Int?
    public var discNumber: Int?
    public var discTotal: Int?
    public var year: Int?
    public var originalYear: Int?
    public var releaseDate: String?
    public var comment: String?
    public var grouping: String?
    public var copyright: String?
    public var isrc: String?
    public var barcode: String?
    public var catalogNumber: String?
    public var recordLabel: String?
    public var bpm: Int?
    public var musicalKey: String?
    public var isCompilation: Bool
    public var isGapless: Bool

    // Sort tags
    public var sortTitle: String?
    public var sortArtist: String?
    public var sortAlbum: String?
    public var sortAlbumArtist: String?
    public var sortComposer: String?

    // Classical metadata
    public var composers: [String]
    public var work: String?
    public var movement: String?
    public var movementNumber: Int?
    public var movementTotal: Int?
    public var conductors: [String]
    public var performers: [String]
    public var orchestra: String?

    // Additional multi-value & custom fields
    public var moods: [String]
    public var styles: [String]
    public var customFields: [String: [String]]

    // External IDs
    public var musicBrainzTrackID: String?
    public var musicBrainzRecordingID: String?
    public var musicBrainzReleaseID: String?
    public var musicBrainzArtistID: String?
    public var discogsReleaseID: String?

    // Play stats & ratings (0...100 where 20 = 1 star, 10 = half star, 100 = 5 stars)
    public var rating: Int
    public var playCount: Int
    public var skipCount: Int
    public var lastPlayed: Date?
    public var isLoved: Bool
    /// When true, skipped automatically in Shuffle and Auto-DJ while remaining manually playable (B3).
    public var isSkippedInAutomation: Bool

    // Schema v4 spectral analysis, resume position & release classification
    public var spectralVerdict: String?
    public var effectiveCutoffHz: Double?
    public var resumePositionSeconds: Double?
    public var albumType: String?

    // Schema v5 read-only edit tracking & legacy upgrade protection
    public var userEditedFields: Set<String>
    public var hasLegacyMetadataGuard: Bool

    // Schema v6 Wi-Fi sync, release grouping & monotonic LWW metadata timestamps
    public var contentSHA256: String?
    public var albumReleaseType: AlbumReleaseType
    public var ratingUpdatedAt: Date?
    public var lovedUpdatedAt: Date?
    public var tagsUpdatedAt: Date?
    public var playCountSyncedBaseline: Int

    /// Copies all library-only (database-owned) metadata fields from `source` onto `self`
    /// so disk re-reads, raw-tag writes, and rollback restores NEVER drop ratings, play counts,
    /// automation exclusions, resume positions, spectral verdicts, or read-only metadata guards.
    /// Pass `preserveContentSHA256: false` whenever file bytes changed on disk so sync servers re-hash fresh bytes.
    public mutating func copyLibraryOnlyMetadata(from source: Track, preserveContentSHA256: Bool = true) {
        self.id = source.id
        self.dateAdded = source.dateAdded
        self.waveformPeaks = source.waveformPeaks
        self.playCount = source.playCount
        self.skipCount = source.skipCount
        self.lastPlayed = source.lastPlayed
        self.isLoved = source.isLoved
        self.rating = source.rating
        self.isSkippedInAutomation = source.isSkippedInAutomation
        self.dynamicRangeDR = source.dynamicRangeDR
        self.peakToLoudnessRatio = source.peakToLoudnessRatio
        self.spectralVerdict = source.spectralVerdict
        self.effectiveCutoffHz = source.effectiveCutoffHz
        self.resumePositionSeconds = source.resumePositionSeconds
        self.albumType = source.albumType
        self.userEditedFields = source.userEditedFields
        self.hasLegacyMetadataGuard = source.hasLegacyMetadataGuard
        self.contentSHA256 = preserveContentSHA256 ? source.contentSHA256 : nil
        self.albumReleaseType = source.albumReleaseType
        self.ratingUpdatedAt = source.ratingUpdatedAt
        self.lovedUpdatedAt = source.lovedUpdatedAt
        self.tagsUpdatedAt = source.tagsUpdatedAt
        self.playCountSyncedBaseline = source.playCountSyncedBaseline
    }

    /// Takes over everything that describes the song from another copy of it: names, numbers, credits, lyrics,
    /// artwork and IDs. Ratings, plays, analysis results and the audio file itself stay as they are.
    public mutating func copyDescriptiveTags(from source: Track) {
        title = source.title
        artists = source.artists
        album = source.album
        albumArtists = source.albumArtists
        genres = source.genres
        trackNumber = source.trackNumber
        trackTotal = source.trackTotal
        discNumber = source.discNumber
        discTotal = source.discTotal
        year = source.year
        originalYear = source.originalYear
        releaseDate = source.releaseDate
        comment = source.comment
        grouping = source.grouping
        copyright = source.copyright
        isrc = source.isrc
        barcode = source.barcode
        catalogNumber = source.catalogNumber
        recordLabel = source.recordLabel
        bpm = source.bpm
        musicalKey = source.musicalKey
        isCompilation = source.isCompilation
        isGapless = source.isGapless
        sortTitle = source.sortTitle
        sortArtist = source.sortArtist
        sortAlbum = source.sortAlbum
        sortAlbumArtist = source.sortAlbumArtist
        sortComposer = source.sortComposer
        composers = source.composers
        work = source.work
        movement = source.movement
        movementNumber = source.movementNumber
        movementTotal = source.movementTotal
        conductors = source.conductors
        performers = source.performers
        orchestra = source.orchestra
        moods = source.moods
        styles = source.styles
        customFields = source.customFields
        musicBrainzTrackID = source.musicBrainzTrackID
        musicBrainzRecordingID = source.musicBrainzRecordingID
        musicBrainzReleaseID = source.musicBrainzReleaseID
        musicBrainzArtistID = source.musicBrainzArtistID
        discogsReleaseID = source.discogsReleaseID
        lyricsPlain = source.lyricsPlain
        lyricsSyncedLRC = source.lyricsSyncedLRC
        hasLyricsFlag = source.hasLyricsFlag
        artworkHash = source.artworkHash
        artworkWidth = source.artworkWidth
        artworkHeight = source.artworkHeight
        hasFrontCover = source.hasFrontCover
        hasBackCover = source.hasBackCover
        hasBooklet = source.hasBooklet
        albumType = source.albumType
        albumReleaseType = source.albumReleaseType
    }

    /// Preserves all DB-owned fields AND every unrelated library-only overridden value tracked in `source.userEditedFields`
    /// (such as read-only comments, lyrics, artwork, or individual custom fields) while clearing ONLY fields/keys rewritten on disk.
    public mutating func preserveUnrelatedLibraryOverrides(
        from source: Track,
        clearedOnDiskFields: Set<TrackMetadataField>,
        clearedCustomFieldKeys: Set<String> = [],
        preserveContentSHA256: Bool = false
    ) {
        copyLibraryOnlyMetadata(from: source, preserveContentSHA256: preserveContentSHA256)
        let clearedRaw = Set(clearedOnDiskFields.map(\.rawValue))
        let clearedCustomLower = Set(clearedCustomFieldKeys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        var remaining = source.userEditedFields.subtracting(clearedRaw)
        // Re-apply every surviving library-only override value so disk re-reads never wipe unrelated user edits
        for fieldName in remaining {
            guard let field = TrackMetadataField(rawValue: fieldName) else { continue }
            switch field {
            case .title:
                self.title = source.title
            case .artist, .artists:
                self.artists = source.artists
            case .albumArtist, .albumArtists:
                self.albumArtists = source.albumArtists
            case .album:
                self.album = source.album
            case .composer:
                self.composers = source.composers
            case .conductor:
                self.conductors = source.conductors
            case .orchestra:
                self.orchestra = source.orchestra
            case .work:
                self.work = source.work
            case .movement:
                self.movement = source.movement
            case .movementNumber:
                self.movementNumber = source.movementNumber
            case .movementTotal:
                self.movementTotal = source.movementTotal
            case .genre, .genres:
                self.genres = source.genres
            case .year:
                self.year = source.year
            case .trackNumber:
                self.trackNumber = source.trackNumber
            case .trackTotal:
                self.trackTotal = source.trackTotal
            case .discNumber:
                self.discNumber = source.discNumber
            case .discTotal:
                self.discTotal = source.discTotal
            case .comment:
                self.comment = source.comment
            case .bpm:
                self.bpm = source.bpm
            case .grouping:
                self.grouping = source.grouping
            case .lyrics:
                self.lyricsPlain = source.lyricsPlain
                self.lyricsSyncedLRC = source.lyricsSyncedLRC
                self.hasLyricsFlag = source.hasLyricsFlag
            case .artwork:
                self.artworkHash = source.artworkHash
                self.artworkWidth = source.artworkWidth
                self.artworkHeight = source.artworkHeight
                self.hasFrontCover = source.hasFrontCover
                self.hasBackCover = source.hasBackCover
                self.hasBooklet = source.hasBooklet
            case .customTags:
                // H4: Start from the authoritative library-only `source.customFields` dictionary so custom keys
                // deliberately DELETED in Library Only mode stay deleted (never resurrected from disk!),
                // and replace/remove ONLY keys explicitly touched in `clearedCustomLower` using fresh disk values.
                let diskCustom = self.customFields
                var mergedCustom = source.customFields
                if !clearedCustomLower.isEmpty {
                    // Remove any existing library-only entry matching an explicitly rewritten custom key
                    for existingKey in Array(mergedCustom.keys) {
                        let norm = existingKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        if clearedCustomLower.contains(norm) {
                            mergedCustom.removeValue(forKey: existingKey)
                        }
                    }
                    // Apply updated disk values ONLY for the explicitly rewritten custom keys
                    for (diskKey, diskVal) in diskCustom {
                        let norm = diskKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        if clearedCustomLower.contains(norm) {
                            mergedCustom[diskKey] = diskVal
                        }
                    }
                }
                self.customFields = mergedCustom
                if mergedCustom == diskCustom {
                    remaining.remove(TrackMetadataField.customTags.rawValue)
                }
            case .originalYear:
                self.originalYear = source.originalYear
            case .releaseDate:
                self.releaseDate = source.releaseDate
            case .copyright:
                self.copyright = source.copyright
            case .isrc:
                self.isrc = source.isrc
            case .barcode:
                self.barcode = source.barcode
            case .catalogNumber:
                self.catalogNumber = source.catalogNumber
            case .recordLabel:
                self.recordLabel = source.recordLabel
            case .musicalKey:
                self.musicalKey = source.musicalKey
            case .isCompilation:
                self.isCompilation = source.isCompilation
            case .isGapless:
                self.isGapless = source.isGapless
            case .sortTitle:
                self.sortTitle = source.sortTitle
            case .sortArtist:
                self.sortArtist = source.sortArtist
            case .sortAlbum:
                self.sortAlbum = source.sortAlbum
            case .sortAlbumArtist:
                self.sortAlbumArtist = source.sortAlbumArtist
            case .sortComposer:
                self.sortComposer = source.sortComposer
            case .performers:
                self.performers = source.performers
            case .moods:
                self.moods = source.moods
            case .styles:
                self.styles = source.styles
            case .musicBrainzTrackID:
                self.musicBrainzTrackID = source.musicBrainzTrackID
            case .musicBrainzRecordingID:
                self.musicBrainzRecordingID = source.musicBrainzRecordingID
            case .musicBrainzReleaseID:
                self.musicBrainzReleaseID = source.musicBrainzReleaseID
            case .musicBrainzArtistID:
                self.musicBrainzArtistID = source.musicBrainzArtistID
            case .discogsReleaseID:
                self.discogsReleaseID = source.discogsReleaseID
            case .albumType:
                self.albumType = source.albumType
            }
        }
        self.userEditedFields = remaining
        if !clearedOnDiskFields.isEmpty || !clearedCustomLower.isEmpty {
            self.tagsUpdatedAt = Date()
        }
    }

    public init(
        id: UUID = UUID(),
        sourceID: UUID? = nil,
        filePath: String,
        volumeUUID: String? = nil,
        relativePath: String? = nil,
        isOffline: Bool = false,
        fileSize: Int64 = 0,
        fileHash: String? = nil,
        audioFingerprint: String? = nil,
        dateAdded: Date = Date(),
        dateModified: Date = Date(),
        isCorrupt: Bool = false,
        corruptionReason: String? = nil,
        format: AudioFormat = .unknown,
        tagTypes: [TagContainerType] = [],
        codecName: String = "",
        sampleRate: Int = 44100,
        bitDepth: Int = 16,
        channels: Int = 2,
        bitrateKbps: Int = 0,
        durationSeconds: Double = 0,
        isLossless: Bool = false,
        isHiRes: Bool = false,
        cueSheetPath: String? = nil,
        cueTrackNumber: Int? = nil,
        cueStartSeconds: Double? = nil,
        cueEndSeconds: Double? = nil,
        replayGainTrackDb: Double? = nil,
        replayGainTrackPeak: Double? = nil,
        replayGainAlbumDb: Double? = nil,
        replayGainAlbumPeak: Double? = nil,
        dynamicRangeDR: Int? = nil,
        peakToLoudnessRatio: Double? = nil,
        waveformPeaks: [Float] = [],
        artworkHash: String? = nil,
        artworkWidth: Int = 0,
        artworkHeight: Int = 0,
        hasFrontCover: Bool = false,
        hasBackCover: Bool = false,
        hasBooklet: Bool = false,
        lyricsPlain: String? = nil,
        lyricsSyncedLRC: String? = nil,
        title: String = "",
        artists: [String] = [],
        album: String = "",
        albumArtists: [String] = [],
        genres: [String] = [],
        trackNumber: Int? = nil,
        trackTotal: Int? = nil,
        discNumber: Int? = nil,
        discTotal: Int? = nil,
        year: Int? = nil,
        originalYear: Int? = nil,
        releaseDate: String? = nil,
        comment: String? = nil,
        grouping: String? = nil,
        copyright: String? = nil,
        isrc: String? = nil,
        barcode: String? = nil,
        catalogNumber: String? = nil,
        recordLabel: String? = nil,
        bpm: Int? = nil,
        musicalKey: String? = nil,
        isCompilation: Bool = false,
        isGapless: Bool = false,
        sortTitle: String? = nil,
        sortArtist: String? = nil,
        sortAlbum: String? = nil,
        sortAlbumArtist: String? = nil,
        sortComposer: String? = nil,
        composers: [String] = [],
        work: String? = nil,
        movement: String? = nil,
        movementNumber: Int? = nil,
        movementTotal: Int? = nil,
        conductors: [String] = [],
        performers: [String] = [],
        orchestra: String? = nil,
        moods: [String] = [],
        styles: [String] = [],
        customFields: [String: [String]] = [:],
        musicBrainzTrackID: String? = nil,
        musicBrainzRecordingID: String? = nil,
        musicBrainzReleaseID: String? = nil,
        musicBrainzArtistID: String? = nil,
        discogsReleaseID: String? = nil,
        rating: Int = 0,
        playCount: Int = 0,
        skipCount: Int = 0,
        lastPlayed: Date? = nil,
        isLoved: Bool = false,
        isSkippedInAutomation: Bool = false,
        hasLyricsFlag: Bool? = nil,
        spectralVerdict: String? = nil,
        effectiveCutoffHz: Double? = nil,
        resumePositionSeconds: Double? = nil,
        albumType: String? = nil,
        userEditedFields: Set<String> = [],
        hasLegacyMetadataGuard: Bool = false,
        contentSHA256: String? = nil,
        albumReleaseType: AlbumReleaseType = .album,
        ratingUpdatedAt: Date? = nil,
        lovedUpdatedAt: Date? = nil,
        tagsUpdatedAt: Date? = nil,
        playCountSyncedBaseline: Int = 0
    ) {
        self.id = id
        self.sourceID = sourceID
        self.filePath = filePath
        self.volumeUUID = volumeUUID
        self.relativePath = relativePath
        self.isOffline = isOffline
        self.fileSize = fileSize
        self.fileHash = fileHash
        self.audioFingerprint = audioFingerprint
        self.dateAdded = dateAdded
        self.dateModified = dateModified
        self.isCorrupt = isCorrupt
        self.corruptionReason = corruptionReason
        self.format = format
        self.tagTypes = tagTypes
        self.codecName = codecName
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.channels = channels
        self.bitrateKbps = bitrateKbps
        self.durationSeconds = durationSeconds
        self.isLossless = isLossless
        self.isHiRes = isHiRes
        self.cueSheetPath = cueSheetPath
        self.cueTrackNumber = cueTrackNumber
        self.cueStartSeconds = cueStartSeconds
        self.cueEndSeconds = cueEndSeconds
        self.replayGainTrackDb = replayGainTrackDb
        self.replayGainTrackPeak = replayGainTrackPeak
        self.replayGainAlbumDb = replayGainAlbumDb
        self.replayGainAlbumPeak = replayGainAlbumPeak
        self.dynamicRangeDR = dynamicRangeDR
        self.peakToLoudnessRatio = peakToLoudnessRatio
        self.waveformPeaks = waveformPeaks
        self.artworkHash = artworkHash
        self.artworkWidth = artworkWidth
        self.artworkHeight = artworkHeight
        self.hasFrontCover = hasFrontCover
        self.hasBackCover = hasBackCover
        self.hasBooklet = hasBooklet
        self.lyricsPlain = lyricsPlain
        self.lyricsSyncedLRC = lyricsSyncedLRC
        self.title = title
        self.artists = artists
        self.album = album
        self.albumArtists = albumArtists
        self.genres = genres
        self.trackNumber = trackNumber
        self.trackTotal = trackTotal
        self.discNumber = discNumber
        self.discTotal = discTotal
        self.year = year
        self.originalYear = originalYear
        self.releaseDate = releaseDate
        self.comment = comment
        self.grouping = grouping
        self.copyright = copyright
        self.isrc = isrc
        self.barcode = barcode
        self.catalogNumber = catalogNumber
        self.recordLabel = recordLabel
        self.bpm = bpm
        self.musicalKey = musicalKey
        self.isCompilation = isCompilation
        self.isGapless = isGapless
        self.sortTitle = sortTitle
        self.sortArtist = sortArtist
        self.sortAlbum = sortAlbum
        self.sortAlbumArtist = sortAlbumArtist
        self.sortComposer = sortComposer
        self.composers = composers
        self.work = work
        self.movement = movement
        self.movementNumber = movementNumber
        self.movementTotal = movementTotal
        self.conductors = conductors
        self.performers = performers
        self.orchestra = orchestra
        self.moods = moods
        self.styles = styles
        self.customFields = customFields
        self.musicBrainzTrackID = musicBrainzTrackID
        self.musicBrainzRecordingID = musicBrainzRecordingID
        self.musicBrainzReleaseID = musicBrainzReleaseID
        self.musicBrainzArtistID = musicBrainzArtistID
        self.discogsReleaseID = discogsReleaseID
        self.rating = rating
        self.playCount = playCount
        self.skipCount = skipCount
        self.lastPlayed = lastPlayed
        self.isLoved = isLoved
        self.isSkippedInAutomation = isSkippedInAutomation
        self.hasLyricsFlag = hasLyricsFlag
        self.spectralVerdict = spectralVerdict
        self.effectiveCutoffHz = effectiveCutoffHz
        self.resumePositionSeconds = resumePositionSeconds
        self.albumType = albumType
        self.userEditedFields = userEditedFields
        self.hasLegacyMetadataGuard = hasLegacyMetadataGuard
        self.contentSHA256 = contentSHA256
        self.albumReleaseType = albumReleaseType
        self.ratingUpdatedAt = ratingUpdatedAt
        self.lovedUpdatedAt = lovedUpdatedAt
        self.tagsUpdatedAt = tagsUpdatedAt
        self.playCountSyncedBaseline = playCountSyncedBaseline
    }

    private enum CodingKeys: String, CodingKey {
        case id, sourceID, filePath, volumeUUID, relativePath, isOffline
        case fileSize, fileHash, audioFingerprint, dateAdded, dateModified, isCorrupt, corruptionReason
        case format, tagTypes, codecName, sampleRate, bitDepth, channels, bitrateKbps, durationSeconds, isLossless, isHiRes
        case cueSheetPath, cueTrackNumber, cueStartSeconds, cueEndSeconds
        case replayGainTrackDb, replayGainTrackPeak, replayGainAlbumDb, replayGainAlbumPeak
        case dynamicRangeDR, peakToLoudnessRatio, waveformPeaks
        case artworkHash, artworkWidth, artworkHeight, hasFrontCover, hasBackCover, hasBooklet
        case lyricsPlain, lyricsSyncedLRC, hasLyricsFlag
        case title, artists, album, albumArtists, genres
        case trackNumber, trackTotal, discNumber, discTotal, year, originalYear, releaseDate
        case comment, grouping, copyright, isrc, barcode, catalogNumber, recordLabel, bpm, musicalKey
        case isCompilation, isGapless
        case sortTitle, sortArtist, sortAlbum, sortAlbumArtist, sortComposer
        case composers, work, movement, movementNumber, movementTotal, conductors, performers, orchestra
        case moods, styles, customFields
        case musicBrainzTrackID, musicBrainzRecordingID, musicBrainzReleaseID, musicBrainzArtistID, discogsReleaseID
        case rating, playCount, skipCount, lastPlayed, isLoved, isSkippedInAutomation
        case spectralVerdict, effectiveCutoffHz, resumePositionSeconds, albumType
        case userEditedFields, hasLegacyMetadataGuard
        case contentSHA256, albumReleaseType, ratingUpdatedAt, lovedUpdatedAt, tagsUpdatedAt, playCountSyncedBaseline
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.sourceID = try c.decodeIfPresent(UUID.self, forKey: .sourceID)
        self.filePath = try c.decode(String.self, forKey: .filePath)
        self.volumeUUID = try c.decodeIfPresent(String.self, forKey: .volumeUUID)
        self.relativePath = try c.decodeIfPresent(String.self, forKey: .relativePath)
        self.isOffline = try c.decodeIfPresent(Bool.self, forKey: .isOffline) ?? false

        self.fileSize = try c.decodeIfPresent(Int64.self, forKey: .fileSize) ?? 0
        self.fileHash = try c.decodeIfPresent(String.self, forKey: .fileHash)
        self.audioFingerprint = try c.decodeIfPresent(String.self, forKey: .audioFingerprint)
        self.dateAdded = try c.decodeIfPresent(Date.self, forKey: .dateAdded) ?? Date()
        self.dateModified = try c.decodeIfPresent(Date.self, forKey: .dateModified) ?? Date()
        self.isCorrupt = try c.decodeIfPresent(Bool.self, forKey: .isCorrupt) ?? false
        self.corruptionReason = try c.decodeIfPresent(String.self, forKey: .corruptionReason)

        self.format = try c.decodeIfPresent(AudioFormat.self, forKey: .format) ?? .unknown
        self.tagTypes = try c.decodeIfPresent([TagContainerType].self, forKey: .tagTypes) ?? []
        self.codecName = try c.decodeIfPresent(String.self, forKey: .codecName) ?? ""
        self.sampleRate = try c.decodeIfPresent(Int.self, forKey: .sampleRate) ?? 44100
        self.bitDepth = try c.decodeIfPresent(Int.self, forKey: .bitDepth) ?? 16
        self.channels = try c.decodeIfPresent(Int.self, forKey: .channels) ?? 2
        self.bitrateKbps = try c.decodeIfPresent(Int.self, forKey: .bitrateKbps) ?? 0
        self.durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? 0
        self.isLossless = try c.decodeIfPresent(Bool.self, forKey: .isLossless) ?? false
        self.isHiRes = try c.decodeIfPresent(Bool.self, forKey: .isHiRes) ?? false

        self.cueSheetPath = try c.decodeIfPresent(String.self, forKey: .cueSheetPath)
        self.cueTrackNumber = try c.decodeIfPresent(Int.self, forKey: .cueTrackNumber)
        self.cueStartSeconds = try c.decodeIfPresent(Double.self, forKey: .cueStartSeconds)
        self.cueEndSeconds = try c.decodeIfPresent(Double.self, forKey: .cueEndSeconds)

        self.replayGainTrackDb = try c.decodeIfPresent(Double.self, forKey: .replayGainTrackDb)
        self.replayGainTrackPeak = try c.decodeIfPresent(Double.self, forKey: .replayGainTrackPeak)
        self.replayGainAlbumDb = try c.decodeIfPresent(Double.self, forKey: .replayGainAlbumDb)
        self.replayGainAlbumPeak = try c.decodeIfPresent(Double.self, forKey: .replayGainAlbumPeak)
        self.dynamicRangeDR = try c.decodeIfPresent(Int.self, forKey: .dynamicRangeDR)
        self.peakToLoudnessRatio = try c.decodeIfPresent(Double.self, forKey: .peakToLoudnessRatio)
        self.waveformPeaks = try c.decodeIfPresent([Float].self, forKey: .waveformPeaks) ?? []

        self.artworkHash = try c.decodeIfPresent(String.self, forKey: .artworkHash)
        self.artworkWidth = try c.decodeIfPresent(Int.self, forKey: .artworkWidth) ?? 0
        self.artworkHeight = try c.decodeIfPresent(Int.self, forKey: .artworkHeight) ?? 0
        self.hasFrontCover = try c.decodeIfPresent(Bool.self, forKey: .hasFrontCover) ?? false
        self.hasBackCover = try c.decodeIfPresent(Bool.self, forKey: .hasBackCover) ?? false
        self.hasBooklet = try c.decodeIfPresent(Bool.self, forKey: .hasBooklet) ?? false
        self.lyricsPlain = try c.decodeIfPresent(String.self, forKey: .lyricsPlain)
        self.lyricsSyncedLRC = try c.decodeIfPresent(String.self, forKey: .lyricsSyncedLRC)
        self.hasLyricsFlag = try c.decodeIfPresent(Bool.self, forKey: .hasLyricsFlag)

        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.artists = try c.decodeIfPresent([String].self, forKey: .artists) ?? []
        self.album = try c.decodeIfPresent(String.self, forKey: .album) ?? ""
        self.albumArtists = try c.decodeIfPresent([String].self, forKey: .albumArtists) ?? []
        self.genres = try c.decodeIfPresent([String].self, forKey: .genres) ?? []
        self.trackNumber = try c.decodeIfPresent(Int.self, forKey: .trackNumber)
        self.trackTotal = try c.decodeIfPresent(Int.self, forKey: .trackTotal)
        self.discNumber = try c.decodeIfPresent(Int.self, forKey: .discNumber)
        self.discTotal = try c.decodeIfPresent(Int.self, forKey: .discTotal)
        self.year = try c.decodeIfPresent(Int.self, forKey: .year)
        self.originalYear = try c.decodeIfPresent(Int.self, forKey: .originalYear)
        self.releaseDate = try c.decodeIfPresent(String.self, forKey: .releaseDate)
        self.comment = try c.decodeIfPresent(String.self, forKey: .comment)
        self.grouping = try c.decodeIfPresent(String.self, forKey: .grouping)
        self.copyright = try c.decodeIfPresent(String.self, forKey: .copyright)
        self.isrc = try c.decodeIfPresent(String.self, forKey: .isrc)
        self.barcode = try c.decodeIfPresent(String.self, forKey: .barcode)
        self.catalogNumber = try c.decodeIfPresent(String.self, forKey: .catalogNumber)
        self.recordLabel = try c.decodeIfPresent(String.self, forKey: .recordLabel)
        self.bpm = try c.decodeIfPresent(Int.self, forKey: .bpm)
        self.musicalKey = try c.decodeIfPresent(String.self, forKey: .musicalKey)
        self.isCompilation = try c.decodeIfPresent(Bool.self, forKey: .isCompilation) ?? false
        self.isGapless = try c.decodeIfPresent(Bool.self, forKey: .isGapless) ?? false

        self.sortTitle = try c.decodeIfPresent(String.self, forKey: .sortTitle)
        self.sortArtist = try c.decodeIfPresent(String.self, forKey: .sortArtist)
        self.sortAlbum = try c.decodeIfPresent(String.self, forKey: .sortAlbum)
        self.sortAlbumArtist = try c.decodeIfPresent(String.self, forKey: .sortAlbumArtist)
        self.sortComposer = try c.decodeIfPresent(String.self, forKey: .sortComposer)

        self.composers = try c.decodeIfPresent([String].self, forKey: .composers) ?? []
        self.work = try c.decodeIfPresent(String.self, forKey: .work)
        self.movement = try c.decodeIfPresent(String.self, forKey: .movement)
        self.movementNumber = try c.decodeIfPresent(Int.self, forKey: .movementNumber)
        self.movementTotal = try c.decodeIfPresent(Int.self, forKey: .movementTotal)
        self.conductors = try c.decodeIfPresent([String].self, forKey: .conductors) ?? []
        self.performers = try c.decodeIfPresent([String].self, forKey: .performers) ?? []
        self.orchestra = try c.decodeIfPresent(String.self, forKey: .orchestra)

        self.moods = try c.decodeIfPresent([String].self, forKey: .moods) ?? []
        self.styles = try c.decodeIfPresent([String].self, forKey: .styles) ?? []
        self.customFields = try c.decodeIfPresent([String: [String]].self, forKey: .customFields) ?? [:]

        self.musicBrainzTrackID = try c.decodeIfPresent(String.self, forKey: .musicBrainzTrackID)
        self.musicBrainzRecordingID = try c.decodeIfPresent(String.self, forKey: .musicBrainzRecordingID)
        self.musicBrainzReleaseID = try c.decodeIfPresent(String.self, forKey: .musicBrainzReleaseID)
        self.musicBrainzArtistID = try c.decodeIfPresent(String.self, forKey: .musicBrainzArtistID)
        self.discogsReleaseID = try c.decodeIfPresent(String.self, forKey: .discogsReleaseID)

        self.rating = try c.decodeIfPresent(Int.self, forKey: .rating) ?? 0
        self.playCount = try c.decodeIfPresent(Int.self, forKey: .playCount) ?? 0
        self.skipCount = try c.decodeIfPresent(Int.self, forKey: .skipCount) ?? 0
        self.lastPlayed = try c.decodeIfPresent(Date.self, forKey: .lastPlayed)
        self.isLoved = try c.decodeIfPresent(Bool.self, forKey: .isLoved) ?? false
        self.isSkippedInAutomation = try c.decodeIfPresent(Bool.self, forKey: .isSkippedInAutomation) ?? false

        self.spectralVerdict = try c.decodeIfPresent(String.self, forKey: .spectralVerdict)
        self.effectiveCutoffHz = try c.decodeIfPresent(Double.self, forKey: .effectiveCutoffHz)
        self.resumePositionSeconds = try c.decodeIfPresent(Double.self, forKey: .resumePositionSeconds)
        self.albumType = try c.decodeIfPresent(String.self, forKey: .albumType)

        self.userEditedFields = try c.decodeIfPresent(Set<String>.self, forKey: .userEditedFields) ?? []
        self.hasLegacyMetadataGuard = try c.decodeIfPresent(Bool.self, forKey: .hasLegacyMetadataGuard) ?? false

        self.contentSHA256 = try c.decodeIfPresent(String.self, forKey: .contentSHA256)
        self.albumReleaseType = try c.decodeIfPresent(AlbumReleaseType.self, forKey: .albumReleaseType) ?? .album
        self.ratingUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .ratingUpdatedAt)
        self.lovedUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .lovedUpdatedAt)
        self.tagsUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .tagsUpdatedAt)
        self.playCountSyncedBaseline = try c.decodeIfPresent(Int.self, forKey: .playCountSyncedBaseline) ?? 0
    }

    /// Computes canonical `TrackMetadataField` raw values for every user-editable field
    /// that changed between `old` and `new`.
    public static func diffEditableFields(from old: Track, to new: Track) -> Set<String> {
        var changed: Set<String> = []
        if old.title != new.title { changed.insert(TrackMetadataField.title.rawValue) }
        if old.artists != new.artists {
            changed.insert(TrackMetadataField.artist.rawValue)
            changed.insert(TrackMetadataField.artists.rawValue)
        }
        if old.albumArtists != new.albumArtists {
            changed.insert(TrackMetadataField.albumArtist.rawValue)
            changed.insert(TrackMetadataField.albumArtists.rawValue)
        }
        if old.album != new.album { changed.insert(TrackMetadataField.album.rawValue) }
        if old.composers != new.composers { changed.insert(TrackMetadataField.composer.rawValue) }
        if old.conductors != new.conductors { changed.insert(TrackMetadataField.conductor.rawValue) }
        if old.orchestra != new.orchestra { changed.insert(TrackMetadataField.orchestra.rawValue) }
        if old.work != new.work { changed.insert(TrackMetadataField.work.rawValue) }
        if old.movement != new.movement { changed.insert(TrackMetadataField.movement.rawValue) }
        if old.movementNumber != new.movementNumber { changed.insert(TrackMetadataField.movementNumber.rawValue) }
        if old.movementTotal != new.movementTotal { changed.insert(TrackMetadataField.movementTotal.rawValue) }
        if old.genres != new.genres {
            changed.insert(TrackMetadataField.genre.rawValue)
            changed.insert(TrackMetadataField.genres.rawValue)
        }
        if old.year != new.year { changed.insert(TrackMetadataField.year.rawValue) }
        if old.trackNumber != new.trackNumber { changed.insert(TrackMetadataField.trackNumber.rawValue) }
        if old.trackTotal != new.trackTotal { changed.insert(TrackMetadataField.trackTotal.rawValue) }
        if old.discNumber != new.discNumber { changed.insert(TrackMetadataField.discNumber.rawValue) }
        if old.discTotal != new.discTotal { changed.insert(TrackMetadataField.discTotal.rawValue) }
        if old.comment != new.comment { changed.insert(TrackMetadataField.comment.rawValue) }
        if old.bpm != new.bpm { changed.insert(TrackMetadataField.bpm.rawValue) }
        if old.grouping != new.grouping { changed.insert(TrackMetadataField.grouping.rawValue) }

        let oldOmittedLyrics = (old.hasLyricsFlag == true && old.lyricsPlain == nil && old.lyricsSyncedLRC == nil)
        let newOmittedLyrics = (new.hasLyricsFlag == true && new.lyricsPlain == nil && new.lyricsSyncedLRC == nil)
        if !newOmittedLyrics {
            if oldOmittedLyrics {
                if new.lyricsPlain != nil || new.lyricsSyncedLRC != nil || new.hasLyricsFlag == false {
                    changed.insert(TrackMetadataField.lyrics.rawValue)
                }
            } else if old.lyricsPlain != new.lyricsPlain || old.lyricsSyncedLRC != new.lyricsSyncedLRC {
                changed.insert(TrackMetadataField.lyrics.rawValue)
            }
        }

        if old.artworkHash != new.artworkHash ||
            old.artworkWidth != new.artworkWidth ||
            old.artworkHeight != new.artworkHeight ||
            old.hasFrontCover != new.hasFrontCover ||
            old.hasBackCover != new.hasBackCover ||
            old.hasBooklet != new.hasBooklet {
            changed.insert(TrackMetadataField.artwork.rawValue)
        }

        if old.customFields != new.customFields { changed.insert(TrackMetadataField.customTags.rawValue) }

        if old.originalYear != new.originalYear { changed.insert(TrackMetadataField.originalYear.rawValue) }
        if old.releaseDate != new.releaseDate { changed.insert(TrackMetadataField.releaseDate.rawValue) }
        if old.copyright != new.copyright { changed.insert(TrackMetadataField.copyright.rawValue) }
        if old.isrc != new.isrc { changed.insert(TrackMetadataField.isrc.rawValue) }
        if old.barcode != new.barcode { changed.insert(TrackMetadataField.barcode.rawValue) }
        if old.catalogNumber != new.catalogNumber { changed.insert(TrackMetadataField.catalogNumber.rawValue) }
        if old.recordLabel != new.recordLabel { changed.insert(TrackMetadataField.recordLabel.rawValue) }
        if old.musicalKey != new.musicalKey { changed.insert(TrackMetadataField.musicalKey.rawValue) }
        if old.isCompilation != new.isCompilation { changed.insert(TrackMetadataField.isCompilation.rawValue) }
        if old.isGapless != new.isGapless { changed.insert(TrackMetadataField.isGapless.rawValue) }
        if old.sortTitle != new.sortTitle { changed.insert(TrackMetadataField.sortTitle.rawValue) }
        if old.sortArtist != new.sortArtist { changed.insert(TrackMetadataField.sortArtist.rawValue) }
        if old.sortAlbum != new.sortAlbum { changed.insert(TrackMetadataField.sortAlbum.rawValue) }
        if old.sortAlbumArtist != new.sortAlbumArtist { changed.insert(TrackMetadataField.sortAlbumArtist.rawValue) }
        if old.sortComposer != new.sortComposer { changed.insert(TrackMetadataField.sortComposer.rawValue) }
        if old.performers != new.performers { changed.insert(TrackMetadataField.performers.rawValue) }
        if old.moods != new.moods { changed.insert(TrackMetadataField.moods.rawValue) }
        if old.styles != new.styles { changed.insert(TrackMetadataField.styles.rawValue) }
        if old.musicBrainzTrackID != new.musicBrainzTrackID { changed.insert(TrackMetadataField.musicBrainzTrackID.rawValue) }
        if old.musicBrainzRecordingID != new.musicBrainzRecordingID { changed.insert(TrackMetadataField.musicBrainzRecordingID.rawValue) }
        if old.musicBrainzReleaseID != new.musicBrainzReleaseID { changed.insert(TrackMetadataField.musicBrainzReleaseID.rawValue) }
        if old.musicBrainzArtistID != new.musicBrainzArtistID { changed.insert(TrackMetadataField.musicBrainzArtistID.rawValue) }
        if old.discogsReleaseID != new.discogsReleaseID { changed.insert(TrackMetadataField.discogsReleaseID.rawValue) }
        if old.albumType != new.albumType { changed.insert(TrackMetadataField.albumType.rawValue) }

        return changed
    }

    // Convenience display accessors
    public var displayTitle: String {
        if !title.isEmpty { return title }
        return URL(fileURLWithPath: filePath).deletingPathExtension().lastPathComponent
    }

    public var primaryArtist: String {
        artists.first ?? ""
    }

    public var artistDisplay: String {
        artists.joined(separator: "; ")
    }

    /// The artist an album is filed under: its album artist tag when there is one. Without that tag, songs marked as
    /// part of a compilation belong to "Various Artists", and a guest ("A feat. B") doesn't move a song to another album.
    public var albumArtistDisplay: String {
        if !albumArtists.isEmpty {
            return albumArtists.joined(separator: "; ")
        }
        return isCompilation ? "Various Artists" : AlbumGrouper.withoutGuests(artistDisplay)
    }

    /// Who a play counts for in listening statistics: the album's artist, or the song's own artist on a compilation.
    public var creditedArtistDisplay: String {
        let filedUnder = albumArtistDisplay
        let own = AlbumGrouper.withoutGuests(artistDisplay)
        return !own.isEmpty && AlbumGrouper.isVariousArtists(filedUnder) ? own : filedUnder
    }

    public var genreDisplay: String {
        genres.joined(separator: "; ")
    }

    public var composerDisplay: String {
        composers.joined(separator: "; ")
    }

    public var conductorDisplay: String {
        conductors.joined(separator: "; ")
    }

    public var performerDisplay: String {
        performers.joined(separator: "; ")
    }

    public var effectiveDurationSeconds: Double {
        if let start = cueStartSeconds, let end = cueEndSeconds, end > start {
            return end - start
        }
        return durationSeconds
    }

    public var starRating: Double {
        Double(max(0, min(100, rating))) / 20.0
    }

    /// The codec name of WavPack files that were saved in its smaller, lossy mode.
    public static let lossyWavPackCodecName = "WavPack Hybrid (lossy)"

    /// Whether the file really holds every sample. The format alone is not enough: WavPack is usually
    /// lossless, but its hybrid files are not.
    public var isLosslessSource: Bool {
        isLossless || (format.isLossless && codecName != Self.lossyWavPackCodecName)
    }

    /// The bit depth to show for this file. MP3, AAC and similar formats store none, so it is `nil` for them.
    public var storedBitDepth: Int? {
        isLosslessSource && bitDepth > 0 ? bitDepth : nil
    }

    public var computedIsHiRes: Bool {
        isHiRes || format.isDSD || (isLossless && (sampleRate > 48000 || bitDepth > 16))
    }

    public var formatBadge: String {
        if format.isDSD {
            return DSDRate.name(sampleRate)
        }
        let khz = sampleRate % 1000 == 0 ? "\(sampleRate / 1000)" : String(format: "%.1f", Double(sampleRate) / 1000.0)
        if isLossless {
            return "\(format.displayName) \(bitDepth)/\(khz)"
        }
        if bitrateKbps > 0 {
            return "\(format.displayName) \(bitrateKbps)k"
        }
        return "\(format.displayName) \(khz)k"
    }

    public var hasLyrics: Bool {
        if !(lyricsPlain?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) ||
           !(lyricsSyncedLRC?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
            return true
        }
        return hasLyricsFlag == true
    }

    public var directoryPath: String {
        URL(fileURLWithPath: filePath).deletingLastPathComponent().path
    }
}

/// Lightweight covering row projection for virtualized 500k-track table rendering.
/// Contains only the minimal scalar fields required to paint table rows — zero waveform blobs,
/// zero lyrics, zero file paths, and zero JSON-encoded multi-value arrays in RAM.
public struct TrackRowSummary: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public let title: String
    public let artist: String
    public let album: String
    public let albumArtist: String
    public let genre: String
    public let year: Int?
    public let duration: Double
    public let trackNumber: Int?
    public let discNumber: Int?
    public let format: AudioFormat
    public let sampleRate: Int
    public let bitDepth: Int
    public let bitrateKbps: Int
    public let isLossless: Bool
    public let isHiRes: Bool
    public let isOffline: Bool
    public internal(set) var rating: Int
    public internal(set) var playCount: Int
    public internal(set) var loved: Bool
    public let isSkippedInAutomation: Bool
    public let dynamicRange: Int?
    public let spectralVerdict: String?
    public let albumType: String?
    public let resumePositionSeconds: Double?
    public let dateAdded: Date?
    public let composer: String
    public let work: String
    public let movement: String
    public let conductor: String
    public let replayGainTrackDb: Double?
    /// Where the file is, for dragging the row to the Finder. Empty when unknown.
    public internal(set) var filePath = ""
    public internal(set) var discTotal: Int?
    public internal(set) var movementNumber: Int?
    public internal(set) var replayGainAlbumDb: Double?
    public internal(set) var effectiveCutoffHz: Double?

    public init(
        id: UUID,
        title: String,
        artist: String,
        album: String,
        albumArtist: String,
        genre: String,
        year: Int? = nil,
        duration: Double = 0,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        format: AudioFormat = .unknown,
        sampleRate: Int = 44100,
        bitDepth: Int = 16,
        bitrateKbps: Int = 0,
        isLossless: Bool = false,
        isHiRes: Bool = false,
        isOffline: Bool = false,
        rating: Int = 0,
        playCount: Int = 0,
        loved: Bool = false,
        isSkippedInAutomation: Bool = false,
        dynamicRange: Int? = nil,
        spectralVerdict: String? = nil,
        albumType: String? = nil,
        resumePositionSeconds: Double? = nil,
        dateAdded: Date? = nil,
        composer: String = "",
        work: String = "",
        movement: String = "",
        conductor: String = "",
        replayGainTrackDb: Double? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.albumArtist = albumArtist
        self.genre = genre
        self.year = year
        self.duration = duration
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.format = format
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.bitrateKbps = bitrateKbps
        self.isLossless = isLossless
        self.isHiRes = isHiRes
        self.isOffline = isOffline
        self.rating = rating
        self.playCount = playCount
        self.loved = loved
        self.isSkippedInAutomation = isSkippedInAutomation
        self.dynamicRange = dynamicRange
        self.spectralVerdict = spectralVerdict
        self.albumType = albumType
        self.resumePositionSeconds = resumePositionSeconds
        self.dateAdded = dateAdded
        self.composer = composer
        self.work = work
        self.movement = movement
        self.conductor = conductor
        self.replayGainTrackDb = replayGainTrackDb
    }

    public init(track: Track) {
        self.id = track.id
        self.title = track.displayTitle
        self.artist = track.artistDisplay
        self.album = track.album
        self.albumArtist = track.albumArtistDisplay
        self.genre = track.genreDisplay
        self.year = track.year
        self.duration = track.effectiveDurationSeconds
        self.trackNumber = track.trackNumber
        self.discNumber = track.discNumber
        self.format = track.format
        self.sampleRate = track.sampleRate
        self.bitDepth = track.bitDepth
        self.bitrateKbps = track.bitrateKbps
        self.isLossless = track.isLossless || track.format.isLossless
        self.isHiRes = track.computedIsHiRes
        self.isOffline = track.isOffline
        self.rating = track.rating
        self.playCount = track.playCount
        self.loved = track.isLoved
        self.isSkippedInAutomation = track.isSkippedInAutomation
        self.dynamicRange = track.dynamicRangeDR
        self.spectralVerdict = track.spectralVerdict
        self.albumType = track.albumType
        self.resumePositionSeconds = track.resumePositionSeconds
        self.dateAdded = track.dateAdded
        self.composer = track.composerDisplay
        self.work = track.work ?? ""
        self.movement = track.movement ?? ""
        self.conductor = track.conductorDisplay
        self.replayGainTrackDb = track.replayGainTrackDb
        self.filePath = track.filePath
        self.discTotal = track.discTotal
        self.movementNumber = track.movementNumber
        self.replayGainAlbumDb = track.replayGainAlbumDb
        self.effectiveCutoffHz = track.effectiveCutoffHz
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, artist, album, albumArtist, genre, year, duration
        case trackNumber, discNumber, format, sampleRate, bitDepth, bitrateKbps
        case isLossless, isHiRes, isOffline, rating, playCount, loved, isSkippedInAutomation
        case dynamicRange, spectralVerdict, albumType, resumePositionSeconds
        case dateAdded, composer, work, movement, conductor, replayGainTrackDb
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        self.artist = try c.decode(String.self, forKey: .artist)
        self.album = try c.decode(String.self, forKey: .album)
        self.albumArtist = try c.decode(String.self, forKey: .albumArtist)
        self.genre = try c.decode(String.self, forKey: .genre)
        self.year = try c.decodeIfPresent(Int.self, forKey: .year)
        self.duration = try c.decodeIfPresent(Double.self, forKey: .duration) ?? 0
        self.trackNumber = try c.decodeIfPresent(Int.self, forKey: .trackNumber)
        self.discNumber = try c.decodeIfPresent(Int.self, forKey: .discNumber)
        self.format = try c.decodeIfPresent(AudioFormat.self, forKey: .format) ?? .unknown
        self.sampleRate = try c.decodeIfPresent(Int.self, forKey: .sampleRate) ?? 44100
        self.bitDepth = try c.decodeIfPresent(Int.self, forKey: .bitDepth) ?? 16
        self.bitrateKbps = try c.decodeIfPresent(Int.self, forKey: .bitrateKbps) ?? 0
        self.isLossless = try c.decodeIfPresent(Bool.self, forKey: .isLossless) ?? false
        self.isHiRes = try c.decodeIfPresent(Bool.self, forKey: .isHiRes) ?? false
        self.isOffline = try c.decodeIfPresent(Bool.self, forKey: .isOffline) ?? false
        self.rating = try c.decodeIfPresent(Int.self, forKey: .rating) ?? 0
        self.playCount = try c.decodeIfPresent(Int.self, forKey: .playCount) ?? 0
        self.loved = try c.decodeIfPresent(Bool.self, forKey: .loved) ?? false
        self.isSkippedInAutomation = try c.decodeIfPresent(Bool.self, forKey: .isSkippedInAutomation) ?? false
        self.dynamicRange = try c.decodeIfPresent(Int.self, forKey: .dynamicRange)
        self.spectralVerdict = try c.decodeIfPresent(String.self, forKey: .spectralVerdict)
        self.albumType = try c.decodeIfPresent(String.self, forKey: .albumType)
        self.resumePositionSeconds = try c.decodeIfPresent(Double.self, forKey: .resumePositionSeconds)
        self.dateAdded = try c.decodeIfPresent(Date.self, forKey: .dateAdded)
        self.composer = try c.decodeIfPresent(String.self, forKey: .composer) ?? ""
        self.work = try c.decodeIfPresent(String.self, forKey: .work) ?? ""
        self.movement = try c.decodeIfPresent(String.self, forKey: .movement) ?? ""
        self.conductor = try c.decodeIfPresent(String.self, forKey: .conductor) ?? ""
        self.replayGainTrackDb = try c.decodeIfPresent(Double.self, forKey: .replayGainTrackDb)
    }

    public var displayTitle: String { title }

    public var starRating: Double {
        Double(max(0, min(100, rating))) / 20.0
    }

    public var computedIsHiRes: Bool {
        isHiRes || format.isDSD || (isLossless && (sampleRate > 48000 || bitDepth > 16))
    }

    public var formatBadge: String {
        if format.isDSD {
            return DSDRate.name(sampleRate)
        }
        let khz = sampleRate % 1000 == 0 ? "\(sampleRate / 1000)" : String(format: "%.1f", Double(sampleRate) / 1000.0)
        if isLossless {
            return "\(format.displayName) \(bitDepth)/\(khz)"
        }
        if bitrateKbps > 0 {
            return "\(format.displayName) \(bitrateKbps)k"
        }
        return "\(format.displayName) \(khz)k"
    }
}

/// Quality filter applied to indexed SQLite album summary queries.
public enum AlbumQualityTier: String, Codable, CaseIterable, Sendable, Hashable {
    case all
    case lossless
    case hiRes
}

/// Filter specification for `LibraryDatabase.fetchAlbumSummaries(...)`.
public struct AlbumQueryFilter: Codable, Sendable, Hashable {
    public var quality: AlbumQualityTier
    public var releaseType: String?
    public var releaseTypes: Set<String>
    public var sourceID: UUID?
    public var genre: String?
    public var artist: String?
    public var includeOffline: Bool

    public init(
        quality: AlbumQualityTier = .all,
        releaseType: String? = nil,
        releaseTypes: Set<String> = [],
        sourceID: UUID? = nil,
        genre: String? = nil,
        artist: String? = nil,
        includeOffline: Bool = false
    ) {
        self.quality = quality
        self.releaseType = releaseType
        self.releaseTypes = releaseTypes
        self.sourceID = sourceID
        self.genre = genre
        self.artist = artist
        self.includeOffline = includeOffline
    }

    public static let all = AlbumQueryFilter()
    public static let lossless = AlbumQueryFilter(quality: .lossless)
    public static let hiRes = AlbumQueryFilter(quality: .hiRes)
}

/// Sort order for indexed SQLite album summary queries.
public enum AlbumSortOrder: String, Codable, CaseIterable, Sendable, Hashable {
    case albumArtist
    case albumTitle
    case yearNewest
    case yearOldest
    case dateAddedNewest
    case dateAddedOldest
    case trackCount
    case duration
}

/// Lightweight SQLite-aggregated album summary row for 50k–200k+ track Album Grid & Gallery scaling.
public struct AlbumSummaryRow: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let album: String
    public let albumArtist: String
    public let year: Int?
    public let trackCount: Int
    public let totalDuration: Double
    public let artworkHash: String?
    public let isLossless: Bool
    public let isHiRes: Bool
    public let releaseType: String
    public let dateAdded: Date
    public let maxSampleRate: Int
    public let maxBitDepth: Int
    public let representativeTrackID: UUID

    public init(
        id: String? = nil,
        album: String,
        albumArtist: String,
        year: Int? = nil,
        trackCount: Int,
        totalDuration: Double,
        artworkHash: String? = nil,
        isLossless: Bool = false,
        isHiRes: Bool = false,
        releaseType: String = "studio",
        dateAdded: Date = Date(timeIntervalSince1970: 0),
        maxSampleRate: Int = 44100,
        maxBitDepth: Int = 16,
        representativeTrackID: UUID
    ) {
        self.id = id ?? "\(albumArtist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())|\(album.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
        self.album = album
        self.albumArtist = albumArtist
        self.year = year
        self.trackCount = trackCount
        self.totalDuration = totalDuration
        self.artworkHash = artworkHash
        self.isLossless = isLossless
        self.isHiRes = isHiRes
        self.releaseType = releaseType
        self.dateAdded = dateAdded
        self.maxSampleRate = maxSampleRate
        self.maxBitDepth = maxBitDepth
        self.representativeTrackID = representativeTrackID
    }
}
