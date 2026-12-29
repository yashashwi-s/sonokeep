import Foundation
import SonoKeepCore

/// Loads of a song file what its tag reader looks at: the tags, the pictures and the sizes, not the sound. A lossless
/// album on a network drive is then a few hundred kilobytes to read instead of all of it.
///
/// The result is as long as the file and holds zeros where nothing was loaded. Nothing in it points at the file, so a song
/// that is cut or taken away meanwhile cannot end the app, as it can with a mapped file.
struct SongFileBytes {
    /// Files up to this size are read at once.
    static let smallFile = 256 * 1024
    private static let blockSize = 64 * 1024
    /// Not held in memory above this size when the layout is not known.
    private static let largestFullRead = 64 * 1024 * 1024

    private struct Changed: Error {}

    private let descriptor: Int32
    private let size: Int
    private let bytes: UnsafeMutableRawPointer
    private var isLoaded: [Bool]
    private let onRead: ((_ count: Int) -> Void)?

    /// The bytes of `url` for `MetadataIO.readTrack`. For tests, `gapByte` fills what was not loaded, and `onRead` hears
    /// the size of each read.
    static func load(_ url: URL, gapByte: UInt8 = 0, onRead: ((_ count: Int) -> Void)? = nil) throws -> Data {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        // Let Foundation word the error.
        guard descriptor >= 0 else { return try Data(contentsOf: url) }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else {
            return try Data(contentsOf: url)
        }
        let size = Int(info.st_size)
        let isSmall = size <= smallFile
        // Pages of mapped memory that nobody writes to cost nothing.
        let memory = isSmall ? malloc(size) : mmap(nil, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0)
        guard let bytes = memory, bytes != MAP_FAILED else { return try whole(url) }
        func release() { if isSmall { free(bytes) } else { munmap(bytes, size) } }

        var file = SongFileBytes(
            descriptor: descriptor, size: size, bytes: bytes,
            isLoaded: Array(repeating: false, count: (size + blockSize - 1) / blockSize),
            onRead: onRead
        )
        do {
            if try isSmall || !file.loadKnownLayout() {
                guard size <= largestFullRead else {
                    release()
                    return try whole(url)
                }
                try file.need(0, size)
            }
        } catch is Changed {
            // Another app is writing the file right now. Take it as it is at this moment.
            release()
            return try Data(contentsOf: url)
        } catch {
            release()
            throw error
        }
        if gapByte != 0 { file.fillGaps(with: gapByte) }
        // Not before everything is loaded: a very short Data is a copy and lets go of the memory at once.
        return Data(bytesNoCopy: bytes, count: size, deallocator: .custom { pointer, count in
            if isSmall { free(pointer) } else { munmap(pointer, count) }
        })
    }

    /// Files up to this size are held in memory by `whole`.
    static let largestInMemory = 16 * 1024 * 1024

    /// All bytes of `url`, for the places that need the sound too. A mapped file ends the app when another program cuts it,
    /// so a large one is mapped from a private copy that nobody else knows. On an APFS drive the copy takes no time and no
    /// space. It is gone from the folder at once and from the drive as soon as the data is no longer used.
    static func whole(_ url: URL) throws -> Data {
        // A link would only be copied as a link.
        let file = url.resolvingSymlinksInPath()
        var info = stat()
        guard stat(file.path, &info) == 0, info.st_size > largestInMemory else { return try Data(contentsOf: url) }
        let fm = FileManager.default
        var folder = fm.temporaryDirectory
        var ownFolder: URL?
        #if canImport(Darwin)
        // Copies without cost only work on the same drive. Other drives are copied to the one of the app.
        if (try? file.resourceValues(forKeys: [.volumeSupportsFileCloningKey]).volumeSupportsFileCloning) == true,
           let own = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: file, create: true) {
            folder = own
            ownFolder = own
        }
        #endif
        let copy = folder.appendingPathComponent("SonoKeep-\(UUID().uuidString).copy")
        defer {
            // The copy of a locked song is locked too.
            #if canImport(Darwin)
            _ = chflags(copy.path, 0)
            #endif
            unlink(copy.path)
            if let ownFolder { try? fm.removeItem(at: ownFolder) }
        }
        guard (try? fm.copyItem(at: file, to: copy)) != nil, let data = try? Data(contentsOf: copy, options: .alwaysMapped) else {
            return try Data(contentsOf: url)
        }
        return data
    }

    /// Writes `head` and then everything of `source` from `offset` on to the new file `target`, in pieces.
    static func write(_ head: Data, andRestOf source: URL, from offset: Int, to target: URL) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        try head.write(to: target)
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        try output.seekToEnd()
        try input.seek(toOffset: UInt64(offset))
        while true {
            let isAtEnd = try autoreleasepool {
                guard let piece = try input.read(upToCount: 1024 * 1024), !piece.isEmpty else { return true }
                try output.write(contentsOf: piece)
                return false
            }
            if isAtEnd { return }
        }
    }

    /// Loads the bytes from `start` up to `end`, as far as the file has them.
    private mutating func need(_ start: Int, _ end: Int) throws {
        let end = min(end, size)
        guard start >= 0, start < end else { return }
        var block = start / Self.blockSize
        let lastBlock = (end - 1) / Self.blockSize
        while block <= lastBlock {
            guard !isLoaded[block] else { block += 1; continue }
            var next = block
            while next <= lastBlock, !isLoaded[next] { isLoaded[next] = true; next += 1 }
            var position = block * Self.blockSize
            let stop = min(size, next * Self.blockSize)
            while position < stop {
                let count = pread(descriptor, bytes + position, stop - position, off_t(position))
                if count < 0 && errno == EINTR { continue }
                if count < 0 { throw SonoKeepError.corruptFile(String(cString: strerror(errno))) }
                if count == 0 { throw Changed() }
                onRead?(count)
                position += count
            }
            block = next
        }
    }

    /// Reads a few bytes and not the whole blocks around them. They do not count as loaded.
    private func peek(_ range: Range<Int>) throws {
        guard isLoaded[(range.lowerBound / Self.blockSize)...((range.upperBound - 1) / Self.blockSize)].contains(false) else { return }
        var position = range.lowerBound
        while position < range.upperBound {
            let count = pread(descriptor, bytes + position, range.upperBound - position, off_t(position))
            if count < 0 && errno == EINTR { continue }
            if count < 0 { throw SonoKeepError.corruptFile(String(cString: strerror(errno))) }
            if count == 0 { throw Changed() }
            onRead?(count)
            position += count
        }
    }

    private func fillGaps(with value: UInt8) {
        for block in isLoaded.indices where !isLoaded[block] {
            let start = block * Self.blockSize
            memset(bytes + start, Int32(value), min(Self.blockSize, size - start))
        }
    }

    private func byte(_ position: Int) -> UInt8 { bytes.load(fromByteOffset: position, as: UInt8.self) }

    private func number(_ position: Int, bytes count: Int, littleEndian: Bool = false) -> UInt64 {
        (0..<count).reduce(0) { $0 << 8 | UInt64(byte(position + (littleEndian ? count - 1 - $1 : $1))) }
    }

    private func isText(_ text: StaticString, at position: Int) -> Bool {
        position + text.utf8CodeUnitCount <= size && memcmp(bytes + position, text.utf8Start, text.utf8CodeUnitCount) == 0
    }

    // MARK: - Where the tags are

    /// Each branch takes the steps of the reader for that format. False when the kind of file is not certain, or when its
    /// reader looks at all of it: then everything is needed.
    private mutating func loadKnownLayout() throws -> Bool {
        try need(0, Self.blockSize)
        if isText("fLaC", at: 0) { return try loadFLAC(from: 0) }
        if isText("RIFF", at: 0) || isText("RF64", at: 0) || isText("BW64", at: 0) {
            guard isText("WAVE", at: 8) else { return false }
            return try loadChunks(sound: ["data"], from: 12, sizeBytes: 4, littleEndian: true)
        }
        if isText("FORM", at: 0) {
            guard isText("AIFF", at: 8) || isText("AIFC", at: 8) else { return false }
            return try loadChunks(sound: ["SSND"], from: 12, sizeBytes: 4)
        }
        if isText("FRM8", at: 0) {
            guard isText("DSD ", at: 12) else { return false }
            return try loadChunks(sound: ["DSD ", "DST "], from: 16, sizeBytes: 8)
        }
        if isText("DSD ", at: 0) { return try loadDSF() }
        if isText("wvpk", at: 0) {
            try need(0, 8 + Int(number(4, bytes: 4, littleEndian: true)))
            guard try loadTagsAtEnd() else { return false }
            // Without a length in the first block the last one has to tell it.
            if size >= 32, number(12, bytes: 4) == 0xFFFF_FFFF || number(12, bytes: 4) == 0 {
                let end = APEv2Codec.soundEnd(in: Data(bytesNoCopy: bytes, count: size, deallocator: .none))
                try need(max(0, end - APEv2Codec.lastBlockSearch), end)
            }
            return true
        }
        if isText("MAC ", at: 0) {
            let header = Int(number(8, bytes: 4, littleEndian: true))
            try need(header, header + 24)
            return try loadTagsAtEnd()
        }
        if isText("ftyp", at: 4) { return try loadMP4() }
        if isText("moov", at: 4) || isText("mdat", at: 4) || isText("free", at: 4) || isText("wide", at: 4) {
            guard try loadMP4() else { return false }
            return detectedFormat() == .aac
        }
        if isText("ID3", at: 0) || (byte(0) == 0xFF && byte(1) & 0xE0 == 0xE0) { return try loadMP3() }
        return false
    }

    private mutating func loadFLAC(from start: Int) throws -> Bool {
        var position = start + 4
        while position + 4 <= size {
            try need(position, position + 4)
            let isLast = byte(position) & 0x80 != 0
            position += 4 + Int(number(position + 1, bytes: 3))
            guard position <= size else { return false }
            try need(start, position)
            if isLast { break }
        }
        try need(position, position + 16)
        // Without a length in the header the last frame has to tell it.
        if start + 26 <= size, byte(start + 4) & 0x7F == 0, number(start + 18, bytes: 8) & 0xF_FFFF_FFFF == 0 {
            try need(max(0, size - FLACVorbisCodec.lastFrameSearch), size)
        }
        return true
    }

    private mutating func loadChunks(sound: Set<String>, from start: Int, sizeBytes: Int, littleEndian: Bool = false) throws -> Bool {
        var position = start
        var largeSoundSize: UInt64?
        while position + 4 + sizeBytes <= size {
            try need(position, position + 4 + sizeBytes)
            let name = String(decoding: UnsafeRawBufferPointer(start: bytes + position, count: 4), as: UTF8.self)
            var length = number(position + 4, bytes: sizeBytes, littleEndian: littleEndian)
            position += 4 + sizeBytes
            // Files over 4 GB have the length of the sound in a chunk before it.
            if littleEndian, name == "data", length == 0xFFFF_FFFF, let largeSoundSize { length = largeSoundSize }
            // Cut off or of unknown length: rare enough to read all of it, as there can be tags anywhere behind.
            guard length <= UInt64(size - position) else { return false }
            // The sound of a compressed DFF file begins with its length.
            try need(position, position + (sound.contains(name) ? 32 : Int(length)))
            if littleEndian, name == "ds64", length >= 16 { largeSoundSize = number(position + 8, bytes: 8, littleEndian: true) }
            position += Int(length) + Int(length & 1)
        }
        return true
    }

    private mutating func loadDSF() throws -> Bool {
        let format = number(4, bytes: 8, littleEndian: true)
        let tags = number(20, bytes: 8, littleEndian: true)
        guard format <= 1024, tags <= UInt64(size) else { return false }
        let formatSize = number(Int(format) + 4, bytes: 8, littleEndian: true)
        guard formatSize <= 1024 else { return false }
        if tags > 0 { try need(Int(tags), size) }
        return true
    }

    private mutating func loadMP4() throws -> Bool {
        var position = 0
        while position + 8 <= size {
            try need(position, position + 16)
            let shortLength = number(position, bytes: 4)
            guard shortLength != 1 || position + 16 <= size else { return false }
            let length = shortLength == 1 ? number(position + 8, bytes: 8) : shortLength
            guard length >= 8, length <= UInt64(size - position) else { return false }
            if !isText("mdat", at: position + 4) && !isText("free", at: position + 4) {
                try need(position, position + Int(length))
            }
            position += Int(length)
        }
        return true
    }

    private mutating func loadMP3() throws -> Bool {
        var sound = 0
        while sound + 10 <= size {
            try need(sound, sound + 10)
            guard isText("ID3", at: sound) else { break }
            let length = (6..<10).reduce(0) { $0 << 7 | Int(byte(sound + $1) & 0x7F) }
            let next = sound + 10 + length + (byte(sound + 5) & 0x10 != 0 ? 10 : 0)
            guard next <= size else { return false }
            sound = next
        }
        // The first frame is searched for in 64 KB, and the two after it have to fit it.
        try need(0, sound + 80 * 1024)
        let isFLAC = isText("fLaC", at: sound)
        guard try isFLAC ? loadFLAC(from: sound) : loadTagsAtEnd() else { return false }
        // Without music here the name of the file decides what it is, and so who reads it.
        guard detectedFormat() == (isFLAC ? .flac : .mp3) else { return false }
        return try isFLAC || !hasUnknownLength(from: sound)
    }

    /// Whether an MP3 does not say how long it is and changes its bitrate: only all of its frames tell the length.
    private mutating func hasUnknownLength(from sound: Int) throws -> Bool {
        let all = Data(bytesNoCopy: bytes, count: size, deallocator: .none)
        let end = ID3TagCodec.locateMP3TagRegions(in: all).trailingStart
        guard sound < end else { return false }
        let stream = ID3TagCodec.inspectMPEGStream(data: all, audioStart: sound, audioEnd: end, countsFrames: false)
        guard stream.lengthIsEstimated else { return false }
        for place in ID3TagCodec.bitratePlaces(from: stream.firstFrameOffset, to: end) { try peek(place) }
        return ID3TagCodec.bitrateVaries(in: all, from: stream.firstFrameOffset, to: end)
    }

    private func detectedFormat() -> AudioFormat? {
        MetadataIO.detectMagicFormat(data: Data(bytesNoCopy: bytes, count: size, deallocator: .none))
    }

    /// An APE tag, with an ID3v1 tag behind it or not.
    private mutating func loadTagsAtEnd() throws -> Bool {
        try need(size - Self.blockSize / 2, size)
        for end in [size, size - 128] where isText("APETAGEX", at: end - 32) {
            let length = Int(number(end - 20, bytes: 4, littleEndian: true))
            try need(max(0, end - length - 32), end)
        }
        return true
    }
}
