#if os(macOS)
import AudioToolbox
import Foundation
import SonoKeepCore
import SonoKeepMetadata

/// Final verification verdict for a ripped album (from AccurateRip lookup or offline rip log).
public enum RipVerificationOutcome: Codable, Sendable, Hashable {
    /// Every verified track matched AccurateRip with at least `confidence` matching submissions.
    case accurate(confidence: Int)
    /// The album's disc ID was not found in AccurateRip (or no tracks had AccurateRip entries).
    case notInDatabase
    /// One or more 1-based track numbers failed AccurateRip verification against known pressings.
    case mismatch(tracks: [Int])
    /// Local AccurateRip CRCs were computed offline without network lookup (user did not opt in).
    case localChecksumsOnly
}

/// AccurateRip Disc ID tuple computed strictly from Red Book CD-DA track lengths (zero metadata/PII).
public struct AccurateRipDiscID: Codable, Sendable, Hashable {
    public let trackCount: Int
    public let discID1: UInt32
    public let discID2: UInt32
    public let cddbDiscID: UInt32
    public let trackSectorOffsets: [UInt32]
    public let leadOutSectorOffset: UInt32

    public var discID1Hex: String { String(format: "%08x", discID1) }
    public var discID2Hex: String { String(format: "%08x", discID2) }
    public var cddbDiscIDHex: String { String(format: "%08x", cddbDiscID) }

    /// Standard AccurateRip database lookup path (`<d1[-1]>/<d1[-2]>/<d1[-3]>/dBAR-NNN-dddddddd-dddddddd-dddddddd.bin`).
    public var databaseRelativePath: String {
        let d1 = discID1Hex
        let chars = Array(d1)
        let c1 = String(chars[chars.count - 1])
        let c2 = String(chars[chars.count - 2])
        let c3 = String(chars[chars.count - 3])
        let fileName = String(
            format: "dBAR-%03d-%08x-%08x-%08x.bin",
            trackCount,
            discID1,
            discID2,
            cddbDiscID
        )
        return "\(c1)/\(c2)/\(c3)/\(fileName)"
    }

    public init(
        trackCount: Int,
        discID1: UInt32,
        discID2: UInt32,
        cddbDiscID: UInt32,
        trackSectorOffsets: [UInt32],
        leadOutSectorOffset: UInt32
    ) {
        self.trackCount = trackCount
        self.discID1 = discID1
        self.discID2 = discID2
        self.cddbDiscID = cddbDiscID
        self.trackSectorOffsets = trackSectorOffsets
        self.leadOutSectorOffset = leadOutSectorOffset
    }
}

/// AccurateRip v1 and v2 checksums computed directly from a single decoded lossless CD-DA track.
public struct TrackAccurateRipChecksum: Codable, Sendable, Hashable {
    public let trackNumber: Int
    public let fileURL: URL?
    public let totalStereoFrames: Int64
    public let sectorLength: UInt32
    public let crcV1: UInt32
    public let crcV2: UInt32
    public let isRedBookCDDA: Bool

    public var crcV1Hex: String { String(format: "%08x", crcV1) }
    public var crcV2Hex: String { String(format: "%08x", crcV2) }

    public init(
        trackNumber: Int,
        fileURL: URL? = nil,
        totalStereoFrames: Int64,
        sectorLength: UInt32,
        crcV1: UInt32,
        crcV2: UInt32,
        isRedBookCDDA: Bool = true
    ) {
        self.trackNumber = trackNumber
        self.fileURL = fileURL
        self.totalStereoFrames = totalStereoFrames
        self.sectorLength = sectorLength
        self.crcV1 = crcV1
        self.crcV2 = crcV2
        self.isRedBookCDDA = isRedBookCDDA
    }
}

/// One pressing entry decoded from an AccurateRip binary `dBAR-*.bin` response.
public struct AccurateRipPressing: Codable, Sendable, Hashable {
    public struct TrackEntry: Codable, Sendable, Hashable {
        public let confidence: Int
        public let crc: UInt32
        public let frame450CRC: UInt32

        public init(confidence: Int, crc: UInt32, frame450CRC: UInt32) {
            self.confidence = confidence
            self.crc = crc
            self.frame450CRC = frame450CRC
        }
    }

    public let trackCount: Int
    public let discID1: UInt32
    public let discID2: UInt32
    public let cddbDiscID: UInt32
    public let tracks: [TrackEntry]

    public init(
        trackCount: Int,
        discID1: UInt32,
        discID2: UInt32,
        cddbDiscID: UInt32,
        tracks: [TrackEntry]
    ) {
        self.trackCount = trackCount
        self.discID1 = discID1
        self.discID2 = discID2
        self.cddbDiscID = cddbDiscID
        self.tracks = tracks
    }
}

/// Per-track verification result combining computed local CRCs with AccurateRip database matching.
public struct TrackVerificationDetail: Codable, Sendable, Hashable {
    public let trackNumber: Int
    public let checksum: TrackAccurateRipChecksum
    public let matchedConfidence: Int?
    public let matchedVersion: Int?
    public let isMatched: Bool

    public init(
        trackNumber: Int,
        checksum: TrackAccurateRipChecksum,
        matchedConfidence: Int?,
        matchedVersion: Int?,
        isMatched: Bool
    ) {
        self.trackNumber = trackNumber
        self.checksum = checksum
        self.matchedConfidence = matchedConfidence
        self.matchedVersion = matchedVersion
        self.isMatched = isMatched
    }
}

/// Full report returned by `RipVerificationService.verifyAlbum`.
public struct AlbumRipVerificationReport: Codable, Sendable, Hashable {
    public let outcome: RipVerificationOutcome
    public let discID: AccurateRipDiscID
    public let trackDetails: [TrackVerificationDetail]
    public let matchedPressingCount: Int
    public let usedNetworkLookup: Bool
    public let parsedLog: ParsedRipLog?

    public init(
        outcome: RipVerificationOutcome,
        discID: AccurateRipDiscID,
        trackDetails: [TrackVerificationDetail],
        matchedPressingCount: Int,
        usedNetworkLookup: Bool,
        parsedLog: ParsedRipLog? = nil
    ) {
        self.outcome = outcome
        self.discID = discID
        self.trackDetails = trackDetails
        self.matchedPressingCount = matchedPressingCount
        self.usedNetworkLookup = usedNetworkLookup
        self.parsedLog = parsedLog
    }
}

// MARK: - Offline EAC & XLD Rip Log Models

public enum RipLogToolKind: String, Codable, CaseIterable, Sendable, Hashable {
    case eac
    case xld
    case unknown

    public var displayName: String {
        switch self {
        case .eac: return "Exact Audio Copy (EAC)"
        case .xld: return "X Lossless Decoder (XLD)"
        case .unknown: return String(localized: "Unknown Rip Log")
        }
    }
}

public enum RipLogTrackAccurateRipState: Codable, Sendable, Hashable {
    case accurate(confidence: Int, version: Int?)
    case mismatch(confidence: Int?)
    case notInDatabase
    case unknown
}

public struct RipLogTrackEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: Int { trackNumber }
    public let trackNumber: Int
    public let testCRC: String?
    public let copyCRC: String?
    public let crcMatched: Bool?
    public let trackQualityPercent: Double?
    public let accurateRipState: RipLogTrackAccurateRipState
    public let accurateRipCRC: String?
    public let rawStatusLines: [String]

    public init(
        trackNumber: Int,
        testCRC: String? = nil,
        copyCRC: String? = nil,
        crcMatched: Bool? = nil,
        trackQualityPercent: Double? = nil,
        accurateRipState: RipLogTrackAccurateRipState = .unknown,
        accurateRipCRC: String? = nil,
        rawStatusLines: [String] = []
    ) {
        self.trackNumber = trackNumber
        self.testCRC = testCRC
        self.copyCRC = copyCRC
        self.crcMatched = crcMatched
        self.trackQualityPercent = trackQualityPercent
        self.accurateRipState = accurateRipState
        self.accurateRipCRC = accurateRipCRC
        self.rawStatusLines = rawStatusLines
    }
}

public struct ParsedRipLog: Codable, Sendable, Hashable {
    public let tool: RipLogToolKind
    public let toolVersion: String?
    public let albumTitle: String?
    public let driveModel: String?
    public let readMode: String?
    public let accurateRipSummary: String?
    public let tracks: [RipLogTrackEntry]
    public let outcome: RipVerificationOutcome
    public let hasNoErrorsFooter: Bool
    public let sourceFileName: String?

    public var isCleanSecureRip: Bool {
        if case .accurate = outcome {
            return true
        }
        let allCRCsMatch = !tracks.isEmpty && tracks.allSatisfy { $0.crcMatched != false }
        return hasNoErrorsFooter && allCRCsMatch
    }

    public init(
        tool: RipLogToolKind,
        toolVersion: String? = nil,
        albumTitle: String? = nil,
        driveModel: String? = nil,
        readMode: String? = nil,
        accurateRipSummary: String? = nil,
        tracks: [RipLogTrackEntry],
        outcome: RipVerificationOutcome,
        hasNoErrorsFooter: Bool,
        sourceFileName: String? = nil
    ) {
        self.tool = tool
        self.toolVersion = toolVersion
        self.albumTitle = albumTitle
        self.driveModel = driveModel
        self.readMode = readMode
        self.accurateRipSummary = accurateRipSummary
        self.tracks = tracks
        self.outcome = outcome
        self.hasNoErrorsFooter = hasNoErrorsFooter
        self.sourceFileName = sourceFileName
    }
}

// MARK: - Opt-In Rip Verification Service (Zero CD Ripping, 100% Sandbox Safe)

/// Standalone opt-in AccurateRip v1/v2 album rip verifier and offline EAC/XLD `.log` parser.
/// Decodes lossless album tracks natively via Apple `AudioToolbox` (`ExtAudioFile`), never spawns external
/// tools or CD ripping binaries, and only contacts AccurateRip when the caller explicitly opts in.
public final class RipVerificationService: Sendable {
    public static let redBookSampleRate: Double = 44_100.0
    public static let redBookChannels: Int = 2
    public static let redBookBitDepth: Int = 16
    public static let framesPerCDSector: Int = 588
    public static let boundarySkipSectors: Int = 5
    public static let defaultAccurateRipBaseURL = URL(string: "http://www.accuraterip.com/accuraterip")!
    public static let supportedLosslessExtensions: Set<String> = ["flac", "alac", "m4a", "wav", "wave", "aif", "aiff", "aifc"]

    private let httpClient: HTTPClientProtocol
    private let accurateRipBaseURL: URL

    public init(
        httpClient: HTTPClientProtocol = URLSessionHTTPClient(),
        accurateRipBaseURL: URL = defaultAccurateRipBaseURL
    ) {
        self.httpClient = httpClient
        self.accurateRipBaseURL = accurateRipBaseURL
    }

    // MARK: - Album Verification

    /// Computes AccurateRip v1/v2 CRCs for ordered lossless album tracks and, ONLY when
    /// `optInToNetworkLookup == true`, queries AccurateRip using disc ID + checksums only.
    public func verifyAlbum(
        trackURLs: [URL],
        optInToNetworkLookup: Bool = false,
        pregapSectors: UInt32 = 0,
        ripLogURL: URL? = nil
    ) async throws -> AlbumRipVerificationReport {
        guard !trackURLs.isEmpty else {
            throw SonoKeepError.invalidExpression(String(localized: "At least one lossless audio track is required for rip verification"))
        }

        let parsedLog: ParsedRipLog? = try ripLogURL.map { try parseRipLog(at: $0) }
        var checksums: [TrackAccurateRipChecksum] = []
        checksums.reserveCapacity(trackURLs.count)

        for (idx, url) in trackURLs.enumerated() {
            let checksum = try computeTrackChecksum(
                at: url,
                trackNumber: idx + 1,
                isFirstTrack: idx == 0,
                isLastTrack: idx == trackURLs.count - 1
            )
            checksums.append(checksum)
        }

        let discID = Self.computeDiscID(
            trackSectorLengths: checksums.map(\.sectorLength),
            pregapSectors: pregapSectors
        )

        guard optInToNetworkLookup else {
            let details = checksums.map {
                TrackVerificationDetail(
                    trackNumber: $0.trackNumber,
                    checksum: $0,
                    matchedConfidence: nil,
                    matchedVersion: nil,
                    isMatched: false
                )
            }
            return AlbumRipVerificationReport(
                outcome: .localChecksumsOnly,
                discID: discID,
                trackDetails: details,
                matchedPressingCount: 0,
                usedNetworkLookup: false,
                parsedLog: parsedLog
            )
        }

        let lookupURL = accurateRipBaseURL.appendingPathComponent(discID.databaseRelativePath)
        let response = try await httpClient.get(
            url: lookupURL,
            headers: ["User-Agent": SonoKeepUserAgent.value]
        )

        if response.statusCode == 404 {
            let details = checksums.map {
                TrackVerificationDetail(
                    trackNumber: $0.trackNumber,
                    checksum: $0,
                    matchedConfidence: nil,
                    matchedVersion: nil,
                    isMatched: false
                )
            }
            return AlbumRipVerificationReport(
                outcome: .notInDatabase,
                discID: discID,
                trackDetails: details,
                matchedPressingCount: 0,
                usedNetworkLookup: true,
                parsedLog: parsedLog
            )
        }

        guard response.isSuccess else {
            throw SonoKeepError.networkError("AccurateRip database lookup failed with HTTP \(response.statusCode)")
        }

        // The address is not encrypted, so the login page of a hotel or a train can answer instead.
        if let first = response.data.first, Int(first) != trackURLs.count {
            throw SonoKeepError.networkError("Failed to decode the AccurateRip answer")
        }
        let pressings = try Self.parseAccurateRipBinaryResponse(response.data)
        return Self.matchChecksums(
            checksums,
            discID: discID,
            against: pressings,
            usedNetworkLookup: true,
            parsedLog: parsedLog
        )
    }

    // MARK: - AccurateRip v1 & v2 CRC Calculation

    /// FLAC and Apple Lossless report 0 bits and keep the depth of the source in the format flags.
    private static func has16Bits(_ format: AudioStreamBasicDescription) -> Bool {
        if format.mFormatID == kAudioFormatLinearPCM { return format.mBitsPerChannel == 16 }
        return format.mFormatFlags == kAppleLosslessFormatFlag_16BitSourceData || format.mFormatFlags == 0
    }

    /// Decodes a lossless audio file (FLAC/ALAC/WAV/AIFF) via native Apple `ExtAudioFile` into
    /// interleaved 16-bit 44.1kHz stereo PCM and computes both AccurateRip v1 and v2 CRCs.
    public func computeTrackChecksum(
        at url: URL,
        trackNumber: Int,
        isFirstTrack: Bool,
        isLastTrack: Bool
    ) throws -> TrackAccurateRipChecksum {
        let standardized = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardized.path) else {
            throw SonoKeepError.fileNotFound(standardized.path)
        }

        let ext = standardized.pathExtension.lowercased()
        guard Self.supportedLosslessExtensions.contains(ext) else {
            throw SonoKeepError.unsupportedFormat(
                String(localized: "AccurateRip verification supports lossless FLAC/ALAC/WAV/AIFF tracks (got .\(ext))")
            )
        }

        let (song, openStatus) = CoreAudioSongFile.open(standardized)
        guard let song else {
            throw SonoKeepError.unsupportedFormat("Unable to decode \(standardized.lastPathComponent) via CoreAudio")
        }
        defer { song.close() }
        let extFile = song.ext

        var fileASBD = AudioStreamBasicDescription()
        var propSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let getFmtStatus = ExtAudioFileGetProperty(extFile, kExtAudioFileProperty_FileDataFormat, &propSize, &fileASBD)
        guard getFmtStatus == noErr, fileASBD.mSampleRate > 0, fileASBD.mChannelsPerFrame > 0 else {
            throw SonoKeepError.corruptFile(String(localized: "Invalid audio format in \(standardized.lastPathComponent)"))
        }

        // Verify track is lossless (or PCM)
        let isSupportedCodec = fileASBD.mFormatID == kAudioFormatLinearPCM
            || fileASBD.mFormatID == kAudioFormatFLAC
            || fileASBD.mFormatID == kAudioFormatAppleLossless
        guard isSupportedCodec else {
            throw SonoKeepError.unsupportedFormat(
                String(localized: "AccurateRip requires lossless PCM/FLAC/ALAC audio (\(standardized.lastPathComponent))")
            )
        }

        let isRedBook = Int(clamped: fileASBD.mSampleRate.rounded()) == Int(Self.redBookSampleRate)
            && Int(fileASBD.mChannelsPerFrame) == Self.redBookChannels
            && Self.has16Bits(fileASBD)

        // Configure client format as interleaved signed 16-bit little-endian stereo PCM
        var clientASBD = AudioStreamBasicDescription(
            mSampleRate: fileASBD.mSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        let setFmtStatus = ExtAudioFileSetProperty(
            extFile,
            kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &clientASBD
        )
        guard setFmtStatus == noErr else {
            throw SonoKeepError.audioEngineError("Failed to configure 16-bit stereo PCM client format")
        }

        // Read all decoded stereo Int16 samples
        let chunkFrames: UInt32 = 16_384
        var chunkBuffer = [Int16](repeating: 0, count: Int(chunkFrames) * 2)
        var allSamples: [Int16] = []

        var fileLengthFrames: Int64 = 0
        var lenSize = UInt32(MemoryLayout<Int64>.size)
        if ExtAudioFileGetProperty(extFile, kExtAudioFileProperty_FileLengthFrames, &lenSize, &fileLengthFrames) == noErr,
           fileLengthFrames > 0,
           fileLengthFrames < 250_000_000 {
            allSamples.reserveCapacity(Int(fileLengthFrames) * 2)
        }

        while true {
            var framesToRead = chunkFrames
            let readStatus: OSStatus = chunkBuffer.withUnsafeMutableBytes { rawBuf in
                var abl = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 2,
                        mDataByteSize: UInt32(rawBuf.count),
                        mData: rawBuf.baseAddress
                    )
                )
                return ExtAudioFileRead(extFile, &framesToRead, &abl)
            }
            guard readStatus == noErr else {
                throw SonoKeepError.audioEngineError("CoreAudio decode failed while reading \(standardized.lastPathComponent)")
            }
            if framesToRead == 0 {
                break
            }
            allSamples.append(contentsOf: chunkBuffer[0 ..< (Int(framesToRead) * 2)])
        }

        let (v1, v2) = Self.computeAccurateRipCRCs(
            interleavedStereoInt16: allSamples,
            isFirstTrack: isFirstTrack,
            isLastTrack: isLastTrack
        )
        let totalFrames = Int64(allSamples.count / 2)
        let sectors = UInt32(max(1, (Int(totalFrames) + Self.framesPerCDSector - 1) / Self.framesPerCDSector))

        return TrackAccurateRipChecksum(
            trackNumber: trackNumber,
            fileURL: standardized,
            totalStereoFrames: totalFrames,
            sectorLength: sectors,
            crcV1: v1,
            crcV2: v2,
            isRedBookCDDA: isRedBook
        )
    }

    /// Pure AccurateRip v1 & v2 CRC calculation over interleaved 16-bit signed stereo PCM samples (`[L0, R0, L1, R1, ...]`).
    ///
    /// Follows the AccurateRip specification:
    /// - Packs each stereo frame as `UInt32(UInt16(bitPattern: left)) | (UInt32(UInt16(bitPattern: right)) << 16)`.
    /// - Skips the first `5 * 588 - 1` (2939) frames on track 1 (when track length exceeds boundary skip) and
    ///   the final `5 * 588` (2940) frames on the last track.
    /// - `v1`: wrapping 32-bit sum of `sample32 * (frameIndex + 1)`.
    /// - `v2`: wrapping 32-bit sum of `(hi32 + lo32)` of 64-bit `UInt64(sample32) * UInt64(frameIndex + 1)`.
    public static func computeAccurateRipCRCs(
        interleavedStereoInt16 samples: [Int16],
        isFirstTrack: Bool,
        isLastTrack: Bool
    ) -> (crcV1: UInt32, crcV2: UInt32) {
        let totalFrames = samples.count / 2
        guard totalFrames > 0 else { return (0, 0) }

        let boundaryFrames = boundarySkipSectors * framesPerCDSector // 2940
        let startFrame: Int
        let endFrame: Int

        if isFirstTrack && isLastTrack {
            if totalFrames > (boundaryFrames * 2) {
                startFrame = boundaryFrames - 1
                endFrame = totalFrames - boundaryFrames
            } else {
                startFrame = 0
                endFrame = totalFrames
            }
        } else if isFirstTrack {
            startFrame = totalFrames > boundaryFrames ? (boundaryFrames - 1) : 0
            endFrame = totalFrames
        } else if isLastTrack {
            startFrame = 0
            endFrame = totalFrames > boundaryFrames ? (totalFrames - boundaryFrames) : totalFrames
        } else {
            startFrame = 0
            endFrame = totalFrames
        }

        guard startFrame < endFrame else { return (0, 0) }

        var crcV1: UInt32 = 0
        var crcV2: UInt32 = 0

        samples.withUnsafeBufferPointer { buf in
            for frameIndex in startFrame..<endFrame {
                let left = UInt32(UInt16(bitPattern: buf[frameIndex * 2]))
                let right = UInt32(UInt16(bitPattern: buf[frameIndex * 2 + 1]))
                let sample32: UInt32 = left | (right << 16)
                let multiplier64 = UInt64(frameIndex + 1)

                crcV1 = crcV1 &+ (sample32 &* UInt32(truncatingIfNeeded: multiplier64))

                let product64 = UInt64(sample32) &* multiplier64
                let lo32 = UInt32(truncatingIfNeeded: product64 & 0xFFFF_FFFF)
                let hi32 = UInt32(truncatingIfNeeded: product64 >> 32)
                crcV2 = crcV2 &+ lo32 &+ hi32
            }
        }

        return (crcV1, crcV2)
    }

    // MARK: - AccurateRip Disc ID & Binary Response Parsing

    /// Computes AccurateRip `discID1`, `discID2`, and `cddbDiscID` from track lengths in CD sectors (588 frames = 1 sector).
    public static func computeDiscID(
        trackSectorLengths: [UInt32],
        pregapSectors: UInt32 = 0
    ) -> AccurateRipDiscID {
        let trackCount = trackSectorLengths.count
        var offsets: [UInt32] = []
        offsets.reserveCapacity(trackCount)

        var runningOffset: UInt32 = pregapSectors
        var discID1: UInt32 = 0
        var discID2: UInt32 = 0

        for (idx, length) in trackSectorLengths.enumerated() {
            offsets.append(runningOffset)
            discID1 = discID1 &+ runningOffset
            let factor = UInt32(idx + 1)
            discID2 = discID2 &+ (max(1, runningOffset) &* factor)
            runningOffset = runningOffset &+ length
        }

        // Include lead-out offset in discID1 and discID2
        let leadOut = runningOffset
        discID1 = discID1 &+ leadOut
        discID2 = discID2 &+ (max(1, leadOut) &* UInt32(trackCount + 1))

        // Standard CDDB / FreeDB Disc ID calculation (150-sector standard Red Book lead-in)
        let cddbLeadIn: UInt32 = 150
        var digitSum: UInt32 = 0
        for offset in offsets {
            let seconds = (offset + cddbLeadIn) / 75
            digitSum += sumOfDecimalDigits(seconds)
        }
        let firstSec = ((offsets.first ?? 0) + cddbLeadIn) / 75
        let leadOutSec = (leadOut + cddbLeadIn) / 75
        let totalSeconds = leadOutSec >= firstSec ? (leadOutSec - firstSec) : 0
        let cddbDiscID: UInt32 = ((digitSum % 255) << 24)
            | ((totalSeconds & 0xFFFF) << 8)
            | (UInt32(trackCount) & 0xFF)

        return AccurateRipDiscID(
            trackCount: trackCount,
            discID1: discID1,
            discID2: discID2,
            cddbDiscID: cddbDiscID,
            trackSectorOffsets: offsets,
            leadOutSectorOffset: leadOut
        )
    }

    /// Parses an AccurateRip binary `dBAR-*.bin` response containing one or more disc pressings.
    public static func parseAccurateRipBinaryResponse(_ data: Data) throws -> [AccurateRipPressing] {
        guard !data.isEmpty else { return [] }
        var offset = 0
        var pressings: [AccurateRipPressing] = []

        while offset < data.count {
            guard offset + 13 <= data.count else {
                throw SonoKeepError.tagParseFailure("Truncated AccurateRip binary header at offset \(offset)")
            }
            let trackCount = Int(data[data.startIndex + offset])
            offset += 1
            let discID1 = readUInt32LE(data, at: offset)
            offset += 4
            let discID2 = readUInt32LE(data, at: offset)
            offset += 4
            let cddbDiscID = readUInt32LE(data, at: offset)
            offset += 4

            let entriesByteSize = trackCount * 9
            guard offset + entriesByteSize <= data.count else {
                throw SonoKeepError.tagParseFailure("Truncated AccurateRip track entries at offset \(offset)")
            }

            var tracks: [AccurateRipPressing.TrackEntry] = []
            tracks.reserveCapacity(trackCount)
            for _ in 0..<trackCount {
                let confidence = Int(data[data.startIndex + offset])
                offset += 1
                let crc = readUInt32LE(data, at: offset)
                offset += 4
                let frame450 = readUInt32LE(data, at: offset)
                offset += 4
                tracks.append(
                    AccurateRipPressing.TrackEntry(
                        confidence: confidence,
                        crc: crc,
                        frame450CRC: frame450
                    )
                )
            }

            pressings.append(
                AccurateRipPressing(
                    trackCount: trackCount,
                    discID1: discID1,
                    discID2: discID2,
                    cddbDiscID: cddbDiscID,
                    tracks: tracks
                )
            )
        }

        return pressings
    }

    /// Serializes pressings into the binary AccurateRip `dBAR-*.bin` wire format (useful for caching & tests).
    public static func serializeAccurateRipBinaryResponse(_ pressings: [AccurateRipPressing]) -> Data {
        var out = Data()
        for pressing in pressings {
            out.append(UInt8(truncatingIfNeeded: pressing.trackCount))
            appendUInt32LE(pressing.discID1, to: &out)
            appendUInt32LE(pressing.discID2, to: &out)
            appendUInt32LE(pressing.cddbDiscID, to: &out)
            for entry in pressing.tracks {
                out.append(UInt8(truncatingIfNeeded: entry.confidence))
                appendUInt32LE(entry.crc, to: &out)
                appendUInt32LE(entry.frame450CRC, to: &out)
            }
        }
        return out
    }

    /// Evaluates computed track checksums against AccurateRip database pressings.
    public static func matchChecksums(
        _ checksums: [TrackAccurateRipChecksum],
        discID: AccurateRipDiscID,
        against pressings: [AccurateRipPressing],
        usedNetworkLookup: Bool = true,
        parsedLog: ParsedRipLog? = nil
    ) -> AlbumRipVerificationReport {
        let eligiblePressings = pressings.filter { $0.trackCount == checksums.count }
        guard !eligiblePressings.isEmpty else {
            let details = checksums.map {
                TrackVerificationDetail(
                    trackNumber: $0.trackNumber,
                    checksum: $0,
                    matchedConfidence: nil,
                    matchedVersion: nil,
                    isMatched: false
                )
            }
            return AlbumRipVerificationReport(
                outcome: .notInDatabase,
                discID: discID,
                trackDetails: details,
                matchedPressingCount: 0,
                usedNetworkLookup: usedNetworkLookup,
                parsedLog: parsedLog
            )
        }

        var details: [TrackVerificationDetail] = []
        var mismatchedTracks: [Int] = []
        var matchedPressingIndices: Set<Int> = []
        var minMatchedConfidence = Int.max

        for (idx, checksum) in checksums.enumerated() {
            var bestConfidence: Int?
            var bestVersion: Int?

            for (pressingIdx, pressing) in eligiblePressings.enumerated() {
                guard idx < pressing.tracks.count else { continue }
                let entry = pressing.tracks[idx]
                guard entry.confidence > 0 else { continue }

                if entry.crc == checksum.crcV2 {
                    matchedPressingIndices.insert(pressingIdx)
                    if bestConfidence == nil || entry.confidence > bestConfidence! {
                        bestConfidence = entry.confidence
                        bestVersion = 2
                    }
                } else if entry.crc == checksum.crcV1 {
                    matchedPressingIndices.insert(pressingIdx)
                    if bestConfidence == nil || entry.confidence > bestConfidence! {
                        bestConfidence = entry.confidence
                        bestVersion = 1
                    }
                }
            }

            if let conf = bestConfidence {
                minMatchedConfidence = min(minMatchedConfidence, conf)
                details.append(
                    TrackVerificationDetail(
                        trackNumber: checksum.trackNumber,
                        checksum: checksum,
                        matchedConfidence: conf,
                        matchedVersion: bestVersion,
                        isMatched: true
                    )
                )
            } else {
                mismatchedTracks.append(checksum.trackNumber)
                details.append(
                    TrackVerificationDetail(
                        trackNumber: checksum.trackNumber,
                        checksum: checksum,
                        matchedConfidence: nil,
                        matchedVersion: nil,
                        isMatched: false
                    )
                )
            }
        }

        let outcome: RipVerificationOutcome
        if mismatchedTracks.isEmpty && minMatchedConfidence != Int.max {
            outcome = .accurate(confidence: minMatchedConfidence)
        } else {
            outcome = .mismatch(tracks: mismatchedTracks)
        }

        return AlbumRipVerificationReport(
            outcome: outcome,
            discID: discID,
            trackDetails: details,
            matchedPressingCount: matchedPressingIndices.count,
            usedNetworkLookup: usedNetworkLookup,
            parsedLog: parsedLog
        )
    }

    // MARK: - Offline EAC & XLD Rip Log Parser

    /// Reads and parses a local EAC or XLD `.log` file completely offline (supports UTF-8 and UTF-16LE/BE with BOM).
    public func parseRipLog(at url: URL) throws -> ParsedRipLog {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        let data = try Data(contentsOf: url)
        let text = TextEncodingDetector.decode(data)
        return parseRipLog(content: text, fileName: url.lastPathComponent)
    }

    /// Parses EAC or XLD rip log text completely offline.
    public func parseRipLog(content: String, fileName: String? = nil) -> ParsedRipLog {
        let normalized = content
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        let tool: RipLogToolKind
        var toolVersion: String?
        if let eacLine = lines.first(where: { $0.localizedCaseInsensitiveContains("Exact Audio Copy") }) {
            tool = .eac
            toolVersion = eacLine.trimmingCharacters(in: .whitespaces)
        } else if let xldLine = lines.first(where: { $0.localizedCaseInsensitiveContains("X Lossless Decoder") }) {
            tool = .xld
            toolVersion = xldLine.trimmingCharacters(in: .whitespaces)
        } else {
            tool = .unknown
        }

        switch tool {
        case .eac:
            return parseEACLog(lines: lines, toolVersion: toolVersion, fileName: fileName)
        case .xld:
            return parseXLDLog(lines: lines, toolVersion: toolVersion, fileName: fileName)
        case .unknown:
            return parseGenericLog(lines: lines, fileName: fileName)
        }
    }

    private func parseEACLog(lines: [String], toolVersion: String?, fileName: String?) -> ParsedRipLog {
        var albumTitle: String?
        var driveModel: String?
        var readMode: String?
        var accurateRipSummary: String?
        var hasNoErrors = false

        var tracks: [RipLogTrackEntry] = []
        var currentTrackNum: Int?
        var currentTestCRC: String?
        var currentCopyCRC: String?
        var currentCRCMatch: Bool?
        var currentQuality: Double?
        var currentARState: RipLogTrackAccurateRipState = .unknown
        var currentARCRC: String?
        var currentStatusLines: [String] = []

        func flushTrack() {
            guard let num = currentTrackNum else { return }
            let computedMatch: Bool?
            if let explicit = currentCRCMatch {
                computedMatch = explicit
            } else if let t = currentTestCRC, let c = currentCopyCRC {
                computedMatch = t.caseInsensitiveCompare(c) == .orderedSame
            } else {
                computedMatch = nil
            }
            tracks.append(
                RipLogTrackEntry(
                    trackNumber: num,
                    testCRC: currentTestCRC,
                    copyCRC: currentCopyCRC,
                    crcMatched: computedMatch,
                    trackQualityPercent: currentQuality,
                    accurateRipState: currentARState,
                    accurateRipCRC: currentARCRC,
                    rawStatusLines: currentStatusLines
                )
            )
            currentTrackNum = nil
            currentTestCRC = nil
            currentCopyCRC = nil
            currentCRCMatch = nil
            currentQuality = nil
            currentARState = .unknown
            currentARCRC = nil
            currentStatusLines = []
        }

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if albumTitle == nil && line.hasPrefix("EAC extraction logfile from") {
                continue
            }
            if line.hasPrefix("Used drive") {
                driveModel = extractAfterColon(line)
            } else if line.hasPrefix("Read mode") {
                readMode = extractAfterColon(line)
            } else if line.localizedCaseInsensitiveContains("No errors occurred")
                || line.localizedCaseInsensitiveContains("End of status report") {
                flushTrack()
                if line.localizedCaseInsensitiveContains("No errors occurred") {
                    hasNoErrors = true
                }
                continue
            } else if line.localizedCaseInsensitiveContains("All tracks accurately ripped")
                || line.localizedCaseInsensitiveContains("No tracks could be verified as accurate")
                || line.localizedCaseInsensitiveContains("Some tracks could not be verified")
                || line.localizedCaseInsensitiveContains("None of the tracks are present in the AccurateRip database")
                || line.hasPrefix("AccurateRip summary") {
                flushTrack()
                accurateRipSummary = line
                continue
            }

            // Album line in EAC appears right after "EAC extraction logfile from ..." and before "Used drive"
            if albumTitle == nil,
               driveModel == nil,
               line.contains(" / "),
               !line.hasPrefix("Exact Audio Copy") {
                albumTitle = line
            }

            if let trackNum = parseTrackHeaderNumber(line) {
                flushTrack()
                currentTrackNum = trackNum
                continue
            }

            guard currentTrackNum != nil else { continue }

            if line.hasPrefix("Track quality") {
                currentQuality = extractPercentage(from: line)
                currentStatusLines.append(line)
            } else if line.hasPrefix("Test CRC") {
                currentTestCRC = line.replacingOccurrences(of: "Test CRC", with: "").trimmingCharacters(in: .whitespaces)
                currentStatusLines.append(line)
            } else if line.hasPrefix("Copy CRC") {
                currentCopyCRC = line.replacingOccurrences(of: "Copy CRC", with: "").trimmingCharacters(in: .whitespaces)
                currentStatusLines.append(line)
            } else if line.localizedCaseInsensitiveContains("Copy OK") {
                currentStatusLines.append(line)
            } else if line.localizedCaseInsensitiveContains("Accurately ripped") {
                let conf = extractConfidence(from: line) ?? 1
                let crc = extractBracketedHexCRC(from: line)
                currentARCRC = crc ?? currentARCRC
                currentARState = .accurate(confidence: conf, version: extractARVersion(from: line))
                currentStatusLines.append(line)
            } else if line.localizedCaseInsensitiveContains("Cannot be verified as accurate") {
                let conf = extractConfidence(from: line)
                let crc = extractBracketedHexCRC(from: line)
                currentARCRC = crc ?? currentARCRC
                currentARState = .mismatch(confidence: conf)
                currentStatusLines.append(line)
            } else if line.localizedCaseInsensitiveContains("Track not present in AccurateRip database") {
                currentARState = .notInDatabase
                currentStatusLines.append(line)
            }
        }

        flushTrack()
        tracks = addingSummaryResults(to: tracks, lines: lines)

        let outcome = deriveOutcome(from: tracks, summaryLine: accurateRipSummary)
        return ParsedRipLog(
            tool: .eac,
            toolVersion: toolVersion,
            albumTitle: albumTitle,
            driveModel: driveModel,
            readMode: readMode,
            accurateRipSummary: accurateRipSummary,
            tracks: tracks,
            outcome: outcome,
            hasNoErrorsFooter: hasNoErrors,
            sourceFileName: fileName
        )
    }

    private func parseXLDLog(lines: [String], toolVersion: String?, fileName: String?) -> ParsedRipLog {
        var albumTitle: String?
        var driveModel: String?
        var readMode: String?
        var accurateRipSummary: String?
        var hasNoErrors = false

        var tracks: [RipLogTrackEntry] = []
        var currentTrackNum: Int?
        var currentTestCRC: String?
        var currentCopyCRC: String?
        var currentCRCMatch: Bool?
        var currentARState: RipLogTrackAccurateRipState = .unknown
        var currentARCRC: String?
        var currentStatusLines: [String] = []

        func flushTrack() {
            guard let num = currentTrackNum else { return }
            let computedMatch: Bool?
            if let explicit = currentCRCMatch {
                computedMatch = explicit
            } else if let t = currentTestCRC, let c = currentCopyCRC {
                computedMatch = t.caseInsensitiveCompare(c) == .orderedSame
            } else {
                computedMatch = nil
            }
            tracks.append(
                RipLogTrackEntry(
                    trackNumber: num,
                    testCRC: currentTestCRC,
                    copyCRC: currentCopyCRC,
                    crcMatched: computedMatch,
                    trackQualityPercent: nil,
                    accurateRipState: currentARState,
                    accurateRipCRC: currentARCRC,
                    rawStatusLines: currentStatusLines
                )
            )
            currentTrackNum = nil
            currentTestCRC = nil
            currentCopyCRC = nil
            currentCRCMatch = nil
            currentARState = .unknown
            currentARCRC = nil
            currentStatusLines = []
        }

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if line.hasPrefix("Used drive") {
                driveModel = extractAfterColon(line)
            } else if line.hasPrefix("Ripper mode") {
                readMode = extractAfterColon(line)
            } else if line.localizedCaseInsensitiveContains("No errors occurred")
                || line.localizedCaseInsensitiveContains("End of status report") {
                flushTrack()
                if line.localizedCaseInsensitiveContains("No errors occurred") {
                    hasNoErrors = true
                }
                continue
            } else if line.hasPrefix("AccurateRip Summary")
                || line.localizedCaseInsensitiveContains("All tracks accurately ripped")
                || line.localizedCaseInsensitiveContains("Disc not found in AccurateRip DB") {
                flushTrack()
                accurateRipSummary = line
                continue
            }

            if albumTitle == nil,
               driveModel == nil,
               line.contains(" / "),
               !line.hasPrefix("X Lossless Decoder"),
               !line.hasPrefix("XLD extraction logfile") {
                albumTitle = line
            }

            if let trackNum = parseTrackHeaderNumber(line) {
                flushTrack()
                currentTrackNum = trackNum
                continue
            }

            guard currentTrackNum != nil else { continue }

            if line.hasPrefix("CRC32 hash (test run)") {
                currentTestCRC = extractAfterColon(line)
                currentStatusLines.append(line)
            } else if line.hasPrefix("CRC32 hash") && !line.contains("skip zero") {
                currentCopyCRC = extractAfterColon(line)
                currentStatusLines.append(line)
            } else if line.hasPrefix("AccurateRip v1 signature") || line.hasPrefix("AccurateRip v2 signature") {
                if let sig = extractAfterColon(line) {
                    currentARCRC = sig
                }
                currentStatusLines.append(line)
            } else if line.localizedCaseInsensitiveContains("->Accurately ripped") {
                let conf = extractConfidence(from: line) ?? 1
                let version = extractARVersion(from: line)
                currentARState = .accurate(confidence: conf, version: version)
                currentStatusLines.append(line)
            } else if line.localizedCaseInsensitiveContains("->Track not present in AccurateRip database")
                || line.localizedCaseInsensitiveContains("Not found in AccurateRip") {
                currentARState = .notInDatabase
                currentStatusLines.append(line)
            } else if line.localizedCaseInsensitiveContains("->Rip may not be accurate")
                || line.localizedCaseInsensitiveContains("->Mismatch")
                || line.localizedCaseInsensitiveContains("Cannot be verified as accurate") {
                currentARState = .mismatch(confidence: extractConfidence(from: line))
                currentStatusLines.append(line)
            }
        }

        flushTrack()
        tracks = addingSummaryResults(to: tracks, lines: lines)

        let outcome = deriveOutcome(from: tracks, summaryLine: accurateRipSummary)
        return ParsedRipLog(
            tool: .xld,
            toolVersion: toolVersion,
            albumTitle: albumTitle,
            driveModel: driveModel,
            readMode: readMode,
            accurateRipSummary: accurateRipSummary,
            tracks: tracks,
            outcome: outcome,
            hasNoErrorsFooter: hasNoErrors,
            sourceFileName: fileName
        )
    }

    private func parseGenericLog(lines: [String], fileName: String?) -> ParsedRipLog {
        let hasNoErrors = lines.contains { $0.localizedCaseInsensitiveContains("No errors occurred") }
        return ParsedRipLog(
            tool: .unknown,
            tracks: [],
            outcome: .notInDatabase,
            hasNoErrorsFooter: hasNoErrors,
            sourceFileName: fileName
        )
    }

    /// Discs copied as one file have no section per track. Their results stand in a list, one line for each track:
    /// `Track  1  accurately ripped (confidence 5)  [1234ABCD]  (AR v2)` in Exact Audio Copy,
    /// `Track 01 : OK (v2, confidence 5/8)` in XLD.
    private func parseSummaryTracks(lines: [String]) -> [RipLogTrackEntry] {
        var seen: Set<Int> = []
        return lines.compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let match = line.firstMatch(of: #/^Track\s+(\d{1,2})\s*(:)?\s+(\S.*)$/#),
                  let number = Int(match.1), number > 0 else { return nil }
            let result = match.3.lowercased()
            let state: RipLogTrackAccurateRipState
            if result.hasPrefix("accurately ripped") || (match.2 != nil && result.hasPrefix("ok")) {
                state = .accurate(confidence: extractConfidence(from: line) ?? 1, version: extractARVersion(from: line))
            } else if result.hasPrefix("cannot be verified as accurate") || (match.2 != nil && result.hasPrefix("ng")) {
                state = .mismatch(confidence: extractConfidence(from: line))
            } else if result.hasPrefix("not present in") || result.hasPrefix("not found") {
                state = .notInDatabase
            } else {
                return nil
            }
            guard seen.insert(number).inserted else { return nil }
            return RipLogTrackEntry(
                trackNumber: number, accurateRipState: state,
                accurateRipCRC: extractBracketedHexCRC(from: line), rawStatusLines: [line])
        }
    }

    private func addingSummaryResults(to tracks: [RipLogTrackEntry], lines: [String]) -> [RipLogTrackEntry] {
        guard tracks.allSatisfy({ $0.accurateRipState == .unknown }) else { return tracks }
        let summary = parseSummaryTracks(lines: lines)
        guard !tracks.isEmpty else { return summary }
        let results = Dictionary(summary.map { ($0.trackNumber, $0) }, uniquingKeysWith: { first, _ in first })
        return tracks.map { track in
            guard let result = results[track.trackNumber] else { return track }
            return RipLogTrackEntry(
                trackNumber: track.trackNumber, testCRC: track.testCRC, copyCRC: track.copyCRC,
                crcMatched: track.crcMatched, trackQualityPercent: track.trackQualityPercent,
                accurateRipState: result.accurateRipState, accurateRipCRC: result.accurateRipCRC ?? track.accurateRipCRC,
                rawStatusLines: track.rawStatusLines + result.rawStatusLines)
        }
    }

    private func deriveOutcome(from tracks: [RipLogTrackEntry], summaryLine: String?) -> RipVerificationOutcome {
        guard !tracks.isEmpty else {
            return .notInDatabase
        }

        var mismatched: [Int] = []
        var minConfidence = Int.max
        var anyAccurate = false
        var allNotInDB = true

        for track in tracks {
            switch track.accurateRipState {
            case .accurate(let confidence, _):
                anyAccurate = true
                allNotInDB = false
                minConfidence = min(minConfidence, confidence)
            case .mismatch:
                allNotInDB = false
                mismatched.append(track.trackNumber)
            case .notInDatabase:
                break
            case .unknown:
                break
            }
        }

        if !mismatched.isEmpty {
            return .mismatch(tracks: mismatched)
        }
        if anyAccurate && minConfidence != Int.max {
            let unverified = tracks.compactMap { entry -> Int? in
                if case .accurate = entry.accurateRipState { return nil }
                return entry.trackNumber
            }
            if unverified.isEmpty {
                return .accurate(confidence: minConfidence)
            }
            // If remaining tracks are strictly notInDatabase, still honor partial match vs mismatch
            let onlyMissingInDB = tracks.allSatisfy { entry in
                switch entry.accurateRipState {
                case .accurate, .notInDatabase: return true
                case .mismatch, .unknown: return false
                }
            }
            return onlyMissingInDB ? .accurate(confidence: minConfidence) : .mismatch(tracks: unverified)
        }
        if allNotInDB {
            return .notInDatabase
        }
        if let summary = summaryLine, summary.localizedCaseInsensitiveContains("All tracks accurately ripped") {
            return .accurate(confidence: 1)
        }
        return .notInDatabase
    }

    // MARK: - Helpers

    private func parseTrackHeaderNumber(_ line: String) -> Int? {
        // Matches `Track  1`, `Track 01`, `Track 12` (not `Track quality`, `Track not present`, etc.)
        guard line.hasPrefix("Track ") else { return nil }
        let rest = line.dropFirst("Track ".count).trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty, rest.allSatisfy(\.isNumber), let num = Int(rest), num > 0 else {
            return nil
        }
        return num
    }

    private func extractAfterColon(_ line: String) -> String? {
        guard let idx = line.firstIndex(of: ":") else { return nil }
        let value = String(line[line.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    private func extractPercentage(from line: String) -> Double? {
        let pattern = #"([0-9]+(?:\.[0-9]+)?)\s*%"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)),
              match.numberOfRanges > 1 else {
            return nil
        }
        let str = (line as NSString).substring(with: match.range(at: 1))
        return Double(str)
    }

    private func extractConfidence(from line: String) -> Int? {
        // XLD adds the listeners of both checksum versions: `(v1+v2, confidence 12+34/56)`.
        let pattern = #"confidence\s+(\d+)(?:\+(\d+))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)),
              match.numberOfRanges > 1 else {
            return nil
        }
        let first = Int((line as NSString).substring(with: match.range(at: 1))) ?? 0
        let second = match.range(at: 2).location == NSNotFound
            ? 0 : Int((line as NSString).substring(with: match.range(at: 2))) ?? 0
        return first.addingReportingOverflow(second).partialValue
    }

    private func extractARVersion(from line: String) -> Int? {
        let lower = line.lowercased()
        if lower.contains("v2") || lower.contains("ar v2") { return 2 }
        if lower.contains("v1") || lower.contains("ar v1") { return 1 }
        return nil
    }

    private func extractBracketedHexCRC(from line: String) -> String? {
        let pattern = #"\[([0-9A-Fa-f]{8})\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)),
              match.numberOfRanges > 1 else {
            return nil
        }
        return (line as NSString).substring(with: match.range(at: 1)).uppercased()
    }

    private static func sumOfDecimalDigits(_ value: UInt32) -> UInt32 {
        var n = value
        var sum: UInt32 = 0
        while n > 0 {
            sum += n % 10
            n /= 10
        }
        return sum
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return UInt32(data[i])
            | (UInt32(data[i + 1]) << 8)
            | (UInt32(data[i + 2]) << 16)
            | (UInt32(data[i + 3]) << 24)
    }

    private static func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value >> 16))
        data.append(UInt8(truncatingIfNeeded: value >> 24))
    }
}
#endif
