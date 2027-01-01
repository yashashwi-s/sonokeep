import AudioToolbox
import Foundation

/// Core Audio hands over surround channels in the order the file stores them, and AAC and Apple Lossless
/// store the centre first. The app works in one order everywhere:
/// 3 channels: L R C. 4: L R Ls Rs. 5: L R C Ls Rs. 6: L R C LFE Ls Rs. 7: adds Cs. 8: adds Lrs Rrs.
///
/// An order lists, for each output slot, the input channel that belongs there.
public enum SurroundChannelOrder {

    /// The order that puts the channels of an open file into the app's order, or nil if nothing has to move.
    public static func toStandard(for file: ExtAudioFileRef, channels: Int) -> [Int]? {
        guard channels > 2, let labels = labels(of: file), labels.count == channels else { return nil }
        return toStandard(labels: labels)
    }

    /// Nil when the channels already are in order, or when the layout is one the app has no order for.
    static func toStandard(labels: [AudioChannelLabel]) -> [Int]? {
        let hasWidePair = labels.contains(kAudioChannelLabel_LeftCenter) || labels.contains(kAudioChannelLabel_LeftWide)
        let ranks = labels.compactMap { rank(of: $0, hasWidePair: hasWidePair) }
        guard ranks.count == labels.count, Set(ranks).count == ranks.count else { return nil }

        let order = ranks.indices.sorted { ranks[$0] < ranks[$1] }
        let sorted = order.map { ranks[$0] }
        func isPair(at index: Int) -> Bool {
            sorted[index] >= 4 && sorted[index] < rearCentre && sorted[index] % 2 == 0 && sorted[index + 1] == sorted[index] + 1
        }
        let isKnown: Bool
        switch sorted.count {
        case 3: isKnown = sorted == [0, 1, 2]
        case 5: isKnown = sorted.starts(with: [0, 1, 2]) && isPair(at: 3)
        case 6: isKnown = sorted.starts(with: [0, 1, 2, 3]) && isPair(at: 4)
        case 7: isKnown = sorted.starts(with: [0, 1, 2, 3]) && isPair(at: 4) && sorted[6] == rearCentre
        case 8: isKnown = sorted.starts(with: [0, 1, 2, 3]) && isPair(at: 4) && isPair(at: 6)
        default: isKnown = false
        }
        return isKnown && order != Array(order.indices) ? order : nil
    }

    /// For samples in the order of a WAVE file. `speakers` is its channel mask; a file without one is taken for 6.1 or 7.1.
    static func toStandard(waveSpeakers speakers: UInt32, channels: Int) -> [Int]? {
        let known = speakers.nonzeroBitCount == channels ? speakers : channels == 7 ? 0x70F : channels == 8 ? 0x63F : 0
        let labels: [AudioChannelLabel] = [
            kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Center, kAudioChannelLabel_LFEScreen,
            kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RightSurround, kAudioChannelLabel_LeftCenter,
            kAudioChannelLabel_RightCenter, kAudioChannelLabel_CenterSurround, kAudioChannelLabel_LeftSurroundDirect,
            kAudioChannelLabel_RightSurroundDirect,
        ]
        // Of the old layout with five speakers in front, left and right stay left and right.
        guard known >> labels.count == 0, known & 0xC0 == 0 else { return nil }
        return toStandard(labels: labels.indices.filter { known >> $0 & 1 == 1 }.map { labels[$0] })
    }

    /// The order WAV, AIFF and FLAC files need, given channels in the app's order: the speakers behind come before the sides.
    static func toWave(channels: Int) -> [Int]? {
        switch channels {
        case 7: return [0, 1, 2, 3, 6, 4, 5]
        case 8: return [0, 1, 2, 3, 6, 7, 4, 5]
        default: return nil
        }
    }

    /// The order and layout AAC and Apple Lossless files need, given channels in the app's order.
    static func appleCodecLayout(channels: Int) -> (order: [Int], tag: AudioChannelLayoutTag)? {
        switch channels {
        case 3: return ([2, 0, 1], kAudioChannelLayoutTag_MPEG_3_0_B)
        case 5: return ([2, 0, 1, 3, 4], kAudioChannelLayoutTag_MPEG_5_0_D)
        case 6: return ([2, 0, 1, 4, 5, 3], kAudioChannelLayoutTag_MPEG_5_1_D)
        case 7: return ([2, 0, 1, 4, 5, 6, 3], kAudioChannelLayoutTag_AAC_6_1)
        case 8: return ([2, 0, 1, 4, 5, 6, 7, 3], kAudioChannelLayoutTag_MPEG_7_1_B)
        default: return nil
        }
    }

    /// The single order that does `first` and then `second`, or nil if they cancel out.
    static func combined(_ first: [Int]?, then second: [Int]?) -> [Int]? {
        guard let first else { return second }
        guard let second, second.count == first.count else { return first }
        let result = second.map { first[$0] }
        return result == Array(result.indices) ? nil : result
    }

    public static func apply<Sample: BitwiseCopyable>(
        _ order: [Int],
        to samples: UnsafeMutablePointer<Sample>,
        frames: Int
    ) {
        let channels = order.count
        guard frames > 0, channels > 1 else { return }
        withUnsafeTemporaryAllocation(of: Sample.self, capacity: channels) { frame in
            order.withUnsafeBufferPointer { order in
                for index in 0..<frames {
                    let base = samples + index * channels
                    for channel in 0..<channels { frame[channel] = base[order[channel]] }
                    for channel in 0..<channels { base[channel] = frame[channel] }
                }
            }
        }
    }

    // MARK: - Layouts

    private static let rearCentre = 10

    /// Position in the app's order. Files labelled "front wide" are 7.1 files whose encoder used the only
    /// 7.1 layout AAC had, so their wide pair holds the main speakers.
    private static func rank(of label: AudioChannelLabel, hasWidePair: Bool) -> Int? {
        switch label {
        case kAudioChannelLabel_LeftCenter, kAudioChannelLabel_LeftWide: return 0
        case kAudioChannelLabel_RightCenter, kAudioChannelLabel_RightWide: return 1
        case kAudioChannelLabel_Left: return hasWidePair ? 4 : 0
        case kAudioChannelLabel_Right: return hasWidePair ? 5 : 1
        case kAudioChannelLabel_Center: return 2
        case kAudioChannelLabel_LFEScreen: return 3
        case kAudioChannelLabel_LeftSurroundDirect: return 4
        case kAudioChannelLabel_RightSurroundDirect: return 5
        case kAudioChannelLabel_LeftSurround: return 6
        case kAudioChannelLabel_RightSurround: return 7
        case kAudioChannelLabel_RearSurroundLeft: return 8
        case kAudioChannelLabel_RearSurroundRight: return 9
        case kAudioChannelLabel_CenterSurround: return rearCentre
        default: return nil
        }
    }

    private static func labels(of file: ExtAudioFileRef) -> [AudioChannelLabel]? {
        var size: UInt32 = 0
        guard ExtAudioFileGetPropertyInfo(file, kExtAudioFileProperty_FileChannelLayout, &size, nil) == noErr else {
            return nil
        }
        return readLayout(size: size) { ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileChannelLayout, &$0, $1) }
    }

    /// `isExpanded` marks an answer from Core Audio that spells the layout out channel by channel, although it may
    /// still carry the original tag.
    private static func readLayout(
        size: UInt32,
        isExpanded: Bool = false,
        fill: (inout UInt32, UnsafeMutableRawPointer) -> OSStatus
    ) -> [AudioChannelLabel]? {
        guard size >= 12 else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: max(Int(size), MemoryLayout<AudioChannelLayout>.size),
            alignment: MemoryLayout<AudioChannelLayout>.alignment
        )
        defer { raw.deallocate() }
        var filled = size
        guard fill(&filled, raw) == noErr else { return nil }

        let layout = raw.assumingMemoryBound(to: AudioChannelLayout.self)
        var tag = layout.pointee.mChannelLayoutTag
        if isExpanded || tag == kAudioChannelLayoutTag_UseChannelDescriptions {
            let offset = MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions) ?? 12
            let stride = MemoryLayout<AudioChannelDescription>.stride
            let count = min(Int(layout.pointee.mNumberChannelDescriptions), (Int(filled) - offset) / stride)
            return (0..<max(0, count)).map {
                raw.load(fromByteOffset: offset + $0 * stride, as: AudioChannelLabel.self)
            }
        }

        let query: AudioFormatPropertyID
        if tag == kAudioChannelLayoutTag_UseChannelBitmap {
            tag = layout.pointee.mChannelBitmap.rawValue
            query = kAudioFormatProperty_ChannelLayoutForBitmap
        } else {
            query = kAudioFormatProperty_ChannelLayoutForTag
        }
        let specifierSize = UInt32(MemoryLayout<UInt32>.size)
        var expandedSize: UInt32 = 0
        guard tag != 0, AudioFormatGetPropertyInfo(query, specifierSize, &tag, &expandedSize) == noErr else { return nil }
        return readLayout(size: expandedSize, isExpanded: true) {
            AudioFormatGetProperty(query, specifierSize, &tag, &$0, $1)
        }
    }
}
