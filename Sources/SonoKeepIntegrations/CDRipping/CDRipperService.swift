#if os(macOS)
import AudioToolbox
import CryptoKit
import Foundation
import SonoKeepCore

/// Single track entry in an Audio CD Table of Contents (Red Book CDDA: 75 sectors/sec, 588 stereo samples/sector).
public struct CDTrackTOCEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: Int { trackNumber }
    public let trackNumber: Int
    /// Start sector offset including standard 150-sector (2-second) CDDA lead-in pregap.
    public let startSector: Int
    /// Length of the track in CDDA sectors (75 sectors = 1 second).
    public let lengthSectors: Int
    /// Optional mounted `.aiff` path inside `/Volumes/<Audio CD>`.
    public let aiffFilePath: String?

    public init(
        trackNumber: Int,
        startSector: Int,
        lengthSectors: Int,
        aiffFilePath: String? = nil
    ) {
        self.trackNumber = trackNumber
        self.startSector = startSector
        self.lengthSectors = lengthSectors
        self.aiffFilePath = aiffFilePath
    }

    public var durationSeconds: Double {
        Double(lengthSectors) / 75.0
    }
}

/// Complete Table of Contents for a Red Book Audio CD.
public struct CDTableOfContents: Codable, Sendable, Hashable {
    public let firstTrack: Int
    public let lastTrack: Int
    /// Lead-out sector offset (including the 150-sector lead-in pregap).
    public let leadOutSector: Int
    /// Start sector offset for each audio track (including the 150-sector lead-in pregap).
    public let trackStartSectors: [Int]
    public let entries: [CDTrackTOCEntry]

    public init(
        firstTrack: Int = 1,
        lastTrack: Int,
        leadOutSector: Int,
        trackStartSectors: [Int],
        entries: [CDTrackTOCEntry] = []
    ) {
        self.firstTrack = firstTrack
        self.lastTrack = lastTrack
        self.leadOutSector = leadOutSector
        self.trackStartSectors = trackStartSectors
        if entries.isEmpty {
            var built: [CDTrackTOCEntry] = []
            for idx in 0..<trackStartSectors.count {
                let start = trackStartSectors[idx]
                let next = (idx + 1 < trackStartSectors.count) ? trackStartSectors[idx + 1] : leadOutSector
                built.append(CDTrackTOCEntry(
                    trackNumber: firstTrack + idx,
                    startSector: start,
                    lengthSectors: max(0, next - start)
                ))
            }
            self.entries = built
        } else {
            self.entries = entries
        }
    }

    public var trackCount: Int {
        max(0, lastTrack - firstTrack + 1)
    }
}

/// Metadata identifying a mounted Audio CD volume on macOS.
public struct MountedAudioCD: Codable, Sendable, Hashable, Identifiable {
    public var id: String { musicBrainzDiscID }
    public let volumePath: String
    public let volumeName: String
    public let deviceNode: String?
    public let toc: CDTableOfContents
    public let musicBrainzDiscID: String
    public let accurateRipDiscID1: UInt32
    public let accurateRipDiscID2: UInt32
    public let cddbDiscID: UInt32

    public init(
        volumePath: String,
        volumeName: String,
        deviceNode: String? = nil,
        toc: CDTableOfContents
    ) {
        self.volumePath = volumePath
        self.volumeName = volumeName
        self.deviceNode = deviceNode
        self.toc = toc
        self.musicBrainzDiscID = CDRipperService.computeMusicBrainzDiscID(toc: toc)
        let arIDs = CDRipperService.computeAccurateRipDiscIDs(toc: toc)
        self.accurateRipDiscID1 = arIDs.discID1
        self.accurateRipDiscID2 = arIDs.discID2
        self.cddbDiscID = arIDs.cddbDiscID
    }
}

/// Computed AccurateRip v1 and v2 audio checksums for one CD track.
public struct AccurateRipChecksums: Codable, Sendable, Hashable {
    public let v1CRC: UInt32
    public let v2CRC: UInt32

    public init(v1CRC: UInt32, v2CRC: UInt32) {
        self.v1CRC = v1CRC
        self.v2CRC = v2CRC
    }

    public var v1Hex: String { String(format: "%08X", v1CRC) }
    public var v2Hex: String { String(format: "%08X", v2CRC) }
}

/// Single track entry decoded from an AccurateRip `dBAR-*.bin` response chunk.
public struct AccurateRipTrackRecord: Codable, Sendable, Hashable {
    public let confidence: Int
    public let crc: UInt32
    public let offset450CRC: UInt32

    public init(confidence: Int, crc: UInt32, offset450CRC: UInt32) {
        self.confidence = confidence
        self.crc = crc
        self.offset450CRC = offset450CRC
    }
}

/// One disc pressing chunk inside an AccurateRip `dBAR-*.bin` database payload.
public struct AccurateRipDatabaseChunk: Codable, Sendable, Hashable {
    public let trackCount: Int
    public let discID1: UInt32
    public let discID2: UInt32
    public let cddbDiscID: UInt32
    public let tracks: [AccurateRipTrackRecord]

    public init(
        trackCount: Int,
        discID1: UInt32,
        discID2: UInt32,
        cddbDiscID: UInt32,
        tracks: [AccurateRipTrackRecord]
    ) {
        self.trackCount = trackCount
        self.discID1 = discID1
        self.discID2 = discID2
        self.cddbDiscID = cddbDiscID
        self.tracks = tracks
    }
}

/// Verification outcome comparing locally computed AccurateRip checksums against AccurateRip database records.
public struct AccurateRipVerificationResult: Codable, Sendable, Hashable {
    public let trackNumber: Int
    public let computedChecksums: AccurateRipChecksums
    public let isVerified: Bool
    public let matchedVersion: Int?
    public let confidence: Int
    public let message: String

    public init(
        trackNumber: Int,
        computedChecksums: AccurateRipChecksums,
        isVerified: Bool,
        matchedVersion: Int? = nil,
        confidence: Int = 0,
        message: String
    ) {
        self.trackNumber = trackNumber
        self.computedChecksums = computedChecksums
        self.isVerified = isVerified
        self.matchedVersion = matchedVersion
        self.confidence = confidence
        self.message = message
    }
}

/// Tag metadata applied when ripping a CD track.
public struct CDRipTrackMetadata: Codable, Sendable, Hashable {
    public var title: String
    public var artist: String
    public var album: String
    public var albumArtist: String
    public var genre: String
    public var year: Int?
    public var trackNumber: Int
    public var trackTotal: Int
    public var discNumber: Int
    public var discTotal: Int

    public init(
        title: String,
        artist: String = "",
        album: String = "",
        albumArtist: String = "",
        genre: String = "",
        year: Int? = nil,
        trackNumber: Int,
        trackTotal: Int,
        discNumber: Int = 1,
        discTotal: Int = 1
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.albumArtist = albumArtist
        self.genre = genre
        self.year = year
        self.trackNumber = trackNumber
        self.trackTotal = trackTotal
        self.discNumber = discNumber
        self.discTotal = discTotal
    }
}

/// Progress notification during CD track ripping.
public struct CDRipProgress: Sendable, Hashable {
    public let trackNumber: Int
    public let totalTracks: Int
    public let fractionCompleted: Double
    public let status: String

    public init(trackNumber: Int, totalTracks: Int, fractionCompleted: Double, status: String) {
        self.trackNumber = trackNumber
        self.totalTracks = totalTracks
        self.fractionCompleted = fractionCompleted
        self.status = status
    }
}

/// Result of ripping a single CD track to disk.
public struct CDRipTrackResult: Sendable, Hashable {
    public let trackNumber: Int
    public let outputURL: URL
    public let checksums: AccurateRipChecksums
    public let accurateRipResult: AccurateRipVerificationResult?

    public init(
        trackNumber: Int,
        outputURL: URL,
        checksums: AccurateRipChecksums,
        accurateRipResult: AccurateRipVerificationResult? = nil
    ) {
        self.trackNumber = trackNumber
        self.outputURL = outputURL
        self.checksums = checksums
        self.accurateRipResult = accurateRipResult
    }
}

/// Errors emitted by `CDRipperService`.
public enum CDRipperError: Error, LocalizedError, Sendable, Equatable {
    case unavailableInSandbox(String)
    case trackFileMissing(Int)
    case audioReadFailed(String)
    case encodingFailed(String)
    case accurateRipLookupFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unavailableInSandbox(let notice): return notice
        case .trackFileMissing(let n): return String(localized: "Audio CD track \(n) file could not be located.")
        case .audioReadFailed(let msg): return String(localized: "Failed reading CDDA PCM frames: \(msg)")
        case .encodingFailed(let msg): return String(localized: "Failed encoding ripped CD track: \(msg)")
        case .accurateRipLookupFailed(let msg): return String(localized: "AccurateRip lookup failed: \(msg)")
        }
    }
}

/// Optional Audio CD detection, MusicBrainz DiscID calculation, AccurateRip v1/v2 checksum verification,
/// and CDDA track ripping service. Degrades gracefully inside App Sandbox builds.
public actor CDRipperService {
    public static let cddaSampleRate: Double = 44_100.0
    public static let cddaChannels: UInt32 = 2
    public static let cddaFramesPerSector: Int = 588
    public static let accurateRipEdgeSkipFrames: Int = 5 * 588 // 2,940 stereo frames (5 sectors)
    public static let standardLeadInSectors: Int = 150

    private let httpClient: any HTTPClientProtocol
    private let volumesDirectory: String
    private let environment: [String: String]

    public init(
        httpClient: any HTTPClientProtocol = URLSessionHTTPClient(),
        volumesDirectory: String = "/Volumes",
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.httpClient = httpClient
        self.volumesDirectory = volumesDirectory
        self.environment = environment
    }

    // MARK: - Environment & Sandbox Detection

    public static func isSandboxed(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        #if MAC_APP_STORE
        return true
        #else
        if let containerID = environment["APP_SANDBOX_CONTAINER_ID"], !containerID.isEmpty {
            return true
        }
        return false
        #endif
    }

    public static var isAvailableInCurrentEnvironment: Bool {
        !isSandboxed()
    }

    public static var availabilityNotice: String {
        if isAvailableInCurrentEnvironment {
            return String(localized: "Audio CD ripping and AccurateRip verification are available.")
        }
        return String(localized: "Audio CD ripping is unavailable in sandboxed App Store builds because macOS App Sandbox restricts direct optical drive and helper tool access. Use the direct-download macOS build to rip Audio CDs.")
    }

    public nonisolated var isAvailable: Bool {
        !Self.isSandboxed(environment: environment)
    }

    // MARK: - MusicBrainz DiscID Calculation

    /// Computes the exact MusicBrainz DiscID (SHA-1 over uppercase hex TOC offsets with MusicBrainz Base64 alphabet).
    ///
    /// Specification:
    /// - 2-char uppercase hex `firstTrack`
    /// - 2-char uppercase hex `lastTrack`
    /// - 8-char uppercase hex `leadOutSector`
    /// - 99 entries of 8-char uppercase hex `trackStartSectors[i]` (0-padded for unused slots)
    /// - SHA-1 digest encoded with Base64 replacing `+` -> `.`, `/` -> `_`, `=` -> `-`.
    public static func computeMusicBrainzDiscID(toc: CDTableOfContents) -> String {
        var preimage = String(format: "%02X%02X%08X", toc.firstTrack, toc.lastTrack, toc.leadOutSector)
        preimage.reserveCapacity(804)
        for index in 0..<99 {
            let offset = index < toc.trackStartSectors.count ? toc.trackStartSectors[index] : 0
            preimage.append(String(format: "%08X", offset))
        }
        let digest = Insecure.SHA1.hash(data: Data(preimage.utf8))
        let base64 = Data(digest).base64EncodedString()
        return base64
            .replacingOccurrences(of: "+", with: ".")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "-")
    }

    // MARK: - AccurateRip Disc IDs & Database URL

    /// Computes AccurateRip `discID1`, `discID2`, and `cddbDiscID` from a `CDTableOfContents`.
    public static func computeAccurateRipDiscIDs(
        toc: CDTableOfContents
    ) -> (discID1: UInt32, discID2: UInt32, cddbDiscID: UInt32) {
        let trackCount = toc.trackStartSectors.count
        var discID1: UInt32 = 0
        var discID2: UInt32 = 0
        var cddbDigitSum: UInt32 = 0

        for (index, startSector) in toc.trackStartSectors.enumerated() {
            let trackNum = UInt32(index + 1)
            let offset = UInt32(max(0, startSector - standardLeadInSectors))
            discID1 = discID1 &+ offset
            let id2Term = max(offset, 1) &* trackNum
            discID2 = discID2 &+ id2Term
            cddbDigitSum += sumOfDecimalDigits(startSector / 75)
        }

        let leadOutOffset = UInt32(max(0, toc.leadOutSector - standardLeadInSectors))
        discID1 = discID1 &+ leadOutOffset
        discID2 = discID2 &+ (max(leadOutOffset, 1) &* UInt32(trackCount + 1))

        let firstSec = (toc.trackStartSectors.first ?? standardLeadInSectors) / 75
        let leadOutSec = toc.leadOutSector / 75
        let totalAudioSec = UInt32(max(0, leadOutSec - firstSec))
        let cddbDiscID = ((cddbDigitSum % 255) << 24) | ((totalAudioSec & 0xFFFF) << 8) | UInt32(trackCount & 0xFF)

        return (discID1, discID2, cddbDiscID)
    }

    /// Constructs the canonical AccurateRip lookup URL for a disc TOC.
    public static func accurateRipDatabaseURL(for toc: CDTableOfContents) -> URL {
        let ids = computeAccurateRipDiscIDs(toc: toc)
        let d1Byte0 = String(format: "%x", ids.discID1 & 0xF)
        let d1Byte1 = String(format: "%x", (ids.discID1 >> 4) & 0xF)
        let d1Byte2 = String(format: "%x", (ids.discID1 >> 8) & 0xF)
        let filename = String(
            format: "dBAR-%03d-%08x-%08x-%08x.bin",
            toc.trackStartSectors.count,
            ids.discID1,
            ids.discID2,
            ids.cddbDiscID
        )
        return URL(string: "http://www.accuraterip.com/accuraterip/\(d1Byte0)/\(d1Byte1)/\(d1Byte2)/\(filename)")!
    }

    // MARK: - AccurateRip v1 & v2 PCM Checksum Computation

    /// Computes AccurateRip v1 and v2 checksums over interleaved 16-bit signed stereo PCM samples (`[L0, R0, L1, R1, ...]`).
    public static func computeAccurateRipChecksums(
        pcmSamples: [Int16],
        isFirstTrack: Bool,
        isLastTrack: Bool
    ) -> AccurateRipChecksums {
        let frameCount = pcmSamples.count / 2
        let startFrame = isFirstTrack ? accurateRipEdgeSkipFrames : 0
        let endFrame = isLastTrack ? max(startFrame, frameCount - accurateRipEdgeSkipFrames) : frameCount

        var v1: UInt32 = 0
        var v2: UInt32 = 0

        if startFrame < endFrame {
            for frameIndex in startFrame..<endFrame {
                let left = UInt32(UInt16(bitPattern: pcmSamples[frameIndex * 2]))
                let right = UInt32(UInt16(bitPattern: pcmSamples[frameIndex * 2 + 1]))
                let sample32 = left | (right << 16)
                let mult = UInt64(frameIndex + 1)
                let product = UInt64(sample32) &* mult

                v1 = v1 &+ UInt32(truncatingIfNeeded: product)
                let low32 = UInt32(truncatingIfNeeded: product & 0xFFFF_FFFF)
                let high32 = UInt32(truncatingIfNeeded: product >> 32)
                v2 = v2 &+ low32 &+ high32
            }
        }

        return AccurateRipChecksums(v1CRC: v1, v2CRC: v2)
    }

    /// Computes AccurateRip v1 and v2 checksums directly from raw little-endian 16-bit stereo PCM bytes.
    public static func computeAccurateRipChecksums(
        pcmLittleEndianData: Data,
        isFirstTrack: Bool,
        isLastTrack: Bool
    ) -> AccurateRipChecksums {
        let frameCount = pcmLittleEndianData.count / 4
        let startFrame = isFirstTrack ? accurateRipEdgeSkipFrames : 0
        let endFrame = isLastTrack ? max(startFrame, frameCount - accurateRipEdgeSkipFrames) : frameCount

        var v1: UInt32 = 0
        var v2: UInt32 = 0

        pcmLittleEndianData.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self), startFrame < endFrame else {
                return
            }
            for frameIndex in startFrame..<endFrame {
                let offset = frameIndex * 4
                let b0 = UInt32(ptr[offset])
                let b1 = UInt32(ptr[offset + 1]) << 8
                let b2 = UInt32(ptr[offset + 2]) << 16
                let b3 = UInt32(ptr[offset + 3]) << 24
                let sample32 = b0 | b1 | b2 | b3
                let mult = UInt64(frameIndex + 1)
                let product = UInt64(sample32) &* mult

                v1 = v1 &+ UInt32(truncatingIfNeeded: product)
                let low32 = UInt32(truncatingIfNeeded: product & 0xFFFF_FFFF)
                let high32 = UInt32(truncatingIfNeeded: product >> 32)
                v2 = v2 &+ low32 &+ high32
            }
        }

        return AccurateRipChecksums(v1CRC: v1, v2CRC: v2)
    }

    /// Reads 44.1kHz 16-bit stereo PCM frames from a local audio file (e.g., Audio CD `.aiff`) via `ExtAudioFile`
    /// and computes exact AccurateRip v1/v2 checksums.
    public static func computeAccurateRipChecksums(
        audioFileURL: URL,
        isFirstTrack: Bool,
        isLastTrack: Bool
    ) throws -> AccurateRipChecksums {
        let pcmData = try readCDDARawPCM(from: audioFileURL)
        return computeAccurateRipChecksums(
            pcmLittleEndianData: pcmData,
            isFirstTrack: isFirstTrack,
            isLastTrack: isLastTrack
        )
    }

    // MARK: - AccurateRip Binary Database Parsing & Query

    /// Parses an AccurateRip binary `dBAR-*.bin` response payload into disc pressing chunks.
    public static func parseAccurateRipDatabase(_ data: Data) -> [AccurateRipDatabaseChunk] {
        var chunks: [AccurateRipDatabaseChunk] = []
        var cursor = 0

        while cursor + 13 <= data.count {
            let trackCount = Int(data[cursor])
            let discID1 = readUInt32LE(data, at: cursor + 1)
            let discID2 = readUInt32LE(data, at: cursor + 5)
            let cddbID = readUInt32LE(data, at: cursor + 9)
            cursor += 13

            let neededBytes = trackCount * 9
            guard trackCount > 0, cursor + neededBytes <= data.count else {
                break
            }

            var trackRecords: [AccurateRipTrackRecord] = []
            trackRecords.reserveCapacity(trackCount)
            for _ in 0..<trackCount {
                let confidence = Int(data[cursor])
                let crc = readUInt32LE(data, at: cursor + 1)
                let offset450CRC = readUInt32LE(data, at: cursor + 5)
                cursor += 9
                trackRecords.append(AccurateRipTrackRecord(
                    confidence: confidence,
                    crc: crc,
                    offset450CRC: offset450CRC
                ))
            }

            chunks.append(AccurateRipDatabaseChunk(
                trackCount: trackCount,
                discID1: discID1,
                discID2: discID2,
                cddbDiscID: cddbID,
                tracks: trackRecords
            ))
        }
        return chunks
    }

    /// Queries the AccurateRip HTTP database for a disc TOC and returns all matching pressing chunks.
    public func queryAccurateRipDatabase(for toc: CDTableOfContents) async throws -> [AccurateRipDatabaseChunk] {
        let url = Self.accurateRipDatabaseURL(for: toc)
        let response = try await httpClient.get(
            url: url,
            headers: ["User-Agent": SonoKeepUserAgent.value]
        )
        if response.statusCode == 404 {
            return []
        }
        guard response.isSuccess else {
            throw CDRipperError.accurateRipLookupFailed("HTTP \(response.statusCode)")
        }
        return Self.parseAccurateRipDatabase(response.data)
    }

    /// Verifies computed checksums for a 1-based `trackNumber` against decoded AccurateRip database chunks.
    public static func verifyTrack(
        trackNumber: Int,
        checksums: AccurateRipChecksums,
        against chunks: [AccurateRipDatabaseChunk]
    ) -> AccurateRipVerificationResult {
        guard !chunks.isEmpty else {
            return AccurateRipVerificationResult(
                trackNumber: trackNumber,
                computedChecksums: checksums,
                isVerified: false,
                matchedVersion: nil,
                confidence: 0,
                message: String(localized: "Disc not present in AccurateRip database.")
            )
        }

        let trackIndex = trackNumber - 1
        var bestConfidenceV2 = 0
        var bestConfidenceV1 = 0

        for chunk in chunks where chunk.tracks.indices.contains(trackIndex) {
            let record = chunk.tracks[trackIndex]
            if record.crc == checksums.v2CRC {
                bestConfidenceV2 = max(bestConfidenceV2, record.confidence)
            }
            if record.crc == checksums.v1CRC {
                bestConfidenceV1 = max(bestConfidenceV1, record.confidence)
            }
        }

        if bestConfidenceV2 > 0 {
            return AccurateRipVerificationResult(
                trackNumber: trackNumber,
                computedChecksums: checksums,
                isVerified: true,
                matchedVersion: 2,
                confidence: bestConfidenceV2,
                message: String(localized: "Accurately ripped (AccurateRip v2, confidence \(bestConfidenceV2), CRC \(checksums.v2Hex)).")
            )
        }
        if bestConfidenceV1 > 0 {
            return AccurateRipVerificationResult(
                trackNumber: trackNumber,
                computedChecksums: checksums,
                isVerified: true,
                matchedVersion: 1,
                confidence: bestConfidenceV1,
                message: String(localized: "Accurately ripped (AccurateRip v1, confidence \(bestConfidenceV1), CRC \(checksums.v1Hex)).")
            )
        }
        return AccurateRipVerificationResult(
            trackNumber: trackNumber,
            computedChecksums: checksums,
            isVerified: false,
            matchedVersion: nil,
            confidence: 0,
            message: String(localized: "AccurateRip mismatch (v2=\(checksums.v2Hex), v1=\(checksums.v1Hex)).")
        )
    }

    // MARK: - Mounted Audio CD Detection & TOC Parsing

    /// Scans `/Volumes` for mounted Audio CDs and reads their Table of Contents via `drutil toc` / `.aiff` geometry.
    public func detectMountedAudioCDs() async throws -> [MountedAudioCD] {
        guard isAvailable else {
            throw CDRipperError.unavailableInSandbox(Self.availabilityNotice)
        }

        let fm = FileManager.default
        guard let volumeNames = try? fm.contentsOfDirectory(atPath: volumesDirectory) else {
            return []
        }

        var discs: [MountedAudioCD] = []
        for name in volumeNames {
            let volumePath = (volumesDirectory as NSString).appendingPathComponent(name)
            guard let contents = try? fm.contentsOfDirectory(atPath: volumePath) else { continue }

            let aiffFiles = contents
                .filter { $0.lowercased().hasSuffix(".aiff") || $0.lowercased().hasSuffix(".aif") }
                .sorted { Self.extractLeadingTrackNumber($0) < Self.extractLeadingTrackNumber($1) }

            guard !aiffFiles.isEmpty else { continue }
            let fullPaths = aiffFiles.map { (volumePath as NSString).appendingPathComponent($0) }

            let deviceNode = detectDeviceNode(forVolumePath: volumePath)
            let toc: CDTableOfContents?
            if let drutilOutput = runShellTool(path: "/usr/bin/drutil", arguments: ["toc"]),
               let parsedTOC = Self.parseDrutilTOC(drutilOutput, trackFilePaths: fullPaths) {
                toc = parsedTOC
            } else {
                toc = try? Self.buildTOCFromAIFFTrackFiles(fullPaths)
            }

            if let validTOC = toc, !validTOC.trackStartSectors.isEmpty {
                discs.append(MountedAudioCD(
                    volumePath: volumePath,
                    volumeName: name,
                    deviceNode: deviceNode,
                    toc: validTOC
                ))
            }
        }
        return discs
    }

    /// Parses macOS `drutil toc` textual output into a `CDTableOfContents`.
    public static func parseDrutilTOC(_ output: String, trackFilePaths: [String] = []) -> CDTableOfContents? {
        var starts: [(track: Int, sector: Int)] = []
        var leadOutSector: Int?

        let trackRegex = try? NSRegularExpression(
            pattern: #"Track\s+(\d+).*?(\d{2}):(\d{2})[:.](\d{2})"#,
            options: [.caseInsensitive]
        )
        let leadOutRegex = try? NSRegularExpression(
            pattern: #"(?:Lead-?out|Total).*?(\d{2}):(\d{2})[:.](\d{2})"#,
            options: [.caseInsensitive]
        )

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            let range = NSRange(line.startIndex..<line.endIndex, in: line)

            if let m = trackRegex?.firstMatch(in: line, range: range),
               let rTrack = Range(m.range(at: 1), in: line),
               let rMin = Range(m.range(at: 2), in: line),
               let rSec = Range(m.range(at: 3), in: line),
               let rFrm = Range(m.range(at: 4), in: line),
               let trackNum = Int(line[rTrack]),
               let min = Int(line[rMin]),
               let sec = Int(line[rSec]),
               let frm = Int(line[rFrm]) {
                let sector = (min * 60 + sec) * 75 + frm
                starts.append((trackNum, sector))
            } else if let m = leadOutRegex?.firstMatch(in: line, range: range),
                      let rMin = Range(m.range(at: 1), in: line),
                      let rSec = Range(m.range(at: 2), in: line),
                      let rFrm = Range(m.range(at: 3), in: line),
                      let min = Int(line[rMin]),
                      let sec = Int(line[rSec]),
                      let frm = Int(line[rFrm]) {
                leadOutSector = (min * 60 + sec) * 75 + frm
            }
        }

        let sortedStarts = starts.sorted { $0.track < $1.track }
        guard let first = sortedStarts.first, let last = sortedStarts.last, let leadOut = leadOutSector else {
            return nil
        }

        var entries: [CDTrackTOCEntry] = []
        for (idx, item) in sortedStarts.enumerated() {
            let nextStart = (idx + 1 < sortedStarts.count) ? sortedStarts[idx + 1].sector : leadOut
            let path = idx < trackFilePaths.count ? trackFilePaths[idx] : nil
            entries.append(CDTrackTOCEntry(
                trackNumber: item.track,
                startSector: item.sector,
                lengthSectors: max(0, nextStart - item.sector),
                aiffFilePath: path
            ))
        }

        return CDTableOfContents(
            firstTrack: first.track,
            lastTrack: last.track,
            leadOutSector: leadOut,
            trackStartSectors: sortedStarts.map(\.sector),
            entries: entries
        )
    }

    /// Derives TOC sector offsets from mounted CD `.aiff` track frame counts when `drutil` is unavailable.
    public static func buildTOCFromAIFFTrackFiles(_ filePaths: [String]) throws -> CDTableOfContents {
        var currentSector = standardLeadInSectors
        var starts: [Int] = []
        var entries: [CDTrackTOCEntry] = []

        for (index, path) in filePaths.enumerated() {
            let url = URL(fileURLWithPath: path)
            let frameCount = try readFrameCount(of: url)
            let sectors = Int((frameCount + Int64(cddaFramesPerSector - 1)) / Int64(cddaFramesPerSector))
            starts.append(currentSector)
            entries.append(CDTrackTOCEntry(
                trackNumber: index + 1,
                startSector: currentSector,
                lengthSectors: sectors,
                aiffFilePath: path
            ))
            currentSector += sectors
        }

        return CDTableOfContents(
            firstTrack: 1,
            lastTrack: max(1, entries.count),
            leadOutSector: currentSector,
            trackStartSectors: starts,
            entries: entries
        )
    }

    // MARK: - CD Track Ripping

    /// Rips a single track from a mounted Audio CD, calculates AccurateRip v1/v2 checksums,
    /// verifies against AccurateRip if chunks are supplied, and encodes with metadata tags.
    public func ripTrack(
        entry: CDTrackTOCEntry,
        totalTracks: Int,
        outputDirectory: URL,
        preset: ConversionPreset,
        metadata: CDRipTrackMetadata,
        accurateRipChunks: [AccurateRipDatabaseChunk]? = nil,
        progress: (@Sendable (CDRipProgress) -> Void)? = nil
    ) async throws -> CDRipTrackResult {
        guard isAvailable else {
            throw CDRipperError.unavailableInSandbox(Self.availabilityNotice)
        }
        guard let sourcePath = entry.aiffFilePath, FileManager.default.fileExists(atPath: sourcePath) else {
            throw CDRipperError.trackFileMissing(entry.trackNumber)
        }

        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        progress?(CDRipProgress(
            trackNumber: entry.trackNumber,
            totalTracks: totalTracks,
            fractionCompleted: 0.1,
            status: String(localized: "Reading CDDA audio and computing AccurateRip checksums")
        ))

        let sourceURL = URL(fileURLWithPath: sourcePath)
        let isFirst = (entry.trackNumber == 1)
        let isLast = (entry.trackNumber == totalTracks)
        let checksums = try Self.computeAccurateRipChecksums(
            audioFileURL: sourceURL,
            isFirstTrack: isFirst,
            isLastTrack: isLast
        )

        let verification = accurateRipChunks.map { chunks in
            Self.verifyTrack(trackNumber: entry.trackNumber, checksums: checksums, against: chunks)
        }

        let safeTitle = Self.sanitizeFilename(metadata.title.isEmpty ? String(localized: "Track \(entry.trackNumber)") : metadata.title)
        let filename = String(format: "%02d - %@.%@", entry.trackNumber, safeTitle, preset.targetFormat.defaultFileExtension)
        let outputURL = outputDirectory.appendingPathComponent(filename)

        progress?(CDRipProgress(
            trackNumber: entry.trackNumber,
            totalTracks: totalTracks,
            fractionCompleted: 0.45,
            status: String(localized: "Encoding \(preset.name)")
        ))

        if let ffmpegPath = Self.locateFFmpeg() {
            try encodeWithFFmpeg(
                ffmpegPath: ffmpegPath,
                inputURL: sourceURL,
                outputURL: outputURL,
                preset: preset,
                metadata: metadata
            )
        } else if preset.targetFormat == .wav || preset.targetFormat == .aiff {
            try Self.exportPCMWithExtAudioFile(
                inputURL: sourceURL,
                outputURL: outputURL,
                format: preset.targetFormat
            )
        } else {
            throw CDRipperError.encodingFailed(String(localized: "ffmpeg was not found in PATH or /opt/homebrew/bin; install ffmpeg to encode \(preset.targetFormat.displayName)."))
        }

        progress?(CDRipProgress(
            trackNumber: entry.trackNumber,
            totalTracks: totalTracks,
            fractionCompleted: 1.0,
            status: verification?.message ?? String(localized: "Completed track \(entry.trackNumber).")
        ))

        return CDRipTrackResult(
            trackNumber: entry.trackNumber,
            outputURL: outputURL,
            checksums: checksums,
            accurateRipResult: verification
        )
    }

    // MARK: - Low-Level AudioToolbox & Process Helpers

    private static func readCDDARawPCM(from url: URL) throws -> Data {
        var extFile: ExtAudioFileRef?
        let openStatus = ExtAudioFileOpenURL(url as CFURL, &extFile)
        guard openStatus == noErr, let audioFile = extFile else {
            throw CDRipperError.audioReadFailed(String(localized: "ExtAudioFileOpenURL failed with OSStatus \(String(openStatus))"))
        }
        defer { ExtAudioFileDispose(audioFile) }

        var clientFormat = AudioStreamBasicDescription(
            mSampleRate: cddaSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: cddaChannels,
            mBitsPerChannel: 16,
            mReserved: 0
        )

        let propStatus = ExtAudioFileSetProperty(
            audioFile,
            kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &clientFormat
        )
        guard propStatus == noErr else {
            throw CDRipperError.audioReadFailed(String(localized: "ExtAudioFileSetProperty failed with OSStatus \(String(propStatus))"))
        }

        let chunkFrames: UInt32 = 16_384
        let chunkBytes = Int(chunkFrames) * 4
        var scratch = Data(count: chunkBytes)
        var accumulated = Data()

        while true {
            var frameCount = chunkFrames
            let readStatus: OSStatus = scratch.withUnsafeMutableBytes { rawBuf in
                var bufferList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: cddaChannels,
                        mDataByteSize: UInt32(chunkBytes),
                        mData: rawBuf.baseAddress
                    )
                )
                return ExtAudioFileRead(audioFile, &frameCount, &bufferList)
            }
            guard readStatus == noErr else {
                throw CDRipperError.audioReadFailed(String(localized: "ExtAudioFileRead failed with OSStatus \(String(readStatus))"))
            }
            if frameCount == 0 {
                break
            }
            accumulated.append(scratch.prefix(Int(frameCount) * 4))
        }
        return accumulated
    }

    private static func readFrameCount(of url: URL) throws -> Int64 {
        var extFile: ExtAudioFileRef?
        let openStatus = ExtAudioFileOpenURL(url as CFURL, &extFile)
        guard openStatus == noErr, let audioFile = extFile else {
            throw CDRipperError.audioReadFailed(String(localized: "ExtAudioFileOpenURL failed with OSStatus \(String(openStatus))"))
        }
        defer { ExtAudioFileDispose(audioFile) }

        var lengthFrames: Int64 = 0
        var propSize = UInt32(MemoryLayout<Int64>.size)
        let status = ExtAudioFileGetProperty(
            audioFile,
            kExtAudioFileProperty_FileLengthFrames,
            &propSize,
            &lengthFrames
        )
        guard status == noErr else {
            throw CDRipperError.audioReadFailed(String(localized: "ExtAudioFileGetProperty(FileLengthFrames) failed with \(String(status))"))
        }
        return lengthFrames
    }

    private static func exportPCMWithExtAudioFile(inputURL: URL, outputURL: URL, format: AudioFormat) throws {
        let pcm = try readCDDARawPCM(from: inputURL)
        let fileType: AudioFileTypeID = (format == .aiff) ? kAudioFileAIFFType : kAudioFileWAVEType
        let flags: AudioFormatFlags = (format == .aiff)
            ? (kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked | kLinearPCMFormatFlagIsBigEndian)
            : (kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked)

        var outputFormat = AudioStreamBasicDescription(
            mSampleRate: cddaSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: flags,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: cddaChannels,
            mBitsPerChannel: 16,
            mReserved: 0
        )

        var clientFormat = AudioStreamBasicDescription(
            mSampleRate: cddaSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: cddaChannels,
            mBitsPerChannel: 16,
            mReserved: 0
        )

        var outFile: ExtAudioFileRef?
        let createStatus = ExtAudioFileCreateWithURL(
            outputURL as CFURL,
            fileType,
            &outputFormat,
            nil,
            AudioFileFlags.eraseFile.rawValue,
            &outFile
        )
        guard createStatus == noErr, let created = outFile else {
            throw CDRipperError.encodingFailed(String(localized: "ExtAudioFileCreateWithURL failed with OSStatus \(String(createStatus))"))
        }
        defer { ExtAudioFileDispose(created) }

        let setStatus = ExtAudioFileSetProperty(
            created,
            kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &clientFormat
        )
        guard setStatus == noErr else {
            throw CDRipperError.encodingFailed(String(localized: "ExtAudioFileSetProperty failed with OSStatus \(String(setStatus))"))
        }

        let frameCount = UInt32(pcm.count / 4)
        let writeStatus: OSStatus = pcm.withUnsafeBytes { rawBuf in
            var bufferList = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: cddaChannels,
                    mDataByteSize: UInt32(pcm.count),
                    mData: UnsafeMutableRawPointer(mutating: rawBuf.baseAddress)
                )
            )
            return ExtAudioFileWrite(created, frameCount, &bufferList)
        }
        guard writeStatus == noErr else {
            throw CDRipperError.encodingFailed(String(localized: "ExtAudioFileWrite failed with OSStatus \(String(writeStatus))"))
        }
    }

    private func encodeWithFFmpeg(
        ffmpegPath: String,
        inputURL: URL,
        outputURL: URL,
        preset: ConversionPreset,
        metadata: CDRipTrackMetadata
    ) throws {
        #if MAC_APP_STORE
        throw CDRipperError.unavailableInSandbox(Self.availabilityNotice)
        #else
        var args: [String] = [
            "-y",
            "-v", "error",
            "-i", inputURL.path
        ]

        switch preset.targetFormat {
        case .flac:
            args += ["-c:a", "flac"]
            if let level = preset.flacCompressionLevel {
                args += ["-compression_level", String(max(0, min(12, level)))]
            }
        case .alac:
            args += ["-c:a", "alac"]
        case .wav:
            args += ["-c:a", "pcm_s16le"]
        case .aiff:
            args += ["-c:a", "pcm_s16be"]
        case .mp3:
            args += ["-c:a", "libmp3lame", "-b:a", "\(preset.bitrateKbps ?? 320)k"]
        case .aac:
            args += ["-c:a", "aac", "-b:a", "\(preset.bitrateKbps ?? 256)k"]
        case .opus:
            args += ["-c:a", "libopus", "-b:a", "\(preset.bitrateKbps ?? 192)k"]
        case .ogg:
            args += ["-c:a", "libvorbis", "-b:a", "\(preset.bitrateKbps ?? 256)k"]
        default:
            args += ["-c:a", "flac"]
        }

        if let targetSR = preset.targetSampleRate, targetSR > 0 {
            args += ["-ar", String(targetSR)]
        }

        if preset.preserveTags {
            if !metadata.title.isEmpty { args += ["-metadata", "title=\(metadata.title)"] }
            if !metadata.artist.isEmpty { args += ["-metadata", "artist=\(metadata.artist)"] }
            if !metadata.album.isEmpty { args += ["-metadata", "album=\(metadata.album)"] }
            if !metadata.albumArtist.isEmpty { args += ["-metadata", "album_artist=\(metadata.albumArtist)"] }
            if !metadata.genre.isEmpty { args += ["-metadata", "genre=\(metadata.genre)"] }
            if let year = metadata.year { args += ["-metadata", "date=\(year)"] }
            args += ["-metadata", "track=\(metadata.trackNumber)/\(metadata.trackTotal)"]
            args += ["-metadata", "disc=\(metadata.discNumber)/\(metadata.discTotal)"]
        }

        args.append(outputURL.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpegPath)
        process.arguments = ["-nostdin"] + args
        let stderrPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardError = stderrPipe
        process.standardOutput = FileHandle.nullDevice

        try process.run()
        // Drain stderr BEFORE waitUntilExit to prevent 64KB pipe-buffer deadlocks
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? String(localized: "exit code \(String(process.terminationStatus))")
            throw CDRipperError.encodingFailed(errMsg)
        }
        #endif
    }

    public static func locateFFmpeg() -> String? {
        #if MAC_APP_STORE
        return nil
        #else
        if let bookmarked = ExternalFFmpegBookmarkStore.shared.resolvedFFmpegURL {
            return bookmarked.path
        }
        let candidates = [
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/usr/bin/ffmpeg"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
        #endif
    }

    private func detectDeviceNode(forVolumePath volumePath: String) -> String? {
        guard let output = runShellTool(path: "/usr/sbin/diskutil", arguments: ["info", volumePath]) else {
            return nil
        }
        for line in output.components(separatedBy: .newlines) {
            if line.contains("Device Node:") {
                return line.components(separatedBy: ":").last?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    private func runShellTool(path: String, arguments: [String]) -> String? {
        #if MAC_APP_STORE
        return nil
        #else
        guard FileManager.default.isExecutableFile(atPath: path) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let outPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
        #endif
    }

    private static func sumOfDecimalDigits(_ number: Int) -> UInt32 {
        var n = max(0, number)
        var sum: UInt32 = 0
        while n > 0 {
            sum += UInt32(n % 10)
            n /= 10
        }
        return sum
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let b0 = UInt32(data[offset])
        let b1 = UInt32(data[offset + 1]) << 8
        let b2 = UInt32(data[offset + 2]) << 16
        let b3 = UInt32(data[offset + 3]) << 24
        return b0 | b1 | b2 | b3
    }

    private static func extractLeadingTrackNumber(_ filename: String) -> Int {
        let digits = filename.prefix { $0.isNumber }
        return Int(digits) ?? Int.max
    }

    private static func sanitizeFilename(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let parts = raw.components(separatedBy: invalid)
        return parts.joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
#endif
