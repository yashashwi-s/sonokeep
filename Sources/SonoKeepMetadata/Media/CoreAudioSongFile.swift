import AudioToolbox
import Foundation

/// Opens a song for Apple's decoder and closes it again.
///
/// FLAC files name their smallest and largest block in the header. Apple's reader trusts these two numbers, and
/// encoders do not always write them the way it expects. This type corrects three cases:
/// - Blocks of one size, but the header also counts the short last block: Apple refuses to decode the song.
/// - Blocks of one size, but the header names a wrong one (ffmpeg 9.1 names the last block): the song breaks up.
/// - Blocks that really change size: a very small one stops the song, and a jump lands at the wrong place.
///
/// The decoder gets corrected numbers while it reads. The file itself is never changed. Jumps in a file whose blocks
/// change size read forward from the start.
public final class CoreAudioSongFile: @unchecked Sendable {
    public let audioFile: AudioFileID
    public let ext: ExtAudioFileRef
    private let correctedSource: CorrectedFLACSource?
    private let jumpsByReading: Bool
    private let lock = NSLock()
    private var isClosed = false

    private init(audioFile: AudioFileID, ext: ExtAudioFileRef, correctedSource: CorrectedFLACSource?, jumpsByReading: Bool) {
        self.audioFile = audioFile
        self.ext = ext
        self.correctedSource = correctedSource
        self.jumpsByReading = jumpsByReading
    }

    deinit { close() }

    /// - Parameter typeHint: the container found in the file's first bytes, or 0 to let Apple's reader decide.
    public static func open(_ url: URL, typeHint: AudioFileTypeID = 0) -> (song: CoreAudioSongFile?, status: OSStatus) {
        let blocks = FLACBlockSizes.read(at: url)
        var source: CorrectedFLACSource?
        var audioFile: AudioFileID?
        var status: OSStatus
        if let blocks, let correction = blocks.correction,
           let corrected = CorrectedFLACSource(url: url, offset: blocks.offset, smallest: correction.smallest, largest: correction.largest) {
            source = corrected
            status = corrected.open(&audioFile)
        } else {
            status = AudioFileOpenURL(url as CFURL, .readPermission, typeHint, &audioFile)
        }
        guard status == noErr, let audioFile else { return (nil, status == noErr ? kAudioFileUnspecifiedError : status) }
        var ext: ExtAudioFileRef?
        status = ExtAudioFileWrapAudioFileID(audioFile, false, &ext)
        guard status == noErr, let ext else {
            AudioFileClose(audioFile)
            withExtendedLifetime(source) {}
            return (nil, status == noErr ? kAudioFileUnspecifiedError : status)
        }
        return (CoreAudioSongFile(audioFile: audioFile, ext: ext, correctedSource: source, jumpsByReading: blocks?.changesSize ?? false), noErr)
    }

    /// Jumps to a frame. Set the client format first: a file whose blocks change size is read up to the frame.
    public func seek(toFrame frame: Int64) -> OSStatus {
        guard jumpsByReading, frame > 0 else { return ExtAudioFileSeek(ext, frame) }
        var client = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var status = ExtAudioFileGetProperty(ext, kExtAudioFileProperty_ClientDataFormat, &size, &client)
        guard status == noErr, client.mBytesPerFrame > 0, client.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0 else {
            return ExtAudioFileSeek(ext, frame)
        }
        var file = AudioStreamBasicDescription()
        status = ExtAudioFileGetProperty(ext, kExtAudioFileProperty_FileDataFormat, &size, &file)
        guard status == noErr else { return status }
        status = ExtAudioFileSeek(ext, 0)
        guard status == noErr else { return status }
        // The frame counts at the file's own rate, reading counts at the client's.
        let ratio = file.mSampleRate > 0 && client.mSampleRate > 0 ? client.mSampleRate / file.mSampleRate : 1
        let chunk = 32_768
        var remaining = Int64((Double(frame) * ratio).rounded())
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunk * Int(client.mBytesPerFrame), alignment: 16)
        defer { buffer.deallocate() }
        while remaining > 0 {
            var frames = UInt32(min(Int64(chunk), remaining))
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: client.mChannelsPerFrame, mDataByteSize: frames * client.mBytesPerFrame, mData: buffer))
            status = ExtAudioFileRead(ext, &frames, &list)
            guard status == noErr else { return status }
            if frames == 0 { break }
            remaining -= Int64(frames)
        }
        return noErr
    }

    public func close() {
        let first = lock.withLock { let first = !isClosed; isClosed = true; return first }
        guard first else { return }
        ExtAudioFileDispose(ext)
        AudioFileClose(audioFile)
        // Apple's reader may still read while it closes.
        withExtendedLifetime(correctedSource) {}
    }
}

/// The block sizes of a FLAC file that Apple's reader cannot take as they stand in the header.
struct FLACBlockSizes: Equatable {
    /// Where the smallest and the largest block size stand in the file, two bytes each.
    let offset: Int64
    let smallest: UInt16
    let largest: UInt16
    /// Whether the blocks really change size. The frames say so, not the header.
    let changesSize: Bool
    /// The first block's real size.
    let first: UInt16

    /// The two sizes Apple's decoder must see to play the song, or nil when the header can stay as it is.
    var correction: (smallest: UInt16, largest: UInt16)? {
        guard changesSize else { return first >= 16 ? (first, first) : nil }
        // Below 192 samples Apple's reader gives up, although such a block is allowed.
        let limit: UInt16 = 192
        let top = max(largest, first)
        let bottom = smallest < limit && top > limit ? limit : smallest
        return (bottom, top) == (smallest, largest) ? nil : (bottom, top)
    }

    /// Nil for anything but a FLAC file whose block sizes need care. Reads only the few bytes it needs.
    static func read(at url: URL) -> FLACBlockSizes? {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { Darwin.close(descriptor) }
        func bytes(_ count: Int, at position: Int64) -> [UInt8]? {
            var buffer = [UInt8](repeating: 0, count: count)
            return pread(descriptor, &buffer, count, off_t(position)) == count ? buffer : nil
        }
        var start: Int64 = 0
        guard var head = bytes(10, at: 0) else { return nil }
        if head.starts(with: Array("ID3".utf8)) {
            start = 10 + head[6..<10].reduce(Int64(0)) { $0 << 7 | Int64($1 & 0x7F) }
            guard let next = bytes(10, at: start) else { return nil }
            head = next
        }
        guard head.starts(with: Array("fLaC".utf8)), head[4] & 0x7F == 0,
              let sizes = bytes(4, at: start + 8) else { return nil }
        let smallest = UInt16(sizes[0]) << 8 | UInt16(sizes[1])
        let largest = UInt16(sizes[2]) << 8 | UInt16(sizes[3])
        var position = start + 4
        for _ in 0..<512 {
            guard let block = bytes(4, at: position) else { return nil }
            position += 4 + Int64(block[1]) << 16 + Int64(block[2]) << 8 + Int64(block[3])
            guard block[0] & 0x80 != 0 else { continue }
            guard let frame = bytes(16, at: position), frame[0] == 0xFF, frame[1] & 0xFC == 0xF8,
                  let first = blockSize(ofFrame: frame) else { return nil }
            let changesSize = frame[1] & 1 == 1
            if changesSize ? smallest == largest && first <= largest : smallest == first && largest == first { return nil }
            return FLACBlockSizes(offset: start + 8, smallest: smallest, largest: largest, changesSize: changesSize, first: first)
        }
        return nil
    }

    private static func blockSize(ofFrame frame: [UInt8]) -> UInt16? {
        // The block's number has as many bytes as its first byte starts with ones, or a single byte.
        let place = 4 + max(1, (~frame[4]).leadingZeroBitCount)
        guard place + 1 < frame.count else { return nil }
        switch frame[2] >> 4 {
        case 1: return 192
        case let code where (2...5).contains(code): return 576 << (code - 2)
        case 6: return UInt16(frame[place]) + 1
        case 7:
            let size = (UInt16(frame[place]) << 8 | UInt16(frame[place + 1])).addingReportingOverflow(1)
            return size.overflow ? nil : size.partialValue
        case let code where code >= 8: return 256 << (code - 8)
        default: return nil
        }
    }
}

/// Reads the file for Apple's decoder and shows other block sizes than the file names.
private final class CorrectedFLACSource: @unchecked Sendable {
    private let descriptor: Int32
    private let size: Int64
    private let offset: Int64
    private let replacement: [UInt8]

    init?(url: URL, offset: Int64, smallest: UInt16, largest: UInt16) {
        descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            Darwin.close(descriptor)
            return nil
        }
        size = info.st_size
        self.offset = offset
        replacement = [smallest, largest].flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
    }

    deinit { Darwin.close(descriptor) }

    func open(_ audioFile: inout AudioFileID?) -> OSStatus {
        AudioFileOpenWithCallbacks(
            Unmanaged.passUnretained(self).toOpaque(),
            { client, position, count, buffer, actual in
                Unmanaged<CorrectedFLACSource>.fromOpaque(client).takeUnretainedValue()
                    .read(at: position, count: Int(count), into: buffer, actual: actual)
            },
            nil,
            { client in Unmanaged<CorrectedFLACSource>.fromOpaque(client).takeUnretainedValue().size },
            nil,
            kAudioFileFLACType,
            &audioFile
        )
    }

    private func read(at position: Int64, count: Int, into buffer: UnsafeMutableRawPointer, actual: UnsafeMutablePointer<UInt32>) -> OSStatus {
        var done = 0
        while done < count {
            let got = pread(descriptor, buffer + done, count - done, off_t(position) + off_t(done))
            if got < 0 {
                if errno == EINTR { continue }
                actual.pointee = UInt32(done)
                return kAudioFilePositionError
            }
            if got == 0 { break }
            done += got
        }
        for (index, byte) in replacement.enumerated() {
            let place = offset + Int64(index) - position
            if place >= 0, place < Int64(done) { buffer.storeBytes(of: byte, toByteOffset: Int(place), as: UInt8.self) }
        }
        actual.pointee = UInt32(done)
        return done == 0 && count > 0 ? kAudioFileEndOfFileError : noErr
    }
}
