import Foundation
import SonoKeepCore

public enum OggOpusCodec {

    // MARK: - Exact Ogg CRC32 (Polynomial 0x04C11DB7, MSB-first, init 0, no final XOR)

    private static let crcTable: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var r = UInt32(i) << 24
            for _ in 0..<8 {
                if (r & 0x80000000) != 0 {
                    r = (r << 1) ^ 0x04C11DB7
                } else {
                    r <<= 1
                }
            }
            table[i] = r
        }
        return table
    }()

    public static func oggCRC32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0
        data.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
            let count = rawBuf.count
            for i in 0..<count {
                let idx = Int(((crc >> 24) ^ UInt32(ptr[i])) & 0xFF)
                crc = (crc << 8) ^ crcTable[idx]
            }
        }
        return crc
    }

    // MARK: - Ogg Page Representation

    public struct OggPage: Sendable {
        public var version: UInt8
        public var headerType: UInt8
        public var granulePosition: UInt64
        public var serialNumber: UInt32
        public var sequenceNumber: UInt32
        public var checksum: UInt32
        public var segmentTable: [UInt8]
        public var payload: Data

        public var isContinued: Bool { (headerType & 0x01) != 0 }
        public var isBOS: Bool { (headerType & 0x02) != 0 }
        public var isEOS: Bool { (headerType & 0x04) != 0 }

        public func serializeWithValidCRC() -> Data {
            var out = Data(capacity: 27 + segmentTable.count + payload.count)
            out.append(Data("OggS".utf8))
            out.append(version)
            out.append(headerType)
            out.append(BinaryEncode.uint64LE(granulePosition))
            out.append(BinaryEncode.uint32LE(serialNumber))
            out.append(BinaryEncode.uint32LE(sequenceNumber))
            out.append(Data([0, 0, 0, 0])) // placeholder CRC
            out.append(UInt8(segmentTable.count))
            out.append(contentsOf: segmentTable)
            out.append(payload)

            let crc = OggOpusCodec.oggCRC32(out)
            out[22] = UInt8(crc & 0xFF)
            out[23] = UInt8((crc >> 8) & 0xFF)
            out[24] = UInt8((crc >> 16) & 0xFF)
            out[25] = UInt8((crc >> 24) & 0xFF)
            return out
        }
    }

    // MARK: - Page Parsing

    public static func parsePages(from data: Data) throws -> [OggPage] {
        let (pages, damage) = try parsePages(from: data, copyingPayload: true)
        if let damage { throw SonoKeepError.corruptFile(damage) }
        return pages
    }

    private static let trailingDataReason = "Trailing bytes that are no Ogg page"

    /// Without copies the payloads are slices of `data`: enough to read the tags, and an hour of music is not copied twice.
    /// `damage` says that the end of the file is missing, that something in the middle is no page, or that other data follows
    /// the last page. The pages are the ones around it, as the player finds them.
    private static func parsePages(from data: Data, copyingPayload: Bool) throws -> (pages: [OggPage], damage: String?) {
        guard !data.isEmpty else {
            throw SonoKeepError.corruptFile("No Ogg pages found")
        }
        var pages: [OggPage] = []
        var reader = BinaryReader(data: data)

        func cut(_ reason: String) throws -> (pages: [OggPage], damage: String?) {
            guard !pages.isEmpty else { throw SonoKeepError.corruptFile(reason) }
            return (pages, damage ?? reason)
        }
        var damage: String?
        // It may say a wrong size, so the next whole page is searched right behind its beginning.
        var lastPage = -1

        while reader.remaining > 0 {
            let pageStart = reader.offset
            guard reader.remaining >= 27 else {
                return try cut(
                    "\(trailingDataReason) or a cut one at offset \(pageStart) (\(reader.remaining) byte(s) remaining)"
                )
            }
            let sig = try reader.readASCII(4)
            guard sig == "OggS" else {
                if pages.isEmpty {
                    throw SonoKeepError.corruptFile("Missing OggS capture pattern")
                }
                guard let next = nextWholePage(in: data, from: lastPage + 1) else {
                    return (pages, damage ?? "\(trailingDataReason) at offset \(pageStart) (\(data.count - pageStart) byte(s) unparsed)")
                }
                damage = damage ?? "Damaged Ogg page at offset \(pageStart)"
                reader = try self.reader(of: data, at: next)
                continue
            }
            let version = try reader.readUInt8()
            guard version == 0 else {
                let reason = "Unsupported Ogg page version \(version) at offset \(pageStart)"
                guard !pages.isEmpty else { throw SonoKeepError.corruptFile(reason) }
                damage = damage ?? reason
                guard let next = nextWholePage(in: data, from: lastPage + 1) else { return (pages, damage) }
                reader = try self.reader(of: data, at: next)
                continue
            }
            let headerType = try reader.readUInt8()
            let granule = try reader.readUInt64LE()
            let serial = try reader.readUInt32LE()
            let seq = try reader.readUInt32LE()
            let crc = try reader.readUInt32LE()
            let segCount = Int(try reader.readUInt8())
            guard segCount <= reader.remaining else {
                return try cut("Truncated Ogg segment table at offset \(pageStart)")
            }
            let segBytes = try reader.readBytes(segCount)
            let segmentTable = Array(segBytes)
            let payloadSize = segmentTable.reduce(0) { $0 + Int($1) }
            guard payloadSize <= reader.remaining else {
                // A damaged size in the middle of the file looks the same as a cut.
                if !pages.isEmpty, let next = nextWholePage(in: data, from: lastPage + 1) {
                    damage = damage ?? "Damaged Ogg page at offset \(pageStart)"
                    reader = try self.reader(of: data, at: next)
                    continue
                }
                return try cut(
                    "Truncated Ogg page payload at offset \(pageStart) (expected \(payloadSize), remaining \(reader.remaining))"
                )
            }
            let payload: Data
            if copyingPayload {
                payload = try reader.readBytes(payloadSize)
            } else {
                let start = data.startIndex + reader.offset
                payload = data[start..<(start + payloadSize)]
                try reader.skip(payloadSize)
            }

            lastPage = pageStart
            pages.append(OggPage(
                version: version,
                headerType: headerType,
                granulePosition: granule,
                serialNumber: serial,
                sequenceNumber: seq,
                checksum: crc,
                segmentTable: segmentTable,
                payload: payload
            ))
        }

        guard !pages.isEmpty, reader.offset == data.count else {
            throw SonoKeepError.corruptFile("Incomplete Ogg container consumption (\(reader.offset)/\(data.count) bytes)")
        }
        return (pages, damage)
    }

    private static func reader(of data: Data, at offset: Int) throws -> BinaryReader {
        var reader = BinaryReader(data: data)
        try reader.skip(offset)
        return reader
    }

    /// The next place where a page begins whose checksum is right.
    static func nextWholePage(in data: Data, from start: Int) -> Int? {
        let signature = Data("OggS".utf8)
        var searchStart = data.startIndex + start
        // Places that only look like a page are rare in real files, and checking them is limited.
        var candidatesLeft = 512
        while candidatesLeft > 0, searchStart < data.endIndex, let found = data.range(of: signature, in: searchStart..<data.endIndex)?.lowerBound {
            searchStart = found + 1
            candidatesLeft -= 1
            let body = found + 27
            guard body <= data.endIndex, body + Int(data[found + 26]) <= data.endIndex else { continue }
            let lacing = data[body..<(body + Int(data[found + 26]))]
            let end = lacing.endIndex + lacing.reduce(0) { $0 + Int($1) }
            guard end <= data.endIndex else { continue }
            var page = Data(data[found..<end])
            page.replaceSubrange(22..<26, with: [0, 0, 0, 0])
            let stored = (0..<4).reduce(UInt32(0)) { $0 | UInt32(data[found + 22 + $1]) << UInt32(8 * $1) }
            if oggCRC32(page) == stored { return found - data.startIndex }
        }
        return nil
    }

    /// The first page of the song: in a file with video or other streams next to it, not always the first page of the file.
    private static func firstSongPage(_ pages: [OggPage]) -> OggPage? {
        let beginnings = pages.lazy.filter(\.isBOS)
        return beginnings.first { $0.payload.starts(with: "OpusHead".utf8) || $0.payload.starts(with: [1] + "vorbis".utf8) }
            ?? beginnings.first ?? pages.first
    }

    /// Reconstructs logical packets from a sequence of pages for a given bitstream serial number.
    /// Returns `(packets, firstPageIndexAfterPackets)` up to `maxPackets` (or all if nil).
    private static func extractPackets(
        from pages: [OggPage],
        serial: UInt32,
        maxPackets: Int? = nil
    ) -> (packets: [Data], nextPageIndex: Int) {
        var packets: [Data] = []
        var currentPacket = Data()
        var pageIdx = 0

        while pageIdx < pages.count {
            let page = pages[pageIdx]
            pageIdx += 1
            guard page.serialNumber == serial else { continue }

            var payloadOffset = 0
            for lace in page.segmentTable {
                let len = Int(lace)
                if payloadOffset + len <= page.payload.count {
                    let start = page.payload.startIndex + payloadOffset
                    currentPacket.append(page.payload[start..<(start + len)])
                }
                payloadOffset += len
                if lace < 255 {
                    packets.append(currentPacket)
                    currentPacket = Data()
                }
            }

            if let maxPackets, packets.count >= maxPackets && currentPacket.isEmpty {
                break
            }
        }

        return (packets, pageIdx)
    }

    /// Whether the clock of a Vorbis file does not start at 0, as in the recording of a radio stream or a part cut out of a
    /// longer song: its first page of music names more samples than its packets can hold.
    private static func beginsLate(_ pages: [OggPage], serial: UInt32, largestBlock: Int) -> Bool {
        var packets = 0
        for page in pages[extractPackets(from: pages, serial: serial, maxPackets: 3).nextPageIndex...] where page.serialNumber == serial {
            packets += page.segmentTable.filter { $0 < 255 }.count
            if page.granulePosition != UInt64.max { return !page.isEOS && page.granulePosition > UInt64(packets * largestBlock / 2) }
        }
        return false
    }

    /// Whether other songs follow the first one, as in recordings of the radio and in joined files.
    private static func isChained(_ pages: [OggPage]) -> Bool {
        guard let first = pages.firstIndex(where: { !$0.isBOS }) else { return false }
        return pages[first...].contains { $0.isBOS }
    }

    /// The length of a file whose own numbers do not say it, from the player.
    private static func playedSeconds(_ url: URL, _ format: AudioFormat) -> Double? {
        guard let reader = try? NativeSandboxAudioReader(url: url, format: format) else { return nil }
        defer { reader.close() }
        return reader.format.totalFrames > 0 ? reader.format.durationSeconds : nil
    }

    // MARK: - Read Ogg Vorbis / Ogg Opus

    public static func readOggOrOpus(data: Data, url: URL, sourceID: UUID? = nil) throws -> (track: Track, artworks: [EmbeddedArtwork]) {
        let (pages, damage) = try parsePages(from: data, copyingPayload: false)
        guard let bosPage = firstSongPage(pages) else {
            throw SonoKeepError.corruptFile("Ogg file missing BOS page")
        }
        let serial = bosPage.serialNumber

        // Verify first page CRC for quick corruption check. A tag of another kind behind the last page is no damage.
        let isComplete = damage?.hasPrefix(trailingDataReason) == true && pages.last?.isEOS == true
        var isCorrupt = damage != nil && !isComplete
        var corruptionReason = isComplete ? nil : damage
        let expectedFirstCRC = bosPage.serializeWithValidCRC()
        let firstStoredCRC = bosPage.checksum
        let firstCalcCRC = UInt32(expectedFirstCRC[22])
            | (UInt32(expectedFirstCRC[23]) << 8)
            | (UInt32(expectedFirstCRC[24]) << 16)
            | (UInt32(expectedFirstCRC[25]) << 24)
        if firstStoredCRC != firstCalcCRC {
            isCorrupt = true
            corruptionReason = "Ogg BOS page CRC32 mismatch"
        }

        let (headerPackets, afterTwoPacketsIdx) = extractPackets(from: pages, serial: serial, maxPackets: 2)
        guard !headerPackets.isEmpty else {
            throw SonoKeepError.corruptFile("Ogg stream has no header packets")
        }
        let idPacket = headerPackets[0]

        var track = Track(
            sourceID: sourceID,
            filePath: url.path,
            fileSize: Int64(data.count),
            isCorrupt: isCorrupt,
            corruptionReason: corruptionReason,
            format: .ogg,
            tagTypes: [.vorbis],
            isLossless: false,
            isHiRes: false
        )
        var artworks: [EmbeddedArtwork] = []

        // Find last valid granule position for this stream
        // A damaged page can name any time.
        let timed = pages.lazy.reversed().filter { $0.serialNumber == serial && $0.granulePosition != UInt64.max }
        let lastGranule: UInt64 = (timed.first(where: hasValidCRC) ?? timed.first)?.granulePosition ?? 0

        func serializedByteSize(of pageRange: ArraySlice<OggPage>) -> Int {
            pageRange.reduce(0) { $0 + 27 + $1.segmentTable.count + $1.payload.count }
        }

        // Detect Ogg Opus vs Ogg Vorbis
        if idPacket.count >= 19 && String(decoding: idPacket[0..<8], as: UTF8.self) == "OpusHead" {
            track.format = .opus
            track.codecName = "Opus"
            let channels = Int(idPacket[9])
            let preSkip = Int(UInt16(idPacket[10]) | (UInt16(idPacket[11]) << 8))
            let inputRate = Int(
                UInt32(idPacket[12])
                | (UInt32(idPacket[13]) << 8)
                | (UInt32(idPacket[14]) << 16)
                | (UInt32(idPacket[15]) << 24)
            )
            track.channels = max(1, channels)
            // Opus internally runs at 48 kHz; display 48000 if inputRate == 0
            track.sampleRate = inputRate > 0 ? inputRate : 48000
            var beginning = NativeOpusDecoder.Beginning()
            for page in pages[afterTwoPacketsIdx...] where page.serialNumber == serial {
                beginning.add(lacing: page.segmentTable, body: page.payload)
                if page.granulePosition != UInt64.max {
                    beginning.end(granule: page.granulePosition, isLastPage: page.isEOS)
                    break
                }
            }
            if lastGranule > beginning.granule + UInt64(preSkip) {
                track.durationSeconds = Double(lastGranule - beginning.granule - UInt64(preSkip)) / 48000.0
            }
            if isChained(pages), let seconds = playedSeconds(url, .opus) { track.durationSeconds = seconds }
            if track.durationSeconds > 0 {
                // Exclude OpusHead + OpusTags header/artwork pages from audio bitrate calculation
                let audioPageBytes = afterTwoPacketsIdx < pages.count
                    ? serializedByteSize(of: pages[afterTwoPacketsIdx..<pages.count])
                    : 0
                let bitrateSourceBytes = audioPageBytes > 0 ? audioPageBytes : data.count
                track.bitrateKbps = Int(clamped: (Double(bitrateSourceBytes) * 8.0 / track.durationSeconds / 1000.0).rounded())
            }

            if headerPackets.count >= 2 {
                let tagPacket = headerPackets[1]
                if tagPacket.count >= 8 && String(decoding: tagPacket[0..<8], as: UTF8.self) == "OpusTags" {
                    readComments(Data(tagPacket.dropFirst(8)), into: &track, artworks: &artworks)
                }
            }
        } else if idPacket.count >= 30 && idPacket[0] == 0x01 && String(decoding: idPacket[1..<7], as: UTF8.self) == "vorbis" {
            track.format = .ogg
            track.codecName = "Ogg Vorbis"
            let channels = Int(idPacket[11])
            let sampleRate = Int(
                UInt32(idPacket[12])
                | (UInt32(idPacket[13]) << 8)
                | (UInt32(idPacket[14]) << 16)
                | (UInt32(idPacket[15]) << 24)
            )
            let nominalBitrate = Int32(bitPattern:
                UInt32(idPacket[20])
                | (UInt32(idPacket[21]) << 8)
                | (UInt32(idPacket[22]) << 16)
                | (UInt32(idPacket[23]) << 24)
            )
            track.channels = max(1, channels)
            track.sampleRate = sampleRate > 0 ? sampleRate : 44100
            if sampleRate > 0 && lastGranule > 0 {
                track.durationSeconds = Double(lastGranule) / Double(sampleRate)
            }
            let largestBlock = 1 << Int(idPacket[28] >> 4)
            if isChained(pages) || beginsLate(pages, serial: serial, largestBlock: largestBlock), let seconds = playedSeconds(url, .ogg) {
                track.durationSeconds = seconds
            }
            if nominalBitrate > 0 {
                track.bitrateKbps = Int(nominalBitrate / 1000)
            } else if track.durationSeconds > 0 {
                let (_, afterThreePacketsIdx) = extractPackets(from: pages, serial: serial, maxPackets: 3)
                let audioPageBytes = afterThreePacketsIdx < pages.count
                    ? serializedByteSize(of: pages[afterThreePacketsIdx..<pages.count])
                    : 0
                let bitrateSourceBytes = audioPageBytes > 0 ? audioPageBytes : data.count
                track.bitrateKbps = Int(clamped: (Double(bitrateSourceBytes) * 8.0 / track.durationSeconds / 1000.0).rounded())
            }

            if headerPackets.count >= 2 {
                let commentPacket = headerPackets[1]
                if commentPacket.count >= 7 && commentPacket[0] == 0x03 && String(decoding: commentPacket[1..<7], as: UTF8.self) == "vorbis" {
                    readComments(Data(commentPacket.dropFirst(7)), into: &track, artworks: &artworks)
                }
            }
        } else {
            throw SonoKeepError.unsupportedFormat("Unrecognized Ogg stream codec header")
        }

        ImageInspectHelper.applyArtworkSummary(artworks: artworks, to: &track)
        return (track, artworks)
    }

    /// The sound is all there without its tags, so a song with damaged ones still belongs into the library.
    private static func readComments(_ data: Data, into track: inout Track, artworks: inout [EmbeddedArtwork]) {
        do {
            try VorbisCommentCodec.parse(data: data, into: &track, artworks: &artworks)
        } catch {
            track.isCorrupt = true
            track.corruptionReason = "Ogg tags are damaged: \(error.localizedDescription)"
        }
    }

    private static func extractVendorString(from commentPacket: Data, prefixLength: Int) -> String? {
        guard commentPacket.count >= prefixLength + 4 else { return nil }
        var reader = BinaryReader(data: Data(commentPacket.dropFirst(prefixLength)))
        guard let vendorLen = try? Int(reader.readUInt32LE()),
              vendorLen > 0,
              vendorLen <= reader.remaining,
              let bytes = try? reader.readBytes(vendorLen) else {
            return nil
        }
        let s = String(decoding: bytes, as: UTF8.self)
        return s.isEmpty ? nil : s
    }

    /// Extracts header pages (before audio pages) for compact tag-region rollback when headers and audio do not share a page.
    internal static func extractHeaderPagesBackup(from data: Data) throws -> (headerBytes: Data, nextAudioSequence: UInt32)? {
        let pages = try parsePages(from: data)
        guard let bosPage = pages.first(where: { $0.isBOS }) else { return nil }
        let serial = bosPage.serialNumber
        let (bosPackets, _) = extractPackets(from: pages, serial: serial, maxPackets: 1)
        guard let idPacket = bosPackets.first else { return nil }

        let isOpus = idPacket.count >= 8 && String(decoding: idPacket[0..<8], as: UTF8.self) == "OpusHead"
        let isVorbis = idPacket.count >= 7 && idPacket[0] == 0x01 && String(decoding: idPacket[1..<7], as: UTF8.self) == "vorbis"
        guard isOpus || isVorbis else { return nil }

        let expectedHeaderCount = isOpus ? 2 : 3
        let (headerPackets, audioStartPageIdx) = extractPackets(from: pages, serial: serial, maxPackets: expectedHeaderCount)
        guard headerPackets.count == expectedHeaderCount else {
            return nil // Audio packets share the last header page; caller falls back to full-file snapshot
        }

        var headerBytes = Data()
        var nextSeq: UInt32 = bosPage.sequenceNumber
        for idx in 0..<audioStartPageIdx {
            headerBytes.append(pages[idx].serializeWithValidCRC())
            if pages[idx].serialNumber == serial {
                nextSeq = pages[idx].sequenceNumber &+ 1
            }
        }
        return (headerBytes, nextSeq)
    }

    /// The sound of the file without the page headers, which get new numbers and checksums with every edit.
    internal static func soundPages(in data: Data) throws -> Data {
        let pages = try parsePages(from: data, copyingPayload: false).pages
        guard let bosPage = pages.first(where: { $0.isBOS }),
              let idPacket = extractPackets(from: pages, serial: bosPage.serialNumber, maxPackets: 1).packets.first else { return Data() }
        let isOpus = idPacket.count >= 8 && String(decoding: idPacket[0..<8], as: UTF8.self) == "OpusHead"
        let start = extractPackets(from: pages, serial: bosPage.serialNumber, maxPackets: isOpus ? 2 : 3).nextPageIndex
        return pages[min(start, pages.count)...].reduce(into: Data()) { $0.append($1.payload) }
    }

    /// Restores saved Ogg/Opus header pages and re-sequences remaining audio pages with valid CRCs.
    internal static func spliceHeaderPagesBackup(
        into currentData: Data,
        headerBytes: Data,
        nextAudioSequence: UInt32
    ) throws -> Data {
        let pages = try parsePages(from: currentData)
        guard let bosPage = pages.first(where: { $0.isBOS }) else {
            throw SonoKeepError.corruptFile("Ogg file missing BOS page")
        }
        let serial = bosPage.serialNumber
        let (bosPackets, _) = extractPackets(from: pages, serial: serial, maxPackets: 1)
        guard let idPacket = bosPackets.first else {
            throw SonoKeepError.corruptFile("Ogg BOS packet missing")
        }
        let isOpus = idPacket.count >= 8 && String(decoding: idPacket[0..<8], as: UTF8.self) == "OpusHead"
        let expectedHeaderCount = isOpus ? 2 : 3
        let (_, audioStartPageIdx) = extractPackets(from: pages, serial: serial, maxPackets: expectedHeaderCount)

        var out = Data(headerBytes)
        var seq = nextAudioSequence
        for idx in audioStartPageIdx..<pages.count {
            var page = pages[idx]
            if page.serialNumber == serial {
                page.sequenceNumber = seq
                seq &+= 1
            }
            out.append(page.serializeWithValidCRC())
        }
        return out
    }

    private static func hasValidCRC(_ page: OggPage) -> Bool {
        let reserialized = page.serializeWithValidCRC()
        let calcCRC = UInt32(reserialized[22])
            | (UInt32(reserialized[23]) << 8)
            | (UInt32(reserialized[24]) << 16)
            | (UInt32(reserialized[25]) << 24)
        return page.checksum == calcCRC
    }

    // MARK: - Write Ogg Vorbis / Ogg Opus

    public static func writeOggOrOpus(
        originalData: Data,
        track: Track,
        artworks: [EmbeddedArtwork]
    ) throws -> Data {
        let (pages, damage) = try parsePages(from: originalData, copyingPayload: true)
        // Such a file is left as it is, and the edit is kept in the library. Any other error would stop the edit of all songs.
        if let damage { throw SonoKeepError.unsupportedFormat(damage) }
        guard let bosPage = pages.first(where: { $0.isBOS }) else {
            throw SonoKeepError.corruptFile("Ogg file missing BOS page")
        }
        let serial = bosPage.serialNumber

        // Reject multiplexed or chained Ogg streams to prevent stream corruption.
        let isSingleStream = pages.allSatisfy { $0.serialNumber == serial }
            && pages.filter(\.isBOS).count == 1
        guard isSingleStream else {
            throw SonoKeepError.unsupportedFormat("Chained or multiplexed Ogg streams cannot be safely rewritten.")
        }

        // Validate every existing page CRC32 before rewriting so corrupt pages are never silently re-signed.
        for (idx, page) in pages.enumerated() {
            guard hasValidCRC(page) else {
                throw SonoKeepError.unsupportedFormat("Ogg page \(idx) failed CRC32 integrity check")
            }
        }

        // Detect codec from BOS packet
        let (bosPackets, afterBosIdx) = extractPackets(from: pages, serial: serial, maxPackets: 1)
        guard let idPacket = bosPackets.first else {
            throw SonoKeepError.corruptFile("Ogg BOS packet missing")
        }

        let isOpus = idPacket.count >= 8 && String(decoding: idPacket[0..<8], as: UTF8.self) == "OpusHead"
        let isVorbis = idPacket.count >= 7 && idPacket[0] == 0x01 && String(decoding: idPacket[1..<7], as: UTF8.self) == "vorbis"

        guard isOpus || isVorbis else {
            throw SonoKeepError.unsupportedFormat("Ogg tag writing supports Vorbis and Opus streams")
        }

        var out = Data()
        // Page 0: Original BOS page untouched (preserving its original sequence number)
        out.append(bosPage.serializeWithValidCRC())
        var nextSeq: UInt32 = bosPage.sequenceNumber &+ 1

        if isOpus {
            // Opus has 2 header packets: Packet 0 (OpusHead), Packet 1 (OpusTags)
            let (allHeaderPackets, audioStartPageIdx) = extractPackets(from: pages, serial: serial, maxPackets: 2)
            let existingVendor = allHeaderPackets.count >= 2
                ? extractVendorString(from: allHeaderPackets[1], prefixLength: 8)
                : nil
            let existingComments = allHeaderPackets.count >= 2 ? Data(allHeaderPackets[1].dropFirst(8)) : Data()
            let vcPayload = VorbisCommentCodec.update(
                existing: [existingComments],
                track: track,
                artworks: artworks,
                embedArtworksAsMetadataBlockPicture: true,
                vendor: existingVendor ?? VorbisCommentCodec.defaultVendor
            )

            var opusTagsPacket = Data("OpusTags".utf8)
            opusTagsPacket.append(vcPayload)
            opusTagsPacket.append(VorbisCommentCodec.opusTrailingData(in: existingComments))

            // Header pages MUST end with granulePosition = 0
            let commentPages = segmentPacketsIntoPages(
                packets: [opusTagsPacket],
                serial: serial,
                startSequence: nextSeq,
                finalGranule: 0,
                markFinalPageEOS: false
            )
            for p in commentPages {
                out.append(p.serializeWithValidCRC())
            }
            nextSeq &+= UInt32(truncatingIfNeeded: commentPages.count)

            // If audio packets were packed on the same page as OpusTags, emit them on a new page preserving granule/EOS
            if allHeaderPackets.count > 2 {
                let trailingAudioPackets = Array(allHeaderPackets.dropFirst(2))
                let sourcePage = (audioStartPageIdx > 0 && audioStartPageIdx <= pages.count)
                    ? pages[audioStartPageIdx - 1]
                    : nil
                let trailingPages = segmentPacketsIntoPages(
                    packets: trailingAudioPackets,
                    serial: serial,
                    startSequence: nextSeq,
                    finalGranule: sourcePage?.granulePosition ?? 0,
                    markFinalPageEOS: sourcePage?.isEOS ?? false
                )
                for p in trailingPages {
                    out.append(p.serializeWithValidCRC())
                }
                nextSeq &+= UInt32(truncatingIfNeeded: trailingPages.count)
            }

            // Re-emit all remaining pages with updated sequence numbers & recomputed CRC32
            let startIdx = max(afterBosIdx, audioStartPageIdx)
            for idx in startIdx..<pages.count {
                var page = pages[idx]
                if page.serialNumber == serial {
                    page.sequenceNumber = nextSeq
                    nextSeq &+= 1
                }
                out.append(page.serializeWithValidCRC())
            }
        } else {
            // Vorbis has 3 header packets: Packet 0 (\x01vorbis), Packet 1 (\x03vorbis), Packet 2 (\x05vorbis setup)
            let (allHeaderPackets, audioStartPageIdx) = extractPackets(from: pages, serial: serial, maxPackets: 3)
            guard allHeaderPackets.count >= 3 else {
                throw SonoKeepError.corruptFile("Ogg Vorbis missing required 3 header packets")
            }

            let existingVendor = extractVendorString(from: allHeaderPackets[1], prefixLength: 7)
            let vcPayload = VorbisCommentCodec.update(
                existing: [Data(allHeaderPackets[1].dropFirst(7))],
                track: track,
                artworks: artworks,
                embedArtworksAsMetadataBlockPicture: true,
                vendor: existingVendor ?? VorbisCommentCodec.defaultVendor
            )

            var commentPacket = Data([0x03])
            commentPacket.append(Data("vorbis".utf8))
            commentPacket.append(vcPayload)
            commentPacket.append(0x01) // required Vorbis framing bit!

            let setupPacket = allHeaderPackets[2]
            // Emit header packets strictly with granulePosition = 0
            let headerPages = segmentPacketsIntoPages(
                packets: [commentPacket, setupPacket],
                serial: serial,
                startSequence: nextSeq,
                finalGranule: 0,
                markFinalPageEOS: false
            )
            for p in headerPages {
                out.append(p.serializeWithValidCRC())
            }
            nextSeq &+= UInt32(truncatingIfNeeded: headerPages.count)

            // Emit any trailing audio packets that had been packed onto the setup header page on a new page preserving granule/EOS
            if allHeaderPackets.count > 3 {
                let trailingAudioPackets = Array(allHeaderPackets.dropFirst(3))
                let sourcePage = (audioStartPageIdx > 0 && audioStartPageIdx <= pages.count)
                    ? pages[audioStartPageIdx - 1]
                    : nil
                let trailingPages = segmentPacketsIntoPages(
                    packets: trailingAudioPackets,
                    serial: serial,
                    startSequence: nextSeq,
                    finalGranule: sourcePage?.granulePosition ?? 0,
                    markFinalPageEOS: sourcePage?.isEOS ?? false
                )
                for p in trailingPages {
                    out.append(p.serializeWithValidCRC())
                }
                nextSeq &+= UInt32(truncatingIfNeeded: trailingPages.count)
            }

            // Ensure we start after all pages consumed for the 3 header packets
            let startIdx = max(afterBosIdx, audioStartPageIdx)
            for idx in startIdx..<pages.count {
                var page = pages[idx]
                if page.serialNumber == serial {
                    page.sequenceNumber = nextSeq
                    nextSeq &+= 1
                }
                out.append(page.serializeWithValidCRC())
            }
        }

        return out
    }

    /// Segments one or more packets into valid Ogg pages (each page holds up to 255 lacing entries, max 65025 bytes).
    private static func segmentPacketsIntoPages(
        packets: [Data],
        serial: UInt32,
        startSequence: UInt32,
        finalGranule: UInt64,
        markFinalPageEOS: Bool = false
    ) -> [OggPage] {
        var result: [OggPage] = []
        var seq = startSequence

        var currentLacing: [UInt8] = []
        var currentPayload = Data()
        var pageContinuesPrevious = false
        var packetCompletedOnCurrentPage = false

        func flushPage(nextPageContinues: Bool, isLastPage: Bool = false) {
            guard !currentLacing.isEmpty else { return }
            var headerType: UInt8 = pageContinuesPrevious ? 0x01 : 0x00
            if isLastPage && markFinalPageEOS {
                headerType |= 0x04
            }
            let granule: UInt64
            if finalGranule == 0 {
                granule = packetCompletedOnCurrentPage ? 0 : UInt64.max
            } else {
                granule = isLastPage ? finalGranule : UInt64.max
            }
            result.append(OggPage(
                version: 0,
                headerType: headerType,
                granulePosition: granule,
                serialNumber: serial,
                sequenceNumber: seq,
                checksum: 0,
                segmentTable: currentLacing,
                payload: currentPayload
            ))
            seq &+= 1
            currentLacing = []
            currentPayload = Data()
            pageContinuesPrevious = nextPageContinues
            packetCompletedOnCurrentPage = false
        }

        for packet in packets {
            var offset = 0
            while true {
                let remaining = packet.count - offset
                let chunkSize = min(255, remaining)

                if currentLacing.count == 255 {
                    flushPage(nextPageContinues: offset > 0)
                }

                currentLacing.append(UInt8(chunkSize))
                if chunkSize > 0 {
                    let start = packet.startIndex + offset
                    currentPayload.append(packet[start..<(start + chunkSize)])
                    offset += chunkSize
                }

                if chunkSize < 255 {
                    // Packet finished!
                    packetCompletedOnCurrentPage = true
                    break
                } else if offset == packet.count {
                    // Exact multiple of 255: must emit a 0-length terminating lace
                    if currentLacing.count == 255 {
                        flushPage(nextPageContinues: true)
                    }
                    currentLacing.append(0)
                    packetCompletedOnCurrentPage = true
                    break
                }
            }
        }

        flushPage(nextPageContinues: false, isLastPage: true)
        return result
    }

    // MARK: - Raw Comment Packet Extraction, Audio Fingerprinting & Byte-Preserving Rewrite

    internal struct ParsedOggCommentStream {
        let isOpus: Bool
        let serial: UInt32
        let pages: [OggPage]
        let bosPage: OggPage
        let afterBosIdx: Int
        let allHeaderPackets: [Data]
        let audioStartPageIdx: Int
        let commentPayload: Data
        let hasValidFramingBit: Bool
        let isSingleStream: Bool
        let hasValidPageCRCs: Bool
    }

    internal static func parseOggCommentStream(from data: Data) -> ParsedOggCommentStream? {
        guard let pages = try? parsePages(from: data),
              let bosPage = pages.first(where: { $0.isBOS }) else {
            return nil
        }
        let serial = bosPage.serialNumber
        let isSingleStream = pages.allSatisfy { $0.serialNumber == serial }
            && pages.filter(\.isBOS).count == 1
        let hasValidPageCRCs = pages.allSatisfy { hasValidCRC($0) }

        let (bosPackets, afterBosIdx) = extractPackets(from: pages, serial: serial, maxPackets: 1)
        guard let idPacket = bosPackets.first else { return nil }

        let isOpus = idPacket.count >= 8 && String(decoding: idPacket[0..<8], as: UTF8.self) == "OpusHead"
        let isVorbis = idPacket.count >= 7 && idPacket[0] == 0x01 && String(decoding: idPacket[1..<7], as: UTF8.self) == "vorbis"
        guard isOpus || isVorbis else { return nil }

        let expectedHeaderCount = isOpus ? 2 : 3
        let (allHeaderPackets, audioStartPageIdx) = extractPackets(
            from: pages,
            serial: serial,
            maxPackets: expectedHeaderCount
        )
        guard allHeaderPackets.count >= expectedHeaderCount else { return nil }

        let commentPacket = allHeaderPackets[1]
        if isOpus {
            guard commentPacket.count >= 8,
                  String(decoding: commentPacket[0..<8], as: UTF8.self) == "OpusTags" else {
                return nil
            }
            return ParsedOggCommentStream(
                isOpus: true,
                serial: serial,
                pages: pages,
                bosPage: bosPage,
                afterBosIdx: afterBosIdx,
                allHeaderPackets: allHeaderPackets,
                audioStartPageIdx: audioStartPageIdx,
                commentPayload: Data(commentPacket.dropFirst(8)),
                hasValidFramingBit: true,
                isSingleStream: isSingleStream,
                hasValidPageCRCs: hasValidPageCRCs
            )
        } else {
            guard commentPacket.count >= 8,
                  commentPacket[0] == 0x03,
                  String(decoding: commentPacket[1..<7], as: UTF8.self) == "vorbis" else {
                return nil
            }
            let framingByte = commentPacket[commentPacket.endIndex - 1]
            let hasValidFramingBit = (framingByte & 0x01) != 0
            let vcBytes = Data(commentPacket[(commentPacket.startIndex + 7)..<(commentPacket.endIndex - 1)])
            return ParsedOggCommentStream(
                isOpus: false,
                serial: serial,
                pages: pages,
                bosPage: bosPage,
                afterBosIdx: afterBosIdx,
                allHeaderPackets: allHeaderPackets,
                audioStartPageIdx: audioStartPageIdx,
                commentPayload: vcBytes,
                hasValidFramingBit: hasValidFramingBit,
                isSingleStream: isSingleStream,
                hasValidPageCRCs: hasValidPageCRCs
            )
        }
    }

    /// Extracts canonical non-comment stream payload (BOS packet, Vorbis setup packet, and all audio packets +
    /// audio page granule positions) so raw comment rewrites can prove zero audio mutation even when page count changes.
    internal static func audioStreamFingerprintData(from data: Data) throws -> Data {
        guard let stream = parseOggCommentStream(from: data) else {
            throw SonoKeepError.corruptFile("Unable to parse Ogg/Opus stream for audio payload verification.")
        }
        var out = Data()
        let headerCount = stream.isOpus ? 2 : 3
        let (allPackets, _) = extractPackets(from: stream.pages, serial: stream.serial, maxPackets: nil)
        guard allPackets.count >= headerCount else {
            throw SonoKeepError.corruptFile("Ogg/Opus stream missing required headers.")
        }
        // Packet 0 (BOS codec identification)
        out.append(BinaryEncode.uint32LE(UInt32(allPackets[0].count)))
        out.append(allPackets[0])
        // Packet 2 (Vorbis codec setup header)
        if !stream.isOpus {
            out.append(BinaryEncode.uint32LE(UInt32(allPackets[2].count)))
            out.append(allPackets[2])
        }
        // All audio packets starting at index `headerCount`
        for idx in headerCount..<allPackets.count {
            out.append(BinaryEncode.uint32LE(UInt32(allPackets[idx].count)))
            out.append(allPackets[idx])
        }
        // Preserve final granule position
        if let lastGranule = stream.pages.last(where: { $0.serialNumber == stream.serial && $0.granulePosition != UInt64.max })?.granulePosition {
            out.append(BinaryEncode.uint64LE(lastGranule))
        }
        return out
    }

    /// Rewrites ONLY the Vorbis Comment payload inside an Ogg Vorbis or Ogg Opus stream, preserving
    /// BOS identification, Vorbis setup packet, all audio packets, granule positions, and valid Ogg CRC32 checksums.
    internal static func rewriteOggCommentPayload(
        originalData: Data,
        newVorbisCommentPayload: Data
    ) throws -> Data {
        guard let stream = parseOggCommentStream(from: originalData) else {
            throw SonoKeepError.tagWriteFailure("Invalid or unsupported Ogg/Opus container structure.")
        }
        guard stream.isSingleStream else {
            throw SonoKeepError.tagWriteFailure("Chained or multiplexed Ogg streams are read-only in Raw Tag Inspector.")
        }
        guard stream.hasValidPageCRCs else {
            throw SonoKeepError.corruptFile("Ogg/Opus stream contains a page with invalid CRC32 checksum.")
        }

        let pages = stream.pages
        let serial = stream.serial
        var out = Data()
        out.append(stream.bosPage.serializeWithValidCRC())
        var nextSeq: UInt32 = stream.bosPage.sequenceNumber &+ 1

        if stream.isOpus {
            var opusTagsPacket = Data("OpusTags".utf8)
            opusTagsPacket.append(newVorbisCommentPayload)

            let commentPages = segmentPacketsIntoPages(
                packets: [opusTagsPacket],
                serial: serial,
                startSequence: nextSeq,
                finalGranule: 0,
                markFinalPageEOS: false
            )
            for p in commentPages {
                out.append(p.serializeWithValidCRC())
            }
            nextSeq &+= UInt32(truncatingIfNeeded: commentPages.count)

            if stream.allHeaderPackets.count > 2 {
                let trailingAudioPackets = Array(stream.allHeaderPackets.dropFirst(2))
                let sourcePage = (stream.audioStartPageIdx > 0 && stream.audioStartPageIdx <= pages.count)
                    ? pages[stream.audioStartPageIdx - 1]
                    : nil
                let trailingPages = segmentPacketsIntoPages(
                    packets: trailingAudioPackets,
                    serial: serial,
                    startSequence: nextSeq,
                    finalGranule: sourcePage?.granulePosition ?? 0,
                    markFinalPageEOS: sourcePage?.isEOS ?? false
                )
                for p in trailingPages {
                    out.append(p.serializeWithValidCRC())
                }
                nextSeq &+= UInt32(truncatingIfNeeded: trailingPages.count)
            }

            let startIdx = max(stream.afterBosIdx, stream.audioStartPageIdx)
            for idx in startIdx..<pages.count {
                var page = pages[idx]
                if page.serialNumber == serial {
                    page.sequenceNumber = nextSeq
                    nextSeq &+= 1
                }
                out.append(page.serializeWithValidCRC())
            }
        } else {
            var commentPacket = Data([0x03])
            commentPacket.append(Data("vorbis".utf8))
            commentPacket.append(newVorbisCommentPayload)
            commentPacket.append(0x01) // Required Vorbis framing bit

            let setupPacket = stream.allHeaderPackets[2]
            let headerPages = segmentPacketsIntoPages(
                packets: [commentPacket, setupPacket],
                serial: serial,
                startSequence: nextSeq,
                finalGranule: 0,
                markFinalPageEOS: false
            )
            for p in headerPages {
                out.append(p.serializeWithValidCRC())
            }
            nextSeq &+= UInt32(truncatingIfNeeded: headerPages.count)

            if stream.allHeaderPackets.count > 3 {
                let trailingAudioPackets = Array(stream.allHeaderPackets.dropFirst(3))
                let sourcePage = (stream.audioStartPageIdx > 0 && stream.audioStartPageIdx <= pages.count)
                    ? pages[stream.audioStartPageIdx - 1]
                    : nil
                let trailingPages = segmentPacketsIntoPages(
                    packets: trailingAudioPackets,
                    serial: serial,
                    startSequence: nextSeq,
                    finalGranule: sourcePage?.granulePosition ?? 0,
                    markFinalPageEOS: sourcePage?.isEOS ?? false
                )
                for p in trailingPages {
                    out.append(p.serializeWithValidCRC())
                }
                nextSeq &+= UInt32(truncatingIfNeeded: trailingPages.count)
            }

            let startIdx = max(stream.afterBosIdx, stream.audioStartPageIdx)
            for idx in startIdx..<pages.count {
                var page = pages[idx]
                if page.serialNumber == serial {
                    page.sequenceNumber = nextSeq
                    nextSeq &+= 1
                }
                out.append(page.serializeWithValidCRC())
            }
        }

        return out
    }

    // MARK: - Raw Extended Frame Inspection

    public static func inspectRawFrames(data: Data) -> [RawTagFrame] {
        guard let pages = try? parsePages(from: data),
              let bosPage = pages.first(where: { $0.isBOS }) ?? pages.first else {
            return []
        }
        let (headerPackets, _) = extractPackets(from: pages, serial: bosPage.serialNumber, maxPackets: 2)
        guard headerPackets.count >= 2 else { return [] }
        let tagPacket = headerPackets[1]

        if tagPacket.count >= 8 && String(decoding: tagPacket[0..<8], as: UTF8.self) == "OpusTags" {
            return VorbisCommentCodec.inspectRawFrames(data: Data(tagPacket.dropFirst(8)))
        }
        if tagPacket.count >= 7 && tagPacket[0] == 0x03 && String(decoding: tagPacket[1..<7], as: UTF8.self) == "vorbis" {
            return VorbisCommentCodec.inspectRawFrames(data: Data(tagPacket.dropFirst(7)))
        }
        return []
    }
}
