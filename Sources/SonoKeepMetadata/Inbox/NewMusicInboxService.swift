import Foundation
import Compression
import CryptoKit
import os
import SonoKeepCore

// MARK: - Pure-Swift Sandbox-Safe ZIP Extractor & Archiver (Zero Process() Calls)

public struct ExtractedZipEntry: Codable, Sendable, Hashable {
    public var relativePath: String
    public var destinationURL: URL
    public var uncompressedBytes: Int
    public var crc32: UInt32

    public init(relativePath: String, destinationURL: URL, uncompressedBytes: Int, crc32: UInt32) {
        self.relativePath = relativePath
        self.destinationURL = destinationURL
        self.uncompressedBytes = uncompressedBytes
        self.crc32 = crc32
    }
}

public struct ExtractedZipRecord: Codable, Sendable, Hashable {
    public var archiveURL: URL
    public var stagingDirectory: URL
    public var extractedFiles: [ExtractedZipEntry]
    public var skippedMacOSMetadataCount: Int

    public init(
        archiveURL: URL,
        stagingDirectory: URL,
        extractedFiles: [ExtractedZipEntry] = [],
        skippedMacOSMetadataCount: Int = 0
    ) {
        self.archiveURL = archiveURL
        self.stagingDirectory = stagingDirectory
        self.extractedFiles = extractedFiles
        self.skippedMacOSMetadataCount = skippedMacOSMetadataCount
    }
}

/// 100% Mac App Store sandbox-safe pure-Swift ZIP extractor & writer powered by Apple's `Compression`
/// framework (`COMPRESSION_ZLIB` raw RFC 1951 DEFLATE) with IEEE CRC-32 verification and Zip-Slip defense.
public enum PureSwiftZipExtractor {

    private static let eocdSignature: UInt32 = 0x06054b50
    private static let centralHeaderSignature: UInt32 = 0x02014b50
    private static let localHeaderSignature: UInt32 = 0x04034b50

    // Precomputed IEEE 802.3 CRC-32 lookup table
    private static let crc32Table: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    public static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        data.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
            let count = rawBuf.count
            for i in 0..<count {
                let idx = Int((crc ^ UInt32(ptr[i])) & 0xFF)
                crc = crc32Table[idx] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFFFFFF
    }

    /// Extracts a `.zip` archive into `destinationDirectory` using only in-process Swift + Apple `Compression`
    /// framework (zero `Process()` calls, safe inside the Mac App Store sandbox).
    @discardableResult
    public static func extract(
        archiveURL: URL,
        to destinationDirectory: URL
    ) throws -> ExtractedZipRecord {
        guard FileManager.default.fileExists(atPath: archiveURL.path) else {
            throw SonoKeepError.fileNotFound(archiveURL.path)
        }
        let data = try SongFileBytes.whole(archiveURL)
        return try extract(archiveData: data, archiveURL: archiveURL, to: destinationDirectory)
    }

    @discardableResult
    public static func extract(
        archiveData data: Data,
        archiveURL: URL,
        to destinationDirectory: URL
    ) throws -> ExtractedZipRecord {
        guard data.count >= 22 else {
            throw SonoKeepError.corruptFile(String(localized: "ZIP archive '\(archiveURL.lastPathComponent)' is too small"))
        }

        let fm = FileManager.default
        let destRoot = destinationDirectory.standardizedFileURL
        try fm.createDirectory(at: destRoot, withIntermediateDirectories: true)
        let destRootPath = destRoot.path.hasSuffix("/") ? destRoot.path : (destRoot.path + "/")

        // 1. Locate End of Central Directory (EOCD) scanning backwards up to 64KB + 22 bytes
        guard let eocdOffset = findEOCDOffset(in: data) else {
            throw SonoKeepError.corruptFile(String(localized: "ZIP archive '\(archiveURL.lastPathComponent)' is missing End of Central Directory"))
        }

        var eocdReader = BinaryReader(data: data, offset: eocdOffset + 4)
        _ = try eocdReader.readUInt16LE() // diskNumber
        _ = try eocdReader.readUInt16LE() // cdStartDisk
        _ = try eocdReader.readUInt16LE() // diskEntries
        var totalEntries = UInt64(try eocdReader.readUInt16LE())
        var cdSize = UInt64(try eocdReader.readUInt32LE())
        var cdOffset = UInt64(try eocdReader.readUInt32LE())

        // P2-4: ZIP64 End of Central Directory Locator (0x07064b50) & Record (0x06064b50) for archives > 4 GB or > 65535 entries.
        if (totalEntries == 0xFFFF || cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF), eocdOffset >= 20 {
            var locReader = BinaryReader(data: data, offset: eocdOffset - 20)
            if (try? locReader.readUInt32LE()) == 0x07064b50 {
                _ = try? locReader.readUInt32LE() // diskWithEOCD64
                if let eocd64Offset = try? locReader.readUInt64LE(),
                   eocd64Offset <= UInt64(data.count),
                   Int(eocd64Offset) + 56 <= data.count {
                    var e64 = BinaryReader(data: data, offset: Int(eocd64Offset))
                    if (try? e64.readUInt32LE()) == 0x06064b50 {
                        _ = try? e64.readUInt64LE() // recordSize
                        _ = try? e64.readUInt16LE() // versionMadeBy
                        _ = try? e64.readUInt16LE() // versionNeeded
                        _ = try? e64.readUInt32LE() // diskNum
                        _ = try? e64.readUInt32LE() // cdStartDisk
                        _ = try? e64.readUInt64LE() // diskEntries
                        if let e64Total = try? e64.readUInt64LE(),
                           let e64CDSize = try? e64.readUInt64LE(),
                           let e64CDOffset = try? e64.readUInt64LE() {
                            totalEntries = e64Total
                            cdSize = e64CDSize
                            cdOffset = e64CDOffset
                        }
                    }
                }
            }
        }

        // Compared with the length first, because adding two huge numbers from a damaged archive would crash.
        guard cdOffset <= UInt64(data.count),
              cdSize <= UInt64(data.count),
              totalEntries <= 250_000,
              Int(cdOffset) + Int(cdSize) <= data.count else {
            throw SonoKeepError.corruptFile(String(localized: "ZIP Central Directory bounds exceed archive length"))
        }

        // 2. Parse Central Directory entries
        var cdReader = BinaryReader(data: data, offset: Int(cdOffset))
        var extractedEntries: [ExtractedZipEntry] = []
        var skippedMacOSCount = 0
        var totalExtractedBytes: UInt64 = 0
        let maxTotalArchiveBytes: UInt64 = 8 * 1024 * 1024 * 1024 // 8 GB archive ceiling (P2-4 zip-bomb guard)

        for _ in 0..<Int(totalEntries) {
            guard cdReader.remaining >= 46 else {
                throw SonoKeepError.corruptFile(String(localized: "ZIP Central Directory entry truncated"))
            }
            let sig = try cdReader.readUInt32LE()
            guard sig == centralHeaderSignature else {
                throw SonoKeepError.corruptFile(String(localized: "Invalid ZIP Central Directory signature"))
            }
            _ = try cdReader.readUInt16LE() // versionMadeBy
            _ = try cdReader.readUInt16LE() // versionNeeded
            let flags = try cdReader.readUInt16LE()
            let compressionMethod = try cdReader.readUInt16LE()
            _ = try cdReader.readUInt16LE() // modTime
            _ = try cdReader.readUInt16LE() // modDate
            let expectedCRC = try cdReader.readUInt32LE()
            var compressedSize = UInt64(try cdReader.readUInt32LE())
            var uncompressedSize = UInt64(try cdReader.readUInt32LE())
            let fileNameLength = Int(try cdReader.readUInt16LE())
            let extraLength = Int(try cdReader.readUInt16LE())
            let commentLength = Int(try cdReader.readUInt16LE())
            _ = try cdReader.readUInt16LE() // diskStart
            _ = try cdReader.readUInt16LE() // internalAttrs
            _ = try cdReader.readUInt32LE() // externalAttrs
            var localHeaderOffset = UInt64(try cdReader.readUInt32LE())

            let nameData = try cdReader.readBytes(fileNameLength)
            let extraData = try cdReader.readBytes(extraLength)
            _ = try cdReader.readBytes(commentLength)

            // Parse ZIP64 extra field (header ID 0x0001) if 32-bit fields overflowed
            if uncompressedSize == 0xFFFFFFFF || compressedSize == 0xFFFFFFFF || localHeaderOffset == 0xFFFFFFFF {
                applyZIP64Extra(
                    extraData,
                    uncompressedSize: &uncompressedSize,
                    compressedSize: &compressedSize,
                    localHeaderOffset: &localHeaderOffset
                )
            }

            if (flags & 0x01) != 0 {
                throw SonoKeepError.unsupportedFormat(String(localized: "Encrypted ZIP archives are not supported: \(archiveURL.lastPathComponent)"))
            }

            let rawName: String
            if (flags & (1 << 11)) != 0, let utf8 = String(data: nameData, encoding: .utf8) {
                rawName = utf8
            } else if let utf8 = String(data: nameData, encoding: .utf8) {
                rawName = utf8
            } else {
                rawName = String(data: nameData, encoding: .isoLatin1) ?? ""
            }

            let normalizedRel = rawName.replacingOccurrences(of: "\\", with: "/")
            guard !normalizedRel.isEmpty else { continue }

            // Skip harmless archive root directory entry ("./") while still rejecting file entries named "."
            if normalizedRel == "./" {
                continue
            }

            // Skip macOS archive clutter cleanly
            if isMacOSJunkEntry(normalizedRel) {
                skippedMacOSCount += 1
                continue
            }

            // Zip-Slip path traversal defense
            let safeTargetURL = try validatedDestinationURL(
                relativePath: normalizedRel,
                destRoot: destRoot,
                destRootPath: destRootPath
            )

            // Directory entry
            if normalizedRel.hasSuffix("/") {
                try fm.createDirectory(at: safeTargetURL, withIntermediateDirectories: true)
                continue
            }

            // 3. Locate compressed payload via Local File Header
            guard localHeaderOffset <= UInt64(data.count), Int(localHeaderOffset) + 30 <= data.count else {
                throw SonoKeepError.corruptFile("ZIP local file header offset out of bounds for '\(normalizedRel)'")
            }
            var lhReader = BinaryReader(data: data, offset: Int(localHeaderOffset))
            let lhSig = try lhReader.readUInt32LE()
            guard lhSig == localHeaderSignature else {
                throw SonoKeepError.corruptFile("Invalid ZIP local header signature for '\(normalizedRel)'")
            }
            try lhReader.skip(22) // version..uncompressedSize
            let lhNameLen = Int(try lhReader.readUInt16LE())
            let lhExtraLen = Int(try lhReader.readUInt16LE())
            let payloadStart = Int(localHeaderOffset) + 30 + lhNameLen + lhExtraLen
            guard compressedSize <= UInt64(data.count),
                  payloadStart >= 0,
                  payloadStart + Int(compressedSize) <= data.count else {
                throw SonoKeepError.corruptFile(String(localized: "ZIP payload bounds invalid for '\(normalizedRel)'"))
            }

            let startIdx = data.startIndex + payloadStart
            let endIdx = startIdx + Int(compressedSize)
            let compressedSlice = Data(data[startIdx..<endIdx])

            let maxEntryBytes: UInt64 = 4 * 1024 * 1024 * 1024 // 4 GB single entry ceiling
            guard uncompressedSize <= maxEntryBytes else {
                throw SonoKeepError.corruptFile(String(localized: "ZIP entry '\(normalizedRel)' exceeds 4 GB safety limit"))
            }
            let maxSafeExpanded = Self.maxSafeUncompressedBytes(forCompressedSize: compressedSize)
            if uncompressedSize > maxSafeExpanded {
                throw SonoKeepError.corruptFile(String(localized: "ZIP entry '\(normalizedRel)' exceeds safe compression ratio (possible zip bomb)"))
            }

            let uncompressedData: Data
            switch compressionMethod {
            case 0: // STORED
                uncompressedData = compressedSlice
            case 8: // DEFLATE (RFC 1951 raw deflate via Apple Compression framework)
                let inflateLimit = min(
                    maxEntryBytes,
                    Self.maxSafeUncompressedBytes(forCompressedSize: UInt64(compressedSlice.count))
                )
                uncompressedData = try inflateRawDeflate(
                    compressedSlice,
                    expectedSizeHint: Int(min(uncompressedSize, 64 * 1024 * 1024)),
                    maxOutputBytes: Int(min(inflateLimit, UInt64(Int.max)))
                )
            default:
                throw SonoKeepError.unsupportedFormat(String(localized: "Unsupported ZIP compression method \(String(compressionMethod)) for '\(normalizedRel)'"))
            }
            totalExtractedBytes += UInt64(uncompressedData.count)
            guard totalExtractedBytes <= maxTotalArchiveBytes else {
                throw SonoKeepError.corruptFile(String(localized: "ZIP archive '\(archiveURL.lastPathComponent)' exceeds 8 GB extracted safety limit"))
            }

            // Verify CRC-32 integrity
            let actualCRC = crc32(uncompressedData)
            if actualCRC != expectedCRC {
                throw SonoKeepError.corruptFile(String(localized: "ZIP CRC-32 mismatch for '\(normalizedRel)' (expected \(String(expectedCRC, radix: 16)), got \(String(actualCRC, radix: 16)))"))
            }

            try fm.createDirectory(at: safeTargetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try uncompressedData.write(to: safeTargetURL, options: .atomic)

            extractedEntries.append(ExtractedZipEntry(
                relativePath: normalizedRel,
                destinationURL: safeTargetURL,
                uncompressedBytes: uncompressedData.count,
                crc32: actualCRC
            ))
        }

        return ExtractedZipRecord(
            archiveURL: archiveURL,
            stagingDirectory: destRoot,
            extractedFiles: extractedEntries,
            skippedMacOSMetadataCount: skippedMacOSCount
        )
    }

    /// Creates a standard ZIP archive in memory (supporting both STORED and raw DEFLATE via `Compression`).
    public static func createZip(
        entries: [(relativePath: String, data: Data)],
        compress: Bool = true
    ) throws -> Data {
        var archive = Data()
        var centralDirectory = Data()

        for entry in entries {
            let pathData = Data(entry.relativePath.utf8)
            let crc = crc32(entry.data)
            let uncompressedLen = UInt32(entry.data.count)

            let method: UInt16
            let payload: Data
            if compress && !entry.data.isEmpty {
                let deflated = try deflateRaw(entry.data)
                if deflated.count < entry.data.count {
                    method = 8
                    payload = deflated
                } else {
                    method = 0
                    payload = entry.data
                }
            } else {
                method = 0
                payload = entry.data
            }

            let compressedLen = UInt32(payload.count)
            let localOffset = UInt32(archive.count)
            let flags: UInt16 = 1 << 11 // UTF-8 filename

            // Local File Header
            archive.append(BinaryEncode.uint32LE(localHeaderSignature))
            archive.append(BinaryEncode.uint16LE(20)) // version needed 2.0
            archive.append(BinaryEncode.uint16LE(flags))
            archive.append(BinaryEncode.uint16LE(method))
            archive.append(BinaryEncode.uint16LE(0)) // modTime
            archive.append(BinaryEncode.uint16LE(0)) // modDate
            archive.append(BinaryEncode.uint32LE(crc))
            archive.append(BinaryEncode.uint32LE(compressedLen))
            archive.append(BinaryEncode.uint32LE(uncompressedLen))
            archive.append(BinaryEncode.uint16LE(UInt16(pathData.count)))
            archive.append(BinaryEncode.uint16LE(0)) // extra length
            archive.append(pathData)
            archive.append(payload)

            // Central Directory Header
            centralDirectory.append(BinaryEncode.uint32LE(centralHeaderSignature))
            centralDirectory.append(BinaryEncode.uint16LE(20)) // version made by
            centralDirectory.append(BinaryEncode.uint16LE(20)) // version needed
            centralDirectory.append(BinaryEncode.uint16LE(flags))
            centralDirectory.append(BinaryEncode.uint16LE(method))
            centralDirectory.append(BinaryEncode.uint16LE(0)) // modTime
            centralDirectory.append(BinaryEncode.uint16LE(0)) // modDate
            centralDirectory.append(BinaryEncode.uint32LE(crc))
            centralDirectory.append(BinaryEncode.uint32LE(compressedLen))
            centralDirectory.append(BinaryEncode.uint32LE(uncompressedLen))
            centralDirectory.append(BinaryEncode.uint16LE(UInt16(pathData.count)))
            centralDirectory.append(BinaryEncode.uint16LE(0)) // extra
            centralDirectory.append(BinaryEncode.uint16LE(0)) // comment
            centralDirectory.append(BinaryEncode.uint16LE(0)) // diskStart
            centralDirectory.append(BinaryEncode.uint16LE(0)) // internalAttrs
            centralDirectory.append(BinaryEncode.uint32LE(0)) // externalAttrs
            centralDirectory.append(BinaryEncode.uint32LE(localOffset))
            centralDirectory.append(pathData)
        }

        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDirectory.count)
        archive.append(centralDirectory)

        // End of Central Directory (EOCD)
        archive.append(BinaryEncode.uint32LE(eocdSignature))
        archive.append(BinaryEncode.uint16LE(0)) // disk number
        archive.append(BinaryEncode.uint16LE(0)) // cd disk
        archive.append(BinaryEncode.uint16LE(UInt16(entries.count)))
        archive.append(BinaryEncode.uint16LE(UInt16(entries.count)))
        archive.append(BinaryEncode.uint32LE(cdSize))
        archive.append(BinaryEncode.uint32LE(cdOffset))
        archive.append(BinaryEncode.uint16LE(0)) // comment length

        return archive
    }

    // MARK: - Compression Framework Streaming Raw DEFLATE / INFLATE

    internal static func inflateRawDeflate(
        _ compressed: Data,
        expectedSizeHint: Int = 65536,
        maxOutputBytes: Int = 512 * 1024 * 1024
    ) throws -> Data {
        guard !compressed.isEmpty else { return Data() }

        let dummyPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { dummyPtr.deallocate() }

        var stream = compression_stream(
            dst_ptr: dummyPtr,
            dst_size: 0,
            src_ptr: UnsafePointer(dummyPtr),
            src_size: 0,
            state: nil
        )
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw SonoKeepError.corruptFile("Failed to initialize zlib inflate stream")
        }
        defer { compression_stream_destroy(&stream) }

        let chunkSize = 65536
        let outBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { outBuffer.deallocate() }

        var output = Data(capacity: min(max(expectedSizeHint, 1024), maxOutputBytes))
        let ratioCeilingU64 = Self.maxSafeUncompressedBytes(forCompressedSize: UInt64(compressed.count))
        let ratioCeiling = min(maxOutputBytes, Int(min(ratioCeilingU64, UInt64(Int.max))))

        try compressed.withUnsafeBytes { rawSrc in
            guard let srcBase = rawSrc.bindMemory(to: UInt8.self).baseAddress else { return }
            stream.src_ptr = srcBase
            stream.src_size = rawSrc.count

            while true {
                stream.dst_ptr = outBuffer
                stream.dst_size = chunkSize

                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    if output.count + produced > ratioCeiling {
                        throw SonoKeepError.corruptFile(String(localized: "ZIP DEFLATE stream exceeded safe expansion limit (possible zip bomb)"))
                    }
                    output.append(outBuffer, count: produced)
                }

                if status == COMPRESSION_STATUS_END {
                    break
                } else if status == COMPRESSION_STATUS_OK {
                    if produced == 0 && stream.src_size == 0 {
                        throw SonoKeepError.corruptFile(String(localized: "Truncated DEFLATE stream inside ZIP"))
                    }
                    continue
                } else {
                    throw SonoKeepError.corruptFile(String(localized: "Corrupt DEFLATE stream inside ZIP"))
                }
            }
        }

        return output
    }

    internal static func deflateRaw(_ uncompressed: Data) throws -> Data {
        guard !uncompressed.isEmpty else { return Data() }

        let dummyPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { dummyPtr.deallocate() }

        var stream = compression_stream(
            dst_ptr: dummyPtr,
            dst_size: 0,
            src_ptr: UnsafePointer(dummyPtr),
            src_size: 0,
            state: nil
        )
        guard compression_stream_init(&stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw SonoKeepError.tagWriteFailure("Failed to initialize zlib deflate stream")
        }
        defer { compression_stream_destroy(&stream) }

        let chunkSize = 65536
        let outBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { outBuffer.deallocate() }

        var output = Data(capacity: max(uncompressed.count / 2, 256))

        try uncompressed.withUnsafeBytes { rawSrc in
            guard let srcBase = rawSrc.bindMemory(to: UInt8.self).baseAddress else { return }
            stream.src_ptr = srcBase
            stream.src_size = rawSrc.count

            while true {
                stream.dst_ptr = outBuffer
                stream.dst_size = chunkSize

                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    output.append(outBuffer, count: produced)
                }

                if status == COMPRESSION_STATUS_END {
                    break
                } else if status == COMPRESSION_STATUS_OK {
                    continue
                } else {
                    throw SonoKeepError.tagWriteFailure(String(localized: "DEFLATE compression failed"))
                }
            }
        }

        return output
    }

    // MARK: - Internal ZIP Helpers

    private static func findEOCDOffset(in data: Data) -> Int? {
        let minOffset = max(0, data.count - 65535 - 22)
        var pos = data.count - 22
        while pos >= minOffset {
            let i = data.startIndex + pos
            if data[i] == 0x50 && data[i + 1] == 0x4B && data[i + 2] == 0x05 && data[i + 3] == 0x06 {
                let commentLen = Int(UInt16(data[i + 20]) | (UInt16(data[i + 21]) << 8))
                if pos + 22 + commentLen == data.count {
                    return pos
                }
            }
            pos -= 1
        }
        return nil
    }

    private static func applyZIP64Extra(
        _ extra: Data,
        uncompressedSize: inout UInt64,
        compressedSize: inout UInt64,
        localHeaderOffset: inout UInt64
    ) {
        var r = BinaryReader(data: extra)
        while r.remaining >= 4 {
            guard let headerID = try? r.readUInt16LE(),
                  let blockSize = try? r.readUInt16LE(),
                  Int(blockSize) <= r.remaining else {
                break
            }
            if headerID == 0x0001 {
                let blockEnd = r.offset + Int(blockSize)
                if uncompressedSize == 0xFFFFFFFF && r.offset + 8 <= blockEnd, let v = try? r.readUInt64LE() {
                    uncompressedSize = v
                }
                if compressedSize == 0xFFFFFFFF && r.offset + 8 <= blockEnd, let v = try? r.readUInt64LE() {
                    compressedSize = v
                }
                if localHeaderOffset == 0xFFFFFFFF && r.offset + 8 <= blockEnd, let v = try? r.readUInt64LE() {
                    localHeaderOffset = v
                }
                break
            } else {
                try? r.skip(Int(blockSize))
            }
        }
    }

    private static func isMacOSJunkEntry(_ path: String) -> Bool {
        let components = path.split(separator: "/").map(String.init)
        if components.contains("__MACOSX") { return true }
        if let last = components.last {
            if last == ".DS_Store" || last.hasPrefix("._") { return true }
        }
        return false
    }

    internal static func maxSafeUncompressedBytes(forCompressedSize compressedSize: UInt64) -> UInt64 {
        let floorBytes: UInt64 = 128 * 1024 * 1024 // 128 MiB floor + 1100:1 ceiling allows legitimate silent uncompressed WAV/BMP tracks (DEFLATE max ~1032:1)
        let (product, overflow) = compressedSize.multipliedReportingOverflow(by: 1100)
        let scaled = overflow ? UInt64.max : product
        return max(floorBytes, scaled)
    }

    /// Resolves symlinks on the deepest existing ancestor (or dangling symlink chain) of `url`,
    /// expanding up to 16 hops and returning `nil` if a cycle or excessive hop count is encountered.
    private static func resolvedPathViaDeepestExistingAncestor(for url: URL) -> String? {
        let fm = FileManager.default
        let maxSymlinkHops = 16
        var candidate = url.standardizedFileURL
        var visited: Set<String> = []

        for _ in 0...maxSymlinkHops {
            var current = candidate.standardizedFileURL
            var trailing: [String] = []
            var hitDanglingSymlink = false

            while !fm.fileExists(atPath: current.path) {
                if let linkDest = try? fm.destinationOfSymbolicLink(atPath: current.path) {
                    guard visited.insert(current.path).inserted else {
                        return nil
                    }
                    let target = linkDest.hasPrefix("/")
                        ? URL(fileURLWithPath: linkDest)
                        : current.deletingLastPathComponent().appendingPathComponent(linkDest)
                    var nextURL = target.standardizedFileURL
                    for comp in trailing.reversed() {
                        nextURL.appendPathComponent(comp)
                    }
                    candidate = nextURL.standardizedFileURL
                    hitDanglingSymlink = true
                    break
                }
                let parent = current.deletingLastPathComponent()
                if parent.path == current.path { break }
                trailing.append(current.lastPathComponent)
                current = parent
            }

            if hitDanglingSymlink {
                continue
            }

            var resolved = current.resolvingSymlinksInPath().standardizedFileURL
            for comp in trailing.reversed() {
                resolved.appendPathComponent(comp)
            }
            let finalURL = resolved.standardizedFileURL
            if finalURL.path == candidate.path {
                return finalURL.path
            }
            guard visited.insert(candidate.path).inserted else {
                return nil
            }
            candidate = finalURL
        }

        return nil
    }

    internal static func validatedDestinationURL(
        relativePath: String,
        destRoot: URL,
        destRootPath: String
    ) throws -> URL {
        if relativePath.hasPrefix("/") || ImporterPathRemapper.isWindowsDrivePath(relativePath) {
            throw SonoKeepError.corruptFile(String(localized: "ZIP entry uses unsafe absolute path: '\(relativePath)'"))
        }
        let components = relativePath.split(separator: "/").map(String.init)
        if components.contains("..") {
            throw SonoKeepError.corruptFile(String(localized: "ZIP entry attempts directory traversal (Zip-Slip): '\(relativePath)'"))
        }
        guard let resolvedRootPath = resolvedPathViaDeepestExistingAncestor(for: destRoot) else {
            throw SonoKeepError.corruptFile(String(localized: "ZIP entry escapes destination directory: '\(relativePath)'"))
        }
        let resolvedRoot = URL(fileURLWithPath: resolvedRootPath)
        let resolvedRootPrefix = resolvedRootPath.hasSuffix("/") ? resolvedRootPath : (resolvedRootPath + "/")

        let candidate = resolvedRoot.appendingPathComponent(relativePath).standardizedFileURL
        guard let candidatePath = resolvedPathViaDeepestExistingAncestor(for: candidate),
              candidatePath != resolvedRootPath,
              candidatePath.hasPrefix(resolvedRootPrefix) else {
            throw SonoKeepError.corruptFile(String(localized: "ZIP entry escapes destination directory: '\(relativePath)'"))
        }
        return URL(fileURLWithPath: candidatePath)
    }
}

// MARK: - New Music Inbox Models

public enum InboxDownloadSource: String, Codable, CaseIterable, Sendable, Hashable {
    case bandcamp
    case qobuz
    case xldRip
    case generic
}

public enum InboxIssueKind: String, Codable, CaseIterable, Sendable, Hashable {
    case missingArtwork
    case lowResArtwork
    case missingTags
    case messyBandcampFilename
    case numberingGap
    case mixedAudioFormats
    case duplicateInLibrary
    case corruptFile
    case zipExtractionWarning
}

public struct InboxIssue: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(kind.rawValue)-\(message)" }
    public var kind: InboxIssueKind
    public var severity: IssueSeverity
    public var message: String

    public init(kind: InboxIssueKind, severity: IssueSeverity, message: String) {
        self.kind = kind
        self.severity = severity
        self.message = message
    }
}

public struct BandcampParsedFilename: Codable, Sendable, Hashable {
    public var artist: String
    public var album: String
    public var discNumber: Int?
    public var trackNumber: Int
    public var title: String

    public init(artist: String, album: String, discNumber: Int? = nil, trackNumber: Int, title: String) {
        self.artist = artist
        self.album = album
        self.discNumber = discNumber
        self.trackNumber = trackNumber
        self.title = title
    }
}

public struct InboxTrackItem: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { track.id }
    public var track: Track
    public var sourceURL: URL
    public var proposedDestinationURL: URL
    public var collisionResolved: Bool
    public var parsedFromBandcampFilename: Bool

    public init(
        track: Track,
        sourceURL: URL,
        proposedDestinationURL: URL,
        collisionResolved: Bool = false,
        parsedFromBandcampFilename: Bool = false
    ) {
        self.track = track
        self.sourceURL = sourceURL
        self.proposedDestinationURL = proposedDestinationURL
        self.collisionResolved = collisionResolved
        self.parsedFromBandcampFilename = parsedFromBandcampFilename
    }
}

public struct InboxAlbumGroup: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var artist: String
    public var album: String
    public var year: Int?
    public var source: InboxDownloadSource
    public var sourceDirectory: URL
    public var extractedFromZipURL: URL?
    public var tracks: [InboxTrackItem]
    public var sidecarArtworkURLs: [URL]
    public var bookletAndLogURLs: [URL]
    public var issues: [InboxIssue]
    public var proposedDestinationDirectory: URL?
    public var totalBytes: Int64
    public var isLossless: Bool
    public var isHiRes: Bool

    public var trackCount: Int { tracks.count }
    public var hasCriticalIssues: Bool { issues.contains { $0.severity == .critical } }
    public var isReadyToFile: Bool { !tracks.isEmpty && !hasCriticalIssues }

    public init(
        id: UUID = UUID(),
        artist: String,
        album: String,
        year: Int? = nil,
        source: InboxDownloadSource = .generic,
        sourceDirectory: URL,
        extractedFromZipURL: URL? = nil,
        tracks: [InboxTrackItem] = [],
        sidecarArtworkURLs: [URL] = [],
        bookletAndLogURLs: [URL] = [],
        issues: [InboxIssue] = [],
        proposedDestinationDirectory: URL? = nil,
        totalBytes: Int64 = 0,
        isLossless: Bool = false,
        isHiRes: Bool = false
    ) {
        self.id = id
        self.artist = artist
        self.album = album
        self.year = year
        self.source = source
        self.sourceDirectory = sourceDirectory
        self.extractedFromZipURL = extractedFromZipURL
        self.tracks = tracks
        self.sidecarArtworkURLs = sidecarArtworkURLs
        self.bookletAndLogURLs = bookletAndLogURLs
        self.issues = issues
        self.proposedDestinationDirectory = proposedDestinationDirectory
        self.totalBytes = totalBytes
        self.isLossless = isLossless
        self.isHiRes = isHiRes
    }
}

public struct InboxScanResult: Codable, Sendable, Hashable {
    public var scannedAt: Date
    public var watchFolders: [URL]
    public var extractedArchives: [ExtractedZipRecord]
    public var albumGroups: [InboxAlbumGroup]
    public var warnings: [String]

    public var albumCount: Int { albumGroups.count }
    public var totalTrackCount: Int { albumGroups.reduce(0) { $0 + $1.trackCount } }

    public init(
        scannedAt: Date = Date(),
        watchFolders: [URL] = [],
        extractedArchives: [ExtractedZipRecord] = [],
        albumGroups: [InboxAlbumGroup] = [],
        warnings: [String] = []
    ) {
        self.scannedAt = scannedAt
        self.watchFolders = watchFolders
        self.extractedArchives = extractedArchives
        self.albumGroups = albumGroups
        self.warnings = warnings
    }
}

public struct InboxSidecarMove: Codable, Sendable, Hashable {
    public var sourcePath: String
    public var destinationPath: String

    public init(sourcePath: String, destinationPath: String) {
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
    }

    public var moveRecord: FileMoveRecord {
        FileMoveRecord(trackID: UUID(), sourcePath: sourcePath, destinationPath: destinationPath)
    }
}

public struct InboxFilePreview: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { groupID }
    public var groupID: UUID
    public var artist: String
    public var album: String
    public var organizePlan: [OrganizePlanItem]
    public var sidecarMoves: [InboxSidecarMove]
    public var destinationDirectory: URL?
    public var warnings: [String]

    public init(
        groupID: UUID,
        artist: String,
        album: String,
        organizePlan: [OrganizePlanItem] = [],
        sidecarMoves: [InboxSidecarMove] = [],
        destinationDirectory: URL? = nil,
        warnings: [String] = []
    ) {
        self.groupID = groupID
        self.artist = artist
        self.album = album
        self.organizePlan = organizePlan
        self.sidecarMoves = sidecarMoves
        self.destinationDirectory = destinationDirectory
        self.warnings = warnings
    }
}

public struct InboxFilingTransaction: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var filedAt: Date
    public var groupID: UUID
    public var artist: String
    public var album: String
    public var trackMoves: [FileMoveRecord]
    public var sidecarMoves: [FileMoveRecord]
    public var filedTracks: [Track]
    public var isUndone: Bool
    /// The folder of the library the album was filed into. Nil in journals of older versions.
    public var library: String?
    /// Destination library root folder used when filing this album, so Undo can tell whether the
    /// drive or library folder itself is away vs. a single file deleted by the user. Nil in older journals.
    public var destinationRoot: String?
    /// Set by Undo when a file came back under another name, because its old one was taken again.
    public var restoredUnderOtherNames: Bool?
    /// Written down before the first file moved. Only seen after the app ended in the middle of it.
    var isPlanned: Bool?

    public init(
        id: UUID = UUID(),
        filedAt: Date = Date(),
        groupID: UUID,
        artist: String,
        album: String,
        trackMoves: [FileMoveRecord] = [],
        sidecarMoves: [FileMoveRecord] = [],
        filedTracks: [Track] = [],
        isUndone: Bool = false,
        library: String? = nil,
        destinationRoot: String? = nil
    ) {
        self.id = id
        self.filedAt = filedAt
        self.groupID = groupID
        self.artist = artist
        self.album = album
        self.trackMoves = trackMoves
        self.sidecarMoves = sidecarMoves
        self.filedTracks = filedTracks
        self.isUndone = isUndone
        self.library = library
        self.destinationRoot = destinationRoot
    }
}

// MARK: - New Music Inbox Service

public final class NewMusicInboxService: @unchecked Sendable {

    public static let defaultOrganizePattern = "%albumartist%/%year% - %album%/%track:02d% %title%"

    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "tiff", "tif", "bmp"]
    private static let bookletAndLogExtensions: Set<String> = ["pdf", "log", "cue", "txt"]

    private struct SessionState: Codable {
        var batches: [[InboxFilingTransaction]] = []
        var allTransactions: [InboxFilingTransaction] = []
    }

    private let stateLock = OSAllocatedUnfairLock(initialState: SessionState())
    private let journalURL: URL?

    /// P1-4: Pass a `journalURL` to persist filing undo transactions durably across app relaunches.
    public init(journalURL: URL? = nil) {
        self.journalURL = journalURL
        if let journalURL,
           let raw = try? Data(contentsOf: journalURL),
           let decoded = try? JSONDecoder().decodeStored(SessionState.self, from: raw) {
            var state = decoded
            // What did not move any more is still in the Inbox.
            state.batches = state.batches.map { $0.compactMap(Self.whatMoved) }.filter { !$0.isEmpty }
            state.allTransactions = state.allTransactions.compactMap(Self.whatMoved)
            // Version 1.0 had one library and did not name it. It is the one in the folder of this journal.
            let onlyLibrary = journalURL.deletingLastPathComponent().standardizedFileURL.path
            state.batches = state.batches.map { $0.map { Self.named($0, library: onlyLibrary) } }
            state.allTransactions = state.allTransactions.map { Self.named($0, library: onlyLibrary) }
            let loaded = state
            stateLock.withLock { $0 = loaded }
        }
    }

    private static func named(_ filing: InboxFilingTransaction, library: String) -> InboxFilingTransaction {
        guard filing.library == nil else { return filing }
        var named = filing
        named.library = library
        return named
    }

    /// The part of a filing that was carried out before the app ended. Nil when nothing was.
    private static func whatMoved(_ filing: InboxFilingTransaction) -> InboxFilingTransaction? {
        guard filing.isPlanned == true else { return filing }
        let fm = FileManager.default
        let isStillThere: (FileMoveRecord) -> Bool = {
            fm.fileExists(atPath: $0.sourcePath) && !fm.fileExists(atPath: $0.destinationPath)
        }
        let stayed = Set(filing.trackMoves.filter(isStillThere).map(\.destinationPath))
        var moved = filing
        moved.isPlanned = nil
        moved.trackMoves.removeAll { stayed.contains($0.destinationPath) }
        moved.sidecarMoves.removeAll(where: isStillThere)
        moved.filedTracks.removeAll { stayed.contains($0.filePath) }
        return moved.trackMoves.isEmpty && moved.sidecarMoves.isEmpty ? nil : moved
    }

    private func persistJournalLocked(_ state: SessionState) {
        guard let journalURL else { return }
        do {
            try FileManager.default.createDirectory(at: journalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(state)
            try data.write(to: journalURL, options: .atomic)
        } catch {
            // Non-fatal: in-memory undo stack remains active even if journal write fails
        }
    }

    public var undoStackCount: Int {
        stateLock.withLock { $0.batches.count }
    }

    /// The newest filing of a library that can still be undone, named by its first transaction.
    public func lastFiling(inLibrary library: String) -> UUID? {
        stateLock.withLock { state in state.batches.last { $0.first?.library == library }?.first?.id }
    }

    public var sessionTransactions: [InboxFilingTransaction] {
        stateLock.withLock { $0.allTransactions }
    }

    // MARK: - Bandcamp Filename Parser

    /// Parses Bandcamp's standard flat download filenames such as:
    /// - `"Artist - Album - 01 Track Title.flac"`
    /// - `"Artist - Album - 1-01 Track Title.flac"`
    /// - `"Artist - Album - 01 - Track Title.flac"`
    public static func parseBandcampFilename(_ filename: String) -> BandcampParsedFilename? {
        let stem = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stem.isEmpty else { return nil }

        let parts = stem.components(separatedBy: " - ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard parts.count >= 3 else { return nil }

        // Variant A: "Artist - Album - 01 - Track Title" (4+ parts where parts[n-2] is pure track number)
        if parts.count >= 4 {
            let numPart = parts[parts.count - 2]
            if let (disc, num) = parsePureTrackNumber(numPart) {
                let artist = parts[0]
                let album = parts[1..<(parts.count - 2)].joined(separator: " - ")
                let title = parts[parts.count - 1]
                if !artist.isEmpty && !album.isEmpty && !title.isEmpty {
                    return BandcampParsedFilename(
                        artist: artist,
                        album: album,
                        discNumber: disc,
                        trackNumber: num,
                        title: title
                    )
                }
            }
        }

        // Variant B: "Artist - Album - 01 Track Title" or "Artist - Album - 1-01 Track Title"
        let lastPart = parts[parts.count - 1]
        if let (disc, num, title) = parseNumberAndTitle(lastPart) {
            let artist = parts[0]
            let album = parts[1..<(parts.count - 1)].joined(separator: " - ")
            if !artist.isEmpty && !album.isEmpty && !title.isEmpty {
                return BandcampParsedFilename(
                    artist: artist,
                    album: album,
                    discNumber: disc,
                    trackNumber: num,
                    title: title
                )
            }
        }

        return nil
    }

    // MARK: - Watch Folder Scanning & Auto-Extraction

    /// Scans one or more user-configured watch folders (Bandcamp downloads, Qobuz downloads, XLD rips),
    /// auto-extracts Bandcamp `.zip` downloads into clean staging directories using `PureSwiftZipExtractor`,
    /// groups tracks into structured `InboxAlbumGroup`s with issue detection, and computes proposed
    /// rule-based destination paths via `FileOrganizer`.
    ///
    /// `onProgress` hears how many songs are read and how many there are. Before the first one it hears (0, 0) for each
    /// archive that is unpacked, as the number of songs is not known yet. The scan ends when it throws; it never changes
    /// anything in the watch folders.
    public func scan(
        watchFolders: [URL],
        libraryRoot: URL,
        organizePattern: String = NewMusicInboxService.defaultOrganizePattern,
        stagingDirectory: URL? = nil,
        existingLibraryTracks: [Track] = [],
        autoExtractZips: Bool = true,
        fat32Safe: Bool = true,
        isMacAppStore: Bool = AppDistribution.isMacAppStore,
        onProgress: ((_ done: Int, _ total: Int) throws -> Void)? = nil
    ) throws -> InboxScanResult {
        let fm = FileManager.default
        var warnings: [String] = []
        var extractedArchives: [ExtractedZipRecord] = []
        var scanRoots: [(url: URL, extractedFromZip: URL?, watchRoot: URL)] = []

        let resolvedStagingRoot: URL = stagingDirectory?.standardizedFileURL
            ?? fm.temporaryDirectory.appendingPathComponent("SonoKeepInboxStaging", isDirectory: true)

        for folder in watchFolders {
            let stdFolder = folder.standardizedFileURL
            guard fm.fileExists(atPath: stdFolder.path) else {
                warnings.append(String(localized: "Watch folder not found: \(stdFolder.path)"))
                continue
            }

            // 1. Discover & auto-extract .zip archives in this watch folder
            if autoExtractZips {
                let zipURLs = discoverZipFiles(in: stdFolder)
                for zipURL in zipURLs {
                    try onProgress?(0, 0)
                    let targetStaging = stagingSubdirectory(for: zipURL, stagingRoot: resolvedStagingRoot)
                    do {
                        let record = try PureSwiftZipExtractor.extract(archiveURL: zipURL, to: targetStaging)
                        extractedArchives.append(record)
                        scanRoots.append((url: targetStaging, extractedFromZip: zipURL, watchRoot: stdFolder))
                    } catch {
                        warnings.append(String(localized: "Could not unpack “\(zipURL.lastPathComponent)”: \(error.plainText)"))
                    }
                }
            }

            // 2. Scan loose / already-unpacked directories inside watch folder
            scanRoots.append((url: stdFolder, extractedFromZip: nil, watchRoot: stdFolder))
        }

        // Collect existing library album keys & file keys for duplicate detection
        let existingAlbumKeys = Set(existingLibraryTracks.compactMap { track -> String? in
            let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !album.isEmpty else { return nil }
            let artist = track.albumArtistDisplay.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return "\(artist)|\(album)"
        })
        let existingPathKeys = Set(existingLibraryTracks.map { CanonicalPath.key($0.filePath) })

        // Discover audio files & sidecars grouped by source directory
        struct FolderInventory {
            var directory: URL
            var extractedFromZip: URL?
            var watchRoot: URL
            var audioFiles: [URL] = []
            var imageFiles: [URL] = []
            var bookletLogFiles: [URL] = []
        }

        var inventoriesByDirPath: [String: FolderInventory] = [:]
        var seenAudioPaths: Set<String> = []
        var skippedWMACount = 0

        for root in scanRoots {
            guard let enumerator = fm.enumerator(
                at: root.url,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for case let fileURL as URL in enumerator {
                let stdURL = fileURL.standardizedFileURL
                guard (try? stdURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }

                // Skip files inside staging if staging lives under a watch folder (avoid double-counting)
                if root.extractedFromZip == nil && stdURL.path.hasPrefix(resolvedStagingRoot.path + "/") {
                    continue
                }

                let ext = stdURL.pathExtension.lowercased()
                let parentDir = stdURL.deletingLastPathComponent().standardizedFileURL
                let dirKey = parentDir.path

                if AudioFormat.isSupportedInCurrentBuild(fileExtension: ext, isMacAppStore: isMacAppStore) {
                    let canonical = CanonicalPath.key(stdURL.path)
                    guard !seenAudioPaths.contains(canonical) else { continue }
                    seenAudioPaths.insert(canonical)
                    var inv = inventoriesByDirPath[dirKey] ?? FolderInventory(
                        directory: parentDir,
                        extractedFromZip: root.extractedFromZip,
                        watchRoot: root.watchRoot
                    )
                    inv.audioFiles.append(stdURL)
                    inventoriesByDirPath[dirKey] = inv
                } else if AudioFormat.isUnsupportedInMacAppStore(fileExtension: ext, isMacAppStore: isMacAppStore) {
                    skippedWMACount += 1
                } else if Self.imageExtensions.contains(ext) {
                    var inv = inventoriesByDirPath[dirKey] ?? FolderInventory(
                        directory: parentDir,
                        extractedFromZip: root.extractedFromZip,
                        watchRoot: root.watchRoot
                    )
                    inv.imageFiles.append(stdURL)
                    inventoriesByDirPath[dirKey] = inv
                } else if Self.bookletAndLogExtensions.contains(ext) {
                    var inv = inventoriesByDirPath[dirKey] ?? FolderInventory(
                        directory: parentDir,
                        extractedFromZip: root.extractedFromZip,
                        watchRoot: root.watchRoot
                    )
                    inv.bookletLogFiles.append(stdURL)
                    inventoriesByDirPath[dirKey] = inv
                }
            }
        }

        // Build structured InboxAlbumGroups
        var albumGroups: [InboxAlbumGroup] = []
        let songCount = inventoriesByDirPath.values.reduce(0) { $0 + $1.audioFiles.count }
        var songsRead = 0

        for dirKey in inventoriesByDirPath.keys.sorted() {
            guard let inv = inventoriesByDirPath[dirKey], !inv.audioFiles.isEmpty else { continue }

            let sortedAudio = inv.audioFiles.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            let sortedImages = inv.imageFiles.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            let sortedExtras = inv.bookletLogFiles.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

            // Read & normalize each track; bucket by (albumArtist, album) within the folder
            struct TrackRecord {
                var track: Track
                var sourceURL: URL
                var parsedFromBandcamp: Bool
                var readFailureReason: String?
            }

            var buckets: [String: [TrackRecord]] = [:]
            var bucketOrder: [String] = []

            for audioURL in sortedAudio {
                try onProgress?(songsRead, songCount)
                songsRead += 1
                let parsedBandcamp = Self.parseBandcampFilename(audioURL.lastPathComponent)
                var readFailure: String? = nil
                var track: Track

                do {
                    let (readTrack, _) = try MetadataIO.readTrack(at: audioURL)
                    track = readTrack
                } catch {
                    readFailure = error.localizedDescription
                    let ext = audioURL.pathExtension.lowercased()
                    let format = AudioFormat.from(fileExtension: ext)
                    let sz = (try? audioURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                    track = Track(
                        filePath: audioURL.path,
                        fileSize: sz,
                        isCorrupt: true,
                        corruptionReason: error.localizedDescription,
                        format: format,
                        codecName: format.displayName,
                        isLossless: format.isLossless
                    )
                }

                // Clean up Bandcamp naming when tags are missing or still hold the flat Bandcamp filename
                if let bc = parsedBandcamp {
                    if track.artists.isEmpty {
                        track.artists = [bc.artist]
                    }
                    if track.albumArtists.isEmpty {
                        track.albumArtists = [bc.artist]
                    }
                    if track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        track.album = bc.album
                    }
                    let trimmedTitle = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let stem = audioURL.deletingPathExtension().lastPathComponent
                    if trimmedTitle.isEmpty || trimmedTitle == stem {
                        track.title = bc.title
                    }
                    if track.trackNumber == nil {
                        track.trackNumber = bc.trackNumber
                    }
                    if track.discNumber == nil, let d = bc.discNumber {
                        track.discNumber = d
                    }
                } else {
                    // Fallback: extract leading track number + folder name when tags are empty
                    if track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let stem = audioURL.deletingPathExtension().lastPathComponent
                        if let (disc, num, cleanTitle) = Self.parseNumberAndTitle(stem) {
                            track.title = cleanTitle
                            if track.trackNumber == nil { track.trackNumber = num }
                            if track.discNumber == nil, let d = disc { track.discNumber = d }
                        } else {
                            track.title = stem
                        }
                    }
                    if track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let dirName = inv.directory.lastPathComponent
                        if let sep = dirName.range(of: " - ") {
                            let inferredArtist = String(dirName[..<sep.lowerBound]).trimmingCharacters(in: .whitespaces)
                            let inferredAlbum = String(dirName[sep.upperBound...]).trimmingCharacters(in: .whitespaces)
                            if track.artists.isEmpty && !inferredArtist.isEmpty { track.artists = [inferredArtist] }
                            if track.albumArtists.isEmpty && !inferredArtist.isEmpty { track.albumArtists = [inferredArtist] }
                            if !inferredAlbum.isEmpty { track.album = inferredAlbum }
                        } else {
                            track.album = dirName
                        }
                    }
                    if track.albumArtists.isEmpty && !track.artists.isEmpty {
                        track.albumArtists = track.artists
                    }
                }

                let groupArtist = track.albumArtistDisplay.isEmpty ? "Unknown Artist" : track.albumArtistDisplay
                let groupAlbum = track.album.isEmpty ? inv.directory.lastPathComponent : track.album
                let bucketKey = "\(groupArtist.lowercased())|\(groupAlbum.lowercased())"

                if buckets[bucketKey] == nil {
                    bucketOrder.append(bucketKey)
                }
                buckets[bucketKey, default: []].append(TrackRecord(
                    track: track,
                    sourceURL: audioURL,
                    parsedFromBandcamp: parsedBandcamp != nil,
                    readFailureReason: readFailure
                ))
            }

            let albumImages = Self.albumImages(ofSheetsIn: sortedExtras)
            for bucketKey in bucketOrder {
                guard let records = buckets[bucketKey], !records.isEmpty else { continue }
                let sortedRecords = records.sorted { lhs, rhs in
                    let d1 = lhs.track.discNumber ?? 1
                    let d2 = rhs.track.discNumber ?? 1
                    if d1 != d2 { return d1 < d2 }
                    let t1 = lhs.track.trackNumber ?? Int.max
                    let t2 = rhs.track.trackNumber ?? Int.max
                    if t1 != t2 { return t1 < t2 }
                    return lhs.sourceURL.lastPathComponent.localizedStandardCompare(rhs.sourceURL.lastPathComponent) == .orderedAscending
                }

                let tracks = sortedRecords.map(\.track)
                let organizePlan = FileOrganizer.previewOrganizePlan(
                    tracks: tracks,
                    rootDirectory: libraryRoot,
                    pattern: organizePattern,
                    fat32Safe: fat32Safe,
                    albumImages: albumImages
                )

                var trackItems: [InboxTrackItem] = []
                for (rec, planItem) in zip(sortedRecords, organizePlan) {
                    trackItems.append(InboxTrackItem(
                        track: rec.track,
                        sourceURL: rec.sourceURL,
                        proposedDestinationURL: URL(fileURLWithPath: planItem.destinationPath),
                        collisionResolved: planItem.collisionResolved,
                        parsedFromBandcampFilename: rec.parsedFromBandcamp
                    ))
                }

                let firstTrack = tracks[0]
                let albumArtist = firstTrack.albumArtistDisplay.isEmpty ? "Unknown Artist" : firstTrack.albumArtistDisplay
                let albumTitle = firstTrack.album.isEmpty ? inv.directory.lastPathComponent : firstTrack.album
                let albumYear = tracks.compactMap(\.year).first
                let totalBytes = tracks.reduce(Int64(0)) { $0 + $1.fileSize }
                let allLossless = !tracks.isEmpty && tracks.allSatisfy(\.isLossless)
                let anyHiRes = tracks.contains(where: \.computedIsHiRes)

                let sourceKind = classifySource(
                    directory: inv.directory,
                    watchRoot: inv.watchRoot,
                    extractedFromZip: inv.extractedFromZip,
                    records: sortedRecords.map { ($0.parsedFromBandcamp, $0.track) },
                    bookletAndLogURLs: sortedExtras
                )

                // Issue detection
                var issues: [InboxIssue] = []

                let corruptCount = sortedRecords.filter { $0.readFailureReason != nil }.count
                if corruptCount > 0 {
                    issues.append(InboxIssue(
                        kind: .corruptFile,
                        severity: .critical,
                        message: String(localized: "\(countText(corruptCount, "audio file")) could not be read and may be damaged")
                    ))
                }

                let bandcampNamedCount = sortedRecords.filter(\.parsedFromBandcamp).count
                if bandcampNamedCount > 0 {
                    issues.append(InboxIssue(
                        kind: .messyBandcampFilename,
                        severity: .info,
                        message: String(localized: "Cleaned Bandcamp naming on \(countText(bandcampNamedCount, "track"))")
                    ))
                }

                let hasEmbeddedArt = tracks.contains { $0.hasFrontCover || $0.artworkHash != nil }
                let hasSidecarArt = !sortedImages.isEmpty
                if !hasEmbeddedArt && !hasSidecarArt {
                    issues.append(InboxIssue(
                        kind: .missingArtwork,
                        severity: .warning,
                        message: String(localized: "No embedded cover art or sidecar cover image found")
                    ))
                } else {
                    let maxEmbeddedDim = tracks.map { max($0.artworkWidth, $0.artworkHeight) }.max() ?? 0
                    var maxSidecarDim = 0
                    for imgURL in sortedImages {
                        if let imgData = try? Data(contentsOf: imgURL),
                           let dims = ArtworkManager.inspectImage(imgData) {
                            maxSidecarDim = max(maxSidecarDim, max(dims.width, dims.height))
                        }
                    }
                    let bestDim = max(maxEmbeddedDim, maxSidecarDim)
                    if bestDim > 0 && bestDim < 500 {
                        issues.append(InboxIssue(
                            kind: .lowResArtwork,
                            severity: .warning,
                            message: String(localized: "Artwork resolution is low (\(bestDim)px; recommended >= 500px)")
                        ))
                    }
                }

                let missingTagTracks = tracks.filter {
                    $0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || $0.artists.isEmpty
                        || $0.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                if !missingTagTracks.isEmpty {
                    issues.append(InboxIssue(
                        kind: .missingTags,
                        severity: .warning,
                        message: String(localized: "\(countText(missingTagTracks.count, "track")) missing title, artist or album tags")
                    ))
                }

                if hasTrackNumberingGap(tracks) {
                    issues.append(InboxIssue(
                        kind: .numberingGap,
                        severity: .warning,
                        message: String(localized: "Track numbering gap or duplicate track number detected")
                    ))
                }

                let distinctFormats = Set(tracks.map(\.format))
                if distinctFormats.count > 1 {
                    issues.append(InboxIssue(
                        kind: .mixedAudioFormats,
                        severity: .info,
                        message: String(localized: "Album contains mixed audio formats (\(distinctFormats.map(\.displayName).sorted().joined(separator: ", ")))")
                    ))
                }

                let dupAlbumKey = "\(albumArtist.lowercased())|\(albumTitle.lowercased())"
                let hasPathDup = trackItems.contains { existingPathKeys.contains(CanonicalPath.key($0.proposedDestinationURL.path)) }
                if existingAlbumKeys.contains(dupAlbumKey) || hasPathDup {
                    issues.append(InboxIssue(
                        kind: .duplicateInLibrary,
                        severity: .warning,
                        message: String(localized: "An album matching '\(albumArtist) - \(albumTitle)' already exists in your library")
                    ))
                }

                let proposedDestDir = trackItems.first?.proposedDestinationURL.deletingLastPathComponent()

                albumGroups.append(InboxAlbumGroup(
                    artist: albumArtist,
                    album: albumTitle,
                    year: albumYear,
                    source: sourceKind,
                    sourceDirectory: inv.directory,
                    extractedFromZipURL: inv.extractedFromZip,
                    tracks: trackItems,
                    sidecarArtworkURLs: sortedImages,
                    bookletAndLogURLs: sortedExtras,
                    issues: issues,
                    proposedDestinationDirectory: proposedDestDir,
                    totalBytes: totalBytes,
                    isLossless: allLossless,
                    isHiRes: anyHiRes
                ))
            }
        }

        if songCount > 0 { try onProgress?(songCount, songCount) }

        if let wmaNotice = AudioFormat.macAppStoreSkippedWMAMessage(count: skippedWMACount) {
            warnings.append(wmaNotice)
        }

        return InboxScanResult(
            scannedAt: Date(),
            watchFolders: watchFolders.map(\.standardizedFileURL),
            extractedArchives: extractedArchives,
            albumGroups: albumGroups,
            warnings: warnings
        )
    }

    // MARK: - Dry-Run Preview

    /// Builds a complete non-destructive dry-run preview of all audio track moves and sidecar moves
    /// (cover art, PDFs, XLD/EAC logs, CUE sheets) before the user approves "File into Library".
    public func previewFileIntoLibrary(
        groups: [InboxAlbumGroup],
        libraryRoot: URL,
        organizePattern: String = NewMusicInboxService.defaultOrganizePattern,
        includeSidecars: Bool = true,
        fat32Safe: Bool = true
    ) -> [InboxFilePreview] {
        var previews: [InboxFilePreview] = []
        let fm = FileManager.default
        // Albums filed together may come from one folder and share its cover, or be parts of the same album.
        var claimedPaths: Set<String> = []
        var claimedSidecars: Set<String> = []

        for group in groups {
            let tracks = group.tracks.map(\.track)
            let plan = FileOrganizer.previewOrganizePlan(
                tracks: tracks,
                rootDirectory: libraryRoot,
                pattern: organizePattern,
                fat32Safe: fat32Safe,
                takenLowerPaths: claimedPaths,
                albumImages: Self.albumImages(ofSheetsIn: group.bookletAndLogURLs)
            )
            claimedPaths.formUnion(plan.map { $0.destinationPath.lowercased() })
            let ownSongs = Set(plan.map { $0.sourcePath.lowercased() })
            let destDir = plan.first.map { URL(fileURLWithPath: $0.destinationPath).deletingLastPathComponent() }

            var sidecarMoves: [InboxSidecarMove] = []
            var warnings: [String] = []

            if includeSidecars, let destDir {
                let sidecars = group.sidecarArtworkURLs + group.bookletAndLogURLs
                for sidecarURL in sidecars {
                    let srcPath = sidecarURL.standardizedFileURL.path
                    guard fm.fileExists(atPath: srcPath), !claimedSidecars.contains(srcPath),
                          !holdsLyricsOfAnotherSong(sidecarURL, ownSongs: ownSongs) else { continue }
                    claimedSidecars.insert(srcPath)
                    let candidateDest = uniqueDestinationURL(
                        baseName: sidecarURL.lastPathComponent,
                        in: destDir,
                        claimedLowerPaths: &claimedPaths
                    )
                    if srcPath != candidateDest.path {
                        sidecarMoves.append(InboxSidecarMove(sourcePath: srcPath, destinationPath: candidateDest.path))
                    }
                }
            }

            if group.hasCriticalIssues {
                warnings.append(String(localized: "Check “\(group.album)” before filing it. It has serious problems."))
            }

            previews.append(InboxFilePreview(
                groupID: group.id,
                artist: group.artist,
                album: group.album,
                organizePlan: plan,
                sidecarMoves: sidecarMoves,
                destinationDirectory: destDir,
                warnings: warnings
            ))
        }

        return previews
    }

    // MARK: - Atomic "File into Library" & Session-Level Undo

    /// Atomically files approved `InboxAlbumGroup`s into `libraryRoot` using `FileOrganizer`.
    /// On ANY error partway through, rolls back all completed moves across all groups in the batch so
    /// the library and watch folders are never left half-moved. Pushes the batch onto the session Undo stack.
    ///
    /// `onProgress` hears after each song how many are filed and how many there are. When it throws, everything goes back
    /// in the same way.
    @discardableResult
    public func fileIntoLibrary(
        groups: [InboxAlbumGroup],
        libraryRoot: URL,
        organizePattern: String = NewMusicInboxService.defaultOrganizePattern,
        includeSidecars: Bool = true,
        removeEmptySourceDirs: Bool = false,
        fat32Safe: Bool = true,
        policy: TagWritePolicy = .canWriteTags,
        library: String? = nil,
        onProgress: ((_ done: Int, _ total: Int) throws -> Void)? = nil
    ) throws -> [InboxFilingTransaction] {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation(String(localized: "Refused to file \(groups.count) inbox album(s) while in read-only mode"))
        }

        let previews = previewFileIntoLibrary(
            groups: groups,
            libraryRoot: libraryRoot,
            organizePattern: organizePattern,
            includeSidecars: includeSidecars,
            fat32Safe: fat32Safe
        )

        var completedTransactions: [InboxFilingTransaction] = []
        var allCompletedTrackMoves: [FileMoveRecord] = []
        var allCompletedSidecarMoves: [FileMoveRecord] = []
        let songCount = previews.reduce(0) { $0 + $1.organizePlan.filter(\.willChange).count }
        var songsFiled = 0
        var newDirs: [URL] = []

        /// Songs of an album with the places they get.
        func filedTracks(_ group: InboxAlbumGroup, _ preview: InboxFilePreview) -> [Track] {
            let destByTrackID = Dictionary(preview.organizePlan.map { ($0.trackID, $0.destinationPath) }, uniquingKeysWith: { first, _ in first })
            return group.tracks.map { item in
                var updated = item.track
                if let newPath = destByTrackID[item.track.id] { updated.filePath = newPath }
                return updated
            }
        }
        // Written down before the first file moves. If the app ends in the middle, the way back is still known.
        let planned = zip(groups, previews).map { group, preview -> InboxFilingTransaction in
            var filing = InboxFilingTransaction(
                groupID: group.id, artist: group.artist, album: group.album,
                trackMoves: FileOrganizer.withLyrics(preview.organizePlan.filter(\.willChange).map(\.moveRecord)),
                sidecarMoves: preview.sidecarMoves.map(\.moveRecord), filedTracks: filedTracks(group, preview),
                library: library, destinationRoot: libraryRoot.standardizedFileURL.path
            )
            filing.isPlanned = true
            return filing
        }
        stateLock.withLock { state in
            var withPlan = state
            withPlan.batches.append(planned)
            withPlan.allTransactions += planned
            persistJournalLocked(withPlan)
        }

        do {
            for (group, preview) in zip(groups, previews) {
                if let folder = preview.destinationDirectory { newDirs += FileOrganizer.missingDirectories(upTo: folder) }
                let plannedTrackMoves = preview.organizePlan.filter(\.willChange).map(\.moveRecord)
                let filedBefore = songsFiled
                let executedTrackMoves = try FileOrganizer.executeMoves(
                    plannedTrackMoves,
                    createDirectories: true,
                    removeEmptySourceDirs: false,
                    policy: policy,
                    preserveAlbumSidecars: false,
                    onProgress: onProgress.map { report in { done, _ in try report(filedBefore + done, songCount) } }
                )
                songsFiled += plannedTrackMoves.count
                allCompletedTrackMoves.append(contentsOf: executedTrackMoves)

                // Lyrics already moved with their songs.
                let plannedSidecarMoves = preview.sidecarMoves.map(\.moveRecord)
                    .filter { move in !executedTrackMoves.contains { $0.sourcePath == move.sourcePath } }
                let executedSidecarMoves = try FileOrganizer.executeMoves(
                    plannedSidecarMoves,
                    createDirectories: true,
                    removeEmptySourceDirs: removeEmptySourceDirs,
                    policy: policy,
                    preserveAlbumSidecars: false
                )
                allCompletedSidecarMoves.append(contentsOf: executedSidecarMoves)

                if removeEmptySourceDirs {
                    pruneEmptyDirectoryIfNeeded(group.sourceDirectory)
                }

                completedTransactions.append(InboxFilingTransaction(
                    filedAt: Date(),
                    groupID: group.id,
                    artist: group.artist,
                    album: group.album,
                    trackMoves: executedTrackMoves,
                    sidecarMoves: executedSidecarMoves,
                    filedTracks: filedTracks(group, preview),
                    isUndone: false,
                    library: library,
                    destinationRoot: libraryRoot.standardizedFileURL.path
                ))
            }
        } catch {
            // Atomic rollback of the entire batch on any failure
            let fm = FileManager.default
            let toRestore = (allCompletedTrackMoves + allCompletedSidecarMoves).filter {
                // A file that is back already needs nothing.
                fm.fileExists(atPath: $0.destinationPath) || !fm.fileExists(atPath: $0.sourcePath)
            }
            var problems = FileOrganizer.rollbackCompletedMoves(toRestore, fileManager: fm)
            for dir in newDirs.reversed() { FileOrganizer.pruneEmptyDirectory(dir) }
            stateLock.withLock { persistJournalLocked($0) }
            guard !problems.isEmpty else { throw error }
            // Some files are still in the library: the user has to hear which.
            var reason = error.localizedDescription
            if let inner = error as? FileOrganizerRollbackError {
                reason = inner.primaryErrorDescription
                problems = inner.rollbackFailures + problems
            }
            throw FileOrganizerRollbackError(primaryErrorDescription: reason, rollbackFailures: problems)
        }

        let finalTransactions = completedTransactions
        stateLock.withLock { state in
            state.batches.append(finalTransactions)
            state.allTransactions.append(contentsOf: finalTransactions)
            if state.batches.count > 40 {
                state.batches.removeFirst(state.batches.count - 40)
            }
            if state.allTransactions.count > 120 {
                state.allTransactions.removeFirst(state.allTransactions.count - 120)
            }
            self.persistJournalLocked(state)
        }

        return finalTransactions
    }

    /// Returns the unavailable drive or library folder path when the destination root (or its `/Volumes/<name>`
    /// mount for older journals without `destinationRoot`) is absent. Returns `nil` when the library folder is online.
    private static func unavailableDestinationLocation(
        for destinationPath: String,
        destinationRoot: String?,
        fileManager fm: FileManager
    ) -> String? {
        if let root = destinationRoot, !root.isEmpty {
            return fm.fileExists(atPath: root) ? nil : root
        }
        let std = URL(fileURLWithPath: destinationPath).standardizedFileURL.path
        if std.hasPrefix("/Volumes/") {
            let remainder = std.dropFirst("/Volumes/".count)
            if let slashIdx = remainder.firstIndex(of: "/") {
                let volumeRoot = "/Volumes/" + remainder[..<slashIdx]
                if !fm.fileExists(atPath: volumeRoot) {
                    return volumeRoot
                }
            }
        }
        return nil
    }

    /// Thrown by `undoLastFiling` when one or more albums in a multi-album batch were restored
    /// before another album failed, so callers can still clean up the restored albums from the library.
    /// An album that is only partly back is in the list too, with `isUndone` false and only the songs that are back.
    public struct PartialUndoError: LocalizedError, Sendable {
        public let undoneTransactions: [InboxFilingTransaction]
        public let underlyingError: Error

        public init(undoneTransactions: [InboxFilingTransaction], underlyingError: Error) {
            self.undoneTransactions = undoneTransactions
            self.underlyingError = underlyingError
        }

        public var errorDescription: String? {
            underlyingError.localizedDescription
        }
    }

    /// The song's place without its ending: a song and the lyrics of the same name share it.
    private static func pairKey(_ path: String) -> String {
        URL(fileURLWithPath: path).deletingPathExtension().path.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func numbered(_ path: String, _ number: Int) -> String {
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        return url.deletingLastPathComponent()
            .appendingPathComponent(ext.isEmpty ? "\(stem) (\(number))" : "\(stem) (\(number)).\(ext)").path
    }

    /// The new places for files whose old name in the Inbox is taken again, by old place. Files that share a name
    /// (a song and its lyrics) get the same number, so that lyrics never end up beside another song.
    private static func restorePlaces(for moves: [FileMoveRecord], fileManager fm: FileManager) -> [String: String] {
        let coming = moves.filter { $0.destinationPath != $0.sourcePath && fm.fileExists(atPath: $0.destinationPath) }
        // Where capitals make no difference, a file whose name changed only in them is found under both names.
        let taken = Set(coming.filter {
            fm.fileExists(atPath: $0.sourcePath) && $0.sourcePath.lowercased() != $0.destinationPath.lowercased()
        }.map { pairKey($0.sourcePath) })
        guard !taken.isEmpty else { return [:] }
        var reserved = Set(coming.map { pairKey($0.sourcePath) })
        var places: [String: String] = [:]
        for (key, files) in Dictionary(grouping: coming, by: { pairKey($0.sourcePath) }).sorted(by: { $0.key < $1.key }) where taken.contains(key) {
            var number = 2
            while files.contains(where: {
                let candidate = numbered($0.sourcePath, number)
                return fm.fileExists(atPath: candidate) || reserved.contains(pairKey(candidate))
            }) { number += 1 }
            for file in files {
                let place = numbered(file.sourcePath, number)
                places[file.sourcePath] = place
                reserved.insert(pairKey(place))
            }
        }
        return places
    }

    /// The library places without a file although the library is there. Asked before the first file moves back: when the last
    /// one leaves, its empty folder goes too, and that can be the library folder itself. It would look like a drive that is away.
    private static func placesWithoutFile(_ moves: [FileMoveRecord], destinationRoot: String?) -> Set<String> {
        let fm = FileManager.default
        return Set(moves.map(\.destinationPath).filter {
            !fm.fileExists(atPath: $0)
                && unavailableDestinationLocation(for: $0, destinationRoot: destinationRoot, fileManager: fm) == nil
        })
    }

    /// P1-A: Undoes a list of file moves resiliently, skipping entries already reverted on disk,
    /// restoring beside colliding files that arrived in the Inbox again, and collecting any
    /// remaining per-file failures instead of wedging the undo stack on the first error.
    /// `back` holds the library places of the files that are in the Inbox again. `moved` gets every file that moves here.
    /// It ends only when `onFile` throws, which it hears before each file.
    private static func undoMovesResiliently(
        _ moves: [FileMoveRecord],
        places: [String: String],
        withoutFile: Set<String>,
        destinationRoot: String?,
        policy: TagWritePolicy,
        moved: inout [FileMoveRecord],
        onFile: () throws -> Void = {}
    ) throws -> (errors: [Error], back: Set<String>) {
        let fm = FileManager.default
        var errors: [Error] = []
        var back = Set<String>()
        for move in moves.reversed() {
            try onFile()
            if move.destinationPath == move.sourcePath { continue }
            let dstExists = fm.fileExists(atPath: move.destinationPath)
            let srcExists = fm.fileExists(atPath: move.sourcePath)
            if !dstExists {
                // Only fail and keep the undo record when the drive or library folder itself is away;
                // a single file deleted or moved by the user must not block undoing this or earlier filings.
                // What has the old name in the Inbox then is another file, a new download for example.
                if !withoutFile.contains(move.destinationPath), let missingLocation = unavailableDestinationLocation(
                    for: move.destinationPath,
                    destinationRoot: destinationRoot,
                    fileManager: fm
                ) {
                    errors.append(SonoKeepError.fileNotFound(missingLocation))
                } else if srcExists {
                    // Already reverted on disk during an earlier partial undo attempt.
                    back.insert(move.destinationPath)
                }
                continue
            }
            let effectiveMove = FileMoveRecord(
                trackID: move.trackID,
                sourcePath: places[move.sourcePath] ?? move.sourcePath,
                destinationPath: move.destinationPath
            )
            do {
                _ = try FileOrganizer.undoMoves([effectiveMove], policy: policy)
                back.insert(move.destinationPath)
                moved.append(FileMoveRecord(
                    trackID: move.trackID, sourcePath: effectiveMove.destinationPath, destinationPath: effectiveMove.sourcePath
                ))
            } catch {
                errors.append(error)
            }
        }
        return (errors, back)
    }

    /// Undoes the most recent "File into Library" batch in this session, moving every track and sidecar
    /// back to its original watch/staging location in reverse order.
    /// With `library` it is the last one of that library, with `filing` only the one that holds this transaction.
    ///
    /// `onProgress` hears how many files are back and how many there are. When it throws, those that are back return to the
    /// library, the filing stays as it was, and the same error is thrown.
    @discardableResult
    public func undoLastFiling(
        policy: TagWritePolicy = .canWriteTags,
        library: String? = nil,
        filing: UUID? = nil,
        onProgress: ((_ done: Int, _ total: Int) throws -> Void)? = nil
    ) throws -> [InboxFilingTransaction] {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation(String(localized: "Refused to undo inbox filing while in read-only mode"))
        }

        guard let batch = stateLock.withLock({ state -> [InboxFilingTransaction]? in
            state.batches.last { batch in
                (library == nil || batch.first?.library == library) && (filing == nil || batch.contains { $0.id == filing })
            }
        }) else {
            return []
        }

        var undoneBatch: [InboxFilingTransaction] = []
        var partlyUndone: [InboxFilingTransaction] = []
        var collectedErrors: [Error] = []
        // Before the first album goes back: the last song that leaves can take the empty library folder with it.
        var withoutFile = Set<String>()
        for tx in batch {
            withoutFile.formUnion(Self.placesWithoutFile(tx.sidecarMoves + tx.trackMoves, destinationRoot: tx.destinationRoot))
        }
        let fileCount = batch.reduce(0) { $0 + $1.sidecarMoves.count + $1.trackMoves.count }
        var filesDone = 0
        var moved: [FileMoveRecord] = []
        var newDirs: [URL] = []
        let onFile: () throws -> Void = {
            try onProgress?(filesDone, fileCount)
            filesDone += 1
        }
        for tx in batch.reversed() {
            // Looked up once for the whole album, before the first file moves.
            let places = Self.restorePlaces(for: tx.sidecarMoves + tx.trackMoves, fileManager: .default)
            let folders = Set((tx.sidecarMoves + tx.trackMoves).map { URL(fileURLWithPath: $0.sourcePath).deletingLastPathComponent() })
            newDirs += folders.flatMap { FileOrganizer.missingDirectories(upTo: $0) }
            let sidecars: (errors: [Error], back: Set<String>), songs: (errors: [Error], back: Set<String>)
            do {
                sidecars = try Self.undoMovesResiliently(
                    tx.sidecarMoves, places: places, withoutFile: withoutFile, destinationRoot: tx.destinationRoot, policy: policy,
                    moved: &moved, onFile: onFile
                )
                songs = try Self.undoMovesResiliently(
                    tx.trackMoves, places: places, withoutFile: withoutFile, destinationRoot: tx.destinationRoot, policy: policy,
                    moved: &moved, onFile: onFile
                )
            } catch {
                throw FileOrganizer.puttingBack(moved, newDirs: newDirs, after: error)
            }
            let txErrors = sidecars.errors + songs.errors
            collectedErrors.append(contentsOf: txErrors)
            var marked = tx
            marked.restoredUnderOtherNames = places.isEmpty ? nil : true
            if txErrors.isEmpty {
                marked.isUndone = true
                undoneBatch.append(marked)
            } else {
                // The songs that are back have to leave the library, or it keeps them at a place without a file.
                marked.filedTracks = tx.filedTracks.filter { songs.back.contains($0.filePath) }
                if !marked.filedTracks.isEmpty { partlyUndone.append(marked) }
            }
        }

        // Nothing is left to stop.
        if fileCount > 0 { try? onProgress?(fileCount, fileCount) }

        let undoneIDs = Set(undoneBatch.map(\.id))
        stateLock.withLock { state in
            if let place = state.batches.firstIndex(where: { filed in filed.contains { undoneIDs.contains($0.id) } }) {
                state.batches[place].removeAll { undoneIDs.contains($0.id) }
                if state.batches[place].isEmpty { state.batches.remove(at: place) }
            }
            for idx in state.allTransactions.indices where undoneIDs.contains(state.allTransactions[idx].id) {
                state.allTransactions[idx].isUndone = true
            }
            self.persistJournalLocked(state)
        }

        if let firstError = collectedErrors.first {
            if !undoneBatch.isEmpty || !partlyUndone.isEmpty {
                throw PartialUndoError(undoneTransactions: (partlyUndone + undoneBatch).reversed(), underlyingError: firstError)
            }
            throw firstError
        }

        return undoneBatch.reversed()
    }

    /// Undoes a specific session transaction by ID.
    @discardableResult
    public func undoTransaction(id: UUID, policy: TagWritePolicy = .canWriteTags) throws -> InboxFilingTransaction {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation(String(localized: "Refused to undo inbox filing transaction while in read-only mode"))
        }

        guard let tx = stateLock.withLock({ state in
            state.allTransactions.first(where: { $0.id == id && !$0.isUndone })
        }) else {
            throw SonoKeepError.fileNotFound(String(localized: "Inbox filing transaction \(id.uuidString) not found or already undone"))
        }

        let places = Self.restorePlaces(for: tx.sidecarMoves + tx.trackMoves, fileManager: .default)
        let withoutFile = Self.placesWithoutFile(tx.sidecarMoves + tx.trackMoves, destinationRoot: tx.destinationRoot)
        var moved: [FileMoveRecord] = []
        let sidecars = try Self.undoMovesResiliently(
            tx.sidecarMoves, places: places, withoutFile: withoutFile, destinationRoot: tx.destinationRoot, policy: policy, moved: &moved
        )
        let songs = try Self.undoMovesResiliently(
            tx.trackMoves, places: places, withoutFile: withoutFile, destinationRoot: tx.destinationRoot, policy: policy, moved: &moved
        )
        let txErrors = sidecars.errors + songs.errors

        var updated = tx
        updated.restoredUnderOtherNames = places.isEmpty ? nil : true

        if let firstError = txErrors.first {
            updated.filedTracks = tx.filedTracks.filter { songs.back.contains($0.filePath) }
            if !updated.filedTracks.isEmpty {
                throw PartialUndoError(undoneTransactions: [updated], underlyingError: firstError)
            }
            throw firstError
        }

        updated.isUndone = true

        stateLock.withLock { state in
            for idx in state.allTransactions.indices where state.allTransactions[idx].id == id {
                state.allTransactions[idx].isUndone = true
            }
            state.batches = state.batches.compactMap { batch in
                let remaining = batch.filter { $0.id != id }
                return remaining.isEmpty ? nil : remaining
            }
            self.persistJournalLocked(state)
        }

        return updated
    }

    // MARK: - Internal Helpers

    private func discoverZipFiles(in folder: URL) -> [URL] {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        return contents
            .filter { $0.pathExtension.lowercased() == "zip" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func stagingSubdirectory(for zipURL: URL, stagingRoot: URL) -> URL {
        let stem = FileOrganizer.sanitizePathComponent(zipURL.deletingPathExtension().lastPathComponent)
        let digest = SHA256.hash(data: Data(zipURL.standardizedFileURL.path.utf8))
        let shortHash = digest.prefix(4).map { String(format: "%02x", $0) }.joined()
        return stagingRoot.appendingPathComponent("\(stem)-\(shortHash)", isDirectory: true)
    }

    private static func parsePureTrackNumber(_ s: String) -> (disc: Int?, track: Int)? {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if let dash = trimmed.firstIndex(of: "-") {
            let dStr = String(trimmed[..<dash])
            let tStr = String(trimmed[trimmed.index(after: dash)...])
            if let d = Int(dStr), let t = Int(tStr), d > 0, t > 0, t <= 999 {
                return (d, t)
            }
            return nil
        }
        if let t = Int(trimmed), t > 0, t <= 999 {
            return (nil, t)
        }
        return nil
    }

    private static func parseNumberAndTitle(_ s: String) -> (disc: Int?, track: Int, title: String)? {
        let pattern = #"^(?:(\d{1,2})-)?(\d{1,3})(?:\s*[.\-]\s*|\s+)(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = s as NSString
        guard let match = regex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }

        let disc: Int? = match.range(at: 1).location != NSNotFound ? Int(ns.substring(with: match.range(at: 1))) : nil
        guard let trackNum = Int(ns.substring(with: match.range(at: 2))), trackNum > 0 else { return nil }
        let title = ns.substring(with: match.range(at: 3)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        return (disc, trackNum, title)
    }

    private func classifySource(
        directory: URL,
        watchRoot: URL,
        extractedFromZip: URL?,
        records: [(parsedFromBandcamp: Bool, track: Track)],
        bookletAndLogURLs: [URL]
    ) -> InboxDownloadSource {
        let lowerPath = (directory.path + "/" + watchRoot.path).lowercased()
        let hasLogOrCue = bookletAndLogURLs.contains { ["log", "cue"].contains($0.pathExtension.lowercased()) }
        // "eac" only as a word of its own: "Beach", "Peace" and "Teacher" are no rips.
        let namesEAC = lowerPath.split { !$0.isLetter && !$0.isNumber }.contains("eac")
        if hasLogOrCue || lowerPath.contains("xld") || namesEAC {
            return .xldRip
        }
        if lowerPath.contains("bandcamp") || extractedFromZip != nil || records.contains(where: \.parsedFromBandcamp) {
            return .bandcamp
        }
        if lowerPath.contains("qobuz") {
            return .qobuz
        }
        return .generic
    }

    private func hasTrackNumberingGap(_ tracks: [Track]) -> Bool {
        let byDisc = Dictionary(grouping: tracks) { $0.discNumber ?? 1 }
        for (_, discTracks) in byDisc {
            let nums = discTracks.compactMap(\.trackNumber).sorted()
            guard nums.count >= 2 else { continue }
            if Set(nums).count != nums.count { return true } // duplicates
            if let first = nums.first, let last = nums.last {
                if first > 1 || (last - first + 1) != nums.count {
                    return true
                }
            }
        }
        return false
    }

    /// The files that hold a whole album for one of the CUE sheets in `files`, as paths in small letters. The sheet finds
    /// them by their name, so they keep it: with another name the album would stay one long song.
    private static func albumImages(ofSheetsIn files: [URL]) -> Set<String> {
        var images: Set<String> = []
        for file in files where file.pathExtension.lowercased() == "cue" {
            guard let sheet = try? CueSheetEngine.parse(url: file) else { continue }
            let songs = CueSheetEngine.existingAudioFiles(in: sheet, sheetURL: file)
            guard !CueSheetEngine.listsSeparateTrackFiles(sheet, audioFiles: songs) else { continue }
            images.formUnion(songs.map { $0.standardizedFileURL.path.lowercased() })
        }
        return images
    }

    /// Lyrics in a text file belong to the song of the same name and move with it, not with the rest of the folder.
    private func holdsLyricsOfAnotherSong(_ file: URL, ownSongs: Set<String>) -> Bool {
        guard file.pathExtension.lowercased() == "txt" else { return false }
        let base = file.standardizedFileURL.deletingPathExtension()
        return AudioFormat.directDistributionSupportedExtensions.contains { ext in
            let song = base.appendingPathExtension(ext).path
            return !ownSongs.contains(song.lowercased()) && FileManager.default.fileExists(atPath: song)
        }
    }

    private func uniqueDestinationURL(
        baseName: String,
        in dir: URL,
        claimedLowerPaths: inout Set<String>
    ) -> URL {
        let fm = FileManager.default
        let baseURL = dir.appendingPathComponent(baseName, isDirectory: false)
        var candidate = baseURL
        var suffix = 2
        while claimedLowerPaths.contains(candidate.path.lowercased()) || fm.fileExists(atPath: candidate.path) {
            let ext = baseURL.pathExtension
            let stem = baseURL.deletingPathExtension().lastPathComponent
            let renamed = ext.isEmpty ? "\(stem) (\(suffix))" : "\(stem) (\(suffix)).\(ext)"
            candidate = dir.appendingPathComponent(renamed, isDirectory: false)
            suffix += 1
        }
        claimedLowerPaths.insert(candidate.path.lowercased())
        return candidate
    }

    private func pruneEmptyDirectoryIfNeeded(_ dir: URL) {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        if contents.filter({ $0 != ".DS_Store" }).isEmpty {
            try? fm.removeItem(at: dir)
        }
    }
}
