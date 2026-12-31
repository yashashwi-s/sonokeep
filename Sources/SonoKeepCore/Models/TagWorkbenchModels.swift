import Foundation

public enum TagWritePolicy: String, Codable, CaseIterable, Sendable, Hashable {
    case neverModifyFiles
    case canWriteTags
}

public enum TagField: String, Codable, CaseIterable, Sendable, Hashable {
    case title
    case artist
    case album
    case albumArtist
    case genre
    case composer
    case work
    case movement
    case movementNumber
    case movementTotal
    case conductor
    case performer
    case orchestra
    case trackNumber
    case trackTotal
    case discNumber
    case discTotal
    case year
    case originalYear
    case releaseDate
    case comment
    case grouping
    case copyright
    case isrc
    case barcode
    case catalogNumber
    case recordLabel
    case bpm
    case musicalKey
    case mood
    case style
    case sortTitle
    case sortArtist
    case sortAlbum
    case sortAlbumArtist
    case sortComposer
    case lyricsPlain
    case lyricsSynced
    case rating
    case playCount
    case compilation
    case custom
}

public struct TagDiffEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(trackID.uuidString)-\(field.rawValue)-\(customKey ?? "")" }
    public var trackID: UUID
    public var trackDisplayTitle: String
    public var filePath: String
    public var field: TagField
    public var customKey: String?
    public var oldValue: String
    public var newValue: String

    public init(
        trackID: UUID,
        trackDisplayTitle: String,
        filePath: String,
        field: TagField,
        customKey: String? = nil,
        oldValue: String,
        newValue: String
    ) {
        self.trackID = trackID
        self.trackDisplayTitle = trackDisplayTitle
        self.filePath = filePath
        self.field = field
        self.customKey = customKey
        self.oldValue = oldValue
        self.newValue = newValue
    }
}

public struct TagDiffPreview: Codable, Sendable, Hashable {
    public var operationName: String
    public var entries: [TagDiffEntry]
    public var affectedTrackCount: Int
    public var warnings: [String]

    public init(
        operationName: String,
        entries: [TagDiffEntry],
        affectedTrackCount: Int? = nil,
        warnings: [String] = []
    ) {
        self.operationName = operationName
        self.entries = entries
        self.affectedTrackCount = affectedTrackCount ?? Set(entries.map(\.trackID)).count
        self.warnings = warnings
    }
}

public struct TagSnapshot: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var transactionID: UUID
    public var trackID: UUID
    public var filePath: String
    public var createdAt: Date
    public var operationName: String
    public var previousTrack: Track
    /// Optional backup path to raw pre-edit audio tag bytes or sidecar snapshot.
    public var rawTagBackupPath: String?

    public init(
        id: UUID = UUID(),
        transactionID: UUID,
        trackID: UUID,
        filePath: String,
        createdAt: Date = Date(),
        operationName: String,
        previousTrack: Track,
        rawTagBackupPath: String? = nil
    ) {
        self.id = id
        self.transactionID = transactionID
        self.trackID = trackID
        self.filePath = filePath
        self.createdAt = createdAt
        self.operationName = operationName
        self.previousTrack = previousTrack
        self.rawTagBackupPath = rawTagBackupPath
    }
}

public struct TagEditTransaction: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var operationName: String
    public var createdAt: Date
    public var snapshots: [TagSnapshot]
    public var fileMoves: [FileMoveRecord]
    public var isRestored: Bool
    public var writePolicyAtCommit: TagWritePolicy
    public var modifiedFilesOnDisk: Bool

    public init(
        id: UUID = UUID(),
        operationName: String,
        createdAt: Date = Date(),
        snapshots: [TagSnapshot] = [],
        fileMoves: [FileMoveRecord] = [],
        isRestored: Bool = false,
        writePolicyAtCommit: TagWritePolicy = .canWriteTags,
        modifiedFilesOnDisk: Bool = true
    ) {
        self.id = id
        self.operationName = operationName
        self.createdAt = createdAt
        self.snapshots = snapshots
        self.fileMoves = fileMoves
        self.isRestored = isRestored
        self.writePolicyAtCommit = writePolicyAtCommit
        self.modifiedFilesOnDisk = modifiedFilesOnDisk
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case operationName
        case createdAt
        case snapshots
        case fileMoves
        case isRestored
        case writePolicyAtCommit
        case modifiedFilesOnDisk
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.operationName = try container.decode(String.self, forKey: .operationName)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.snapshots = try container.decodeIfPresent([TagSnapshot].self, forKey: .snapshots) ?? []
        self.fileMoves = try container.decodeIfPresent([FileMoveRecord].self, forKey: .fileMoves) ?? []
        self.isRestored = try container.decodeIfPresent(Bool.self, forKey: .isRestored) ?? false
        self.writePolicyAtCommit = try container.decodeIfPresent(TagWritePolicy.self, forKey: .writePolicyAtCommit) ?? .canWriteTags
        self.modifiedFilesOnDisk = try container.decodeIfPresent(Bool.self, forKey: .modifiedFilesOnDisk) ?? true
    }
}

public struct FileMoveRecord: Codable, Sendable, Hashable {
    public var trackID: UUID
    public var sourcePath: String
    public var destinationPath: String

    public init(trackID: UUID, sourcePath: String, destinationPath: String) {
        self.trackID = trackID
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
    }
}

public enum LibraryHealthIssueKind: String, Codable, CaseIterable, Sendable, Hashable {
    case missingArtwork
    case lowResArtwork
    case missingAlbumArtist
    case inconsistentAlbumNames
    case numberingGaps
    case mixedSampleRates
    case corruptOrTruncated
    case movedOrMissingFiles

    public var displayName: String {
        switch self {
        case .missingArtwork: return String(localized: "Missing Artwork")
        case .lowResArtwork: return String(localized: "Low-Resolution Covers")
        case .missingAlbumArtist: return String(localized: "Missing Album Artist")
        case .inconsistentAlbumNames: return String(localized: "Inconsistent Album Names")
        case .numberingGaps: return String(localized: "Track Numbering Gaps")
        case .mixedSampleRates: return String(localized: "Mixed Sample Rates in Album")
        case .corruptOrTruncated: return String(localized: "Corrupt or Truncated Files")
        case .movedOrMissingFiles: return String(localized: "Moved or Missing Files")
        }
    }
}

public enum IssueSeverity: String, Codable, Sendable, Hashable {
    case info
    case warning
    case critical
}

public struct LibraryHealthIssue: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var kind: LibraryHealthIssueKind
    public var severity: IssueSeverity
    public var title: String
    public var detail: String
    public var trackIDs: [UUID]
    public var suggestedFixDescription: String
    public var canAutoFix: Bool
    public var metadata: [String: String]

    public init(
        id: UUID = UUID(),
        kind: LibraryHealthIssueKind,
        severity: IssueSeverity,
        title: String,
        detail: String,
        trackIDs: [UUID],
        suggestedFixDescription: String,
        canAutoFix: Bool = true,
        metadata: [String: String] = [:]
    ) {
        self.id = id
        self.kind = kind
        self.severity = severity
        self.title = title
        self.detail = detail
        self.trackIDs = trackIDs
        self.suggestedFixDescription = suggestedFixDescription
        self.canAutoFix = canAutoFix
        self.metadata = metadata
    }
}

public struct LibraryHealthReport: Codable, Sendable, Hashable {
    public var generatedAt: Date
    public var scannedTrackCount: Int
    public var issues: [LibraryHealthIssue]
    public var healthScore: Int // 0...100

    public init(
        generatedAt: Date = Date(),
        scannedTrackCount: Int,
        issues: [LibraryHealthIssue],
        healthScore: Int
    ) {
        self.generatedAt = generatedAt
        self.scannedTrackCount = scannedTrackCount
        self.issues = issues
        self.healthScore = healthScore
    }
}

public enum DuplicateMatchMethod: String, Codable, CaseIterable, Sendable, Hashable {
    case exactHash
    case audioFingerprint
    case tags
}

public struct DuplicateGroup: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var method: DuplicateMatchMethod
    public var matchKey: String
    public var confidence: Double // 0...1
    public var trackIDs: [UUID]
    public var recommendedKeepTrackID: UUID
    public var qualityScores: [UUID: Double]
    public var reason: String

    public init(
        id: UUID = UUID(),
        method: DuplicateMatchMethod,
        matchKey: String,
        confidence: Double,
        trackIDs: [UUID],
        recommendedKeepTrackID: UUID,
        qualityScores: [UUID: Double],
        reason: String
    ) {
        self.id = id
        self.method = method
        self.matchKey = matchKey
        self.confidence = confidence
        self.trackIDs = trackIDs
        self.recommendedKeepTrackID = recommendedKeepTrackID
        self.qualityScores = qualityScores
        self.reason = reason
    }
}

public struct CueTrack: Codable, Sendable, Hashable, Identifiable {
    public var id: Int { number }
    public var number: Int
    public var title: String
    public var performer: String?
    public var songwriter: String?
    public var isrc: String?
    public var pregapSeconds: Double?
    public var index00Seconds: Double?
    public var index01Seconds: Double
    public var durationSeconds: Double?
    public var remFields: [String: String]

    public init(
        number: Int,
        title: String,
        performer: String? = nil,
        songwriter: String? = nil,
        isrc: String? = nil,
        pregapSeconds: Double? = nil,
        index00Seconds: Double? = nil,
        index01Seconds: Double,
        durationSeconds: Double? = nil,
        remFields: [String: String] = [:]
    ) {
        self.number = number
        self.title = title
        self.performer = performer
        self.songwriter = songwriter
        self.isrc = isrc
        self.pregapSeconds = pregapSeconds
        self.index00Seconds = index00Seconds
        self.index01Seconds = index01Seconds
        self.durationSeconds = durationSeconds
        self.remFields = remFields
    }
}

public struct CueSheet: Codable, Sendable, Hashable, Identifiable {
    public var id: String { sheetPath ?? audioFileName }
    public var sheetPath: String?
    public var audioFileName: String
    public var audioFileType: String
    public var albumTitle: String
    public var albumPerformer: String
    public var catalog: String?
    public var genre: String?
    public var date: String?
    public var discID: String?
    public var comment: String?
    public var remFields: [String: String]
    public var tracks: [CueTrack]

    public init(
        sheetPath: String? = nil,
        audioFileName: String,
        audioFileType: String = "WAVE",
        albumTitle: String = "",
        albumPerformer: String = "",
        catalog: String? = nil,
        genre: String? = nil,
        date: String? = nil,
        discID: String? = nil,
        comment: String? = nil,
        remFields: [String: String] = [:],
        tracks: [CueTrack] = []
    ) {
        self.sheetPath = sheetPath
        self.audioFileName = audioFileName
        self.audioFileType = audioFileType
        self.albumTitle = albumTitle
        self.albumPerformer = albumPerformer
        self.catalog = catalog
        self.genre = genre
        self.date = date
        self.discID = discID
        self.comment = comment
        self.remFields = remFields
        self.tracks = tracks
    }
}

public struct ConversionPreset: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var targetFormat: AudioFormat
    public var bitrateKbps: Int?
    public var flacCompressionLevel: Int?
    public var targetSampleRate: Int?
    public var preserveTags: Bool
    public var preserveArtwork: Bool

    public init(
        id: String,
        name: String,
        targetFormat: AudioFormat,
        bitrateKbps: Int? = nil,
        flacCompressionLevel: Int? = nil,
        targetSampleRate: Int? = nil,
        preserveTags: Bool = true,
        preserveArtwork: Bool = true
    ) {
        self.id = id
        self.name = name
        self.targetFormat = targetFormat
        self.bitrateKbps = bitrateKbps
        self.flacCompressionLevel = flacCompressionLevel
        self.targetSampleRate = targetSampleRate
        self.preserveTags = preserveTags
        self.preserveArtwork = preserveArtwork
    }

    #if MAC_APP_STORE
    public static let defaults: [ConversionPreset] = [
        ConversionPreset(id: "alac", name: String(localized: "ALAC Lossless (M4A)"), targetFormat: .alac),
        ConversionPreset(id: "wav", name: String(localized: "WAV Uncompressed"), targetFormat: .wav),
        ConversionPreset(id: "aiff", name: String(localized: "AIFF Uncompressed"), targetFormat: .aiff),
        ConversionPreset(id: "aac-256", name: "AAC 256 kbps (M4A)", targetFormat: .aac, bitrateKbps: 256)
    ]
    #else
    public static let defaults: [ConversionPreset] = [
        ConversionPreset(id: "flac-5", name: String(localized: "FLAC Lossless (Level 5)"), targetFormat: .flac, flacCompressionLevel: 5),
        ConversionPreset(id: "alac", name: String(localized: "ALAC Lossless (M4A)"), targetFormat: .alac),
        ConversionPreset(id: "wav", name: String(localized: "WAV Uncompressed"), targetFormat: .wav),
        ConversionPreset(id: "aiff", name: String(localized: "AIFF Uncompressed"), targetFormat: .aiff),
        ConversionPreset(id: "aac-256", name: "AAC 256 kbps (M4A)", targetFormat: .aac, bitrateKbps: 256),
        ConversionPreset(id: "mp3-320", name: "MP3 320 kbps CBR", targetFormat: .mp3, bitrateKbps: 320),
        ConversionPreset(id: "opus-192", name: "Opus 192 kbps", targetFormat: .opus, bitrateKbps: 192),
        ConversionPreset(id: "ogg-256", name: "Ogg Vorbis 256 kbps", targetFormat: .ogg, bitrateKbps: 256)
    ]
    #endif
}

public struct AutoTagCandidate: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var sourceName: String // "MusicBrainz", "Discogs", "AcoustID"
    public var confidence: Double // 0.0...1.0
    public var title: String?
    public var artists: [String]
    public var album: String?
    public var albumArtists: [String]
    public var genres: [String]
    public var year: Int?
    public var releaseDate: String?
    public var trackNumber: Int?
    public var trackTotal: Int?
    public var discNumber: Int?
    public var discTotal: Int?
    public var recordLabel: String?
    public var catalogNumber: String?
    public var barcode: String?
    public var isrc: String?
    public var musicBrainzRecordingID: String?
    public var musicBrainzReleaseID: String?
    public var musicBrainzArtistID: String?
    public var discogsReleaseID: String?
    public var coverArtURL: String?
    public var durationSeconds: Double?
    /// An official album, and not a single, a compilation or a concert. `nil` when the service doesn't say.
    public var isStudioAlbum: Bool?

    public init(
        id: UUID = UUID(),
        sourceName: String,
        confidence: Double,
        title: String? = nil,
        artists: [String] = [],
        album: String? = nil,
        albumArtists: [String] = [],
        genres: [String] = [],
        year: Int? = nil,
        releaseDate: String? = nil,
        trackNumber: Int? = nil,
        trackTotal: Int? = nil,
        discNumber: Int? = nil,
        discTotal: Int? = nil,
        recordLabel: String? = nil,
        catalogNumber: String? = nil,
        barcode: String? = nil,
        isrc: String? = nil,
        musicBrainzRecordingID: String? = nil,
        musicBrainzReleaseID: String? = nil,
        musicBrainzArtistID: String? = nil,
        discogsReleaseID: String? = nil,
        coverArtURL: String? = nil,
        durationSeconds: Double? = nil,
        isStudioAlbum: Bool? = nil
    ) {
        self.id = id
        self.sourceName = sourceName
        self.confidence = confidence
        self.title = title
        self.artists = artists
        self.album = album
        self.albumArtists = albumArtists
        self.genres = genres
        self.year = year
        self.releaseDate = releaseDate
        self.trackNumber = trackNumber
        self.trackTotal = trackTotal
        self.discNumber = discNumber
        self.discTotal = discTotal
        self.recordLabel = recordLabel
        self.catalogNumber = catalogNumber
        self.barcode = barcode
        self.isrc = isrc
        self.musicBrainzRecordingID = musicBrainzRecordingID
        self.musicBrainzReleaseID = musicBrainzReleaseID
        self.musicBrainzArtistID = musicBrainzArtistID
        self.discogsReleaseID = discogsReleaseID
        self.coverArtURL = coverArtURL
        self.durationSeconds = durationSeconds
        self.isStudioAlbum = isStudioAlbum
    }
}


// MARK: - Mp3tag-Style Reusable Tag Action Groups (Saved Multi-Step Pipelines)

public enum TagActionStepKind: String, Codable, CaseIterable, Sendable, Hashable {
    case trimAndNormalize
    case normalizeCase
    case regexReplace
    case splitArtistTitle
    case autoNumber
    case generateSortTags
    case formatField
    case cleanJunkComments
    case tagFromFilename
}

public struct TagActionStep: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var kind: TagActionStepKind
    public var isEnabled: Bool
    public var fields: [TagField]
    public var parameterA: String
    public var parameterB: String
    public var flag: Bool

    public init(
        id: UUID = UUID(),
        kind: TagActionStepKind,
        isEnabled: Bool = true,
        fields: [TagField] = [.title, .artist, .album, .albumArtist],
        parameterA: String = "",
        parameterB: String = "",
        flag: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.isEnabled = isEnabled
        self.fields = fields
        self.parameterA = parameterA
        self.parameterB = parameterB
        self.flag = flag
    }
}

public struct TagActionGroup: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var description: String
    public var steps: [TagActionStep]
    public var isBuiltIn: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        description: String = "",
        steps: [TagActionStep] = [],
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.steps = steps
        self.isBuiltIn = isBuiltIn
    }

    public static let builtIns: [TagActionGroup] = [
        TagActionGroup(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000301")!,
            name: String(localized: "Standard Album Cleanup"),
            description: String(localized: "Trim whitespace & NFC, smart title case, remove URL/ripping comments, generate sort tags"),
            steps: [
                TagActionStep(kind: .trimAndNormalize, fields: [.title, .artist, .album, .albumArtist, .genre]),
                TagActionStep(kind: .normalizeCase, fields: [.title, .album], parameterA: "titleCase"),
                TagActionStep(kind: .cleanJunkComments, fields: [.comment]),
                TagActionStep(kind: .generateSortTags, fields: [], flag: false)
            ],
            isBuiltIn: true
        ),
        TagActionGroup(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000302")!,
            name: String(localized: "New Download Hygiene"),
            description: String(localized: "Replace underscores with spaces, trim, split Artist - Title, auto-number tracks per disc"),
            steps: [
                TagActionStep(kind: .regexReplace, fields: [.title, .artist, .album], parameterA: "_", parameterB: " "),
                TagActionStep(kind: .trimAndNormalize, fields: [.title, .artist, .album, .albumArtist]),
                TagActionStep(kind: .splitArtistTitle, fields: [.title], parameterA: " - "),
                TagActionStep(kind: .autoNumber, fields: [], parameterA: "1", flag: true)
            ],
            isBuiltIn: true
        ),
        TagActionGroup(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000303")!,
            name: String(localized: "Classical Cataloging"),
            description: String(localized: "Trim classical fields, invert composer/artist sort tags (Last, First), format Work - Movement"),
            steps: [
                TagActionStep(kind: .trimAndNormalize, fields: [.title, .composer, .work, .movement, .conductor, .orchestra]),
                TagActionStep(kind: .generateSortTags, fields: [], flag: true)
            ],
            isBuiltIn: true
        ),
        TagActionGroup(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000304")!,
            name: String(localized: "Fill Album Artist & Sort"),
            description: String(localized: "Copy primary artist into empty album artist and populate sort tags"),
            steps: [
                TagActionStep(kind: .formatField, fields: [.albumArtist], parameterA: "%artist%"),
                TagActionStep(kind: .generateSortTags, fields: [], flag: false)
            ],
            isBuiltIn: true
        )
    ]
}

// MARK: - Raw Extended Binary Tag Frame (Mp3tag / foobar2000 Extended Tags Inspector)

public struct RawTagFrame: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(container.rawValue)|\(frameID)|\(description)|\(value.prefix(64))" }
    public var container: TagContainerType
    public var frameID: String
    public var description: String
    public var value: String
    public var byteSize: Int

    public init(
        container: TagContainerType,
        frameID: String,
        description: String = "",
        value: String,
        byteSize: Int = 0
    ) {
        self.container = container
        self.frameID = frameID
        self.description = description
        self.value = value
        self.byteSize = byteSize
    }
}
