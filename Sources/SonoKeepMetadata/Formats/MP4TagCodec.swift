import Foundation
import SonoKeepCore

public enum MP4TagCodec {

    // MARK: - ISO BMFF Atom Header & Scanning

    internal struct AtomSpan {
        let type: String // ISO-8859-1 4-char code (preserves 0xA9 = ©)
        let offset: Int
        let headerSize: Int
        let totalSize: Int

        var payloadStart: Int { offset + headerSize }
        var end: Int { offset + totalSize }
        var payloadSize: Int { max(0, totalSize - headerSize) }
    }

    internal static func readFourCC(_ data: Data, at offset: Int) -> String {
        let slice = data[(data.startIndex + offset)..<(data.startIndex + offset + 4)]
        return String(bytes: slice, encoding: .isoLatin1) ?? ""
    }

    internal static func fourCCBytes(_ code: String) -> Data {
        if let d = code.data(using: .isoLatin1), d.count == 4 {
            return d
        }
        return Data(code.utf8.prefix(4))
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

    private static func readUInt16BE(_ data: Data, at offset: Int) -> UInt16 {
        let i = data.startIndex + offset
        return (UInt16(data[i]) << 8) | UInt16(data[i + 1])
    }

    internal static func parseChildAtoms(in data: Data, range: Range<Int>) -> [AtomSpan] {
        var atoms: [AtomSpan] = []
        var pos = range.lowerBound
        let end = min(range.upperBound, data.count)

        while pos + 8 <= end {
            let size32 = readUInt32BE(data, at: pos)
            let type = readFourCC(data, at: pos + 4)
            var headerSize = 8
            var totalSize: Int

            if size32 == 1 {
                guard pos + 16 <= end else { break }
                let size64 = readUInt64BE(data, at: pos + 8)
                guard size64 >= 16 && size64 <= UInt64(end - pos) else { break }
                headerSize = 16
                totalSize = Int(size64)
            } else if size32 == 0 {
                totalSize = end - pos
            } else {
                guard size32 >= 8 && pos + Int(size32) <= end else { break }
                totalSize = Int(size32)
            }

            atoms.append(AtomSpan(type: type, offset: pos, headerSize: headerSize, totalSize: totalSize))
            pos += totalSize
        }
        return atoms
    }

    /// `allowTerminator` accepts the 32-bit zero QuickTime may write after the last child of `udta`.
    internal static func parseChildAtomsStrict(
        in data: Data,
        range: Range<Int>,
        allowSizeToEOF: Bool = false,
        allowTerminator: Bool = false
    ) throws -> [AtomSpan] {
        var atoms: [AtomSpan] = []
        var pos = range.lowerBound
        var end = min(range.upperBound, data.count)
        if allowTerminator, hasTerminator(in: data, range: pos..<max(pos, end)) {
            end -= 4
        }

        while pos < end {
            guard pos + 8 <= end else {
                throw SonoKeepError.tagWriteFailure("Truncated MP4 atom header at offset \(pos) (\(end - pos) trailing byte(s))")
            }
            let size32 = readUInt32BE(data, at: pos)
            let type = readFourCC(data, at: pos + 4)
            let headerSize: Int
            let totalSize: Int

            if size32 == 1 {
                guard pos + 16 <= end else {
                    throw SonoKeepError.tagWriteFailure("Truncated 64-bit extended MP4 header for '\(type)' at offset \(pos)")
                }
                let size64 = readUInt64BE(data, at: pos + 8)
                guard size64 >= 16 && size64 <= UInt64(end - pos) else {
                    throw SonoKeepError.tagWriteFailure("Invalid 64-bit extended MP4 size (\(size64)) for '\(type)' at offset \(pos)")
                }
                headerSize = 16
                totalSize = Int(size64)
            } else if size32 == 0 {
                guard allowSizeToEOF else {
                    throw SonoKeepError.tagWriteFailure("Invalid size-to-EOF (size == 0) nested MP4 atom '\(type)' at offset \(pos)")
                }
                headerSize = 8
                totalSize = end - pos
            } else {
                guard size32 >= 8 && pos + Int(size32) <= end else {
                    throw SonoKeepError.tagWriteFailure("Invalid MP4 atom size (\(size32)) for '\(type)' at offset \(pos)")
                }
                headerSize = 8
                totalSize = Int(size32)
            }

            atoms.append(AtomSpan(type: type, offset: pos, headerSize: headerSize, totalSize: totalSize))
            pos += totalSize
        }

        guard pos == end else {
            throw SonoKeepError.tagWriteFailure("Unparsed trailing MP4 container bytes (\(end - pos) byte(s))")
        }
        return atoms
    }

    /// True when a box's children are followed by a 32-bit zero instead of ending exactly at the box end.
    private static func hasTerminator(in data: Data, range: Range<Int>) -> Bool {
        let childrenEnd = parseChildAtoms(in: data, range: range).last?.end ?? range.lowerBound
        return range.upperBound - childrenEnd == 4 && readUInt32BE(data, at: childrenEnd) == 0
    }

    /// Resolves the child atom start offset inside an MP4 `meta` box and whether it has a standard 4-byte FullBox header.
    /// Treats `meta` as a 4-byte FullBox whenever its first 4 payload bytes are zero (`version == 0 && flags == 0`)
    /// and strict child-atom parsing succeeds from `payloadStart + 4` (even when preceded by a `free` atom),
    /// falling back to headerless `meta` only if the FullBox layout does not parse.
    internal static func resolveMetaContentStart(in data: Data, meta: AtomSpan) -> (contentStart: Int, isStandardFullBox: Bool) {
        guard meta.payloadSize >= 4 else {
            return (meta.payloadStart, false)
        }
        let fullBoxStart = meta.payloadStart + 4
        let hasZeroFullBoxHeader = readUInt32BE(data, at: meta.payloadStart) == 0
        if hasZeroFullBoxHeader {
            if fullBoxStart == meta.end {
                return (fullBoxStart, true)
            }
            if let children = try? parseChildAtomsStrict(in: data, range: fullBoxStart..<meta.end, allowSizeToEOF: false),
               !children.isEmpty {
                return (fullBoxStart, true)
            }
        }
        if meta.payloadSize >= 12 {
            let probeType = readFourCC(data, at: meta.payloadStart + 8)
            if probeType == "hdlr" || probeType == "ilst" {
                return (fullBoxStart, true)
            }
        }
        if let headerlessChildren = try? parseChildAtomsStrict(in: data, range: meta.payloadStart..<meta.end, allowSizeToEOF: false),
           !headerlessChildren.isEmpty {
            return (meta.payloadStart, false)
        }
        return (hasZeroFullBoxHeader ? fullBoxStart : meta.payloadStart, hasZeroFullBoxHeader)
    }

    internal static func buildBox(type: String, payload: Data, useExtendedHeader: Bool = false) -> Data {
        if useExtendedHeader || (8 + payload.count) > Int(UInt32.max) {
            let total = UInt64(16 + payload.count)
            var out = Data(capacity: 16 + payload.count)
            out.append(BinaryEncode.uint32BE(1))
            out.append(fourCCBytes(type))
            out.append(BinaryEncode.uint64BE(total))
            out.append(payload)
            return out
        }
        let total = 8 + payload.count
        var out = Data(capacity: total)
        out.append(BinaryEncode.uint32BE(UInt32(total)))
        out.append(fourCCBytes(type))
        out.append(payload)
        return out
    }

    /// Validates that an MP4 container's top-level boxes, `moov` hierarchy, and all `stco`/`co64`
    /// chunk offset tables are strictly well-formed and fall inside `[mdatDataStart, fileSize)` bounds.
    internal static func validateContainerForRewrite(data rawData: Data) throws {
        let data = rawData.startIndex == 0 ? rawData : Data(rawData)
        let topAtoms = try parseChildAtomsStrict(in: data, range: 0..<data.count, allowSizeToEOF: true)
        guard let moov = topAtoms.first(where: { $0.type == "moov" }) else {
            throw SonoKeepError.corruptFile("MP4 container is missing moov atom")
        }
        let moovChildren = try parseChildAtomsStrict(in: data, range: moov.payloadStart..<moov.end, allowSizeToEOF: false)
        if let udta = moovChildren.first(where: { $0.type == "udta" }) {
            _ = try parseChildAtomsStrict(in: data, range: udta.payloadStart..<udta.end, allowTerminator: true)
        }
        try validateChunkOffsets(in: data)
    }

    private static let maxContainerNestingDepth = 32

    /// Validates that EVERY `stco` / `co64` chunk offset inside `moov` falls strictly within
    /// the container's `[mdatDataStart, newFileSize)` bounds and inside a valid `mdat` payload.
    internal static func validateChunkOffsets(in rawData: Data) throws {
        let data = rawData.startIndex == 0 ? rawData : Data(rawData)
        let topAtoms = try parseChildAtomsStrict(in: data, range: 0..<data.count, allowSizeToEOF: true)
        guard let moov = topAtoms.first(where: { $0.type == "moov" }) else {
            throw SonoKeepError.tagWriteFailure("Rebuilt MP4 is missing moov atom")
        }
        let mdatAtoms = topAtoms.filter { $0.type == "mdat" }
        let fileSize = UInt64(data.count)
        let mdatDataStart: UInt64? = mdatAtoms.map { UInt64($0.payloadStart) }.min()
        let mdatRanges: [Range<UInt64>] = mdatAtoms.map { UInt64($0.payloadStart)..<UInt64($0.end) }

        func validateContainerBox(_ span: AtomSpan, depth: Int = 0) throws {
            guard depth < maxContainerNestingDepth else {
                throw SonoKeepError.unsupportedFormat("MP4 container nesting exceeds safe depth limit (\(maxContainerNestingDepth))")
            }
            let children = try parseChildAtomsStrict(in: data, range: span.payloadStart..<span.end)
            let containerTypes: Set<String> = ["trak", "mdia", "minf", "stbl"]
            for child in children {
                if containerTypes.contains(child.type) {
                    try validateContainerBox(child, depth: depth + 1)
                } else if child.type == "stco" || child.type == "co64" {
                    guard child.payloadSize >= 8 else {
                        throw SonoKeepError.tagWriteFailure("Truncated MP4 \(child.type) atom")
                    }
                    let entryCountU32 = readUInt32BE(data, at: child.payloadStart + 4)
                    let entryCount = Int(entryCountU32)
                    let entryWidth = (child.type == "co64") ? 8 : 4
                    let maxEntries = (child.payloadSize - 8) / entryWidth
                    guard entryCount <= maxEntries else {
                        throw SonoKeepError.tagWriteFailure("MP4 \(child.type) declares \(entryCount) entries but only \(maxEntries) fit")
                    }
                    guard entryCount > 0 else { continue }
                    guard let minMdatStart = mdatDataStart else {
                        throw SonoKeepError.tagWriteFailure("MP4 \(child.type) has \(entryCount) chunk offset(s) but container has no mdat atom")
                    }
                    for i in 0..<entryCount {
                        let pos = child.payloadStart + 8 + i * entryWidth
                        let offset: UInt64 = (child.type == "co64")
                            ? readUInt64BE(data, at: pos)
                            : UInt64(readUInt32BE(data, at: pos))
                        let inOverallRange = (offset >= minMdatStart && offset < fileSize)
                        let inMdatPayload = mdatRanges.contains { $0.contains(offset) }
                        guard inOverallRange && inMdatPayload else {
                            throw SonoKeepError.tagWriteFailure(
                                "MP4 \(child.type) chunk offset \(offset) falls outside valid mdat bounds [\(minMdatStart), \(fileSize))"
                            )
                        }
                    }
                }
            }
        }

        try validateContainerBox(moov)
    }

    // MARK: - Length of Fragmented Files

    /// The length of the first audio track: the samples listed in its header plus those of every fragment.
    private static func fragmentedDuration(in data: Data, topAtoms: [AtomSpan], moovChildren: [AtomSpan], mvex: AtomSpan) -> Double {
        func children(_ atom: AtomSpan) -> [AtomSpan] { parseChildAtoms(in: data, range: atom.payloadStart..<atom.end) }
        func first(_ type: String, in atoms: [AtomSpan]) -> AtomSpan? { atoms.first { $0.type == type } }

        for trak in moovChildren where trak.type == "trak" {
            let trakChildren = children(trak)
            guard let tkhd = first("tkhd", in: trakChildren), tkhd.payloadSize >= 24,
                  let mdia = first("mdia", in: trakChildren) else { continue }
            let mdiaChildren = children(mdia)
            guard let hdlr = first("hdlr", in: mdiaChildren), hdlr.payloadSize >= 12,
                  readFourCC(data, at: hdlr.payloadStart + 8) == "soun",
                  let mdhd = first("mdhd", in: mdiaChildren), mdhd.payloadSize >= 24 else { continue }
            let trackID = readUInt32BE(data, at: tkhd.payloadStart + (data[tkhd.payloadStart] == 1 ? 20 : 12))
            let timescale = readUInt32BE(data, at: mdhd.payloadStart + (data[mdhd.payloadStart] == 1 ? 20 : 12))
            guard timescale > 0 else { continue }

            var total: Double = 0
            if let minf = first("minf", in: mdiaChildren), let stbl = first("stbl", in: children(minf)),
               let stts = first("stts", in: children(stbl)), stts.payloadSize >= 8 {
                let entries = min(Int(readUInt32BE(data, at: stts.payloadStart + 4)), (stts.payloadSize - 8) / 8)
                for entry in 0..<entries {
                    let position = stts.payloadStart + 8 + entry * 8
                    total += Double(readUInt32BE(data, at: position)) * Double(readUInt32BE(data, at: position + 4))
                }
            }
            let trex = children(mvex).first { atom in
                atom.type == "trex" && atom.payloadSize >= 24 && readUInt32BE(data, at: atom.payloadStart + 4) == trackID
            }
            let usualDuration = trex.map { readUInt32BE(data, at: $0.payloadStart + 12) } ?? 0
            for moof in topAtoms where moof.type == "moof" {
                for traf in children(moof) where traf.type == "traf" {
                    total += fragmentDuration(in: data, atoms: children(traf), trackID: trackID, usualDuration: usualDuration)
                }
            }
            return total / Double(timescale)
        }
        return 0
    }

    /// The samples of one fragment, in the time units of its track. Zero when it belongs to another track.
    private static func fragmentDuration(in data: Data, atoms: [AtomSpan], trackID: UInt32, usualDuration: UInt32) -> Double {
        guard let tfhd = atoms.first(where: { $0.type == "tfhd" }), tfhd.payloadSize >= 8,
              readUInt32BE(data, at: tfhd.payloadStart + 4) == trackID else { return 0 }
        var sampleDuration = usualDuration
        let headerFlags = readUInt32BE(data, at: tfhd.payloadStart)
        if headerFlags & 0x08 != 0 {
            let position = 8 + (headerFlags & 0x01 != 0 ? 8 : 0) + (headerFlags & 0x02 != 0 ? 4 : 0)
            if tfhd.payloadSize >= position + 4 { sampleDuration = readUInt32BE(data, at: tfhd.payloadStart + position) }
        }
        var total: Double = 0
        for trun in atoms where trun.type == "trun" && trun.payloadSize >= 8 {
            let flags = readUInt32BE(data, at: trun.payloadStart)
            let samples = Int(readUInt32BE(data, at: trun.payloadStart + 4))
            guard flags & 0x100 != 0 else {
                total += Double(samples) * Double(sampleDuration)
                continue
            }
            let start = 8 + (flags & 0x01 != 0 ? 4 : 0) + (flags & 0x04 != 0 ? 4 : 0)
            let width = 4 * [0x100, 0x200, 0x400, 0x800].filter { flags & $0 != 0 }.count
            for sample in 0..<min(samples, max(0, trun.payloadSize - start) / width) {
                total += Double(readUInt32BE(data, at: trun.payloadStart + start + sample * width))
            }
        }
        return total
    }

    // MARK: - Read MP4 / M4A (ALAC & AAC)

    public static func readMP4(data rawData: Data, url: URL, sourceID: UUID? = nil) throws -> (track: Track, artworks: [EmbeddedArtwork]) {
        let data = rawData.startIndex == 0 ? rawData : Data(rawData)
        let topAtoms = parseChildAtoms(in: data, range: 0..<data.count)
        guard topAtoms.contains(where: { $0.type == "ftyp" || $0.type == "moov" }) else {
            throw SonoKeepError.corruptFile("Invalid MP4/M4A container: missing ftyp/moov atom")
        }

        var track = Track(
            sourceID: sourceID,
            filePath: url.path,
            fileSize: Int64(data.count),
            format: .aac,
            tagTypes: [.mp4],
            codecName: "AAC",
            sampleRate: 44100,
            bitDepth: 16,
            channels: 2,
            isLossless: false,
            isHiRes: false
        )
        var artworks: [EmbeddedArtwork] = []

        guard let moov = topAtoms.first(where: { $0.type == "moov" }) else {
            track.isCorrupt = true
            track.corruptionReason = "MP4 missing moov atom"
            return (track, artworks)
        }

        if !topAtoms.contains(where: { $0.type == "mdat" }) {
            track.isCorrupt = true
            track.corruptionReason = "MP4 missing mdat audio data atom"
        }

        let moovChildren = parseChildAtoms(in: data, range: moov.payloadStart..<moov.end)

        // 1. mvhd -> duration
        if let mvhd = moovChildren.first(where: { $0.type == "mvhd" }), mvhd.payloadSize >= 20 {
            let p = mvhd.payloadStart
            let version = data[p]
            if version == 1 && mvhd.payloadSize >= 32 {
                let timescale = readUInt32BE(data, at: p + 20)
                let duration = readUInt64BE(data, at: p + 24)
                if timescale > 0 {
                    track.durationSeconds = Double(duration) / Double(timescale)
                }
            } else if version == 0 {
                let timescale = readUInt32BE(data, at: p + 12)
                let duration = readUInt32BE(data, at: p + 16)
                if timescale > 0 {
                    track.durationSeconds = Double(duration) / Double(timescale)
                }
            }
        }

        // 2. trak -> mdia -> minf -> stbl -> stsd (detect ALAC vs AAC, sampleRate, bitDepth, channels, bitrate)
        for trak in moovChildren where trak.type == "trak" {
            let trakChildren = parseChildAtoms(in: data, range: trak.payloadStart..<trak.end)
            guard let mdia = trakChildren.first(where: { $0.type == "mdia" }) else { continue }
            let mdiaChildren = parseChildAtoms(in: data, range: mdia.payloadStart..<mdia.end)

            // Also check mdhd duration if mvhd was 0
            if track.durationSeconds <= 0, let mdhd = mdiaChildren.first(where: { $0.type == "mdhd" }), mdhd.payloadSize >= 20 {
                let p = mdhd.payloadStart
                let version = data[p]
                if version == 1 && mdhd.payloadSize >= 32 {
                    let ts = readUInt32BE(data, at: p + 20)
                    let dur = readUInt64BE(data, at: p + 24)
                    if ts > 0 { track.durationSeconds = Double(dur) / Double(ts) }
                } else if version == 0 {
                    let ts = readUInt32BE(data, at: p + 12)
                    let dur = readUInt32BE(data, at: p + 16)
                    if ts > 0 { track.durationSeconds = Double(dur) / Double(ts) }
                }
            }

            guard let minf = mdiaChildren.first(where: { $0.type == "minf" }) else { continue }
            let minfChildren = parseChildAtoms(in: data, range: minf.payloadStart..<minf.end)
            guard let stbl = minfChildren.first(where: { $0.type == "stbl" }) else { continue }
            let stblChildren = parseChildAtoms(in: data, range: stbl.payloadStart..<stbl.end)
            guard let stsd = stblChildren.first(where: { $0.type == "stsd" }), stsd.payloadSize >= 16 else { continue }

            // stsd payload: 4-byte version/flags + 4-byte entryCount + sample entry boxes
            let entries = parseChildAtoms(in: data, range: (stsd.payloadStart + 8)..<stsd.end)
            // The usual place of the sample rate ends at 65,535. The clock of the sound then runs at the real one.
            func readHighSampleRate(_ entry: AtomSpan) {
                guard entry.payloadSize >= 28, readUInt16BE(data, at: entry.payloadStart + 24) == 0,
                      let mdhd = mdiaChildren.first(where: { $0.type == "mdhd" }), mdhd.payloadSize >= 24 else { return }
                let clock = Int(readUInt32BE(data, at: mdhd.payloadStart + (data[mdhd.payloadStart] == 1 ? 20 : 12)))
                if (65_536...768_000).contains(clock) { track.sampleRate = clock }
            }
            for entry in entries {
                if entry.type == "alac" {
                    track.format = .alac
                    track.codecName = "ALAC"
                    track.isLossless = true
                    parseAudioSampleEntry(data: data, entry: entry, track: &track)
                    parseALACMagicCookie(data: data, entry: entry, track: &track)
                    track.isHiRes = track.sampleRate > 48000 || track.bitDepth > 16
                    break
                } else if entry.type == "mp4a" {
                    track.format = .aac
                    track.codecName = "AAC"
                    track.isLossless = false
                    track.isHiRes = false
                    parseAudioSampleEntry(data: data, entry: entry, track: &track)
                    readHighSampleRate(entry)
                    parseESDSBitrate(data: data, entry: entry, track: &track)
                    break
                } else if entry.type == "fLaC" {
                    track.format = .flac
                    track.codecName = "FLAC (MP4)"
                    track.isLossless = true
                    parseAudioSampleEntry(data: data, entry: entry, track: &track)
                    readHighSampleRate(entry)
                    track.isHiRes = track.sampleRate > 48000 || track.bitDepth > 16
                    break
                } else if entry.type == "Opus" {
                    track.format = .opus
                    track.codecName = "Opus (MP4)"
                    track.isLossless = false
                    parseAudioSampleEntry(data: data, entry: entry, track: &track)
                    break
                }
            }
        }

        // Recorders and download tools write the songs in fragments: the header then holds no length or only the first part.
        if let mvex = moovChildren.first(where: { $0.type == "mvex" }) {
            track.durationSeconds = max(
                track.durationSeconds,
                fragmentedDuration(in: data, topAtoms: topAtoms, moovChildren: moovChildren, mvex: mvex)
            )
        }

        // Compute bitrate from mdat if not set from codec header
        if track.bitrateKbps == 0 && track.durationSeconds > 0 {
            let mdatBytes = topAtoms.filter { $0.type == "mdat" }.reduce(0) { $0 + $1.payloadSize }
            if mdatBytes > 0 {
                track.bitrateKbps = Int(clamped: (Double(mdatBytes) * 8.0 / track.durationSeconds / 1000.0).rounded())
            }
        }

        // 3. udta -> meta -> ilst metadata
        if let udta = moovChildren.first(where: { $0.type == "udta" }) {
            let udtaChildren = parseChildAtoms(in: data, range: udta.payloadStart..<udta.end)
            if let meta = udtaChildren.first(where: { $0.type == "meta" }), meta.payloadSize >= 4 {
                let metaContentStart = resolveMetaContentStart(in: data, meta: meta).contentStart
                let metaChildren = parseChildAtoms(in: data, range: metaContentStart..<meta.end)
                if let ilst = metaChildren.first(where: { $0.type == "ilst" }) {
                    parseILST(data: data, range: ilst.payloadStart..<ilst.end, into: &track, artworks: &artworks)
                }
            }
        }

        ImageInspectHelper.applyArtworkSummary(artworks: artworks, to: &track)
        return (track, artworks)
    }

    private static func parseAudioSampleEntry(data: Data, entry: AtomSpan, track: inout Track) {
        // AudioSampleEntry payload layout (28 bytes):
        // 0..5: reserved, 6..7: data_ref_idx, 8..15: reserved, 16..17: channelcount, 18..19: samplesize,
        // 20..23: pre_defined/reserved, 24..27: samplerate (16.16 fixed point)
        guard entry.payloadSize >= 28 else { return }
        let p = entry.payloadStart
        let ch = Int(readUInt16BE(data, at: p + 16))
        let bits = Int(readUInt16BE(data, at: p + 18))
        let sr = Int(readUInt16BE(data, at: p + 24))
        if ch > 0 { track.channels = ch }
        if bits > 0 { track.bitDepth = bits }
        if sr > 0 { track.sampleRate = sr }
    }

    private static func parseALACMagicCookie(data: Data, entry: AtomSpan, track: inout Track) {
        guard entry.payloadSize > 28 else { return }
        let children = parseChildAtoms(in: data, range: (entry.payloadStart + 28)..<entry.end)
        guard let alacBox = children.first(where: { $0.type == "alac" }), alacBox.payloadSize >= 28 else { return }
        // ALAC box payload: 4 bytes version/flags + 24-byte ALACSpecificConfig
        let c = alacBox.payloadStart + 4
        let bitDepth = Int(data[c + 5])
        let channels = Int(data[c + 9])
        let avgBitRate = Int(readUInt32BE(data, at: c + 16))
        let sampleRate = Int(readUInt32BE(data, at: c + 20))
        if bitDepth > 0 { track.bitDepth = bitDepth }
        if channels > 0 { track.channels = channels }
        if sampleRate > 0 { track.sampleRate = sampleRate }
        if avgBitRate > 0 { track.bitrateKbps = avgBitRate / 1000 }
    }

    private static func parseESDSBitrate(data: Data, entry: AtomSpan, track: inout Track) {
        guard entry.payloadSize > 28 else { return }
        let children = parseChildAtoms(in: data, range: (entry.payloadStart + 28)..<entry.end)
        guard let esds = children.first(where: { $0.type == "esds" }), esds.payloadSize >= 20 else { return }
        // Scan for DecoderConfigDescriptor (tag 0x04) inside esds payload
        let start = esds.payloadStart + 4
        let end = esds.end
        var i = start
        while i + 15 < end {
            if data[i] == 0x04 {
                // Skip variable-length size bytes (up to 4 bytes with high bit 0x80)
                var j = i + 1
                var lenBytes = 0
                while j < end && lenBytes < 4 {
                    let b = data[j]
                    j += 1
                    lenBytes += 1
                    if (b & 0x80) == 0 { break }
                }
                // DecoderConfigDescriptor body: objectTypeIndication(1), streamType(1), bufferSizeDB(3), maxBitrate(4), avgBitrate(4)
                if j + 13 <= end {
                    let avgBitrate = readUInt32BE(data, at: j + 9)
                    let maxBitrate = readUInt32BE(data, at: j + 5)
                    let chosen = avgBitrate > 0 ? avgBitrate : maxBitrate
                    if chosen > 0 && chosen < 10_000_000 {
                        track.bitrateKbps = Int(clamped: (Double(chosen) / 1000.0).rounded())
                    }
                }
                break
            }
            i += 1
        }
    }

    // MARK: - ilst Metadata Parsing

    private static func parseILST(
        data: Data,
        range: Range<Int>,
        into track: inout Track,
        artworks: inout [EmbeddedArtwork]
    ) {
        let items = parseChildAtoms(in: data, range: range)
        var multiArtists: [String]?
        var multiAlbumArtists: [String]?
        var multiGenres: [String]?
        var multiComposers: [String]?
        var artworkKindsHint: [ArtworkKind] = []

        for item in items {
            let subAtoms = parseChildAtoms(in: data, range: item.payloadStart..<item.end)

            if item.type == "----" {
                var mean = ""
                var name = ""
                var values: [String] = []
                var hasNonUTF8Data = false
                for sub in subAtoms {
                    if sub.type == "mean", sub.payloadSize > 4 {
                        mean = String(decoding: data[(sub.payloadStart + 4)..<sub.end], as: UTF8.self)
                    } else if sub.type == "name", sub.payloadSize > 4 {
                        name = String(decoding: data[(sub.payloadStart + 4)..<sub.end], as: UTF8.self)
                    } else if sub.type == "data", sub.payloadSize >= 8 {
                        let typeInd = readUInt32BE(data, at: sub.payloadStart)
                        if typeInd != 1 {
                            hasNonUTF8Data = true
                        } else {
                            let s = String(decoding: data[(sub.payloadStart + 8)..<sub.end], as: UTF8.self)
                            if !s.isEmpty { values.append(s) }
                        }
                    }
                }
                // Foreign mean namespaces or non-UTF8 data types are preserved verbatim on write rather than flattened into customFields.
                let isStandardMean = mean.isEmpty || mean == "com.apple.iTunes"
                guard isStandardMean, !hasNonUTF8Data, !name.isEmpty, !values.isEmpty else { continue }
                let first = values[0]
                switch name.uppercased() {
                case "ARTISTS":
                    multiArtists = values
                case "ALBUMARTISTS":
                    multiAlbumArtists = values
                case "GENRES":
                    multiGenres = values
                case "COMPOSERS":
                    multiComposers = values
                case "CONDUCTOR":
                    TagParseHelpers.appendUnique(values, to: &track.conductors)
                case "PERFORMER":
                    TagParseHelpers.appendUnique(values, to: &track.performers)
                case "ORCHESTRA":
                    track.orchestra = first
                case "MOOD":
                    TagParseHelpers.appendUnique(values, to: &track.moods)
                case "STYLE":
                    TagParseHelpers.appendUnique(values, to: &track.styles)
                case "ISRC":
                    track.isrc = first
                case "BARCODE":
                    track.barcode = first
                case "CATALOGNUMBER":
                    track.catalogNumber = first
                case "LABEL", "PUBLISHER":
                    track.recordLabel = first
                case "INITIALKEY", "KEY":
                    track.musicalKey = first
                case "ORIGINALYEAR":
                    if let y = TagParseHelpers.parseYear(from: first) { track.originalYear = y }
                case "SYNCEDLYRICS":
                    track.lyricsSyncedLRC = first
                case "REPLAYGAIN_TRACK_GAIN":
                    if let v = TagParseHelpers.parseReplayGainDb(first) { track.replayGainTrackDb = v }
                case "REPLAYGAIN_TRACK_PEAK":
                    if let v = TagParseHelpers.parseReplayGainPeak(first) { track.replayGainTrackPeak = v }
                case "REPLAYGAIN_ALBUM_GAIN":
                    if let v = TagParseHelpers.parseReplayGainDb(first) { track.replayGainAlbumDb = v }
                case "REPLAYGAIN_ALBUM_PEAK":
                    if let v = TagParseHelpers.parseReplayGainPeak(first) { track.replayGainAlbumPeak = v }
                case "MUSICBRAINZ RELEASE TRACK ID":
                    track.musicBrainzTrackID = first
                case "MUSICBRAINZ TRACK ID":
                    track.musicBrainzRecordingID = first
                case "MUSICBRAINZ ALBUM ID":
                    track.musicBrainzReleaseID = first
                case "MUSICBRAINZ ARTIST ID":
                    track.musicBrainzArtistID = first
                case "DISCOGS_RELEASE_ID":
                    track.discogsReleaseID = first
                case "RATING":
                    if let r = TagParseHelpers.parseRatingString(first) { track.rating = r }
                case "PLAYCOUNT":
                    if let p = TagParseHelpers.believableCount(Int(first)) { track.playCount = p }
                case "SKIPCOUNT":
                    if let s = TagParseHelpers.believableCount(Int(first)) { track.skipCount = s }
                case "LOVED":
                    track.isLoved = TagParseHelpers.parseBoolFlag(first)
                case "ARTWORK_KINDS":
                    artworkKindsHint = values.compactMap { ArtworkKind(rawValue: $0) }
                default:
                    var existing = track.customFields[name] ?? []
                    TagParseHelpers.appendUnique(values, to: &existing)
                    track.customFields[name] = existing
                }
                continue
            }

            let dataAtoms = subAtoms.filter { $0.type == "data" && $0.payloadSize >= 8 }
            guard !dataAtoms.isEmpty else { continue }

            func utf8Strings() -> [String] {
                dataAtoms.compactMap { dAtom in
                    let bytes = data[(dAtom.payloadStart + 8)..<dAtom.end]
                    let s = String(decoding: bytes, as: UTF8.self)
                    return s.isEmpty ? nil : s
                }
            }

            func firstInt() -> Int? {
                guard let dAtom = dataAtoms.first else { return nil }
                let start = dAtom.payloadStart + 8
                let len = dAtom.end - start
                if len == 1 { return Int(data[start]) }
                if len == 2 { return Int(readUInt16BE(data, at: start)) }
                if len == 4 { return Int(readUInt32BE(data, at: start)) }
                return nil
            }

            switch item.type {
            case "©nam":
                if let s = utf8Strings().first { track.title = s }
            case "©ART":
                let strs = utf8Strings().flatMap { TagParseHelpers.splitMultiValues($0) }
                if !strs.isEmpty { track.artists = strs }
            case "aART":
                let strs = utf8Strings().flatMap { TagParseHelpers.splitMultiValues($0) }
                if !strs.isEmpty { track.albumArtists = strs }
            case "©alb":
                if let s = utf8Strings().first { track.album = s }
            case "©gen":
                let strs = utf8Strings().flatMap { TagParseHelpers.splitMultiValues($0) }
                if !strs.isEmpty { track.genres = strs }
            case "gnre":
                if track.genres.isEmpty, let code = firstInt(), code >= 1 && code <= ID3TagCodec.id3v1Genres.count {
                    track.genres = [ID3TagCodec.id3v1Genres[code - 1]]
                }
            case "©wrt":
                let strs = utf8Strings().flatMap { TagParseHelpers.splitMultiValues($0) }
                if !strs.isEmpty { track.composers = strs }
            case "©day":
                if let s = utf8Strings().first, let y = TagParseHelpers.parseYear(from: s) {
                    track.releaseDate = s
                    track.year = y
                }
            case "©cmt":
                if let s = utf8Strings().first { track.comment = s }
            case "©grp":
                if let s = utf8Strings().first { track.grouping = s }
            case "cprt":
                if let s = utf8Strings().first { track.copyright = s }
            case "tmpo":
                if let bpm = TagParseHelpers.believableBPM(firstInt()) { track.bpm = bpm }
            case "cpil":
                if let v = firstInt() { track.isCompilation = (v != 0) }
            case "pgap":
                if let v = firstInt() { track.isGapless = (v != 0) }
            case "trkn":
                if let dAtom = dataAtoms.first {
                    let s = dAtom.payloadStart + 8
                    let len = dAtom.end - s
                    if len >= 4, let n = TagParseHelpers.believableTrackNumber(Int(readUInt16BE(data, at: s + 2))) {
                        track.trackNumber = n
                    }
                    if len >= 6, let t = TagParseHelpers.believableTrackNumber(Int(readUInt16BE(data, at: s + 4))) {
                        track.trackTotal = t
                    }
                }
            case "disk":
                if let dAtom = dataAtoms.first {
                    let s = dAtom.payloadStart + 8
                    let len = dAtom.end - s
                    if len >= 4, let n = TagParseHelpers.believableDiscOrMovementNumber(Int(readUInt16BE(data, at: s + 2))) {
                        track.discNumber = n
                    }
                    if len >= 6, let t = TagParseHelpers.believableDiscOrMovementNumber(Int(readUInt16BE(data, at: s + 4))) {
                        track.discTotal = t
                    }
                }
            case "©lyr":
                if let s = utf8Strings().first { track.lyricsPlain = s }
            case "©wrk":
                if let s = utf8Strings().first { track.work = s }
            case "©mvn":
                if let s = utf8Strings().first { track.movement = s }
            case "©mvi":
                if let v = TagParseHelpers.believableDiscOrMovementNumber(firstInt()) { track.movementNumber = v }
            case "©mvc":
                if let v = TagParseHelpers.believableDiscOrMovementNumber(firstInt()) { track.movementTotal = v }
            case "sonm":
                if let s = utf8Strings().first { track.sortTitle = s }
            case "soar":
                if let s = utf8Strings().first { track.sortArtist = s }
            case "soal":
                if let s = utf8Strings().first { track.sortAlbum = s }
            case "soaa":
                if let s = utf8Strings().first { track.sortAlbumArtist = s }
            case "soco":
                if let s = utf8Strings().first { track.sortComposer = s }
            case "covr":
                for (idx, dAtom) in dataAtoms.enumerated() {
                    let typeInd = readUInt32BE(data, at: dAtom.payloadStart)
                    let imgData = Data(data[(dAtom.payloadStart + 8)..<dAtom.end])
                    guard !imgData.isEmpty else { continue }
                    let fallbackMime = (typeInd == 14) ? "image/png" : "image/jpeg"
                    let info = ImageInspectHelper.dimensionsAndMime(for: imgData, fallbackMime: fallbackMime)
                    let kind: ArtworkKind = idx == 0 ? .frontCover : .other
                    artworks.append(EmbeddedArtwork(
                        kind: kind,
                        mimeType: info.mime,
                        width: info.width,
                        height: info.height,
                        data: imgData
                    ))
                }
            default:
                break
            }
        }

        // Apply multi-value freeform overrides if present
        if let multiArtists, !multiArtists.isEmpty { track.artists = multiArtists }
        if let multiAlbumArtists, !multiAlbumArtists.isEmpty { track.albumArtists = multiAlbumArtists }
        if let multiGenres, !multiGenres.isEmpty { track.genres = multiGenres }
        if let multiComposers, !multiComposers.isEmpty { track.composers = multiComposers }
        if !artworkKindsHint.isEmpty {
            for i in 0..<min(artworks.count, artworkKindsHint.count) {
                artworks[i].kind = artworkKindsHint[i]
            }
        }
    }

    // MARK: - Preserved ilst Atoms & Tag-Region Backup Helpers

    /// Names the Track field an `ilst` item belongs to, or nil for items the app does not model.
    /// Items that share a field share a name.
    private static func fieldGroup(ofItem item: Data) -> String? {
        guard item.count >= 8 else { return nil }
        let type = readFourCC(item, at: 4)
        switch type {
        case "gnre":
            return "©gen"
        case "©nam", "©ART", "aART", "©alb", "©gen", "©wrt", "©day", "©cmt", "©grp", "cprt", "tmpo", "cpil",
             "pgap", "trkn", "disk", "©lyr", "©wrk", "©mvn", "©mvi", "©mvc",
             "sonm", "soar", "soal", "soaa", "soco", "covr":
            return type
        case "----":
            break
        default:
            return nil
        }

        var mean = ""
        var name = ""
        var hasText = false
        guard let itemSpan = parseChildAtoms(in: item, range: 0..<item.count).first else { return nil }
        for sub in parseChildAtoms(in: item, range: itemSpan.payloadStart..<itemSpan.end) {
            if sub.type == "mean", sub.payloadSize > 4 {
                mean = String(decoding: item[(sub.payloadStart + 4)..<sub.end], as: UTF8.self)
            } else if sub.type == "name", sub.payloadSize > 4 {
                name = String(decoding: item[(sub.payloadStart + 4)..<sub.end], as: UTF8.self)
            } else if sub.type == "data", sub.payloadSize >= 8 {
                // Binary values belong to another app.
                guard readUInt32BE(item, at: sub.payloadStart) == 1 else { return nil }
                if sub.payloadSize > 8 { hasText = true }
            }
        }
        guard mean.isEmpty || mean == "com.apple.iTunes", !name.isEmpty, hasText else { return nil }

        let upperName = name.uppercased()
        switch upperName {
        case "ARTISTS": return "©ART"
        case "ALBUMARTISTS": return "aART"
        case "GENRES": return "©gen"
        case "COMPOSERS": return "©wrt"
        case "ARTWORK_KINDS": return "covr"
        case "PUBLISHER": return "LABEL"
        case "KEY": return "INITIALKEY"
        case "CONDUCTOR", "PERFORMER", "ORCHESTRA", "MOOD", "STYLE", "ISRC", "BARCODE", "CATALOGNUMBER",
             "LABEL", "INITIALKEY", "ORIGINALYEAR", "SYNCEDLYRICS",
             "REPLAYGAIN_TRACK_GAIN", "REPLAYGAIN_TRACK_PEAK", "REPLAYGAIN_ALBUM_GAIN", "REPLAYGAIN_ALBUM_PEAK",
             "MUSICBRAINZ RELEASE TRACK ID", "MUSICBRAINZ TRACK ID", "MUSICBRAINZ ALBUM ID", "MUSICBRAINZ ARTIST ID",
             "DISCOGS_RELEASE_ID", "RATING", "PLAYCOUNT", "SKIPCOUNT", "LOVED":
            return upperName
        default:
            return "CUSTOM:" + name
        }
    }

    /// Builds the `meta` box for `track`, leaving every `ilst` item the edit did not change, and every other
    /// child of the existing `meta`, as it was.
    private static func updatedMetaBox(
        in data: Data,
        existing meta: AtomSpan?,
        track: Track,
        artworks: [EmbeddedArtwork]
    ) -> Data {
        // hdlr box: FullBox(4 zeros) + pre_defined(4 zeros) + "mdir" + "appl" + 8 zeros + 1 null byte
        var hdlrPayload = Data(repeating: 0x00, count: 8)
        hdlrPayload.append(Data("mdirappl".utf8))
        hdlrPayload.append(Data(repeating: 0x00, count: 9))
        var hdlrBox = buildBox(type: "hdlr", payload: hdlrPayload)

        var children: [AtomSpan] = []
        if let meta, meta.payloadSize >= 4 {
            let contentStart = resolveMetaContentStart(in: data, meta: meta).contentStart
            children = parseChildAtoms(in: data, range: contentStart..<meta.end)
        }
        if let hdlr = children.first(where: { $0.type == "hdlr" }), hdlr.payloadSize >= 12,
           readFourCC(data, at: hdlr.payloadStart + 8) == "mdir" {
            hdlrBox = Data(data[hdlr.offset..<hdlr.end])
        }

        var original: [TagEntry] = []
        var beforeTrack = Track(filePath: "")
        var beforeArtworks: [EmbeddedArtwork] = []
        if let ilst = children.first(where: { $0.type == "ilst" }) {
            parseILST(data: data, range: ilst.payloadStart..<ilst.end, into: &beforeTrack, artworks: &beforeArtworks)
            for item in parseChildAtoms(in: data, range: ilst.payloadStart..<ilst.end) {
                let bytes = Data(data[item.offset..<item.end])
                original.append(TagEntry(group: fieldGroup(ofItem: bytes), bytes: bytes))
            }
        }
        func entries(for source: Track, _ pictures: [EmbeddedArtwork]) -> [TagEntry] {
            ilstItems(from: source, artworks: pictures).map { TagEntry(group: fieldGroup(ofItem: $0), bytes: $0) }
        }
        var ilstPayload = Data()
        for item in TagEntryMerge.merge(
            original: original,
            before: entries(for: beforeTrack, beforeArtworks),
            after: entries(for: track, artworks)
        ) {
            ilstPayload.append(item)
        }

        var metaPayload = Data([0, 0, 0, 0]) // FullBox version=0 flags=0
        metaPayload.append(hdlrBox)
        metaPayload.append(buildBox(type: "ilst", payload: ilstPayload))
        for child in children where !["hdlr", "ilst", "free"].contains(child.type) {
            metaPayload.append(data[child.offset..<child.end])
        }
        return buildBox(type: "meta", payload: metaPayload)
    }

    /// Restores raw `moov -> udta` bytes (or removes `udta` when `hadUdta == false`), reusing `free` padding if possible.
    internal static func spliceUdtaAtom(into originalData: Data, hadUdta: Bool, udtaBytes: Data) throws -> Data {
        try replaceUdtaInMP4(
            originalData: originalData,
            newUdtaBox: (hadUdta && !udtaBytes.isEmpty) ? udtaBytes : nil
        )
    }

    /// Extracts all MP4 container bytes outside the single `mdat` audio atom (`[0..<mdat.offset]` and `[mdat.end..<EOF]`)
    /// so tag-region rollback restores the exact original `ftyp`, `moov`, `free` padding, and `stco`/`co64` offsets byte-for-byte
    /// without duplicating the large `mdat` audio payload.
    internal static func extractContainerAroundMdat(from rawData: Data) -> (leading: Data, trailing: Data)? {
        let data = rawData.startIndex == 0 ? rawData : Data(rawData)
        let topAtoms = parseChildAtoms(in: data, range: 0..<data.count)
        guard topAtoms.contains(where: { $0.type == "moov" }) else { return nil }
        let mdatAtoms = topAtoms.filter { $0.type == "mdat" }
        guard mdatAtoms.count == 1, let mdat = mdatAtoms.first,
              mdat.offset >= 0, mdat.end <= data.count else {
            return nil
        }
        return (
            leading: Data(data[0..<mdat.offset]),
            trailing: Data(data[mdat.end..<data.count])
        )
    }

    /// What the boxes with the sound hold, also when there are several.
    internal static func soundBoxes(in rawData: Data) -> [Data] {
        let data = rawData.startIndex == 0 ? rawData : Data(rawData)
        return parseChildAtoms(in: data, range: 0..<data.count).filter { $0.type == "mdat" && $0.end <= data.count }
            .map { data[$0.payloadStart..<$0.end] }
    }

    /// Splices previously captured pre-`mdat` and post-`mdat` MP4 container bytes around the current `mdat` atom,
    /// restoring the exact pre-edit file SHA-256 even when tag edits grew/shrank `moov`, consumed `free`, or shifted `stco`/`co64`.
    internal static func spliceContainerAroundMdat(
        into rawCurrentData: Data,
        leading: Data,
        trailing: Data
    ) throws -> Data {
        let currentData = rawCurrentData.startIndex == 0 ? rawCurrentData : Data(rawCurrentData)
        let topAtoms = parseChildAtoms(in: currentData, range: 0..<currentData.count)
        let mdatAtoms = topAtoms.filter { $0.type == "mdat" }
        guard mdatAtoms.count == 1, let mdat = mdatAtoms.first,
              mdat.offset >= 0, mdat.end <= currentData.count else {
            throw SonoKeepError.corruptFile("Cannot restore MP4 backup: expected single mdat atom")
        }
        var out = Data(capacity: leading.count + mdat.totalSize + trailing.count)
        out.append(leading)
        out.append(currentData[mdat.offset..<mdat.end])
        out.append(trailing)
        return out
    }

    // MARK: - Write MP4 / M4A (Rebuilding moov + Reusing free Padding + Adjusting stco/co64 Offsets)

    public static func writeMP4(
        originalData rawOriginalData: Data,
        track: Track,
        artworks: [EmbeddedArtwork]
    ) throws -> Data {
        let originalData = rawOriginalData.startIndex == 0 ? rawOriginalData : Data(rawOriginalData)
        let topAtoms = try parseChildAtomsStrict(in: originalData, range: 0..<originalData.count, allowSizeToEOF: true)
        guard let oldMoov = topAtoms.first(where: { $0.type == "moov" }) else {
            throw SonoKeepError.corruptFile("Cannot write MP4 tags: missing moov atom")
        }
        // Rebuild udta inside moov (preserving any non-meta, non-free children of udta)
        let moovChildren = try parseChildAtomsStrict(in: originalData, range: oldMoov.payloadStart..<oldMoov.end, allowSizeToEOF: false)
        var newUdtaPayload = Data()
        var oldMeta: AtomSpan? = nil
        if let oldUdta = moovChildren.first(where: { $0.type == "udta" }) {
            let udtaChildren = try parseChildAtomsStrict(in: originalData, range: oldUdta.payloadStart..<oldUdta.end, allowTerminator: true)
            oldMeta = udtaChildren.first(where: { $0.type == "meta" })
            for child in udtaChildren where child.type != "meta" && child.type != "free" {
                newUdtaPayload.append(originalData[child.offset..<child.end])
            }
        }
        newUdtaPayload.append(updatedMetaBox(in: originalData, existing: oldMeta, track: track, artworks: artworks))
        let newUdtaBox = buildBox(type: "udta", payload: newUdtaPayload)

        return try replaceUdtaInMP4(originalData: originalData, newUdtaBox: newUdtaBox)
    }

    internal static func replaceUdtaInMP4(originalData rawOriginalData: Data, newUdtaBox: Data?) throws -> Data {
        let originalData = rawOriginalData.startIndex == 0 ? rawOriginalData : Data(rawOriginalData)
        let topAtoms = try parseChildAtomsStrict(in: originalData, range: 0..<originalData.count, allowSizeToEOF: true)
        guard let moovIndex = topAtoms.firstIndex(where: { $0.type == "moov" }) else {
            throw SonoKeepError.corruptFile("Cannot write MP4 tags: missing moov atom")
        }
        let oldMoov = topAtoms[moovIndex]
        let moovUseExtended = (oldMoov.headerSize == 16)
        let moovChildren = try parseChildAtomsStrict(in: originalData, range: oldMoov.payloadStart..<oldMoov.end, allowSizeToEOF: false)

        var provisionalMoovChildren: [Data] = []
        for child in moovChildren where child.type != "udta" && child.type != "free" {
            provisionalMoovChildren.append(Data(originalData[child.offset..<child.end]))
        }
        if let newUdtaBox {
            provisionalMoovChildren.append(newUdtaBox)
        }

        var unshiftedMoovPayload = Data()
        for childBox in provisionalMoovChildren {
            unshiftedMoovPayload.append(childBox)
        }
        let unshiftedMoovBox = buildBox(type: "moov", payload: unshiftedMoovPayload, useExtendedHeader: moovUseExtended)
        let baseMoovSize = unshiftedMoovBox.count

        // Case 1: Fits inside oldMoov (reusing internal free / freed udta space) -> ZERO stco shift!
        if baseMoovSize == oldMoov.totalSize || baseMoovSize + 8 <= oldMoov.totalSize {
            var finalMoovPayload = unshiftedMoovPayload
            if baseMoovSize < oldMoov.totalSize {
                let padPayloadSize = oldMoov.totalSize - baseMoovSize - 8
                finalMoovPayload.append(buildBox(type: "free", payload: Data(repeating: 0x00, count: padPayloadSize)))
            }
            let finalMoovBox = buildBox(type: "moov", payload: finalMoovPayload, useExtendedHeader: moovUseExtended)
            guard finalMoovBox.count == oldMoov.totalSize else {
                throw SonoKeepError.tagWriteFailure("MP4 in-place moov size mismatch (\(finalMoovBox.count) != \(oldMoov.totalSize))")
            }

            var out = Data(capacity: originalData.count)
            for (idx, atom) in topAtoms.enumerated() {
                if idx == moovIndex {
                    out.append(finalMoovBox)
                } else {
                    out.append(originalData[atom.offset..<atom.end])
                }
            }
            try validateChunkOffsets(in: out)
            return out
        }

        // Case 2: Immediately followed by a top-level `free` atom -> consume/shrink it for ZERO stco shift!
        if moovIndex + 1 < topAtoms.count, topAtoms[moovIndex + 1].type == "free" {
            let adjFree = topAtoms[moovIndex + 1]
            let combinedSize = oldMoov.totalSize + adjFree.totalSize
            if baseMoovSize == combinedSize || baseMoovSize + 8 <= combinedSize {
                let finalMoovBox = unshiftedMoovBox
                let remainingFreeSize = combinedSize - baseMoovSize
                let replacementFreeBox: Data? = remainingFreeSize >= 8
                    ? buildBox(type: "free", payload: Data(repeating: 0x00, count: remainingFreeSize - 8))
                    : nil
                guard finalMoovBox.count + (replacementFreeBox?.count ?? 0) == combinedSize else {
                    throw SonoKeepError.tagWriteFailure("MP4 free-absorption moov size mismatch")
                }

                var out = Data(capacity: originalData.count)
                for (idx, atom) in topAtoms.enumerated() {
                    if idx == moovIndex {
                        out.append(finalMoovBox)
                        if let replacementFreeBox {
                            out.append(replacementFreeBox)
                        }
                    } else if idx == moovIndex + 1 {
                        continue // consumed or replaced above
                    } else {
                        out.append(originalData[atom.offset..<atom.end])
                    }
                }
                try validateChunkOffsets(in: out)
                return out
            }
        }

        // Case 3: Must grow/shrink moov -> compute FINAL actual byte delta AFTER serializing rebuilt moov,
        // preserve all 64-bit extended headers verbatim, shift stco/co64, and verify exact final delta + offset bounds!
        let actualDelta = Int64(unshiftedMoovBox.count) - Int64(oldMoov.totalSize)
        // Fragments (`moof`), `sidx` and `mfra` hold file positions that this writer doesn't correct.
        if actualDelta != 0, topAtoms[(moovIndex + 1)...].contains(where: { ["moof", "sidx", "mfra"].contains($0.type) }) {
            throw SonoKeepError.unsupportedFormat(String(localized: "SonoKeep plays this fragmented M4A file but doesn't write tags into it. Your edits stay in the library."))
        }
        var finalMoovPayload = Data(capacity: unshiftedMoovPayload.count)
        for childBox in provisionalMoovChildren {
            let childType = readFourCC(childBox, at: 4)
            if childType == "trak" && actualDelta != 0 {
                finalMoovPayload.append(try shiftChunkOffsetsInBox(childBox, threshold: UInt64(oldMoov.end), delta: actualDelta))
            } else {
                finalMoovPayload.append(childBox)
            }
        }
        let finalMoovBox = buildBox(type: "moov", payload: finalMoovPayload, useExtendedHeader: moovUseExtended)
        let verifiedFinalDelta = Int64(finalMoovBox.count) - Int64(oldMoov.totalSize)
        guard verifiedFinalDelta == actualDelta else {
            throw SonoKeepError.tagWriteFailure(
                "MP4 moov byte-delta mismatch after shifting chunk offsets (expected \(actualDelta), actual \(verifiedFinalDelta))"
            )
        }

        var out = Data(capacity: max(0, originalData.count + Int(verifiedFinalDelta)))
        for (idx, atom) in topAtoms.enumerated() {
            if idx == moovIndex {
                out.append(finalMoovBox)
            } else {
                out.append(originalData[atom.offset..<atom.end])
            }
        }
        try validateChunkOffsets(in: out)
        return out
    }

    /// Recursively traverses a container box (`trak` -> `mdia` -> `minf` -> `stbl`) and shifts
    /// chunk offsets in `stco` / `co64` boxes whenever an offset >= `threshold`,
    /// preserving exact 16-byte extended-size (`size == 1`) headers so container sizes never drift.
    private static func shiftChunkOffsetsInBox(_ boxData: Data, threshold: UInt64, delta: Int64, depth: Int = 0) throws -> Data {
        guard depth < maxContainerNestingDepth else {
            throw SonoKeepError.unsupportedFormat("MP4 container nesting exceeds safe depth limit (\(maxContainerNestingDepth))")
        }
        guard boxData.count >= 8 else { return boxData }
        let size32 = readUInt32BE(boxData, at: 0)
        let type = readFourCC(boxData, at: 4)
        let isExtended = (size32 == 1)
        let headerSize = isExtended ? 16 : 8

        let containerTypes: Set<String> = ["trak", "mdia", "minf", "stbl"]
        if containerTypes.contains(type) {
            guard size32 != 0 else {
                throw SonoKeepError.tagWriteFailure("Unsupported size-to-EOF MP4 container '\(type)' inside moov")
            }
            guard headerSize <= boxData.count else {
                throw SonoKeepError.tagWriteFailure("Truncated MP4 container '\(type)' header")
            }
            let children = try parseChildAtomsStrict(in: boxData, range: headerSize..<boxData.count)
            var newPayload = Data(capacity: boxData.count - headerSize)
            for child in children {
                let childSlice = Data(boxData[child.offset..<child.end])
                newPayload.append(try shiftChunkOffsetsInBox(childSlice, threshold: threshold, delta: delta, depth: depth + 1))
            }
            let rebuilt = buildBox(type: type, payload: newPayload, useExtendedHeader: isExtended)
            guard rebuilt.count == boxData.count else {
                throw SonoKeepError.tagWriteFailure(
                    "MP4 container '\(type)' changed byte size during offset shift (\(boxData.count) -> \(rebuilt.count))"
                )
            }
            return rebuilt
        }

        if type == "stco" {
            guard boxData.count >= headerSize + 8 else {
                throw SonoKeepError.tagWriteFailure("Truncated MP4 stco atom")
            }
            var mutable = boxData
            let entryCount = Int(readUInt32BE(mutable, at: headerSize + 4))
            let maxEntries = (mutable.count - (headerSize + 8)) / 4
            guard entryCount <= maxEntries else {
                throw SonoKeepError.tagWriteFailure("Truncated MP4 stco entry table (expected \(entryCount), fits \(maxEntries))")
            }
            for i in 0..<entryCount {
                let offPos = headerSize + 8 + i * 4
                let oldVal = UInt64(readUInt32BE(mutable, at: offPos))
                if oldVal >= threshold {
                    let shifted = Int64(oldVal) + delta
                    guard shifted >= 0 && shifted <= Int64(UInt32.max) else {
                        throw SonoKeepError.tagWriteFailure("MP4 stco 32-bit chunk offset overflow (\(shifted)); co64 atom required")
                    }
                    let newVal = UInt32(shifted)
                    let encoded = BinaryEncode.uint32BE(newVal)
                    mutable.replaceSubrange(offPos..<(offPos + 4), with: encoded)
                }
            }
            return mutable
        }

        if type == "co64" {
            guard boxData.count >= headerSize + 8 else {
                throw SonoKeepError.tagWriteFailure("Truncated MP4 co64 atom")
            }
            var mutable = boxData
            let entryCount = Int(readUInt32BE(mutable, at: headerSize + 4))
            let maxEntries = (mutable.count - (headerSize + 8)) / 8
            guard entryCount <= maxEntries else {
                throw SonoKeepError.tagWriteFailure("Truncated MP4 co64 entry table (expected \(entryCount), fits \(maxEntries))")
            }
            for i in 0..<entryCount {
                let offPos = headerSize + 8 + i * 8
                let oldVal = readUInt64BE(mutable, at: offPos)
                if oldVal >= threshold {
                    let newVal: UInt64
                    if delta >= 0 {
                        let (added, overflow) = oldVal.addingReportingOverflow(UInt64(delta))
                        guard !overflow else {
                            throw SonoKeepError.tagWriteFailure("MP4 co64 chunk offset overflow")
                        }
                        newVal = added
                    } else {
                        let mag = UInt64(bitPattern: delta == Int64.min ? Int64.min : -delta)
                        guard oldVal >= mag else {
                            throw SonoKeepError.tagWriteFailure("MP4 co64 chunk offset underflow")
                        }
                        newVal = oldVal - mag
                    }
                    let encoded = BinaryEncode.uint64BE(newVal)
                    mutable.replaceSubrange(offPos..<(offPos + 8), with: encoded)
                }
            }
            return mutable
        }

        return boxData
    }

    // MARK: - Building ilst Items

    internal static func buildDataSubAtom(typeIndicator: UInt32, value: Data) -> Data {
        var payload = Data(capacity: 8 + value.count)
        payload.append(BinaryEncode.uint32BE(typeIndicator))
        payload.append(BinaryEncode.uint32BE(0)) // locale
        payload.append(value)
        return buildBox(type: "data", payload: payload)
    }

    private static func buildTextAtom(type: String, text: String?) -> Data? {
        guard let text, !text.isEmpty else { return nil }
        return buildBox(type: type, payload: buildDataSubAtom(typeIndicator: 1, value: Data(text.utf8)))
    }

    private static func buildIntAtom(type: String, value: Int, byteWidth: Int) -> Data {
        let bytes: Data
        switch byteWidth {
        case 1: bytes = Data([UInt8(max(0, min(255, value)))])
        case 2: bytes = BinaryEncode.uint16BE(UInt16(max(0, min(65535, value))))
        default: bytes = BinaryEncode.uint32BE(UInt32(max(0, min(Int(UInt32.max), value))))
        }
        return buildBox(type: type, payload: buildDataSubAtom(typeIndicator: 21, value: bytes))
    }

    private static func buildPairAtom(type: String, number: Int?, total: Int?, padTrailingZeros: Bool) -> Data? {
        guard number != nil || total != nil else { return nil }
        var bytes = Data([0, 0])
        bytes.append(BinaryEncode.uint16BE(UInt16(max(0, min(65535, number ?? 0)))))
        bytes.append(BinaryEncode.uint16BE(UInt16(max(0, min(65535, total ?? 0)))))
        if padTrailingZeros {
            bytes.append(Data([0, 0]))
        }
        return buildBox(type: type, payload: buildDataSubAtom(typeIndicator: 0, value: bytes))
    }

    private static func buildFreeformAtom(name: String, values: [String], mean: String = "com.apple.iTunes") -> Data? {
        let cleaned = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return nil }
        var meanPayload = Data([0, 0, 0, 0])
        meanPayload.append(Data(mean.utf8))
        var namePayload = Data([0, 0, 0, 0])
        namePayload.append(Data(name.utf8))

        var payload = buildBox(type: "mean", payload: meanPayload)
        payload.append(buildBox(type: "name", payload: namePayload))
        for v in cleaned {
            payload.append(buildDataSubAtom(typeIndicator: 1, value: Data(v.utf8)))
        }
        return buildBox(type: "----", payload: payload)
    }

    /// The `ilst` items this app writes for `track`, in order.
    private static func ilstItems(from track: Track, artworks: [EmbeddedArtwork]) -> [Data] {
        var ilst: [Data] = []

        func appendIfPresent(_ d: Data?) {
            if let d { ilst.append(d) }
        }

        // Standard atoms
        appendIfPresent(buildTextAtom(type: "©nam", text: track.title))
        if !track.artists.isEmpty {
            appendIfPresent(buildTextAtom(type: "©ART", text: track.artists.joined(separator: "; ")))
            if track.artists.count > 1 {
                appendIfPresent(buildFreeformAtom(name: "ARTISTS", values: track.artists))
            }
        }
        if !track.albumArtists.isEmpty {
            appendIfPresent(buildTextAtom(type: "aART", text: track.albumArtists.joined(separator: "; ")))
            if track.albumArtists.count > 1 {
                appendIfPresent(buildFreeformAtom(name: "ALBUMARTISTS", values: track.albumArtists))
            }
        }
        appendIfPresent(buildTextAtom(type: "©alb", text: track.album))
        if !track.genres.isEmpty {
            appendIfPresent(buildTextAtom(type: "©gen", text: track.genres.joined(separator: "; ")))
            if track.genres.count > 1 {
                appendIfPresent(buildFreeformAtom(name: "GENRES", values: track.genres))
            }
        }
        if !track.composers.isEmpty {
            appendIfPresent(buildTextAtom(type: "©wrt", text: track.composers.joined(separator: "; ")))
            if track.composers.count > 1 {
                appendIfPresent(buildFreeformAtom(name: "COMPOSERS", values: track.composers))
            }
        }
        if let rd = track.releaseDate, !rd.isEmpty {
            appendIfPresent(buildTextAtom(type: "©day", text: rd))
        } else if let y = track.year {
            appendIfPresent(buildTextAtom(type: "©day", text: "\(y)"))
        }

        appendIfPresent(buildPairAtom(type: "trkn", number: track.trackNumber, total: track.trackTotal, padTrailingZeros: true))
        appendIfPresent(buildPairAtom(type: "disk", number: track.discNumber, total: track.discTotal, padTrailingZeros: false))

        if track.isCompilation { ilst.append(buildIntAtom(type: "cpil", value: 1, byteWidth: 1)) }
        if track.isGapless { ilst.append(buildIntAtom(type: "pgap", value: 1, byteWidth: 1)) }
        if let bpm = track.bpm, bpm > 0 { ilst.append(buildIntAtom(type: "tmpo", value: bpm, byteWidth: 2)) }

        appendIfPresent(buildTextAtom(type: "©cmt", text: track.comment))
        appendIfPresent(buildTextAtom(type: "©grp", text: track.grouping))
        appendIfPresent(buildTextAtom(type: "cprt", text: track.copyright))
        appendIfPresent(buildTextAtom(type: "©lyr", text: track.lyricsPlain))

        // Classical atoms
        appendIfPresent(buildTextAtom(type: "©wrk", text: track.work))
        appendIfPresent(buildTextAtom(type: "©mvn", text: track.movement))
        if let mn = track.movementNumber { ilst.append(buildIntAtom(type: "©mvi", value: mn, byteWidth: 2)) }
        if let mt = track.movementTotal { ilst.append(buildIntAtom(type: "©mvc", value: mt, byteWidth: 2)) }

        // Sort atoms
        appendIfPresent(buildTextAtom(type: "sonm", text: track.sortTitle))
        appendIfPresent(buildTextAtom(type: "soar", text: track.sortArtist))
        appendIfPresent(buildTextAtom(type: "soal", text: track.sortAlbum))
        appendIfPresent(buildTextAtom(type: "soaa", text: track.sortAlbumArtist))
        appendIfPresent(buildTextAtom(type: "soco", text: track.sortComposer))

        // Freeform atoms
        if !track.conductors.isEmpty { appendIfPresent(buildFreeformAtom(name: "CONDUCTOR", values: track.conductors)) }
        if !track.performers.isEmpty { appendIfPresent(buildFreeformAtom(name: "PERFORMER", values: track.performers)) }
        if let orch = track.orchestra { appendIfPresent(buildFreeformAtom(name: "ORCHESTRA", values: [orch])) }
        if !track.moods.isEmpty { appendIfPresent(buildFreeformAtom(name: "MOOD", values: track.moods)) }
        if !track.styles.isEmpty { appendIfPresent(buildFreeformAtom(name: "STYLE", values: track.styles)) }

        if let v = track.isrc { appendIfPresent(buildFreeformAtom(name: "ISRC", values: [v])) }
        if let v = track.barcode { appendIfPresent(buildFreeformAtom(name: "BARCODE", values: [v])) }
        if let v = track.catalogNumber { appendIfPresent(buildFreeformAtom(name: "CATALOGNUMBER", values: [v])) }
        if let v = track.recordLabel { appendIfPresent(buildFreeformAtom(name: "LABEL", values: [v])) }
        if let v = track.musicalKey { appendIfPresent(buildFreeformAtom(name: "INITIALKEY", values: [v])) }
        if let v = track.originalYear { appendIfPresent(buildFreeformAtom(name: "ORIGINALYEAR", values: ["\(v)"])) }
        if let v = track.lyricsSyncedLRC { appendIfPresent(buildFreeformAtom(name: "SYNCEDLYRICS", values: [v])) }

        if let v = track.replayGainTrackDb { appendIfPresent(buildFreeformAtom(name: "REPLAYGAIN_TRACK_GAIN", values: [TagParseHelpers.formatReplayGainDb(v)])) }
        if let v = track.replayGainTrackPeak { appendIfPresent(buildFreeformAtom(name: "REPLAYGAIN_TRACK_PEAK", values: [TagParseHelpers.formatReplayGainPeak(v)])) }
        if let v = track.replayGainAlbumDb { appendIfPresent(buildFreeformAtom(name: "REPLAYGAIN_ALBUM_GAIN", values: [TagParseHelpers.formatReplayGainDb(v)])) }
        if let v = track.replayGainAlbumPeak { appendIfPresent(buildFreeformAtom(name: "REPLAYGAIN_ALBUM_PEAK", values: [TagParseHelpers.formatReplayGainPeak(v)])) }

        if let v = track.musicBrainzTrackID { appendIfPresent(buildFreeformAtom(name: "MusicBrainz Release Track Id", values: [v])) }
        if let v = track.musicBrainzRecordingID { appendIfPresent(buildFreeformAtom(name: "MusicBrainz Track Id", values: [v])) }
        if let v = track.musicBrainzReleaseID { appendIfPresent(buildFreeformAtom(name: "MusicBrainz Album Id", values: [v])) }
        if let v = track.musicBrainzArtistID { appendIfPresent(buildFreeformAtom(name: "MusicBrainz Artist Id", values: [v])) }
        if let v = track.discogsReleaseID { appendIfPresent(buildFreeformAtom(name: "DISCOGS_RELEASE_ID", values: [v])) }

        if track.rating > 0 { appendIfPresent(buildFreeformAtom(name: "RATING", values: ["\(track.rating)"])) }
        if track.playCount > 0 { appendIfPresent(buildFreeformAtom(name: "PLAYCOUNT", values: ["\(track.playCount)"])) }
        if track.skipCount > 0 { appendIfPresent(buildFreeformAtom(name: "SKIPCOUNT", values: ["\(track.skipCount)"])) }
        if track.isLoved { appendIfPresent(buildFreeformAtom(name: "LOVED", values: ["1"])) }

        // From a FLAC, where "ARTISTS" is a field of its own. Here such a list would take the place of the artist.
        let lists: Set<String> = ["ARTISTS", "ALBUMARTISTS", "GENRES", "COMPOSERS", "ARTWORK_KINDS"]
        for key in track.customFields.keys.sorted() where !lists.contains(key.uppercased()) {
            if let vals = track.customFields[key] {
                appendIfPresent(buildFreeformAtom(name: key, values: vals))
            }
        }

        // Artwork (covr + ARTWORK_KINDS hint for multi-cover preservation)
        let validArts = artworks.filter { !$0.data.isEmpty }
        if !validArts.isEmpty {
            var covrPayload = Data()
            for art in validArts {
                let mime = art.mimeType.isEmpty ? (ImageInspectHelper.detectMimeType(art.data) ?? "image/jpeg") : art.mimeType
                let typeInd: UInt32 = mime.lowercased().contains("png") ? 14 : 13
                covrPayload.append(buildDataSubAtom(typeIndicator: typeInd, value: art.data))
            }
            ilst.append(buildBox(type: "covr", payload: covrPayload))
            appendIfPresent(buildFreeformAtom(name: "ARTWORK_KINDS", values: validArts.map { $0.kind.rawValue }))
        }

        return ilst
    }

    // MARK: - Raw Extended Frame Inspection

    public static func inspectMP4RawFrames(data rawData: Data) -> [RawTagFrame] {
        let data = rawData.startIndex == 0 ? rawData : Data(rawData)
        let topAtoms = parseChildAtoms(in: data, range: 0..<data.count)
        guard let moov = topAtoms.first(where: { $0.type == "moov" }) else { return [] }
        let moovChildren = parseChildAtoms(in: data, range: moov.payloadStart..<moov.end)
        guard let udta = moovChildren.first(where: { $0.type == "udta" }) else { return [] }
        let udtaChildren = parseChildAtoms(in: data, range: udta.payloadStart..<udta.end)
        guard let meta = udtaChildren.first(where: { $0.type == "meta" }), meta.payloadSize >= 4 else { return [] }

        let metaContentStart = resolveMetaContentStart(in: data, meta: meta).contentStart

        let metaChildren = parseChildAtoms(in: data, range: metaContentStart..<meta.end)
        guard let ilst = metaChildren.first(where: { $0.type == "ilst" }) else { return [] }

        let items = parseChildAtoms(in: data, range: ilst.payloadStart..<ilst.end)
        var frames: [RawTagFrame] = []

        for item in items {
            let subAtoms = parseChildAtoms(in: data, range: item.payloadStart..<item.end)

            if item.type == "----" {
                var mean = ""
                var name = ""
                var values: [String] = []
                for sub in subAtoms {
                    if sub.type == "mean", sub.payloadSize > 4 {
                        mean = String(decoding: data[(sub.payloadStart + 4)..<sub.end], as: UTF8.self)
                    } else if sub.type == "name", sub.payloadSize > 4 {
                        name = String(decoding: data[(sub.payloadStart + 4)..<sub.end], as: UTF8.self)
                    } else if sub.type == "data", sub.payloadSize >= 8 {
                        let s = String(decoding: data[(sub.payloadStart + 8)..<sub.end], as: UTF8.self)
                        if !s.isEmpty { values.append(s) }
                    }
                }
                let fullID = mean.isEmpty ? "----:\(name)" : "----:\(mean):\(name)"
                frames.append(RawTagFrame(
                    container: .mp4,
                    frameID: fullID,
                    description: name,
                    value: values.joined(separator: "; "),
                    byteSize: item.totalSize
                ))
                continue
            }

            let dataAtoms = subAtoms.filter { $0.type == "data" && $0.payloadSize >= 8 }
            guard !dataAtoms.isEmpty else {
                frames.append(RawTagFrame(
                    container: .mp4,
                    frameID: item.type,
                    value: "<binary \(item.payloadSize) bytes>",
                    byteSize: item.totalSize
                ))
                continue
            }

            if item.type == "covr" {
                for (idx, dAtom) in dataAtoms.enumerated() {
                    let typeInd = readUInt32BE(data, at: dAtom.payloadStart)
                    let imgData = Data(data[(dAtom.payloadStart + 8)..<dAtom.end])
                    let fallbackMime = (typeInd == 14) ? "image/png" : "image/jpeg"
                    let info = ImageInspectHelper.dimensionsAndMime(for: imgData, fallbackMime: fallbackMime)
                    let desc = dataAtoms.count == 1 ? "frontCover" : "cover #\(idx + 1)"
                    let summary = "\(info.mime) (\(info.width)x\(info.height), \(imgData.count) bytes)"
                    frames.append(RawTagFrame(
                        container: .mp4,
                        frameID: "covr",
                        description: desc,
                        value: summary,
                        byteSize: dataAtoms.count == 1 ? item.totalSize : dAtom.totalSize
                    ))
                }
                continue
            }

            if item.type == "trkn" || item.type == "disk" {
                if let dAtom = dataAtoms.first {
                    let s = dAtom.payloadStart + 8
                    let len = dAtom.end - s
                    let num = len >= 4 ? Int(readUInt16BE(data, at: s + 2)) : 0
                    let total = len >= 6 ? Int(readUInt16BE(data, at: s + 4)) : 0
                    let formatted = total > 0 ? "\(num)/\(total)" : "\(num)"
                    frames.append(RawTagFrame(
                        container: .mp4,
                        frameID: item.type,
                        value: formatted,
                        byteSize: item.totalSize
                    ))
                }
                continue
            }

            var renderedValues: [String] = []
            for dAtom in dataAtoms {
                let typeInd = readUInt32BE(data, at: dAtom.payloadStart)
                let start = dAtom.payloadStart + 8
                let len = dAtom.end - start
                let valSlice = Data(data[start..<dAtom.end])

                switch typeInd {
                case 1: // UTF-8
                    renderedValues.append(String(decoding: valSlice, as: UTF8.self))
                case 2: // UTF-16BE
                    renderedValues.append(String(data: valSlice, encoding: .utf16BigEndian) ?? "")
                case 21, 22: // Signed / unsigned big-endian integer
                    if len == 1 {
                        renderedValues.append("\(valSlice[0])")
                    } else if len == 2 {
                        renderedValues.append("\(readUInt16BE(data, at: start))")
                    } else if len == 4 {
                        renderedValues.append("\(readUInt32BE(data, at: start))")
                    } else if len == 8 {
                        renderedValues.append("\(readUInt64BE(data, at: start))")
                    } else {
                        renderedValues.append("<int \(len) bytes>")
                    }
                case 0:
                    if item.type == "gnre", len >= 2 {
                        let code = Int(readUInt16BE(data, at: start))
                        if code >= 1 && code <= ID3TagCodec.id3v1Genres.count {
                            renderedValues.append(ID3TagCodec.id3v1Genres[code - 1])
                        } else {
                            renderedValues.append("\(code)")
                        }
                    } else if len == 1 {
                        renderedValues.append("\(valSlice[0])")
                    } else if len == 2 {
                        renderedValues.append("\(readUInt16BE(data, at: start))")
                    } else {
                        renderedValues.append("<binary \(len) bytes>")
                    }
                default:
                    renderedValues.append("<type \(typeInd), \(len) bytes>")
                }
            }

            frames.append(RawTagFrame(
                container: .mp4,
                frameID: item.type,
                value: renderedValues.filter { !$0.isEmpty }.joined(separator: "; "),
                byteSize: item.totalSize
            ))
        }

        return frames
    }
}
