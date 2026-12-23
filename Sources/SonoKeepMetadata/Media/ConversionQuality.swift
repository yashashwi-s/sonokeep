import AudioToolbox
import Foundation

/// Quality settings for changing the sample rate or bit depth of a file.
///
/// Apple's defaults are made for speed. Measured on a 96 kHz file converted to 44.1 kHz, they fold a 24 kHz tone back
/// to 20.1 kHz at -24 dB and make 20 kHz 6 dB quieter. With these settings both errors are below -150 dB.
public enum ConversionQuality {
    /// Call after the client format is set: the file has no converter before that.
    ///
    /// - Parameter dither: Adds the faint noise that keeps quiet passages free of distortion when a result has to be
    ///   rounded to 16 bits. Leave it off when the samples are only copied, so the copy stays bit for bit the same.
    public static func useBest(for file: ExtAudioFileRef, dither: Bool) {
        guard let converter = converter(of: file) else { return }
        // Both are refused when the sample rate stays the same, and then they aren't needed.
        set(kAudioConverterSampleRateConverterComplexity, to: kAudioConverterSampleRateConverterComplexity_Mastering, on: converter)
        set(kAudioConverterSampleRateConverterQuality, to: kAudioConverterQuality_Max, on: converter)
        #if os(macOS)
        if dither { set(kAudioConverterPropertyDithering, to: UInt32(kDitherAlgorithm_TPDF), on: converter) }
        #endif
        applyConverterChanges(to: file)
    }

    /// Sets the bitrate of an AAC file to the nearest one the encoder offers. Call after the client format is set.
    public static func setAACBitrate(_ kbps: Int, for file: ExtAudioFileRef) {
        guard let converter = converter(of: file) else { return }
        set(kAudioConverterCodecQuality, to: kAudioConverterQuality_Max, on: converter)

        let wanted = Double(max(64, min(512, kbps)) * 1000)
        var chosen = wanted
        var size: UInt32 = 0
        if AudioConverterGetPropertyInfo(converter, kAudioConverterApplicableEncodeBitRates, &size, nil) == noErr,
           size >= UInt32(MemoryLayout<AudioValueRange>.size) {
            var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
            if AudioConverterGetProperty(converter, kAudioConverterApplicableEncodeBitRates, &size, &ranges) == noErr {
                chosen = ranges
                    .map { min($0.mMaximum, max($0.mMinimum, wanted)) }
                    .min { abs($0 - wanted) < abs($1 - wanted) } ?? wanted
            }
        }
        set(kAudioConverterEncodeBitRate, to: UInt32(clamped: chosen.rounded()), on: converter)
        applyConverterChanges(to: file)
    }

    private static func converter(of file: ExtAudioFileRef) -> AudioConverterRef? {
        var converter: AudioConverterRef?
        var size = UInt32(MemoryLayout<AudioConverterRef?>.size)
        guard ExtAudioFileGetProperty(file, kExtAudioFileProperty_AudioConverter, &size, &converter) == noErr else { return nil }
        return converter
    }

    private static func set(_ property: AudioConverterPropertyID, to value: UInt32, on converter: AudioConverterRef) {
        var value = value
        _ = AudioConverterSetProperty(converter, property, UInt32(MemoryLayout<UInt32>.size), &value)
    }

    /// The file keeps its own copy of the settings and has to be told that they changed (Apple QA1479).
    private static func applyConverterChanges(to file: ExtAudioFileRef) {
        var none: UnsafeRawPointer?
        _ = ExtAudioFileSetProperty(
            file, kExtAudioFileProperty_ConverterConfig, UInt32(MemoryLayout<UnsafeRawPointer?>.size), &none
        )
    }
}
