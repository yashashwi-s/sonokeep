import Foundation
import SonoKeepCore

public enum RIFFAndDSDCodec {

    // MARK: - 1. WAV (RIFF / WAVE)

    public static func readWAV(data: Data, url: URL, sourceID: UUID? = nil) throws -> (track: Track, artworks: [EmbeddedArtwork]) {
        guard isWAV(data) else {
            throw SonoKeepError.corruptFile("Invalid WAV file: missing RIFF/WAVE signature")
        }

        var track = Track(
            sourceID: sourceID,
            filePath: url.path,
            fileSize: Int64(data.count),
            format: .wav,
            codecName: "WAV PCM",
            sampleRate: 44100,
            bitDepth: 16,
            channels: 2,
            isLossless: true
        )
        var artworks: [EmbeddedArtwork] = []

        // Files over 4 GB (RF64), and recordings written while the length was still unknown, say 0xFFFFFFFF here.
        let sizeIsElsewhere = 0xFFFF_FFFF
        var largeDataSize: Int?
        let riffDeclaredSize = Int(readUInt32LE(data, at: 4))
        if riffDeclaredSize != sizeIsElsewhere, riffDeclaredSize + 8 > data.count + 8 {
            track.isCorrupt = true
            track.corruptionReason = "WAV RIFF header declares \(riffDeclaredSize + 8) bytes but file has \(data.count) bytes"
        }

        var byteRate: Int = 0
        var dataChunkSize: Int = 0
        var compressedSamples = 0
        var isPacked = false
        var sawFmt = false
        var sawData = false
        var offset = 12

        while offset + 8 <= data.count {
            let chunkID = String(decoding: data[offset..<(offset + 4)], as: UTF8.self)
            var chunkSize = Int(readUInt32LE(data, at: offset + 4))
            let payloadStart = offset + 8
            let available = data.count - payloadStart
            if chunkID == "data", chunkSize == sizeIsElsewhere {
                chunkSize = largeDataSize ?? available
            }

            if chunkSize > available {
                if chunkID == "data" {
                    sawData = true
                    dataChunkSize = available
                    track.isCorrupt = true
                    track.corruptionReason = "WAV data chunk truncated: declares \(chunkSize) bytes but only \(available) bytes available"
                } else if !track.isCorrupt {
                    track.isCorrupt = true
                    track.corruptionReason = "WAV chunk '\(chunkID)' truncated"
                }
                break
            }

            let payloadEnd = payloadStart + chunkSize
            // The audio itself can be gigabytes and only its size is needed.
            let payload = chunkID == "data" ? Data() : Data(data[payloadStart..<payloadEnd])

            switch chunkID {
            case "ds64":
                if payload.count >= 16 { largeDataSize = Int(exactly: readUInt64LE(payload, at: 8)) }
            case "fmt ":
                if payload.count >= 16 {
                    sawFmt = true
                    let audioFormat = readUInt16LE(payload, at: 0)
                    let channels = Int(readUInt16LE(payload, at: 2))
                    let sampleRate = Int(readUInt32LE(payload, at: 4))
                    byteRate = Int(readUInt32LE(payload, at: 8))
                    let bitsPerSample = Int(readUInt16LE(payload, at: 14))

                    if channels > 0 { track.channels = channels }
                    if sampleRate > 0 { track.sampleRate = sampleRate }
                    if bitsPerSample > 0 { track.bitDepth = bitsPerSample }
                    if audioFormat == 3 {
                        track.codecName = "WAV IEEE Float"
                    } else if audioFormat == 0xFFFE {
                        track.codecName = "WAV PCM Extensible"
                    } else {
                        track.codecName = "WAV PCM"
                    }
                    track.isLossless = (audioFormat == 1 || audioFormat == 3 || audioFormat == 0xFFFE)
                    // Neither samples as they are nor A-law and µ-law, which take one byte each.
                    isPacked = !track.isLossless && audioFormat != 6 && audioFormat != 7
                }
            case "fact":
                if payload.count >= 4 { compressedSamples = Int(readUInt32LE(payload, at: 0)) }
            case "data":
                sawData = true
                dataChunkSize = chunkSize
            case "LIST":
                if payload.count >= 4 && String(decoding: payload[0..<4], as: UTF8.self) == "INFO" {
                    parseRIFFInfo(Data(payload.dropFirst(4)), into: &track)
                    if !track.tagTypes.contains(.riffInfo) {
                        track.tagTypes.append(.riffInfo)
                    }
                }
            case "id3 ", "ID3 ":
                if payload.count >= 10 {
                    try? ID3TagCodec.parseID3v2(data: payload, into: &track, artworks: &artworks)
                    let v = payload[3] == 4 ? TagContainerType.id3v24 : .id3v23
                    if !track.tagTypes.contains(v) { track.tagTypes.append(v) }
                }
            default:
                break
            }

            // RIFF chunks are word-aligned (padded to even byte boundary)
            let paddedSize = chunkSize + (chunkSize & 1)
            offset = payloadStart + paddedSize
        }

        if !sawFmt || !sawData {
            if !track.isCorrupt {
                track.isCorrupt = true
                track.corruptionReason = !sawFmt ? "WAV missing fmt chunk" : "WAV missing data chunk"
            }
        }

        if byteRate > 0 && dataChunkSize > 0 {
            track.durationSeconds = Double(dataChunkSize) / Double(byteRate)
            track.bitrateKbps = Int(clamped: (Double(byteRate) * 8.0 / 1000.0).rounded())
        } else if track.sampleRate > 0 && track.channels > 0 && track.bitDepth > 0 && dataChunkSize > 0 {
            let bytesPerSample = max(1, (track.bitDepth + 7) / 8)
            let bytesPerSec = track.sampleRate * track.channels * bytesPerSample
            if bytesPerSec > 0 {
                track.durationSeconds = Double(dataChunkSize) / Double(bytesPerSec)
                track.bitrateKbps = Int(clamped: (Double(bytesPerSec) * 8.0 / 1000.0).rounded())
            }
        }

        // MP3 or ADPCM in a WAV: programs write any number for the bytes in a second, but here the samples are counted.
        if isPacked, dataChunkSize > 0, compressedSamples > 0, compressedSamples < sizeIsElsewhere, track.sampleRate > 0 {
            track.durationSeconds = Double(compressedSamples) / Double(track.sampleRate)
            track.bitrateKbps = Int(clamped: (Double(dataChunkSize) * 8.0 / track.durationSeconds / 1000.0).rounded())
        }

        track.isHiRes = track.isLossless && (track.sampleRate > 48000 || track.bitDepth > 16)
        ImageInspectHelper.applyArtworkSummary(artworks: artworks, to: &track)
        return (track, artworks)
    }

    /// How long a WAV was before its end was cut off, or nil when all of its sound is there.
    static func secondsOfCutWAV(_ data: Data) -> Double? {
        guard isWAV(data) else { return nil }
        var bytesPerSecond = 0, largeSize: UInt64?, offset = 12
        while offset + 8 <= data.count {
            var size = UInt64(readUInt32LE(data, at: offset + 4))
            let payload = offset + 8, available = UInt64(data.count - payload)
            switch String(decoding: data[offset..<(offset + 4)], as: UTF8.self) {
            case "ds64" where size >= 16 && size <= available: largeSize = readUInt64LE(data, at: payload + 8)
            case "fmt " where size >= 16 && size <= available: bytesPerSecond = Int(readUInt32LE(data, at: payload + 8))
            case "data":
                // Programs that write into a pipe do not know the length and put the largest number they can.
                if size == 0xFFFF_FFFF { size = largeSize ?? 0 } else if size >= 0x7FFF_0000 { return nil }
                return size > available && bytesPerSecond > 0 ? Double(size) / Double(bytesPerSecond) : nil
            default: break
            }
            guard size <= available else { return nil }
            offset = payload + Int(size) + Int(size & 1)
        }
        return nil
    }

    /// `RF64` and `BW64` are WAV files that can be larger than 4 GB.
    static func isWAV(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        let start = data.startIndex
        let container = String(decoding: data[start..<(start + 4)], as: UTF8.self)
        let kind = String(decoding: data[(start + 8)..<(start + 12)], as: UTF8.self)
        return ["RIFF", "RF64", "BW64"].contains(container) && kind == "WAVE"
    }

    /// What follows the last chunk that can be read. It belongs to the file and stays in it. When it is more than what was
    /// found of the sound, a size in the header is wrong and this is the song itself, so the file is better left alone.
    private static func unreadRest(of data: Data, from offset: Int, soundBytes: Int) throws -> Data {
        guard offset < data.count else { return Data() }
        let rest = Data(data[offset..<data.count])
        guard rest.count <= max(soundBytes, 1_024) else {
            throw SonoKeepError.corruptFile("The header of this file is damaged; aborting write to prevent audio loss")
        }
        return rest
    }

    public static func writeWAV(
        originalData: Data,
        track: Track,
        artworks: [EmbeddedArtwork]
    ) throws -> Data {
        if isWAV(originalData), String(decoding: originalData[0..<4], as: UTF8.self) != "RIFF" {
            throw SonoKeepError.unsupportedFormat(String(localized: "SonoKeep plays RF64 WAV files but doesn't write tags into them. Your edits stay in the library."))
        }
        guard originalData.count >= 12,
              String(decoding: originalData[0..<4], as: UTF8.self) == "RIFF",
              String(decoding: originalData[8..<12], as: UTF8.self) == "WAVE" else {
            throw SonoKeepError.corruptFile("Invalid WAV file")
        }

        var body = Data("WAVE".utf8)
        var offset = 12
        var copiedDataChunk = false
        var soundBytes = 0
        var existingID3Tags: [Data] = [] // the last chunk wins on read, so it comes first here
        var infoSubchunks: [(id: String, rawPayload: Data)] = []

        // Copy all existing chunks except LIST/INFO and id3 /ID3  which we replace cleanly
        while offset + 8 <= originalData.count {
            let chunkID = String(decoding: originalData[offset..<(offset + 4)], as: UTF8.self)
            let rawChunkSize = readUInt32LE(originalData, at: offset + 4)
            let payloadStart = offset + 8
            let available = originalData.count - payloadStart

            if chunkID == "data" {
                let declaredSize = Int(exactly: rawChunkSize)
                if rawChunkSize == 0 || rawChunkSize == 0xFFFF_FFFF || declaredSize == nil || declaredSize! > available {
                    // Streaming/pipe-generated or truncated WAV: copy all remaining audio bytes to EOF and fix up size
                    guard available <= Int(UInt32.max) else {
                        throw SonoKeepError.corruptFile("WAV data chunk exceeds 4 GB RIFF limit")
                    }
                    body.append(Data("data".utf8))
                    body.append(BinaryEncode.uint32LE(UInt32(available)))
                    if available > 0 {
                        body.append(originalData[payloadStart..<originalData.count])
                    }
                    if (available & 1) == 1 {
                        body.append(0x00)
                    }
                    copiedDataChunk = true
                    offset = originalData.count
                    break
                } else {
                    let chunkSize = declaredSize!
                    guard let payloadEnd = checkedAdd(payloadStart, chunkSize),
                          payloadEnd <= originalData.count else {
                        throw SonoKeepError.corruptFile("WAV data chunk bounds overflow")
                    }
                    body.append(originalData[offset..<payloadEnd])
                    if (chunkSize & 1) == 1 {
                        body.append(0x00)
                    }
                    copiedDataChunk = true
                    soundBytes += chunkSize
                    guard let nextOffset = checkedAdd(payloadEnd, chunkSize & 1) else { break }
                    offset = nextOffset
                    continue
                }
            }

            guard let chunkSize = Int(exactly: rawChunkSize),
                  chunkSize <= available,
                  let payloadEnd = checkedAdd(payloadStart, chunkSize) else {
                break
            }

            let isInfoList = chunkID == "LIST"
                && chunkSize >= 4
                && String(decoding: originalData[payloadStart..<(payloadStart + 4)], as: UTF8.self) == "INFO"
            let isID3Chunk = (chunkID == "id3 " || chunkID == "ID3 ")

            if isID3Chunk && chunkSize >= 10 {
                existingID3Tags.insert(Data(originalData[payloadStart..<payloadEnd]), at: 0)
            } else if isInfoList {
                infoSubchunks.append(contentsOf: storedRIFFInfoSubchunks(Data(originalData[(payloadStart + 4)..<payloadEnd])))
            } else if !isInfoList && !isID3Chunk {
                body.append(originalData[offset..<payloadEnd])
                if (chunkSize & 1) == 1 {
                    body.append(0x00)
                }
            }

            guard let nextOffset = checkedAdd(payloadEnd, chunkSize & 1) else { break }
            offset = nextOffset
        }

        guard copiedDataChunk else {
            throw SonoKeepError.corruptFile("WAV file missing audio 'data' chunk; aborting write to prevent audio loss")
        }
        let rest = try unreadRest(of: originalData, from: offset, soundBytes: soundBytes)

        // What the file says now, across INFO and ID3. Fields that already have the new value stay as they are.
        let previous = try? readWAV(data: originalData, url: URL(fileURLWithPath: track.filePath))

        // Append updated LIST/INFO chunk. A file that carries only an ID3 tag does not gain one.
        if !infoSubchunks.isEmpty || existingID3Tags.isEmpty {
            body.append(updatedRIFFInfoChunk(existing: infoSubchunks, previous: previous?.track, track: track))
        }

        // Append the ID3v2 chunk (`id3 `)
        let id3Bytes = ID3TagCodec.updateID3v2(
            existingTags: existingID3Tags,
            previous: previous,
            track: track,
            artworks: artworks,
            version: existingID3Tags.first.map { ID3TagCodec.storedVersion(of: $0) } ?? .v24,
            paddingBytes: 64
        )
        body.append(Data("id3 ".utf8))
        body.append(BinaryEncode.uint32LE(UInt32(id3Bytes.count)))
        body.append(id3Bytes)
        if (id3Bytes.count & 1) == 1 {
            body.append(0x00)
        }

        guard body.count <= Int(UInt32.max) else {
            throw SonoKeepError.tagWriteFailure("WAV output exceeds 4 GB RIFF size limit")
        }

        var out = Data(capacity: 8 + body.count)
        out.append(Data("RIFF".utf8))
        out.append(BinaryEncode.uint32LE(UInt32(body.count)))
        out.append(body)
        out.append(rest)
        return out
    }

    /// Decodes text written either as UTF-8 or in the encoding older software used for this container.
    private static func decodeText(_ stored: Data, legacyEncoding: String.Encoding) -> String {
        // Some programs, ffmpeg among them, fill a text up with a zero byte and count it as part of the text.
        let bytes = stored.prefix((stored.lastIndex { $0 != 0 }).map { $0 - stored.startIndex + 1 } ?? 0)
        let text = String(data: bytes, encoding: .utf8)
            ?? String(data: bytes, encoding: legacyEncoding)
            ?? String(decoding: bytes, as: UTF8.self)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func legacyText(inRIFFInfo entries: [(id: String, rawPayload: Data)]) -> LegacyTagText {
        LegacyTagText(fields: entries.map { Data($0.rawPayload.prefix { $0 != 0 }) })
    }

    private static func parseRIFFInfo(_ data: Data, into track: inout Track) {
        let legacyText = self.legacyText(inRIFFInfo: storedRIFFInfoSubchunks(data))
        var offset = 0
        while offset + 8 <= data.count {
            let id = String(decoding: data[offset..<(offset + 4)], as: UTF8.self)
            let sz = Int(readUInt32LE(data, at: offset + 4))
            let start = offset + 8
            guard start + sz <= data.count else { break }
            let raw = data[start..<(start + sz)]
            let trimmedBytes = raw.prefix { $0 != 0 }
            let text = legacyText.text(Data(trimmedBytes)).trimmingCharacters(in: .whitespacesAndNewlines)

            if !text.isEmpty {
                switch id {
                case "INAM": if track.title.isEmpty { track.title = text }
                case "IART": if track.artists.isEmpty { track.artists = TagParseHelpers.splitMultiValues(text) }
                case "IPRD": if track.album.isEmpty { track.album = text }
                case "IGNR": if track.genres.isEmpty { track.genres = TagParseHelpers.splitMultiValues(text) }
                case "ICRD":
                    if track.releaseDate == nil { track.releaseDate = text }
                    if track.year == nil { track.year = TagParseHelpers.parseYear(from: text) }
                case "ICMT": if track.comment == nil { track.comment = text }
                case "ICOP": if track.copyright == nil { track.copyright = text }
                case "ITRK", "IPRT":
                    if track.trackNumber == nil {
                        let (n, t) = TagParseHelpers.parsePair(text)
                        track.trackNumber = n
                        if let t { track.trackTotal = t }
                    }
                case "TCOM": if track.composers.isEmpty { track.composers = TagParseHelpers.splitMultiValues(text) }
                default: break
                }
            }
            offset = start + sz + (sz & 1)
        }
    }

    private static func storedRIFFInfoSubchunks(_ data: Data) -> [(id: String, rawPayload: Data)] {
        var stored: [(id: String, rawPayload: Data)] = []
        var offset = 0
        while offset + 8 <= data.count {
            let idBytes = data[offset..<(offset + 4)]
            let id = String(data: Data(idBytes), encoding: .isoLatin1) ?? ""
            let sz = Int(readUInt32LE(data, at: offset + 4))
            let start = offset + 8
            guard sz >= 0 && start + sz <= data.count else { break }
            stored.append((id: id, rawPayload: Data(data[start..<(start + sz)])))
            offset = start + sz + (sz & 1)
        }
        return stored
    }

    private static func encodeRIFFSubchunk(id: String, payload: Data) -> Data {
        var bytes = id.data(using: .isoLatin1) ?? Data(id.utf8)
        bytes.append(BinaryEncode.uint32LE(UInt32(payload.count)))
        bytes.append(payload)
        if (payload.count & 1) == 1 { bytes.append(0x00) }
        return bytes
    }

    /// Updates the INFO entries found in a file, leaving every one the edit did not change as it was.
    private static func updatedRIFFInfoChunk(
        existing: [(id: String, rawPayload: Data)],
        previous: Track?,
        track: Track
    ) -> Data {
        var beforeTrack = Track(filePath: "")
        var original: [TagEntry] = []
        var hasComposer = false
        var storesTrackTotal = false
        // Text in an encoding from before Unicode becomes UTF-8, so that it still reads right next to the new values.
        let legacyText = self.legacyText(inRIFFInfo: existing)
        for stored in existing {
            var sub = stored
            let text = Data(stored.rawPayload.prefix { $0 != 0 })
            if legacyText.encoding != nil, LegacyTagText.holdsHighBytes(text) {
                sub.rawPayload = Data(legacyText.text(text).utf8) + [0]
            }
            let bytes = encodeRIFFSubchunk(id: sub.id, payload: sub.rawPayload)
            parseRIFFInfo(bytes, into: &beforeTrack)
            var group: String? = nil
            switch sub.id {
            case "INAM", "IART", "IPRD", "IGNR", "ICRD", "ICMT", "ICOP":
                group = sub.id
            case "ITRK", "IPRT":
                let text = decodeText(Data(sub.rawPayload.prefix { $0 != 0 }), legacyEncoding: .windowsCP1252)
                if text.contains("/") { storesTrackTotal = true }
                // Vinyl-style "A1" has no number to show, so no edit can have changed it.
                group = track.trackNumber == nil && TagParseHelpers.isUnreadableNumber(text) ? nil : "ITRK"
            case "TCOM":
                hasComposer = true
                group = "TCOM"
            default:
                break
            }
            original.append(TagEntry(group: group, bytes: bytes))
        }

        func entries(for source: Track) -> [TagEntry] {
            var result: [TagEntry] = []
            func add(_ fourCC: String, _ value: String?) {
                guard let value, !value.isEmpty else { return }
                let payload = Data(value.utf8) + Data([0x00])
                result.append(TagEntry(group: fourCC, bytes: encodeRIFFSubchunk(id: fourCC, payload: payload)))
            }
            add("INAM", source.title)
            add("IART", source.artists.joined(separator: "; "))
            add("IPRD", source.album)
            add("IGNR", source.genres.joined(separator: "; "))
            add("ICRD", source.releaseDate ?? source.year.map { "\($0)" })
            add("ICMT", source.comment)
            add("ICOP", source.copyright)
            if let number = source.trackNumber {
                let total = storesTrackTotal ? source.trackTotal.map { "/\($0)" } : nil
                add("ITRK", "\(number)\(total ?? "")")
            }
            if hasComposer { add("TCOM", source.composers.joined(separator: "; ")) }
            return result
        }

        let subchunks = TagEntryMerge.merge(
            original: original,
            before: existing.isEmpty ? [] : entries(for: previous ?? beforeTrack),
            after: entries(for: track)
        )
        guard !subchunks.isEmpty else { return Data() }
        var items = Data("INFO".utf8)
        for subchunk in subchunks { items.append(subchunk) }
        var list = Data("LIST".utf8)
        list.append(BinaryEncode.uint32LE(UInt32(items.count)))
        list.append(items)
        if (items.count & 1) == 1 { list.append(0x00) }
        return list
    }

    /// Extracts raw WAV tag chunks (`LIST/INFO`, `id3 `, `ID3 `) for compact tag-region rollback.
    internal static func extractWAVTagChunks(from data: Data) -> Data {
        guard data.count >= 12,
              String(decoding: data[0..<4], as: UTF8.self) == "RIFF",
              String(decoding: data[8..<12], as: UTF8.self) == "WAVE" else { return Data() }
        var tagChunks = Data()
        var offset = 12
        while offset + 8 <= data.count {
            let chunkID = String(decoding: data[offset..<(offset + 4)], as: UTF8.self)
            guard let chunkSize = Int(exactly: readUInt32LE(data, at: offset + 4)),
                  let payloadStart = checkedAdd(offset, 8),
                  let payloadEnd = checkedAdd(payloadStart, chunkSize),
                  payloadEnd <= data.count else { break }
            let isInfoList = chunkID == "LIST"
                && chunkSize >= 4
                && String(decoding: data[payloadStart..<(payloadStart + 4)], as: UTF8.self) == "INFO"
            let isID3Chunk = (chunkID == "id3 " || chunkID == "ID3 ")
            if isInfoList || isID3Chunk {
                tagChunks.append(data[offset..<payloadEnd])
                if (chunkSize & 1) == 1 { tagChunks.append(0x00) }
            }
            guard let nextOffset = checkedAdd(payloadEnd, chunkSize & 1) else { break }
            offset = nextOffset
        }
        return tagChunks
    }

    /// Splices previously saved WAV tag chunks back into a WAV file without touching the `data` chunk.
    internal static func spliceWAVTagChunks(into currentData: Data, tagChunks: Data) throws -> Data {
        guard currentData.count >= 12,
              String(decoding: currentData[0..<4], as: UTF8.self) == "RIFF",
              String(decoding: currentData[8..<12], as: UTF8.self) == "WAVE" else {
            throw SonoKeepError.corruptFile("Invalid WAV file")
        }
        var body = Data("WAVE".utf8)
        var offset = 12
        var copiedDataChunk = false
        while offset + 8 <= currentData.count {
            let chunkID = String(decoding: currentData[offset..<(offset + 4)], as: UTF8.self)
            guard let chunkSize = Int(exactly: readUInt32LE(currentData, at: offset + 4)),
                  let payloadStart = checkedAdd(offset, 8),
                  let payloadEnd = checkedAdd(payloadStart, chunkSize),
                  payloadEnd <= currentData.count else { break }
            let isInfoList = chunkID == "LIST"
                && chunkSize >= 4
                && String(decoding: currentData[payloadStart..<(payloadStart + 4)], as: UTF8.self) == "INFO"
            let isID3Chunk = (chunkID == "id3 " || chunkID == "ID3 ")
            if chunkID == "data" { copiedDataChunk = true }
            if !isInfoList && !isID3Chunk {
                body.append(currentData[offset..<payloadEnd])
                if (chunkSize & 1) == 1 { body.append(0x00) }
            }
            guard let nextOffset = checkedAdd(payloadEnd, chunkSize & 1) else { break }
            offset = nextOffset
        }
        guard copiedDataChunk else {
            throw SonoKeepError.corruptFile("WAV file missing audio 'data' chunk during rollback")
        }
        body.append(tagChunks)
        guard body.count <= Int(UInt32.max) else {
            throw SonoKeepError.tagWriteFailure("WAV output exceeds 4 GB RIFF size limit")
        }
        var out = Data(capacity: 8 + body.count)
        out.append(Data("RIFF".utf8))
        out.append(BinaryEncode.uint32LE(UInt32(body.count)))
        out.append(body)
        return out
    }

    private static func locateWAVDataPayloadRange(in data: Data) -> Range<Int>? {
        guard data.count >= 12,
              String(decoding: data[0..<4], as: UTF8.self) == "RIFF",
              String(decoding: data[8..<12], as: UTF8.self) == "WAVE" else { return nil }
        var offset = 12
        var dataRange: Range<Int>? = nil
        while offset + 8 <= data.count {
            let chunkID = String(decoding: data[offset..<(offset + 4)], as: UTF8.self)
            let rawChunkSize = readUInt32LE(data, at: offset + 4)
            guard let payloadStart = checkedAdd(offset, 8), payloadStart <= data.count else { break }
            let available = data.count - payloadStart
            if chunkID == "data" {
                if dataRange != nil { return nil }
                let declaredSize = Int(exactly: rawChunkSize)
                if rawChunkSize == 0 || rawChunkSize == 0xFFFF_FFFF || declaredSize == nil || declaredSize! > available {
                    dataRange = payloadStart..<data.count
                    break
                } else {
                    let chunkSize = declaredSize!
                    guard let payloadEnd = checkedAdd(payloadStart, chunkSize), payloadEnd <= data.count else { return nil }
                    dataRange = payloadStart..<payloadEnd
                    guard let nextOffset = checkedAdd(payloadEnd, chunkSize & 1) else { break }
                    offset = nextOffset
                    continue
                }
            }
            guard let chunkSize = Int(exactly: rawChunkSize),
                  chunkSize <= available,
                  let payloadEnd = checkedAdd(payloadStart, chunkSize),
                  let nextOffset = checkedAdd(payloadEnd, chunkSize & 1) else { break }
            offset = nextOffset
        }
        return dataRange
    }

    /// Extracts all WAV container bytes outside the single `data` audio payload (`[0..<dataPayloadStart]` and `[dataPayloadEnd..<EOF]`)
    /// so rollback restores exact pre-edit chunk ordering, RIFF header size, and padding byte-for-byte.
    internal static func extractWAVContainerAroundData(from data: Data) -> (leading: Data, trailing: Data)? {
        guard let range = locateWAVDataPayloadRange(in: data) else { return nil }
        return (
            leading: Data(data[0..<range.lowerBound]),
            trailing: Data(data[range.upperBound..<data.count])
        )
    }

    /// Splices previously captured pre-`data` and post-`data` WAV bytes around the current `data` audio payload.
    internal static func spliceWAVContainerAroundData(
        into currentData: Data,
        leading: Data,
        trailing: Data
    ) throws -> Data {
        guard let range = locateWAVDataPayloadRange(in: currentData) else {
            throw SonoKeepError.corruptFile("WAV file missing audio 'data' chunk during rollback")
        }
        var out = Data(capacity: leading.count + range.count + trailing.count)
        out.append(leading)
        out.append(currentData[range])
        out.append(trailing)
        return out
    }

    // MARK: - 2. AIFF / AIFC (FORM / AIFF)

    public static func readAIFF(data: Data, url: URL, sourceID: UUID? = nil) throws -> (track: Track, artworks: [EmbeddedArtwork]) {
        guard data.count >= 12,
              String(decoding: data[0..<4], as: UTF8.self) == "FORM" else {
            throw SonoKeepError.corruptFile("Invalid AIFF file: missing FORM header")
        }
        let formType = String(decoding: data[8..<12], as: UTF8.self)
        guard formType == "AIFF" || formType == "AIFC" else {
            throw SonoKeepError.corruptFile("Invalid AIFF form type: \(formType)")
        }

        var track = Track(
            sourceID: sourceID,
            filePath: url.path,
            fileSize: Int64(data.count),
            format: .aiff,
            codecName: formType == "AIFC" ? "AIFF-C" : "AIFF PCM",
            sampleRate: 44100,
            bitDepth: 16,
            channels: 2,
            isLossless: true
        )
        var artworks: [EmbeddedArtwork] = []

        let formDeclaredSize = Int(readUInt32BE(data, at: 4))
        if formDeclaredSize + 8 > data.count + 8 {
            track.isCorrupt = true
            track.corruptionReason = "AIFF FORM header declares \(formDeclaredSize + 8) bytes but file has \(data.count) bytes"
        }

        var sawComm = false
        var sawSSND = false
        var offset = 12

        while offset + 8 <= data.count {
            let chunkID = String(decoding: data[offset..<(offset + 4)], as: UTF8.self)
            let chunkSize = Int(readUInt32BE(data, at: offset + 4))
            let payloadStart = offset + 8
            let available = data.count - payloadStart

            if chunkSize > available {
                if !track.isCorrupt {
                    track.isCorrupt = true
                    track.corruptionReason = "AIFF chunk '\(chunkID)' truncated (declares \(chunkSize) bytes, \(available) available)"
                }
                break
            }

            // The audio itself can be gigabytes and only its presence is needed.
            let payload = chunkID == "SSND" ? Data() : Data(data[payloadStart..<(payloadStart + chunkSize)])

            switch chunkID {
            case "COMM":
                if payload.count >= 18 {
                    sawComm = true
                    let channels = Int(readUInt16BE(payload, at: 0))
                    // This kind counts packets of 64 samples.
                    let isPacked = formType == "AIFC" && payload.count >= 22 && String(decoding: payload[18..<22], as: UTF8.self) == "ima4"
                    let numSampleFrames = Int(readUInt32BE(payload, at: 2)) * (isPacked ? 64 : 1)
                    let sampleSize = Int(readUInt16BE(payload, at: 6))
                    let sr = decodeIEEE80Extended(payload, at: 8)

                    if channels > 0 { track.channels = channels }
                    if sampleSize > 0 { track.bitDepth = sampleSize }
                    if sr > 0 { track.sampleRate = Int(clamped: sr.rounded()) }
                    if sr > 0 && numSampleFrames > 0 {
                        track.durationSeconds = Double(numSampleFrames) / sr
                        let bps = Double(track.sampleRate) * Double(track.channels) * Double(track.bitDepth)
                        track.bitrateKbps = Int(clamped: (bps / 1000.0).rounded())
                    }
                }
            case "SSND":
                sawSSND = true
            case "NAME":
                let s = decodeText(payload, legacyEncoding: .macOSRoman)
                if !s.isEmpty && track.title.isEmpty { track.title = s }
            case "AUTH":
                let s = decodeText(payload, legacyEncoding: .macOSRoman)
                if !s.isEmpty && track.artists.isEmpty { track.artists = [s] }
            case "(c) ":
                let s = decodeText(payload, legacyEncoding: .macOSRoman)
                if !s.isEmpty && track.copyright == nil { track.copyright = s }
            case "ANNO":
                let s = decodeText(payload, legacyEncoding: .macOSRoman)
                if !s.isEmpty && track.comment == nil { track.comment = s }
            case "ID3 ", "id3 ":
                if payload.count >= 10 {
                    try? ID3TagCodec.parseID3v2(data: payload, into: &track, artworks: &artworks)
                    let v = payload[3] == 4 ? TagContainerType.id3v24 : .id3v23
                    if !track.tagTypes.contains(v) { track.tagTypes.append(v) }
                }
            default:
                break
            }

            offset = payloadStart + chunkSize + (chunkSize & 1)
        }

        if !sawComm || !sawSSND {
            if !track.isCorrupt {
                track.isCorrupt = true
                track.corruptionReason = !sawComm ? "AIFF missing COMM chunk" : "AIFF missing SSND chunk"
            }
        }

        track.isHiRes = track.isLossless && (track.sampleRate > 48000 || track.bitDepth > 16)
        ImageInspectHelper.applyArtworkSummary(artworks: artworks, to: &track)
        return (track, artworks)
    }

    private static let aiffMetadataChunkIDs: Set<String> = [
        "ID3 ", "id3 ", "NAME", "AUTH", "(c) ", "ANNO"
    ]

    public static func writeAIFF(
        originalData: Data,
        track: Track,
        artworks: [EmbeddedArtwork]
    ) throws -> Data {
        guard originalData.count >= 12,
              String(decoding: originalData[0..<4], as: UTF8.self) == "FORM" else {
            throw SonoKeepError.corruptFile("Invalid AIFF file")
        }
        let formType = Data(originalData[8..<12])
        var body = Data()
        body.append(formType)

        var offset = 12
        var copiedSSND = false
        var soundBytes = 0
        var existingID3Tags: [Data] = [] // the last chunk wins on read, so it comes first here
        var textChunks: [TagEntry] = []
        while offset + 8 <= originalData.count {
            let chunkID = String(decoding: originalData[offset..<(offset + 4)], as: UTF8.self)
            guard let chunkSize = Int(exactly: readUInt32BE(originalData, at: offset + 4)),
                  let payloadStart = checkedAdd(offset, 8),
                  let payloadEnd = checkedAdd(payloadStart, chunkSize),
                  payloadEnd <= originalData.count else { break }

            if chunkID == "ID3 " || chunkID == "id3 " {
                if chunkSize >= 10 {
                    existingID3Tags.insert(Data(originalData[payloadStart..<payloadEnd]), at: 0)
                }
            } else if aiffMetadataChunkIDs.contains(chunkID) {
                var bytes = Data(originalData[offset..<payloadEnd])
                if (chunkSize & 1) == 1 { bytes.append(0x00) }
                // The first chunk of each kind is the one shown in the app; further annotations are kept.
                let isRepeat = textChunks.contains { $0.group == chunkID }
                textChunks.append(TagEntry(group: chunkID, bytes: bytes, isSecondary: isRepeat))
            } else {
                if chunkID == "SSND" {
                    copiedSSND = true
                    soundBytes += chunkSize
                }
                body.append(originalData[offset..<payloadEnd])
                if (chunkSize & 1) == 1 { body.append(0x00) }
            }
            guard let nextOffset = checkedAdd(payloadEnd, chunkSize & 1) else { break }
            offset = nextOffset
        }

        guard copiedSSND else {
            throw SonoKeepError.corruptFile("AIFF file missing audio 'SSND' chunk; aborting write to prevent audio loss")
        }
        let rest = try unreadRest(of: originalData, from: offset, soundBytes: soundBytes)

        // What the file says now, across its text chunks and ID3. Fields that already have the new value stay as they are.
        let previous = try? readAIFF(data: originalData, url: URL(fileURLWithPath: track.filePath))

        func textEntries(for source: Track) -> [TagEntry] {
            [
                ("NAME", source.title),
                ("AUTH", source.artists.joined(separator: "; ")),
                ("(c) ", source.copyright ?? ""),
                ("ANNO", source.comment ?? "")
            ].compactMap { fourCC, value -> TagEntry? in
                guard !value.isEmpty else { return nil }
                let text = Data(value.utf8)
                var bytes = Data(fourCC.utf8)
                bytes.append(BinaryEncode.uint32BE(UInt32(text.count)))
                bytes.append(text)
                if (text.count & 1) == 1 { bytes.append(0x00) }
                return TagEntry(group: fourCC, bytes: bytes)
            }
        }

        // Update the standard AIFF text chunks. A file that carries only an ID3 tag does not gain them.
        if !textChunks.isEmpty || existingID3Tags.isEmpty {
            let updated = TagEntryMerge.merge(
                original: textChunks,
                before: textChunks.isEmpty ? [] : (previous.map { textEntries(for: $0.track) } ?? []),
                after: textEntries(for: track)
            )
            for chunk in updated { body.append(chunk) }
        }

        // Append the ID3v2 chunk (`ID3 `)
        let id3Bytes = ID3TagCodec.updateID3v2(
            existingTags: existingID3Tags,
            previous: previous,
            track: track,
            artworks: artworks,
            version: existingID3Tags.first.map { ID3TagCodec.storedVersion(of: $0) } ?? .v24,
            paddingBytes: 64
        )
        body.append(Data("ID3 ".utf8))
        body.append(BinaryEncode.uint32BE(UInt32(id3Bytes.count)))
        body.append(id3Bytes)
        if (id3Bytes.count & 1) == 1 { body.append(0x00) }

        guard body.count <= Int(UInt32.max) else {
            throw SonoKeepError.tagWriteFailure("AIFF output exceeds 4 GB FORM size limit")
        }

        var out = Data(capacity: 8 + body.count)
        out.append(Data("FORM".utf8))
        out.append(BinaryEncode.uint32BE(UInt32(body.count)))
        out.append(body)
        out.append(rest)
        return out
    }

    /// Extracts raw AIFF tag chunks (`ID3 `, `id3 `, `NAME`, `AUTH`, `(c) `, `ANNO`) for compact tag-region rollback.
    internal static func extractAIFFTagChunks(from data: Data) -> Data {
        guard data.count >= 12,
              String(decoding: data[0..<4], as: UTF8.self) == "FORM" else { return Data() }
        var tagChunks = Data()
        var offset = 12
        while offset + 8 <= data.count {
            let chunkID = String(decoding: data[offset..<(offset + 4)], as: UTF8.self)
            guard let chunkSize = Int(exactly: readUInt32BE(data, at: offset + 4)),
                  let payloadStart = checkedAdd(offset, 8),
                  let payloadEnd = checkedAdd(payloadStart, chunkSize),
                  payloadEnd <= data.count else { break }
            if aiffMetadataChunkIDs.contains(chunkID) {
                tagChunks.append(data[offset..<payloadEnd])
                if (chunkSize & 1) == 1 { tagChunks.append(0x00) }
            }
            guard let nextOffset = checkedAdd(payloadEnd, chunkSize & 1) else { break }
            offset = nextOffset
        }
        return tagChunks
    }

    /// Splices previously saved AIFF tag chunks back into an AIFF file without touching `SSND`.
    internal static func spliceAIFFTagChunks(into currentData: Data, tagChunks: Data) throws -> Data {
        guard currentData.count >= 12,
              String(decoding: currentData[0..<4], as: UTF8.self) == "FORM" else {
            throw SonoKeepError.corruptFile("Invalid AIFF file")
        }
        var body = Data(currentData[8..<12])
        var offset = 12
        var copiedSSND = false
        while offset + 8 <= currentData.count {
            let chunkID = String(decoding: currentData[offset..<(offset + 4)], as: UTF8.self)
            guard let chunkSize = Int(exactly: readUInt32BE(currentData, at: offset + 4)),
                  let payloadStart = checkedAdd(offset, 8),
                  let payloadEnd = checkedAdd(payloadStart, chunkSize),
                  payloadEnd <= currentData.count else { break }
            if chunkID == "SSND" { copiedSSND = true }
            if !aiffMetadataChunkIDs.contains(chunkID) {
                body.append(currentData[offset..<payloadEnd])
                if (chunkSize & 1) == 1 { body.append(0x00) }
            }
            guard let nextOffset = checkedAdd(payloadEnd, chunkSize & 1) else { break }
            offset = nextOffset
        }
        guard copiedSSND else {
            throw SonoKeepError.corruptFile("AIFF file missing audio 'SSND' chunk during rollback")
        }
        body.append(tagChunks)
        guard body.count <= Int(UInt32.max) else {
            throw SonoKeepError.tagWriteFailure("AIFF output exceeds 4 GB FORM size limit")
        }
        var out = Data(capacity: 8 + body.count)
        out.append(Data("FORM".utf8))
        out.append(BinaryEncode.uint32BE(UInt32(body.count)))
        out.append(body)
        return out
    }

    private static func locateAIFFSSNDPayloadRange(in data: Data) -> Range<Int>? {
        guard data.count >= 12,
              String(decoding: data[0..<4], as: UTF8.self) == "FORM" else { return nil }
        let formType = String(decoding: data[8..<12], as: UTF8.self)
        guard formType == "AIFF" || formType == "AIFC" else { return nil }
        var offset = 12
        var ssndRange: Range<Int>? = nil
        while offset + 8 <= data.count {
            let chunkID = String(decoding: data[offset..<(offset + 4)], as: UTF8.self)
            guard let chunkSize = Int(exactly: readUInt32BE(data, at: offset + 4)),
                  let payloadStart = checkedAdd(offset, 8),
                  let payloadEnd = checkedAdd(payloadStart, chunkSize),
                  payloadEnd <= data.count else { break }
            if chunkID == "SSND" {
                if ssndRange != nil { return nil }
                ssndRange = payloadStart..<payloadEnd
            }
            guard let nextOffset = checkedAdd(payloadEnd, chunkSize & 1) else { break }
            offset = nextOffset
        }
        return ssndRange
    }

    /// Extracts all AIFF/AIFC container bytes outside the single `SSND` audio payload (`[0..<ssndPayloadStart]` and `[ssndPayloadEnd..<EOF]`)
    /// so rollback restores exact pre-edit chunk ordering, FORM header size, and padding byte-for-byte.
    internal static func extractAIFFContainerAroundSSND(from data: Data) -> (leading: Data, trailing: Data)? {
        guard let range = locateAIFFSSNDPayloadRange(in: data) else { return nil }
        return (
            leading: Data(data[0..<range.lowerBound]),
            trailing: Data(data[range.upperBound..<data.count])
        )
    }

    /// Splices previously captured pre-`SSND` and post-`SSND` AIFF bytes around the current `SSND` audio payload.
    internal static func spliceAIFFContainerAroundSSND(
        into currentData: Data,
        leading: Data,
        trailing: Data
    ) throws -> Data {
        guard let range = locateAIFFSSNDPayloadRange(in: currentData) else {
            throw SonoKeepError.corruptFile("AIFF file missing audio 'SSND' chunk during rollback")
        }
        var out = Data(capacity: leading.count + range.count + trailing.count)
        out.append(leading)
        out.append(currentData[range])
        out.append(trailing)
        return out
    }

    private static func decodeIEEE80Extended(_ data: Data, at offset: Int) -> Double {
        guard offset + 10 <= data.count else { return 0 }
        let i = data.startIndex + offset
        let exponRaw = (UInt16(data[i]) << 8) | UInt16(data[i + 1])
        let sign: Double = (exponRaw & 0x8000) != 0 ? -1.0 : 1.0
        let expon = Int(exponRaw & 0x7FFF)
        var mantissa: UInt64 = 0
        for k in 0..<8 {
            mantissa = (mantissa << 8) | UInt64(data[i + 2 + k])
        }
        if expon == 0 && mantissa == 0 { return 0 }
        if expon == 0x7FFF { return .nan }
        let val = scalbn(Double(mantissa), expon - 16383 - 63)
        return sign * val
    }

    // MARK: - 3. DSD DSF (Sony DSD Stream File)

    public static func readDSF(data: Data, url: URL, sourceID: UUID? = nil) throws -> (track: Track, artworks: [EmbeddedArtwork]) {
        // DSD chunk (28 bytes): "DSD "(4), chunkSize=28(8 LE), totalFileSize(8 LE), metadataPointer(8 LE)
        // fmt chunk (52 bytes): "fmt "(4), chunkSize=52(8 LE), formatVersion(4), formatID(4), channelType(4),
        //                       channelNum(4), samplingFrequency(4), bitsPerSample(4), sampleCount(8), blockSizePerChannel(4), reserved(4)
        // data chunk: "data"(4), chunkSize(8 LE), audioBytes...
        guard data.count >= 92,
              String(decoding: data[0..<4], as: UTF8.self) == "DSD " else {
            throw SonoKeepError.corruptFile("Invalid DSF file: missing DSD header")
        }

        var track = Track(
            sourceID: sourceID,
            filePath: url.path,
            fileSize: Int64(data.count),
            format: .dsf,
            codecName: "DSD (DSF)",
            sampleRate: 2822400,
            bitDepth: 1,
            channels: 2,
            isLossless: true,
            isHiRes: true
        )
        var artworks: [EmbeddedArtwork] = []

        guard let dsdChunkSize = Int(exactly: readUInt64LE(data, at: 4)),
              let totalFileSize = Int(exactly: readUInt64LE(data, at: 12)),
              let metadataPointer = Int(exactly: readUInt64LE(data, at: 20)) else {
            throw SonoKeepError.corruptFile("Invalid DSF file: header size or offset overflows")
        }

        if totalFileSize > data.count {
            track.isCorrupt = true
            track.corruptionReason = "DSF declares \(totalFileSize) bytes but file has \(data.count) bytes"
        }

        guard dsdChunkSize >= 28,
              let fmtMinEnd = checkedAdd(dsdChunkSize, 52),
              fmtMinEnd <= data.count,
              String(decoding: data[dsdChunkSize..<(dsdChunkSize + 4)], as: UTF8.self) == "fmt " else {
            throw SonoKeepError.corruptFile("Invalid DSF file: missing or out-of-bounds fmt chunk")
        }

        let fmtOff = dsdChunkSize
        guard let fmtChunkSize = Int(exactly: readUInt64LE(data, at: fmtOff + 4)),
              fmtChunkSize >= 52,
              let dataOff = checkedAdd(fmtOff, fmtChunkSize),
              dataOff <= data.count else {
            throw SonoKeepError.corruptFile("Invalid DSF file: invalid fmt chunk size")
        }
        let channelNum = Int(readUInt32LE(data, at: fmtOff + 24))
        let samplingFreq = Int(readUInt32LE(data, at: fmtOff + 28))
        let sampleCount = readUInt64LE(data, at: fmtOff + 36)
        let blockSizePerChannel = Int(readUInt32LE(data, at: fmtOff + 44))

        if channelNum > 0 { track.channels = channelNum }
        if samplingFreq > 0 { track.sampleRate = samplingFreq }
        track.codecName = "\(DSDRate.name(track.sampleRate)) (DSF)"

        var effectiveSampleCount = sampleCount

        // Validate data chunk header & clamp sampleCount to actual available data bytes on disk
        if let dataHeaderEnd = checkedAdd(dataOff, 12), dataHeaderEnd <= data.count {
            let dataTag = String(decoding: data[dataOff..<(dataOff + 4)], as: UTF8.self)
            guard let dataChunkSize = Int(exactly: readUInt64LE(data, at: dataOff + 4)),
                  dataChunkSize >= 12,
                  let dataEnd = checkedAdd(dataOff, dataChunkSize) else {
                throw SonoKeepError.corruptFile("Invalid DSF file: data chunk size overflows or is too small")
            }
            if dataTag != "data" {
                track.isCorrupt = true
                track.corruptionReason = "DSF missing data chunk"
                effectiveSampleCount = 0
            } else {
                let dataPayloadStart = dataOff + 12
                let declaredPayloadBytes = dataChunkSize - 12
                let diskAudioEnd = (metadataPointer > dataPayloadStart && metadataPointer <= data.count)
                    ? metadataPointer
                    : data.count
                let availablePayloadBytes = max(0, min(declaredPayloadBytes, diskAudioEnd - dataPayloadStart))

                let maxAvailableSamplesPerChannel: UInt64
                if channelNum > 0 && blockSizePerChannel > 0 {
                    let frameStride = UInt64(blockSizePerChannel) * UInt64(channelNum)
                    let availU64 = UInt64(availablePayloadBytes)
                    let fullBlocks = availU64 / frameStride
                    let remainder = availU64 % frameStride
                    let lastChannelOffset = UInt64(channelNum - 1) * UInt64(blockSizePerChannel)
                    let partialPerCh = remainder > lastChannelOffset
                        ? min(UInt64(blockSizePerChannel), remainder - lastChannelOffset)
                        : 0
                    let availableBytesPerCh = fullBlocks * UInt64(blockSizePerChannel) + partialPerCh
                    maxAvailableSamplesPerChannel = availableBytesPerCh * 8
                } else if channelNum > 0 {
                    maxAvailableSamplesPerChannel = (UInt64(availablePayloadBytes) / UInt64(channelNum)) * 8
                } else {
                    maxAvailableSamplesPerChannel = 0
                }

                if dataEnd > data.count || sampleCount > maxAvailableSamplesPerChannel {
                    track.isCorrupt = true
                    track.corruptionReason = "DSF audio data chunk truncated (declares \(sampleCount) samples/ch, only \(maxAvailableSamplesPerChannel) samples/ch available on disk)"
                }
                effectiveSampleCount = min(sampleCount, maxAvailableSamplesPerChannel)
            }
        } else {
            track.isCorrupt = true
            track.corruptionReason = "DSF missing or truncated data chunk header"
            effectiveSampleCount = 0
        }

        if samplingFreq > 0 && effectiveSampleCount > 0 {
            track.durationSeconds = Double(effectiveSampleCount) / Double(samplingFreq)
            let bps = Double(samplingFreq) * Double(track.channels) * Double(track.bitDepth)
            track.bitrateKbps = Int(clamped: (bps / 1000.0).rounded())
        }

        // Parse trailing ID3v2 at metadataPointer
        if metadataPointer > 0 {
            guard let id3HeaderEnd = checkedAdd(metadataPointer, 10) else {
                throw SonoKeepError.corruptFile("Invalid DSF file: metadata pointer overflows")
            }
            if id3HeaderEnd <= data.count {
                let id3Slice = Data(data[metadataPointer..<data.count])
                if id3Slice[0] == 0x49 && id3Slice[1] == 0x44 && id3Slice[2] == 0x33 {
                    try? ID3TagCodec.parseID3v2(data: id3Slice, into: &track, artworks: &artworks)
                    track.tagTypes.append(.dsfId3)
                }
            }
        }

        ImageInspectHelper.applyArtworkSummary(artworks: artworks, to: &track)
        return (track, artworks)
    }

    public static func writeDSF(
        originalData: Data,
        track: Track,
        artworks: [EmbeddedArtwork]
    ) throws -> Data {
        guard originalData.count >= 92,
              String(decoding: originalData[0..<4], as: UTF8.self) == "DSD " else {
            throw SonoKeepError.corruptFile("Invalid DSF file")
        }

        guard let dsdChunkSize = Int(exactly: readUInt64LE(originalData, at: 4)),
              dsdChunkSize >= 28,
              let fmtHeaderEnd = checkedAdd(dsdChunkSize, 12),
              fmtHeaderEnd <= originalData.count,
              String(decoding: originalData[dsdChunkSize..<(dsdChunkSize + 4)], as: UTF8.self) == "fmt " else {
            throw SonoKeepError.corruptFile("Invalid DSF file: out-of-bounds DSD/fmt chunk")
        }

        guard let fmtChunkSize = Int(exactly: readUInt64LE(originalData, at: dsdChunkSize + 4)),
              fmtChunkSize >= 52,
              let dataOff = checkedAdd(dsdChunkSize, fmtChunkSize),
              let dataHeaderEnd = checkedAdd(dataOff, 12),
              dataHeaderEnd <= originalData.count,
              String(decoding: originalData[dataOff..<(dataOff + 4)], as: UTF8.self) == "data" else {
            throw SonoKeepError.corruptFile("DSF missing or invalid data chunk")
        }

        guard let dataChunkSize = Int(exactly: readUInt64LE(originalData, at: dataOff + 4)),
              dataChunkSize >= 12,
              let rawAudioEnd = checkedAdd(dataOff, dataChunkSize) else {
            throw SonoKeepError.corruptFile("Invalid DSF data chunk size")
        }
        guard rawAudioEnd <= originalData.count else {
            throw SonoKeepError.corruptFile("DSF audio data chunk is truncated (declares end \(rawAudioEnd), file size \(originalData.count)); aborting write")
        }
        let audioEnd = rawAudioEnd

        var existingID3Tags: [Data] = []
        if let metaPtr = Int(exactly: readUInt64LE(originalData, at: 20)),
           metaPtr > 0,
           let metaHeaderEnd = checkedAdd(metaPtr, 10),
           metaHeaderEnd <= originalData.count {
            existingID3Tags = [Data(originalData[metaPtr..<originalData.count])]
        }

        let id3Bytes = ID3TagCodec.updateID3v2(
            existingTags: existingID3Tags,
            track: track,
            artworks: artworks,
            version: existingID3Tags.first.map { ID3TagCodec.storedVersion(of: $0) } ?? .v24,
            paddingBytes: 64
        )
        guard let totalBytes = checkedAdd(audioEnd, id3Bytes.count) else {
            throw SonoKeepError.corruptFile("DSF output size overflows")
        }
        let newMetadataPointer = UInt64(audioEnd)
        let newTotalFileSize = UInt64(totalBytes)

        var out = Data(capacity: totalBytes)
        out.append(originalData[0..<audioEnd])
        out.append(id3Bytes)

        // Update totalFileSize (bytes 12..19) and metadataPointer (bytes 20..27) in DSD chunk header
        out.replaceSubrange(12..<20, with: BinaryEncode.uint64LE(newTotalFileSize))
        out.replaceSubrange(20..<28, with: BinaryEncode.uint64LE(newMetadataPointer))
        return out
    }

    /// The ID3 tag at the end of a DSF file.
    internal static func extractDSFTrailingID3(from data: Data) throws -> Data {
        guard data.count >= 92,
              String(decoding: data[0..<4], as: UTF8.self) == "DSD " else {
            throw SonoKeepError.corruptFile("Invalid DSF file")
        }
        guard let metaPtr = Int(exactly: readUInt64LE(data, at: 20)), metaPtr > 0, metaPtr < data.count else { return Data() }
        return Data(data[metaPtr..<data.count])
    }

    /// The DSD chunk with its pointers, and everything behind the sound, for compact tag-region rollback.
    internal static func extractDSFAroundSound(from data: Data) throws -> (header: Data, trailing: Data) {
        guard data.count >= 92,
              String(decoding: data[0..<4], as: UTF8.self) == "DSD " else {
            throw SonoKeepError.corruptFile("Invalid DSF file")
        }
        let header = Data(data[0..<28])
        if let audioEnd = dsfAudioEnd(in: data) { return (header, Data(data[audioEnd..<data.count])) }
        return (header, Data())
    }

    private static func dsfAudioEnd(in data: Data) -> Int? {
        guard data.count >= 92,
              String(decoding: data[0..<4], as: UTF8.self) == "DSD ",
              let dsdChunkSize = Int(exactly: readUInt64LE(data, at: 4)),
              dsdChunkSize >= 28, dsdChunkSize <= data.count - 12,
              let fmtChunkSize = Int(exactly: readUInt64LE(data, at: dsdChunkSize + 4)),
              fmtChunkSize >= 52,
              let dataOff = checkedAdd(dsdChunkSize, fmtChunkSize),
              let dataHeaderEnd = checkedAdd(dataOff, 12),
              dataHeaderEnd <= data.count,
              String(decoding: data[dataOff..<(dataOff + 4)], as: UTF8.self) == "data",
              let dataChunkSize = Int(exactly: readUInt64LE(data, at: dataOff + 4)),
              dataChunkSize >= 12,
              let audioEnd = checkedAdd(dataOff, dataChunkSize),
              audioEnd <= data.count else { return nil }
        return audioEnd
    }

    /// Puts the bytes saved from behind the sound back. `header` is empty in backups of earlier versions, which kept only
    /// the ID3 tag; the pointers are then worked out.
    internal static func spliceDSFAroundSound(into currentData: Data, header: Data, trailing: Data) throws -> Data {
        guard let audioEnd = dsfAudioEnd(in: currentData), let totalBytes = checkedAdd(audioEnd, trailing.count) else {
            throw SonoKeepError.corruptFile("Invalid or truncated DSF file during rollback")
        }
        var out = Data(capacity: totalBytes)
        out.append(currentData[0..<audioEnd])
        out.append(trailing)
        if header.count == 28 {
            out.replaceSubrange(0..<28, with: header)
        } else {
            out.replaceSubrange(12..<20, with: BinaryEncode.uint64LE(UInt64(totalBytes)))
            out.replaceSubrange(20..<28, with: BinaryEncode.uint64LE(trailing.isEmpty ? 0 : UInt64(audioEnd)))
        }
        return out
    }

    // MARK: - 4. DSD DFF / DSDIFF

    public static func readDFF(data: Data, url: URL, sourceID: UUID? = nil) throws -> (track: Track, artworks: [EmbeddedArtwork]) {
        // DSDIFF (big-endian 64-bit chunk sizes):
        // "FRM8"(4) + chunkSize(8 BE) + "DSD "(4) + child chunks [id(4) + size(8 BE) + payload + pad]
        guard data.count >= 16,
              String(decoding: data[0..<4], as: UTF8.self) == "FRM8",
              String(decoding: data[12..<16], as: UTF8.self) == "DSD " else {
            throw SonoKeepError.corruptFile("Invalid DSDIFF (DFF) file: missing FRM8/DSD header")
        }
        let frm8Size = readUInt64BE(data, at: 4)
        guard frm8Size >= 4,
              let declaredEnd = Int(exactly: frm8Size).flatMap({ checkedAdd(12, $0) }),
              declaredEnd <= data.count else {
            throw SonoKeepError.corruptFile("Invalid or truncated DSDIFF (DFF) file: FRM8 chunk extends past EOF")
        }

        var track = Track(
            sourceID: sourceID,
            filePath: url.path,
            fileSize: Int64(data.count),
            format: .dff,
            tagTypes: [.dff],
            codecName: "DSD (DFF)",
            sampleRate: 2822400,
            bitDepth: 1,
            channels: 2,
            isLossless: true,
            isHiRes: true
        )
        var artworks: [EmbeddedArtwork] = []

        var dsdAudioBytes: UInt64 = 0
        var offset = 16

        while offset + 12 <= data.count {
            let chunkID = String(decoding: data[offset..<(offset + 4)], as: UTF8.self)
            let payloadStart = offset + 12
            guard let chunkSize = Int(exactly: readUInt64BE(data, at: offset + 4)),
                  let payloadEnd = checkedAdd(payloadStart, chunkSize),
                  let nextOffset = checkedAdd(payloadEnd, chunkSize & 1),
                  payloadEnd <= data.count else {
                // Some taggers leave a few bytes behind the last chunk. The song itself is complete by then.
                if offset >= declaredEnd { break }
                throw SonoKeepError.corruptFile("Invalid DFF file: chunk '\(chunkID)' extends past EOF")
            }

            switch chunkID {
            case "PROP":
                if chunkSize >= 4 && String(decoding: data[payloadStart..<(payloadStart + 4)], as: UTF8.self) == "SND " {
                    var pOff = payloadStart + 4
                    while pOff + 12 <= payloadEnd {
                        let subID = String(decoding: data[pOff..<(pOff + 4)], as: UTF8.self)
                        let subStart = pOff + 12
                        guard let subSize = Int(exactly: readUInt64BE(data, at: pOff + 4)),
                              let subEnd = checkedAdd(subStart, subSize),
                              let nextPOff = checkedAdd(subEnd, subSize & 1) else {
                            throw SonoKeepError.corruptFile("Invalid DFF file: PROP subchunk size overflow")
                        }
                        guard subEnd <= payloadEnd else {
                            throw SonoKeepError.corruptFile("Invalid DFF file: PROP subchunk '\(subID)' exceeds parent bounds")
                        }
                        if subID == "FS  " && subSize >= 4 {
                            let fs = Int(readUInt32BE(data, at: subStart))
                            if fs > 0 { track.sampleRate = fs }
                        } else if subID == "CHNL" && subSize >= 2 {
                            let ch = Int(readUInt16BE(data, at: subStart))
                            if ch > 0 { track.channels = ch }
                        } else if subID == "CMPR" && subSize >= 4 {
                            let comp = String(decoding: data[subStart..<(subStart + 4)], as: UTF8.self)
                            if comp == "DST " { track.codecName = "DST (DFF)" }
                        }
                        pOff = nextPOff
                    }
                }
            case "DSD ":
                dsdAudioBytes = UInt64(chunkSize)
            case "DST ":
                // The compressed kind of an SACD begins with its number of frames and how many of them make a second
                if chunkSize >= 18, String(decoding: data[payloadStart..<(payloadStart + 4)], as: UTF8.self) == "FRTE" {
                    let frames = readUInt32BE(data, at: payloadStart + 12)
                    let framesPerSecond = readUInt16BE(data, at: payloadStart + 16)
                    if framesPerSecond > 0 { track.durationSeconds = Double(frames) / Double(framesPerSecond) }
                }
            case "DIIN":
                var dOff = payloadStart
                while dOff + 12 <= payloadEnd {
                    let subID = String(decoding: data[dOff..<(dOff + 4)], as: UTF8.self)
                    let subStart = dOff + 12
                    guard let subSize = Int(exactly: readUInt64BE(data, at: dOff + 4)),
                          let subEnd = checkedAdd(subStart, subSize),
                          let nextDOff = checkedAdd(subEnd, subSize & 1),
                          subEnd <= payloadEnd else { break }
                    if subSize >= 4, let strLen = Int(exactly: readUInt32BE(data, at: subStart)),
                       let strStart = checkedAdd(subStart, 4),
                       let strEnd = checkedAdd(strStart, strLen),
                       strEnd <= subEnd {
                        let s = decodeText(Data(data[strStart..<strEnd]), legacyEncoding: .isoLatin1)
                        if subID == "DIAR" && !s.isEmpty && track.artists.isEmpty { track.artists = [s] }
                        if subID == "DITI" && !s.isEmpty && track.title.isEmpty { track.title = s }
                    }
                    dOff = nextDOff
                }
            case "ID3 ", "id3 ":
                if chunkSize >= 10 {
                    let id3Data = Data(data[payloadStart..<payloadEnd])
                    try? ID3TagCodec.parseID3v2(data: id3Data, into: &track, artworks: &artworks)
                    let v = id3Data[3] == 4 ? TagContainerType.id3v24 : .id3v23
                    if !track.tagTypes.contains(v) { track.tagTypes.append(v) }
                }
            default:
                break
            }

            offset = nextOffset
        }

        if track.codecName == "DSD (DFF)" {
            track.codecName = "\(DSDRate.name(track.sampleRate)) (DFF)"
        }
        if dsdAudioBytes > 0 && track.sampleRate > 0 && track.channels > 0 {
            let totalBitsPerChannel = Double(dsdAudioBytes) * 8.0 / Double(track.channels)
            track.durationSeconds = totalBitsPerChannel / Double(track.sampleRate)
            track.bitrateKbps = Int(clamped: (Double(track.sampleRate * track.channels) / 1000.0).rounded())
        }

        ImageInspectHelper.applyArtworkSummary(artworks: artworks, to: &track)
        return (track, artworks)
    }

    // MARK: - 5. WMA / ASF (Advanced Systems Format GUID Parser)

    private static let guidHeaderObject = Data([0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11, 0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C])
    private static let guidFileProperties = Data([0xA1, 0xDC, 0xAB, 0x8C, 0x47, 0xA9, 0xCF, 0x11, 0x8E, 0xE4, 0x00, 0xC0, 0x0C, 0x20, 0x53, 0x65])
    private static let guidStreamProperties = Data([0x91, 0x07, 0xDC, 0xB7, 0xB7, 0xA9, 0xCF, 0x11, 0x8E, 0xE6, 0x00, 0xC0, 0x0C, 0x20, 0x53, 0x65])
    private static let guidAudioMedia = Data([0x40, 0x9E, 0x69, 0xF8, 0x4D, 0x5B, 0xCF, 0x11, 0xA8, 0xFD, 0x00, 0x80, 0x5F, 0x5C, 0x44, 0x2B])
    private static let guidContentDescription = Data([0x33, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11, 0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C])
    private static let guidExtendedContent = Data([0x40, 0xA4, 0xD0, 0xD2, 0x07, 0xE3, 0xD2, 0x11, 0x97, 0xF0, 0x00, 0xA0, 0xC9, 0x5E, 0xA8, 0x50])
    private static let guidHeaderExtension = Data([0xB5, 0x03, 0xBF, 0x5F, 0x2E, 0xA9, 0xCF, 0x11, 0x8E, 0xE3, 0x00, 0xC0, 0x0C, 0x20, 0x53, 0x65])
    private static let guidMetadataLibrary = Data([0x94, 0x1C, 0x23, 0x44, 0x98, 0x94, 0xD1, 0x49, 0xA1, 0x41, 0x1D, 0x13, 0x4E, 0x45, 0x70, 0x54])

    public static func readWMA(data: Data, url: URL, sourceID: UUID? = nil) throws -> (track: Track, artworks: [EmbeddedArtwork]) {
        guard data.count >= 30, data[0..<16] == guidHeaderObject else {
            throw SonoKeepError.corruptFile("Invalid WMA/ASF file: missing ASF Header Object GUID")
        }

        var track = Track(
            sourceID: sourceID,
            filePath: url.path,
            fileSize: Int64(data.count),
            format: .wma,
            tagTypes: [.asf],
            codecName: "WMA",
            sampleRate: 44100,
            bitDepth: 16,
            channels: 2,
            isLossless: false
        )
        var artworks: [EmbeddedArtwork] = []

        guard let headerSize = Int(exactly: readUInt64LE(data, at: 16)) else {
            throw SonoKeepError.corruptFile("Invalid WMA/ASF header size overflow")
        }
        let objectCount = Int(readUInt32LE(data, at: 24))
        let headerEnd = min(data.count, headerSize)

        var offset = 30
        var parsedObjects = 0

        while parsedObjects < objectCount && offset + 24 <= headerEnd {
            let guid = Data(data[offset..<(offset + 16)])
            guard let objSize = Int(exactly: readUInt64LE(data, at: offset + 16)),
                  objSize >= 24,
                  let payloadEnd = checkedAdd(offset, objSize),
                  payloadEnd <= headerEnd else { break }
            let payloadStart = offset + 24
            let payload = Data(data[payloadStart..<payloadEnd])

            if guid == guidFileProperties && payload.count >= 80 {
                // playDuration in 100-nanosecond ticks at +40, preroll in ms at +56, maxBitrate at +76
                let playDuration = readUInt64LE(payload, at: 40)
                let prerollMs = readUInt64LE(payload, at: 56)
                let maxBitrate = readUInt32LE(payload, at: 76)
                let rawSec = Double(playDuration) / 10_000_000.0 - Double(prerollMs) / 1000.0
                if rawSec > 0 { track.durationSeconds = rawSec }
                if maxBitrate > 0 && track.bitrateKbps == 0 {
                    track.bitrateKbps = Int(clamped: (Double(maxBitrate) / 1000.0).rounded())
                }
            } else if guid == guidStreamProperties && payload.count >= 70 {
                // Stream type GUID at +0..15; Type-specific data (WAVEFORMATEX) starts at +54
                if payload[0..<16] == guidAudioMedia {
                    let wf = 54
                    let formatTag = readUInt16LE(payload, at: wf)
                    let channels = Int(readUInt16LE(payload, at: wf + 2))
                    let sampleRate = Int(readUInt32LE(payload, at: wf + 4))
                    let avgBytesPerSec = Int(readUInt32LE(payload, at: wf + 8))
                    let bitsPerSample = Int(readUInt16LE(payload, at: wf + 14))

                    if channels > 0 { track.channels = channels }
                    if sampleRate > 0 { track.sampleRate = sampleRate }
                    if bitsPerSample > 0 { track.bitDepth = bitsPerSample }
                    if avgBytesPerSec > 0 {
                        track.bitrateKbps = Int(clamped: (Double(avgBytesPerSec) * 8.0 / 1000.0).rounded())
                    }
                    if formatTag == 0x0163 {
                        track.codecName = "WMA Lossless"
                        track.isLossless = true
                        track.isHiRes = track.sampleRate > 48000 || track.bitDepth > 16
                    } else if formatTag == 0x0162 {
                        track.codecName = "WMA Pro"
                    }
                }
            } else if guid == guidContentDescription && payload.count >= 10 {
                let titleLen = Int(readUInt16LE(payload, at: 0))
                let authorLen = Int(readUInt16LE(payload, at: 2))
                let copyLen = Int(readUInt16LE(payload, at: 4))
                let descLen = Int(readUInt16LE(payload, at: 6))
                let ratingLen = Int(readUInt16LE(payload, at: 8))
                var p = 10

                func readUTF16Field(_ len: Int) -> String {
                    guard len > 0 && p + len <= payload.count else { p += max(0, len); return "" }
                    let s = decodeUTF16LETrimmed(Data(payload[p..<(p + len)]))
                    p += len
                    return s
                }

                let t = readUTF16Field(titleLen)
                let a = readUTF16Field(authorLen)
                let c = readUTF16Field(copyLen)
                let d = readUTF16Field(descLen)
                _ = readUTF16Field(ratingLen)

                if !t.isEmpty { track.title = t }
                if !a.isEmpty { track.artists = TagParseHelpers.splitMultiValues(a) }
                if !c.isEmpty { track.copyright = c }
                if !d.isEmpty { track.comment = d }
            } else if guid == guidExtendedContent && payload.count >= 2 {
                parseASFExtendedContent(payload, into: &track, artworks: &artworks)
            } else if guid == guidHeaderExtension && payload.count >= 22 {
                let extDataSize = Int(readUInt32LE(payload, at: 18))
                var eOff = 22
                let eEnd = min(payload.count, 22 + extDataSize)
                while eOff + 24 <= eEnd {
                    let subGuid = Data(payload[eOff..<(eOff + 16)])
                    guard let subSize = Int(exactly: readUInt64LE(payload, at: eOff + 16)),
                          subSize >= 24,
                          let subEnd = checkedAdd(eOff, subSize),
                          subEnd <= eEnd else { break }
                    if subGuid == guidMetadataLibrary {
                        parseASFMetadataLibrary(Data(payload[(eOff + 24)..<subEnd]), into: &track, artworks: &artworks)
                    }
                    eOff = subEnd
                }
            }

            offset += objSize
            parsedObjects += 1
        }

        ImageInspectHelper.applyArtworkSummary(artworks: artworks, to: &track)
        return (track, artworks)
    }

    private static func parseASFExtendedContent(_ payload: Data, into track: inout Track, artworks: inout [EmbeddedArtwork]) {
        let count = Int(readUInt16LE(payload, at: 0))
        var p = 2
        for _ in 0..<count {
            guard p + 2 <= payload.count else { break }
            let nameLen = Int(readUInt16LE(payload, at: p))
            p += 2
            guard p + nameLen + 4 <= payload.count else { break }
            let name = decodeUTF16LETrimmed(Data(payload[p..<(p + nameLen)]))
            p += nameLen
            let valType = readUInt16LE(payload, at: p)
            let valLen = Int(readUInt16LE(payload, at: p + 2))
            p += 4
            guard p + valLen <= payload.count else { break }
            let valBytes = Data(payload[p..<(p + valLen)])
            p += valLen
            applyASFDescriptor(name: name, type: valType, valueBytes: valBytes, to: &track, artworks: &artworks)
        }
    }

    private static func parseASFMetadataLibrary(_ payload: Data, into track: inout Track, artworks: inout [EmbeddedArtwork]) {
        guard payload.count >= 2 else { return }
        let count = Int(readUInt16LE(payload, at: 0))
        var p = 2
        for _ in 0..<count {
            guard p + 12 <= payload.count else { break }
            let nameLen = Int(readUInt16LE(payload, at: p + 4))
            let valType = readUInt16LE(payload, at: p + 6)
            let valLen = Int(readUInt32LE(payload, at: p + 8))
            p += 12
            guard p + nameLen + valLen <= payload.count else { break }
            let name = decodeUTF16LETrimmed(Data(payload[p..<(p + nameLen)]))
            p += nameLen
            let valBytes = Data(payload[p..<(p + valLen)])
            p += valLen
            applyASFDescriptor(name: name, type: valType, valueBytes: valBytes, to: &track, artworks: &artworks)
        }
    }

    private static func applyASFDescriptor(
        name: String,
        type: UInt16,
        valueBytes: Data,
        to track: inout Track,
        artworks: inout [EmbeddedArtwork]
    ) {
        let upper = name.uppercased()
        if upper == "WM/PICTURE" && type == 1 {
            if let art = parseASFPicture(valueBytes) {
                artworks.append(art)
            }
            return
        }

        let strVal: String
        switch type {
        case 0: // UTF-16LE string
            strVal = decodeUTF16LETrimmed(valueBytes)
        case 2: // Bool (UInt32LE or UInt16LE)
            let b = valueBytes.count >= 4 ? readUInt32LE(valueBytes, at: 0) : UInt32(valueBytes.first ?? 0)
            strVal = b != 0 ? "1" : "0"
        case 3: // DWORD
            strVal = valueBytes.count >= 4 ? "\(readUInt32LE(valueBytes, at: 0))" : ""
        case 4: // QWORD
            strVal = valueBytes.count >= 8 ? "\(readUInt64LE(valueBytes, at: 0))" : ""
        case 5: // WORD
            strVal = valueBytes.count >= 2 ? "\(readUInt16LE(valueBytes, at: 0))" : ""
        default:
            return
        }

        guard !strVal.isEmpty else { return }

        switch upper {
        case "WM/ALBUMTITLE": track.album = strVal
        case "WM/ALBUMARTIST": TagParseHelpers.appendUnique(TagParseHelpers.splitMultiValues(strVal), to: &track.albumArtists)
        case "WM/GENRE": TagParseHelpers.appendUnique(TagParseHelpers.splitMultiValues(strVal), to: &track.genres)
        case "WM/COMPOSER": TagParseHelpers.appendUnique(TagParseHelpers.splitMultiValues(strVal), to: &track.composers)
        case "WM/CONDUCTOR": TagParseHelpers.appendUnique(TagParseHelpers.splitMultiValues(strVal), to: &track.conductors)
        case "WM/YEAR":
            track.releaseDate = strVal
            if let y = TagParseHelpers.parseYear(from: strVal) { track.year = y }
        case "WM/TRACKNUMBER":
            let (n, t) = TagParseHelpers.parsePair(strVal)
            if let n { track.trackNumber = n }
            if let t { track.trackTotal = t }
        case "WM/PARTOFSET":
            let (n, t) = TagParseHelpers.parsePair(strVal)
            if let n { track.discNumber = n }
            if let t { track.discTotal = t }
        case "WM/PUBLISHER": track.recordLabel = strVal
        case "WM/ISRC": track.isrc = strVal
        case "WM/BEATS PER MINUTE", "WM/BEATSPERMINUTE":
            if let bpm = Int(strVal) { track.bpm = bpm }
        case "WM/INITIALKEY": track.musicalKey = strVal
        case "WM/CONTENTGROUPDESCRIPTION": track.grouping = strVal
        case "WM/LYRICS": track.lyricsPlain = strVal
        case "WM/MOOD": TagParseHelpers.appendUnique(strVal, to: &track.moods)
        case "WM/SHAREDUSERRATING":
            if let r = Int(strVal) {
                // WMP 0..99 scale (1=1*, 25=2*, 50=3*, 75=4*, 99=5*)
                let mapped: Int
                switch r {
                case 0: mapped = 0
                case 1...12: mapped = 20
                case 13...37: mapped = 40
                case 38...62: mapped = 60
                case 63...87: mapped = 80
                default: mapped = 100
                }
                track.rating = mapped
            }
        case "REPLAYGAIN_TRACK_GAIN": track.replayGainTrackDb = TagParseHelpers.parseReplayGainDb(strVal)
        case "REPLAYGAIN_TRACK_PEAK": track.replayGainTrackPeak = Double(strVal)
        case "REPLAYGAIN_ALBUM_GAIN": track.replayGainAlbumDb = TagParseHelpers.parseReplayGainDb(strVal)
        case "REPLAYGAIN_ALBUM_PEAK": track.replayGainAlbumPeak = Double(strVal)
        case "MUSICBRAINZ/TRACK ID": track.musicBrainzRecordingID = strVal
        case "MUSICBRAINZ/ALBUM ID": track.musicBrainzReleaseID = strVal
        case "MUSICBRAINZ/ARTIST ID": track.musicBrainzArtistID = strVal
        default:
            if !upper.hasPrefix("WM/") {
                var arr = track.customFields[name] ?? []
                TagParseHelpers.appendUnique(strVal, to: &arr)
                track.customFields[name] = arr
            }
        }
    }

    private static func parseASFPicture(_ data: Data) -> EmbeddedArtwork? {
        // WM/Picture binary format: picType(1) + dataLen(4 LE) + mime(UTF-16LE NUL) + desc(UTF-16LE NUL) + imageBytes
        guard data.count > 9 else { return nil }
        let picType = data[0]
        let dataLen = Int(readUInt32LE(data, at: 1))
        var p = 5

        func readUTF16Z() -> String {
            let start = p
            while p + 1 < data.count {
                if data[p] == 0 && data[p + 1] == 0 {
                    let s = decodeUTF16LETrimmed(Data(data[start..<p]))
                    p += 2
                    return s
                }
                p += 2
            }
            return ""
        }

        let mime = readUTF16Z()
        let desc = readUTF16Z()
        guard p + dataLen <= data.count, dataLen > 0 else { return nil }
        let img = Data(data[p..<(p + dataLen)])
        let info = ImageInspectHelper.dimensionsAndMime(for: img, fallbackMime: mime.isEmpty ? "image/jpeg" : mime)
        return EmbeddedArtwork(
            kind: ArtworkKind.from(id3PictureType: picType),
            mimeType: info.mime,
            description: desc,
            width: info.width,
            height: info.height,
            data: img
        )
    }

    private static func decodeUTF16LETrimmed(_ data: Data) -> String {
        let raw = String(data: data, encoding: .utf16LittleEndian) ?? ""
        return raw.trimmingCharacters(in: CharacterSet(charactersIn: "\0 \r\n\t"))
    }

    // MARK: - Endian & Overflow-Checked Arithmetic Helpers

    private static func checkedAdd(_ a: Int, _ b: Int) -> Int? {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? nil : sum
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        let i = data.startIndex + offset
        return UInt16(data[i]) | (UInt16(data[i + 1]) << 8)
    }

    private static func readUInt16BE(_ data: Data, at offset: Int) -> UInt16 {
        let i = data.startIndex + offset
        return (UInt16(data[i]) << 8) | UInt16(data[i + 1])
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return UInt32(data[i])
            | (UInt32(data[i + 1]) << 8)
            | (UInt32(data[i + 2]) << 16)
            | (UInt32(data[i + 3]) << 24)
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return (UInt32(data[i]) << 24)
            | (UInt32(data[i + 1]) << 16)
            | (UInt32(data[i + 2]) << 8)
            | UInt32(data[i + 3])
    }

    private static func readUInt64LE(_ data: Data, at offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(data, at: offset))
        let hi = UInt64(readUInt32LE(data, at: offset + 4))
        return (hi << 32) | lo
    }

    private static func readUInt64BE(_ data: Data, at offset: Int) -> UInt64 {
        let hi = UInt64(readUInt32BE(data, at: offset))
        let lo = UInt64(readUInt32BE(data, at: offset + 4))
        return (hi << 32) | lo
    }

    // MARK: - Raw Extended Frame Inspection (WAV / AIFF / DSF / DFF / WMA)

    public static func inspectWAVRawFrames(data: Data) -> [RawTagFrame] {
        guard isWAV(data) else {
            return []
        }

        var frames: [RawTagFrame] = []
        var offset = 12
        while offset + 8 <= data.count {
            let chunkID = String(decoding: data[offset..<(offset + 4)], as: UTF8.self)
            let chunkSize = Int(readUInt32LE(data, at: offset + 4))
            let payloadStart = offset + 8
            guard chunkSize >= 0 && payloadStart + chunkSize <= data.count else { break }
            let payload = chunkID == "data" ? Data() : Data(data[payloadStart..<(payloadStart + chunkSize)])

            if chunkID == "LIST" && payload.count >= 4 && String(decoding: payload[0..<4], as: UTF8.self) == "INFO" {
                frames.append(contentsOf: inspectRIFFInfoRawFrames(Data(payload.dropFirst(4))))
            } else if (chunkID == "id3 " || chunkID == "ID3 ") && payload.count >= 10 {
                frames.append(contentsOf: ID3TagCodec.inspectID3v2RawFrames(data: payload))
            }

            offset = payloadStart + chunkSize + (chunkSize & 1)
        }
        return frames
    }

    private static func inspectRIFFInfoRawFrames(_ data: Data) -> [RawTagFrame] {
        var frames: [RawTagFrame] = []
        var offset = 0
        while offset + 8 <= data.count {
            let id = String(decoding: data[offset..<(offset + 4)], as: UTF8.self)
            let sz = Int(readUInt32LE(data, at: offset + 4))
            let start = offset + 8
            guard sz >= 0 && start + sz <= data.count else { break }
            let raw = data[start..<(start + sz)]
            let trimmedBytes = raw.prefix { $0 != 0 }
            let text = decodeText(Data(trimmedBytes), legacyEncoding: .windowsCP1252)
            frames.append(RawTagFrame(
                container: .riffInfo,
                frameID: id,
                value: text,
                byteSize: 8 + sz
            ))
            offset = start + sz + (sz & 1)
        }
        return frames
    }

    public static func inspectAIFFRawFrames(data: Data) -> [RawTagFrame] {
        guard data.count >= 12,
              String(decoding: data[0..<4], as: UTF8.self) == "FORM" else {
            return []
        }

        var frames: [RawTagFrame] = []
        var offset = 12
        while offset + 8 <= data.count {
            let chunkID = String(decoding: data[offset..<(offset + 4)], as: UTF8.self)
            let chunkSize = Int(readUInt32BE(data, at: offset + 4))
            let payloadStart = offset + 8
            guard chunkSize >= 0 && payloadStart + chunkSize <= data.count else { break }
            let payload = chunkID == "SSND" ? Data() : Data(data[payloadStart..<(payloadStart + chunkSize)])

            switch chunkID {
            case "NAME", "AUTH", "(c) ", "ANNO":
                let text = decodeText(payload, legacyEncoding: .macOSRoman)
                frames.append(RawTagFrame(
                    container: .riffInfo,
                    frameID: chunkID.trimmingCharacters(in: .whitespaces),
                    value: text,
                    byteSize: 8 + chunkSize
                ))
            case "ID3 ", "id3 ":
                if payload.count >= 10 {
                    frames.append(contentsOf: ID3TagCodec.inspectID3v2RawFrames(data: payload))
                }
            default:
                break
            }

            offset = payloadStart + chunkSize + (chunkSize & 1)
        }
        return frames
    }

    public static func inspectDSFRawFrames(data: Data) -> [RawTagFrame] {
        guard data.count >= 28,
              String(decoding: data[0..<4], as: UTF8.self) == "DSD " else {
            return []
        }
        guard let metadataPointer = Int(exactly: readUInt64LE(data, at: 20)),
              metadataPointer > 0,
              let headerEnd = checkedAdd(metadataPointer, 10),
              headerEnd <= data.count else { return [] }
        let id3Slice = Data(data[metadataPointer..<data.count])
        return ID3TagCodec.inspectID3v2RawFrames(data: id3Slice, containerOverride: .dsfId3)
    }

    public static func inspectDFFRawFrames(data: Data) -> [RawTagFrame] {
        guard data.count >= 16,
              String(decoding: data[0..<4], as: UTF8.self) == "FRM8",
              String(decoding: data[12..<16], as: UTF8.self) == "DSD " else {
            return []
        }

        var frames: [RawTagFrame] = []
        var offset = 16
        while offset + 12 <= data.count {
            let chunkID = String(decoding: data[offset..<(offset + 4)], as: UTF8.self)
            let payloadStart = offset + 12
            guard let chunkSize = Int(exactly: readUInt64BE(data, at: offset + 4)),
                  let payloadEnd = checkedAdd(payloadStart, chunkSize),
                  let nextOffset = checkedAdd(payloadEnd, chunkSize & 1),
                  payloadEnd <= data.count else { break }

            if chunkID == "DIIN" {
                var dOff = payloadStart
                while dOff + 12 <= payloadEnd {
                    let subID = String(decoding: data[dOff..<(dOff + 4)], as: UTF8.self)
                    let subStart = dOff + 12
                    guard let subSize = Int(exactly: readUInt64BE(data, at: dOff + 4)),
                          subSize >= 4,
                          let subEnd = checkedAdd(subStart, subSize),
                          let nextDOff = checkedAdd(subEnd, subSize & 1),
                          subEnd <= payloadEnd else { break }
                    if let strLen = Int(exactly: readUInt32BE(data, at: subStart)),
                       let strStart = checkedAdd(subStart, 4),
                       let strEnd = checkedAdd(strStart, strLen),
                       strEnd <= subEnd {
                        let s = decodeText(Data(data[strStart..<strEnd]), legacyEncoding: .isoLatin1)
                        frames.append(RawTagFrame(
                            container: .dff,
                            frameID: subID,
                            value: s,
                            byteSize: 12 + subSize
                        ))
                    }
                    dOff = nextDOff
                }
            } else if (chunkID == "ID3 " || chunkID == "id3 ") && chunkSize >= 10 {
                frames.append(contentsOf: ID3TagCodec.inspectID3v2RawFrames(data: Data(data[payloadStart..<payloadEnd])))
            }

            offset = nextOffset
        }
        return frames
    }

    public static func inspectWMARawFrames(data: Data) -> [RawTagFrame] {
        guard data.count >= 30, data[0..<16] == guidHeaderObject else { return [] }
        guard let headerSize = Int(exactly: readUInt64LE(data, at: 16)) else { return [] }
        let objectCount = Int(readUInt32LE(data, at: 24))
        let headerEnd = min(data.count, headerSize)

        var frames: [RawTagFrame] = []
        var offset = 30
        var parsedObjects = 0

        func formatASFValue(name: String, type: UInt16, bytes: Data) -> String {
            if name.uppercased() == "WM/PICTURE" && type == 1, let art = parseASFPicture(bytes) {
                return "\(art.mimeType) (\(art.width)x\(art.height), \(art.data.count) bytes)"
            }
            switch type {
            case 0: return decodeUTF16LETrimmed(bytes)
            case 2:
                let b = bytes.count >= 4 ? readUInt32LE(bytes, at: 0) : UInt32(bytes.first ?? 0)
                return b != 0 ? "true" : "false"
            case 3: return bytes.count >= 4 ? "\(readUInt32LE(bytes, at: 0))" : ""
            case 4: return bytes.count >= 8 ? "\(readUInt64LE(bytes, at: 0))" : ""
            case 5: return bytes.count >= 2 ? "\(readUInt16LE(bytes, at: 0))" : ""
            default: return "<binary \(bytes.count) bytes>"
            }
        }

        while parsedObjects < objectCount && offset + 24 <= headerEnd {
            let guid = Data(data[offset..<(offset + 16)])
            guard let objSize = Int(exactly: readUInt64LE(data, at: offset + 16)),
                  objSize >= 24,
                  let objEnd = checkedAdd(offset, objSize),
                  objEnd <= headerEnd else { break }
            let payload = Data(data[(offset + 24)..<objEnd])

            if guid == guidContentDescription && payload.count >= 10 {
                let lens = [
                    ("Title", Int(readUInt16LE(payload, at: 0))),
                    ("Author", Int(readUInt16LE(payload, at: 2))),
                    ("Copyright", Int(readUInt16LE(payload, at: 4))),
                    ("Description", Int(readUInt16LE(payload, at: 6))),
                    ("Rating", Int(readUInt16LE(payload, at: 8)))
                ]
                var p = 10
                for (field, len) in lens {
                    if len > 0 && p + len <= payload.count {
                        let s = decodeUTF16LETrimmed(Data(payload[p..<(p + len)]))
                        if !s.isEmpty {
                            frames.append(RawTagFrame(container: .asf, frameID: field, value: s, byteSize: len))
                        }
                    }
                    p += max(0, len)
                }
            } else if guid == guidExtendedContent && payload.count >= 2 {
                let count = Int(readUInt16LE(payload, at: 0))
                var p = 2
                for _ in 0..<count {
                    guard p + 2 <= payload.count else { break }
                    let nameLen = Int(readUInt16LE(payload, at: p))
                    p += 2
                    guard p + nameLen + 4 <= payload.count else { break }
                    let name = decodeUTF16LETrimmed(Data(payload[p..<(p + nameLen)]))
                    p += nameLen
                    let valType = readUInt16LE(payload, at: p)
                    let valLen = Int(readUInt16LE(payload, at: p + 2))
                    p += 4
                    guard p + valLen <= payload.count else { break }
                    let valBytes = Data(payload[p..<(p + valLen)])
                    p += valLen
                    frames.append(RawTagFrame(
                        container: .asf,
                        frameID: name,
                        value: formatASFValue(name: name, type: valType, bytes: valBytes),
                        byteSize: 6 + nameLen + valLen
                    ))
                }
            } else if guid == guidHeaderExtension && payload.count >= 22 {
                let extDataSize = Int(readUInt32LE(payload, at: 18))
                var eOff = 22
                let eEnd = min(payload.count, 22 + extDataSize)
                while eOff + 24 <= eEnd {
                    let subGuid = Data(payload[eOff..<(eOff + 16)])
                    guard let subSize = Int(exactly: readUInt64LE(payload, at: eOff + 16)),
                          subSize >= 24,
                          let subEnd = checkedAdd(eOff, subSize),
                          subEnd <= eEnd else { break }
                    if subGuid == guidMetadataLibrary {
                        let lib = Data(payload[(eOff + 24)..<subEnd])
                        if lib.count >= 2 {
                            let cnt = Int(readUInt16LE(lib, at: 0))
                            var lp = 2
                            for _ in 0..<cnt {
                                guard lp + 12 <= lib.count else { break }
                                let nLen = Int(readUInt16LE(lib, at: lp + 4))
                                let vType = readUInt16LE(lib, at: lp + 6)
                                let vLen = Int(readUInt32LE(lib, at: lp + 8))
                                lp += 12
                                guard lp + nLen + vLen <= lib.count else { break }
                                let name = decodeUTF16LETrimmed(Data(lib[lp..<(lp + nLen)]))
                                lp += nLen
                                let vBytes = Data(lib[lp..<(lp + vLen)])
                                lp += vLen
                                frames.append(RawTagFrame(
                                    container: .asf,
                                    frameID: name,
                                    value: formatASFValue(name: name, type: vType, bytes: vBytes),
                                    byteSize: 12 + nLen + vLen
                                ))
                            }
                        }
                    }
                    eOff += subSize
                }
            }

            offset += objSize
            parsedObjects += 1
        }

        return frames
    }
}
