import Foundation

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
        "flac", "alac", "mp3", "aac", "m4a", "wav", "aiff", "aif",
        "dsf", "dff", "ogg", "opus", "wv", "ape"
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
        let noun = count == 1 ? "file" : "files"
        return "Skipped \(count) WMA \(noun). WMA playback is not supported in the Mac App Store build."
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

public struct SyncedLyricLine: Codable, Sendable, Hashable, Identifiable {
    public var id: Double { timestampSeconds }
    public var timestampSeconds: Double
    public var text: String

    public init(timestampSeconds: Double, text: String) {
        self.timestampSeconds = timestampSeconds
        self.text = text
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
        var lines: [SyncedLyricLine] = []
        let pattern = #"\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        for rawLine in syncedLRC.components(separatedBy: .newlines) {
            let nsLine = rawLine as NSString
            let matches = regex.matches(in: rawLine, range: NSRange(location: 0, length: nsLine.length))
            guard !matches.isEmpty else { continue }
            let lastEnd = matches.last!.range.location + matches.last!.range.length
            let text = nsLine.substring(from: lastEnd).trimmingCharacters(in: .whitespaces)
            for match in matches {
                let min = Double(nsLine.substring(with: match.range(at: 1))) ?? 0
                let sec = Double(nsLine.substring(with: match.range(at: 2))) ?? 0
                var frac: Double = 0
                if match.range(at: 3).location != NSNotFound {
                    let fracStr = nsLine.substring(with: match.range(at: 3))
                    let divisor = pow(10.0, Double(fracStr.count))
                    frac = (Double(fracStr) ?? 0) / divisor
                }
                lines.append(SyncedLyricLine(timestampSeconds: min * 60 + sec + frac, text: text))
            }
        }
        return lines.sorted { $0.timestampSeconds < $1.timestampSeconds }
    }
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

    // Play stats & ratings (0...100 where 20 = 1 star, 100 = 5 stars)
    public var rating: Int
    public var playCount: Int
    public var skipCount: Int
    public var lastPlayed: Date?
    public var isLoved: Bool

    // Schema v4 spectral analysis, resume position & release classification
    public var spectralVerdict: String?
    public var effectiveCutoffHz: Double?
    public var resumePositionSeconds: Double?
    public var albumType: String?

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
        hasLyricsFlag: Bool? = nil,
        spectralVerdict: String? = nil,
        effectiveCutoffHz: Double? = nil,
        resumePositionSeconds: Double? = nil,
        albumType: String? = nil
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
        self.hasLyricsFlag = hasLyricsFlag
        self.spectralVerdict = spectralVerdict
        self.effectiveCutoffHz = effectiveCutoffHz
        self.resumePositionSeconds = resumePositionSeconds
        self.albumType = albumType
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

    public var albumArtistDisplay: String {
        if !albumArtists.isEmpty {
            return albumArtists.joined(separator: "; ")
        }
        return artistDisplay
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

    public var computedIsHiRes: Bool {
        isHiRes || format.isDSD || (isLossless && (sampleRate > 48000 || bitDepth > 16))
    }

    public var formatBadge: String {
        if format.isDSD {
            let mult = max(64, sampleRate / 44100)
            return "DSD\(mult)"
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
    public let rating: Int
    public let playCount: Int
    public let loved: Bool
    public let dynamicRange: Int?
    public let spectralVerdict: String?
    public let albumType: String?
    public let resumePositionSeconds: Double?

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
        dynamicRange: Int? = nil,
        spectralVerdict: String? = nil,
        albumType: String? = nil,
        resumePositionSeconds: Double? = nil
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
        self.dynamicRange = dynamicRange
        self.spectralVerdict = spectralVerdict
        self.albumType = albumType
        self.resumePositionSeconds = resumePositionSeconds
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
        self.dynamicRange = track.dynamicRangeDR
        self.spectralVerdict = track.spectralVerdict
        self.albumType = track.albumType
        self.resumePositionSeconds = track.resumePositionSeconds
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
            let mult = max(64, sampleRate / 44100)
            return "DSD\(mult)"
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
