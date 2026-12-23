import AudioToolbox
import Foundation
final class Patched { let fd: Int32; let size: Int64; let at: Int64; let max: (UInt8, UInt8)
  init(_ p: String) { fd = open(p, O_RDONLY); var s = stat(); fstat(fd, &s); size = s.st_size; var b = [UInt8](repeating: 0, count: 42); pread(fd, &b, 42, 0); at = 8; max = (b[10], b[11]) } }
func openPatched(_ p: String) -> (AudioFileID?, OSStatus, Patched) { if getenv("PLAIN") != nil { var af: AudioFileID?; let st = AudioFileOpenURL(URL(fileURLWithPath: p) as CFURL, .readPermission, kAudioFileFLACType, &af); return (af, st, Patched(p)) }
  let c = Patched(p); var af: AudioFileID?
  let st = AudioFileOpenWithCallbacks(Unmanaged.passUnretained(c).toOpaque(), { d, pos, n, buf, got in
    let c = Unmanaged<Patched>.fromOpaque(d).takeUnretainedValue(); let r = pread(c.fd, buf, Int(n), off_t(pos)); if r < 0 { got.pointee = 0; return -1 }; got.pointee = UInt32(r)
    let q = buf.assumingMemoryBound(to: UInt8.self); for (i, v) in [(c.at, c.max.0), (c.at + 1, c.max.1)] where i >= pos && i < pos + Int64(r) { q[Int(i - pos)] = v }
    return r == 0 && n > 0 ? kAudioFileEndOfFileError : noErr }, nil, { d in Unmanaged<Patched>.fromOpaque(d).takeUnretainedValue().size }, nil, kAudioFileFLACType, &af)
  return (af, st, c) }
for p in CommandLine.arguments.dropFirst() {
  let (af, st, c) = openPatched(p); guard let af else { print(p, "open", st); continue }
  var ext: ExtAudioFileRef?; ExtAudioFileWrapAudioFileID(af, false, &ext); var f = AudioStreamBasicDescription(); var n = UInt32(40); ExtAudioFileGetProperty(ext!, kExtAudioFileProperty_FileDataFormat, &n, &f)
  var o = AudioStreamBasicDescription(mSampleRate: f.mSampleRate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
  let s = ExtAudioFileSetProperty(ext!, kExtAudioFileProperty_ClientDataFormat, 40, &o); var len: Int64 = 0; n = 8; ExtAudioFileGetProperty(ext!, kExtAudioFileProperty_FileLengthFrames, &n, &len)
  func read(_ want: Int) -> ([Float], OSStatus) { var out: [Float] = []; var last: OSStatus = 0; while out.count / 2 < want { var b = [Float](repeating: 0, count: 8192); var k = UInt32(min(4096, want - out.count / 2)); let r = b.withUnsafeMutableBytes { q -> OSStatus in var l = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(q.count), mData: q.baseAddress)); return ExtAudioFileRead(ext!, &k, &l) }; last = r; if r != 0 || k == 0 { break }; out += b[0..<Int(k) * 2] }; return (out, last) }
  let (all, e) = read(Int.max / 4); print(p, "set", s, "fpp", f.mFramesPerPacket, "len", len, "read", all.count / 2, "err", e)
  for at in all.isEmpty ? [] : [1000, 100_000, len / 2, len - 5000] as [Int64] where at > 0 && at < len { let q = ExtAudioFileSeek(ext!, at); let (x, _) = read(2000); if all.count <= Int(at) * 2 + x.count { print("   short", at); continue }; let a = Array(all[Int(at) * 2..<Int(at) * 2 + x.count]); var d: Float = 0; for i in 0..<min(a.count, x.count) { d = max(d, abs(a[i] - x[i])) }; print("   seek", at, q, "frames", x.count / 2, "difference", d) }
  _ = c }
