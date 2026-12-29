import Foundation
import SonoKeepCore

/// Input snapshot describing the active playback chain for `SignalPathBuilder`.
public struct SignalPathContext: Sendable {
    public var track: Track
    public var decoderFormat: DecodedAudioFormat?
    public var outputDevice: AudioDeviceInfo?
    public var deviceSettings: PerDeviceAudioSettings?
    public var outputSampleRate: Double
    public var replayGain: ReplayGainComputation
    public var eqActive: Bool
    public var eqDescription: String?
    public var autoEQRouteSummary: String?
    public var headphoneProfileName: String?
    public var audioUnitsActiveCount: Int
    public var audioUnitsLatencyMs: Double
    public var audioUnitsBypassedReason: String?
    public var convolutionName: String?
    public var convolutionLatencyMs: Double
    public var stereoMatrixSummary: String?
    public var crossfeedPreset: CrossfeedPreset
    public var volumeLinear: Float
    public var isExclusiveModeActive: Bool
    public var isDoPActive: Bool
    public var isCrossfading: Bool
    public var isDirectHALOutput: Bool
    public var directHALFormat: AudioHALIntegerFormat?
    public var verifiedHardwareState: AudioHALVerifiedHardwareState?
    public var verifiedHardwareSampleRate: Double?
    public var playbackRate: Double
    public var appliedPitchCents: Double
    public var practiceMode: PracticeDriveMode?
    public var practiceSpeedBypassReason: String?
    public var nightContourSummary: String?
    public var fineDigitalTrimDb: Double
    public var clippingMetrics: ClippingMetrics
    /// Level match of a blind A/B comparison, in dB.
    public var abxGainTrimDb: Double
    /// "Prevent Clipping" is on, so the limiter runs whenever something can raise the level.
    public var limiterEnabled: Bool
    /// The sleep timer is turning the music down.
    public var isSleepFading: Bool

    public init(
        track: Track,
        decoderFormat: DecodedAudioFormat? = nil,
        outputDevice: AudioDeviceInfo? = nil,
        deviceSettings: PerDeviceAudioSettings? = nil,
        outputSampleRate: Double = 44_100,
        replayGain: ReplayGainComputation = .unity,
        eqActive: Bool = false,
        eqDescription: String? = nil,
        autoEQRouteSummary: String? = nil,
        headphoneProfileName: String? = nil,
        audioUnitsActiveCount: Int = 0,
        audioUnitsLatencyMs: Double = 0,
        audioUnitsBypassedReason: String? = nil,
        convolutionName: String? = nil,
        convolutionLatencyMs: Double = 0,
        stereoMatrixSummary: String? = nil,
        crossfeedPreset: CrossfeedPreset = .off,
        volumeLinear: Float = 1.0,
        isExclusiveModeActive: Bool = false,
        isDoPActive: Bool = false,
        isCrossfading: Bool = false,
        isDirectHALOutput: Bool = false,
        directHALFormat: AudioHALIntegerFormat? = nil,
        verifiedHardwareState: AudioHALVerifiedHardwareState? = nil,
        verifiedHardwareSampleRate: Double? = nil,
        playbackRate: Double = 1.0,
        appliedPitchCents: Double = 0.0,
        practiceMode: PracticeDriveMode? = nil,
        practiceSpeedBypassReason: String? = nil,
        nightContourSummary: String? = nil,
        fineDigitalTrimDb: Double = 0.0,
        clippingMetrics: ClippingMetrics = .zero,
        abxGainTrimDb: Double = 0.0,
        limiterEnabled: Bool = false,
        isSleepFading: Bool = false
    ) {
        self.track = track
        self.decoderFormat = decoderFormat
        self.outputDevice = outputDevice
        self.deviceSettings = deviceSettings
        self.outputSampleRate = outputSampleRate
        self.replayGain = replayGain
        self.eqActive = eqActive
        self.eqDescription = eqDescription
        self.autoEQRouteSummary = autoEQRouteSummary
        self.headphoneProfileName = headphoneProfileName
        self.audioUnitsActiveCount = audioUnitsActiveCount
        self.audioUnitsLatencyMs = audioUnitsLatencyMs
        self.audioUnitsBypassedReason = audioUnitsBypassedReason
        self.convolutionName = convolutionName
        self.convolutionLatencyMs = convolutionLatencyMs
        self.stereoMatrixSummary = stereoMatrixSummary
        self.crossfeedPreset = crossfeedPreset
        self.volumeLinear = volumeLinear
        self.isExclusiveModeActive = isExclusiveModeActive
        self.isDoPActive = isDoPActive
        self.isCrossfading = isCrossfading
        self.isDirectHALOutput = isDirectHALOutput
        self.directHALFormat = directHALFormat
        self.verifiedHardwareState = verifiedHardwareState
        self.verifiedHardwareSampleRate = verifiedHardwareSampleRate
        self.playbackRate = playbackRate
        self.appliedPitchCents = appliedPitchCents
        self.practiceMode = practiceMode
        self.practiceSpeedBypassReason = practiceSpeedBypassReason
        self.nightContourSummary = nightContourSummary
        self.fineDigitalTrimDb = fineDigitalTrimDb
        self.clippingMetrics = clippingMetrics
        self.abxGainTrimDb = abxGainTrimDb
        self.limiterEnabled = limiterEnabled
        self.isSleepFading = isSleepFading
    }
}

/// Builds the `SignalPathInfo` that names every stage from the file to the output device.
/// A stage is marked lossless only if no sample can change in it.
public enum SignalPathBuilder {
    public static func build(context: SignalPathContext) -> SignalPathInfo {
        let track = context.track
        let isSourceDSD = track.format.isDSD || context.decoderFormat?.sourceDSDRate != nil
        let isSourceLossless = track.isLosslessSource

        let decodedRate = context.decoderFormat?.sampleRate ?? Double(max(1, track.sampleRate))
        let effectiveBitDepth = context.decoderFormat?.bitDepth ?? (track.bitDepth > 0 ? track.bitDepth : 16)
        let isFloatSource = context.decoderFormat?.isFloatingPoint ?? false
        // The app works in 32-bit float, which holds whole numbers up to 24 bits and 32-bit float itself.
        let fitsFloat32 = effectiveBitDepth <= (isFloatSource ? 32 : 24)
        let channels = context.decoderFormat?.channels ?? max(1, track.channels)
        let channelLabel = channels == 1 ? String(localized: "channels.mono", defaultValue: "Mono") : (channels == 2 ? String(localized: "Stereo") : "\(channels)ch")

        // 1. Source stage
        let sourceSummary: String
        if isSourceDSD {
            let dsdRate = context.decoderFormat?.sourceDSDRate ?? max(2_822_400, track.sampleRate)
            let dsdMult = DSDRate.multiple(dsdRate)
            let mhz = shownNumber("%.4f MHz", Double(dsdRate) / 1_000_000.0)
            sourceSummary = String(localized: "DSD\(String(dsdMult)) (\(mhz) / 1-bit \(channelLabel))")
        } else {
            let khz = formatSampleRate(decodedRate)
            if isSourceLossless {
                let codec = track.codecName.isEmpty ? track.format.displayName : track.codecName
                sourceSummary = "\(codec) \(khz) / \(effectiveBitDepth)-bit \(channelLabel)"
            } else {
                let codec = track.codecName.isEmpty ? track.format.displayName : track.codecName
                let br = track.bitrateKbps > 0 ? " \(track.bitrateKbps) kbps" : ""
                sourceSummary = "\(codec)\(br) • \(khz) \(channelLabel)"
            }
        }

        var nodes: [SignalPathNode] = [
            SignalPathNode(
                stage: "Source",
                title: track.format.displayName,
                detail: sourceSummary,
                isLosslessStep: isSourceLossless
            )
        ]

        // 2. Decoder stage
        let decoderTitle = context.decoderFormat?.decoderName ?? defaultDecoderName(for: track.format, isDoP: context.isDoPActive)
        let decoderDetail: String
        let decoderLossless: Bool
        if isSourceDSD {
            if context.isDoPActive {
                decoderDetail = String(localized: "DoP v1.1 encapsulated in \(formatSampleRate(decodedRate)) / 24-bit PCM")
                decoderLossless = true
            } else {
                decoderDetail = String(localized: "DSD-to-PCM FIR decimated to \(formatSampleRate(decodedRate)) / 32-bit Float")
                decoderLossless = false
            }
        } else {
            decoderDetail = isSourceLossless && !fitsFloat32
                ? String(localized: "Rounded to 32-bit Float PCM at \(formatSampleRate(decodedRate)) (24-bit precision)")
                : String(localized: "Decoded to \(formatSampleRate(decodedRate)) / 32-bit Float PCM")
            decoderLossless = isSourceLossless && fitsFloat32
        }
        nodes.append(
            SignalPathNode(
                stage: "Decoder",
                title: decoderTitle,
                detail: decoderDetail,
                isLosslessStep: decoderLossless
            )
        )

        // 3. ReplayGain stage
        let rgActive = !context.isDoPActive && context.replayGain.isActive
        if rgActive {
            let sign = context.replayGain.appliedGainDb >= 0 ? "+" : ""
            let clipText = context.replayGain.wasClippingPrevented ? String(localized: " (Clipping Guard Active)") : ""
            let modeLabel = context.replayGain.sourceModeUsed.rawValue.capitalized
            let gainText = shownNumber("%@%.2f dB%@", sign, context.replayGain.appliedGainDb, clipText)
            nodes.append(
                SignalPathNode(
                    stage: "ReplayGain",
                    title: context.replayGain.usedNonReplayGainPreamp ? String(localized: "No ReplayGain tag") : String(localized: "ReplayGain (\(modeLabel))"),
                    detail: context.replayGain.usedNonReplayGainPreamp ? String(localized: "Safety preamp \(gainText)") : gainText,
                    isLosslessStep: false
                )
            )
        } else {
            nodes.append(
                SignalPathNode(
                    stage: "ReplayGain",
                    title: String(localized: "ReplayGain Bypassed"),
                    detail: context.isDoPActive ? String(localized: "Bypassed for bit-transparent DoP") : String(localized: "Not applied"),
                    isLosslessStep: true
                )
            )
        }

        // 4. DSP stages (Speed/Pitch, EQ, Headphone Correction, Audio Units, Crossfeed, Crossfade)
        var anyDSPActive = false
        let isDownmixed = !context.isDoPActive && channels > 2
        if isDownmixed {
            anyDSPActive = true
            nodes.append(
                SignalPathNode(
                    stage: "DSP",
                    title: String(localized: "Surround to Stereo"),
                    detail: String(localized: "\(channels) channels mixed down to 2"),
                    isLosslessStep: false
                )
            )
        }
        let hasRateChange = context.playbackRate.isFinite && abs(context.playbackRate - 1.0) > 1e-6
        let hasPitchChange = context.appliedPitchCents.isFinite && context.appliedPitchCents != 0.0
        if !context.isDoPActive {
            if (hasRateChange || hasPitchChange) && context.practiceSpeedBypassReason == nil {
                anyDSPActive = true
                let title: String
                let detail: String
                if hasRateChange && hasPitchChange {
                    switch context.practiceMode {
                    case .tape: title = String(localized: "Tape Speed & Pitch")
                    case .lock: title = String(localized: "Practice Speed & Pitch")
                    case nil: title = String(localized: "Playback Speed")
                    }
                    detail = shownNumber("%.3g× · %+.2f¢", context.playbackRate, context.appliedPitchCents)
                } else if hasPitchChange {
                    title = String(localized: "Pitch Tuning")
                    detail = shownNumber("1.0× · %+.2f¢ (Sinc + WSOLA)", context.appliedPitchCents)
                } else {
                    title = String(localized: "Playback Speed")
                    detail = String(localized: "\(shownNumber("%.3g", context.playbackRate))× (Pitch Locked)")
                }
                nodes.append(
                    SignalPathNode(
                        stage: "DSP",
                        title: title,
                        detail: detail,
                        isLosslessStep: false
                    )
                )
            } else if let speedBypass = context.practiceSpeedBypassReason, !speedBypass.isEmpty {
                nodes.append(
                    SignalPathNode(
                        stage: "DSP",
                        title: String(localized: "Speed & Pitch Bypassed"),
                        detail: speedBypass,
                        isLosslessStep: true
                    )
                )
            }
            if context.eqActive {
                anyDSPActive = true
                let detail = context.autoEQRouteSummary ?? context.eqDescription ?? String(localized: "64-bit Double-Precision Biquad EQ")
                nodes.append(
                    SignalPathNode(
                        stage: "DSP",
                        title: String(localized: "Equalizer"),
                        detail: detail,
                        isLosslessStep: false
                    )
                )
            }
            if let hpName = context.headphoneProfileName {
                anyDSPActive = true
                nodes.append(
                    SignalPathNode(
                        stage: "DSP",
                        title: String(localized: "Headphone Correction"),
                        detail: hpName,
                        isLosslessStep: false
                    )
                )
            }
            if let nightSummary = context.nightContourSummary {
                anyDSPActive = true
                nodes.append(
                    SignalPathNode(
                        stage: "DSP",
                        title: String(localized: "Night Contour"),
                        detail: nightSummary,
                        isLosslessStep: false
                    )
                )
            }
            if context.audioUnitsActiveCount > 0 && context.audioUnitsBypassedReason == nil {
                anyDSPActive = true
                let countLabel = context.audioUnitsActiveCount == 1 ? String(localized: "1 active effect") : String(localized: "\(context.audioUnitsActiveCount) active effects")
                let latText = String(localized: "\(shownNumber("%.1f", context.audioUnitsLatencyMs)) ms latency")
                nodes.append(
                    SignalPathNode(
                        stage: "DSP",
                        title: String(localized: "Audio Units"),
                        detail: "\(countLabel) · \(latText)",
                        isLosslessStep: false
                    )
                )
            } else if let auBypass = context.audioUnitsBypassedReason, !auBypass.isEmpty {
                nodes.append(
                    SignalPathNode(
                        stage: "DSP",
                        title: String(localized: "Audio Units Bypassed"),
                        detail: auBypass,
                        isLosslessStep: true
                    )
                )
            }
            if let convName = context.convolutionName {
                anyDSPActive = true
                let detail = context.convolutionLatencyMs > 0
                    ? String(localized: "\(convName) · \(shownNumber("%.1f", context.convolutionLatencyMs)) ms latency")
                    : convName
                nodes.append(
                    SignalPathNode(
                        stage: "DSP",
                        title: String(localized: "Convolution IR"),
                        detail: detail,
                        isLosslessStep: false
                    )
                )
            }
            if let matrixSummary = context.stereoMatrixSummary {
                anyDSPActive = true
                nodes.append(
                    SignalPathNode(
                        stage: "DSP",
                        title: String(localized: "Stereo Matrix & Headroom"),
                        detail: matrixSummary,
                        isLosslessStep: false
                    )
                )
            }
            if context.crossfeedPreset != .off {
                anyDSPActive = true
                nodes.append(
                    SignalPathNode(
                        stage: "DSP",
                        title: String(localized: "BS2B Crossfeed"),
                        detail: context.crossfeedPreset.displayName,
                        isLosslessStep: false
                    )
                )
            }
            if context.isCrossfading {
                anyDSPActive = true
                nodes.append(
                    SignalPathNode(
                        stage: "DSP",
                        title: String(localized: "Crossfade"),
                        detail: String(localized: "Dual-stream equal-power overlap active"),
                        isLosslessStep: false
                    )
                )
            }
            if context.abxGainTrimDb.isFinite, abs(context.abxGainTrimDb) >= 0.005 {
                anyDSPActive = true
                nodes.append(
                    SignalPathNode(
                        stage: "DSP",
                        title: String(localized: "Level Match for A/B"),
                        detail: shownNumber("%+.2f dB", context.abxGainTrimDb),
                        isLosslessStep: false
                    )
                )
            }
            // The same condition as `ReplayGainProcessor.processLimiterStereo`.
            let runsLimiter = context.limiterEnabled && (
                (rgActive && context.replayGain.linearGain > 1.0001)
                    || context.eqActive
                    || context.headphoneProfileName != nil
                    || context.convolutionName != nil
                    || context.stereoMatrixSummary != nil
                    || context.crossfeedPreset != .off
                    || context.isCrossfading
                    || (context.audioUnitsActiveCount > 0 && context.audioUnitsBypassedReason == nil)
            )
            if runsLimiter {
                anyDSPActive = true
                nodes.append(
                    SignalPathNode(
                        stage: "DSP",
                        title: String(localized: "Peak Limiter"),
                        detail: String(localized: "Turns down only peaks close to 0 dBFS"),
                        isLosslessStep: false
                    )
                )
            }
            if context.isSleepFading {
                anyDSPActive = true
                nodes.append(
                    SignalPathNode(
                        stage: "DSP",
                        title: String(localized: "Sleep Timer"),
                        detail: String(localized: "The music is fading out"),
                        isLosslessStep: false
                    )
                )
            }
        } else {
            if let speedBypass = context.practiceSpeedBypassReason, !speedBypass.isEmpty {
                nodes.append(
                    SignalPathNode(
                        stage: "DSP",
                        title: String(localized: "Speed & Pitch Bypassed"),
                        detail: speedBypass,
                        isLosslessStep: true
                    )
                )
            }
            if let auBypass = context.audioUnitsBypassedReason, !auBypass.isEmpty {
                nodes.append(
                    SignalPathNode(
                        stage: "DSP",
                        title: String(localized: "Audio Units Bypassed"),
                        detail: auBypass,
                        isLosslessStep: true
                    )
                )
            }
        }
        if !anyDSPActive {
            nodes.append(
                SignalPathNode(
                    stage: "DSP",
                    title: String(localized: "DSP Bypassed"),
                    detail: String(localized: "No EQ, Audio Units, headphone correction, or crossfeed applied"),
                    isLosslessStep: true
                )
            )
        }

        // 4b. Post-DSP Headroom Clipping Warning stage (never emitted for clean unity lossless passthrough, protected passthrough, or DoP)
        let isDoP = context.isDoPActive
        // Anything up to 0.005 dB is not applied (`AudioRenderState.setFineDigitalTrimDb`).
        let hasFineTrim = !isDoP && context.fineDigitalTrimDb <= -0.005
        let isFullVolume = context.volumeLinear > 0.999999
        let isMuted = context.volumeLinear <= 0
        let isUnityVolume = isFullVolume && !hasFineTrim
        let bitPerfectEnabled = context.deviceSettings?.bitPerfectEnabled ?? false
        let isProtectedPassthrough = isDoP || (
            bitPerfectEnabled &&
            context.isDirectHALOutput &&
            context.isExclusiveModeActive &&
            !rgActive &&
            !anyDSPActive &&
            isUnityVolume
        )
        let canIntroduceOvershoot = !isDoP && (anyDSPActive || rgActive || context.volumeLinear > 1.0001)
        let showClippingWarning = context.clippingMetrics.isClipped && canIntroduceOvershoot && !isProtectedPassthrough && !isDoP

        if showClippingWarning {
            let count = context.clippingMetrics.clippedSampleCount
            let samples = countText(Int(clamping: count), "sample")
            let detail: String
            if context.clippingMetrics.suggestedAttenuationDb < -0.05 {
                let headroom = shownNumber("%.1f", context.clippingMetrics.suggestedAttenuationDb)
                detail = String(localized: "Peaks above 0 dBFS (\(samples)) · Recommend \(headroom) dB headroom")
            } else {
                detail = String(localized: "Peaks at 0 dBFS (\(samples))")
            }
            nodes.append(
                SignalPathNode(
                    stage: "Warning",
                    title: String(localized: "Headroom Clipping"),
                    detail: detail,
                    isLosslessStep: false
                )
            )
        }

        // 5. Volume & Fine Digital Trim stage
        if isMuted {
            nodes.append(
                SignalPathNode(
                    stage: "Volume",
                    title: String(localized: "Muted"),
                    detail: String(localized: "No music reaches the output"),
                    isLosslessStep: false
                )
            )
        } else if !isUnityVolume && !isDoP {
            let volDb = isFullVolume ? 0.0 : 20.0 * log10(max(Double(context.volumeLinear), 1e-6))
            let totalDb = volDb + (hasFineTrim ? context.fineDigitalTrimDb : 0.0)
            let title = (hasFineTrim && isFullVolume) ? String(localized: "Fine Digital Trim") : String(localized: "Software Volume")
            let detail = (hasFineTrim && !isFullVolume)
                ? String(localized: "\(shownNumber(totalDb > -1 ? "%.2f" : "%.1f", totalDb)) dB (Vol \(shownNumber("%.1f", volDb)) dB + Trim \(shownNumber("%.2f", context.fineDigitalTrimDb)) dB)")
                : shownNumber(totalDb > -1 ? "%.2f dB (32-bit Float)" : "%.1f dB (32-bit Float)", totalDb)
            nodes.append(
                SignalPathNode(
                    stage: "Volume",
                    title: title,
                    detail: detail,
                    isLosslessStep: false
                )
            )
        } else {
            nodes.append(
                SignalPathNode(
                    stage: "Volume",
                    title: String(localized: "Unity Gain (0.0 dB)"),
                    detail: String(localized: "Bit-transparent volume pass-through"),
                    isLosslessStep: true
                )
            )
        }

        // 6. Sample-rate matching stage
        let liveHardwareRate = context.verifiedHardwareSampleRate ?? context.verifiedHardwareState?.verifiedNominalSampleRate
        let outRate = liveHardwareRate ?? (context.outputSampleRate > 0 ? context.outputSampleRate : decodedRate)
        // The app converts to its output rate first; macOS converts again if the device runs at another one.
        let engineRate = context.outputSampleRate > 0 ? context.outputSampleRate : outRate
        let convertsInApp = abs(decodedRate - engineRate) >= 1.0
        let convertsInSystem = abs(engineRate - outRate) >= 1.0
        let isResampling = convertsInApp || convertsInSystem
        let rateSteps = [decodedRate] + (convertsInApp ? [engineRate] : []) + (convertsInSystem ? [outRate] : [])
        nodes.append(
            SignalPathNode(
                stage: "Sample Rate",
                title: isResampling ? String(localized: "Sample Rate Conversion") : String(localized: "Native Sample Rate"),
                detail: isResampling
                    ? rateSteps.map(formatSampleRate).joined(separator: " → ")
                    : String(localized: "\(formatSampleRate(outRate)) (1:1 Native Match)"),
                isLosslessStep: !isResampling
            )
        )

        // 7. Output device stage
        let deviceName = context.outputDevice?.name ?? String(localized: "Default System Output")
        let transportLabel = context.outputDevice.map { transportDisplayName($0.transportType) } ?? "CoreAudio"
        var outputTags: [String] = [transportLabel, formatSampleRate(outRate)]
        // Every Bluetooth codec macOS offers compresses the sound on its way to the headphones.
        let isBluetooth = context.outputDevice?.transportType == .bluetooth
        if isBluetooth { outputTags.append(String(localized: "Compressed for Bluetooth")) }
        // macOS does not tell what AirPlay sends to the speaker, so nothing is claimed about it.
        let isAirPlay = context.outputDevice?.transportType == .airPlay
        if isAirPlay { outputTags.append(String(localized: "Quality over AirPlay unknown")) }
        let hwState = context.verifiedHardwareState
        // A device that takes fewer bits than the file has cannot get every sample unchanged.
        let losesBitsAtOutput: Bool = {
            guard isSourceLossless, !isSourceDSD else { return false }
            // Direct output sends whole numbers, which cannot hold every floating-point sample.
            if context.isDirectHALOutput, isFloatSource { return true }
            guard let hw = hwState, hw.isPhysicalFormatVerified, hw.physicalBitsPerChannel > 0 else {
                return false
            }
            if hw.isPhysicalSignedInteger { return isFloatSource || Int(hw.physicalBitsPerChannel) < effectiveBitDepth }
            return hw.physicalBitsPerChannel < 32
        }()
        if losesBitsAtOutput {
            let sentBits = context.isDirectHALOutput ? (context.directHALFormat == .int24Packed ? 24 : 32) : Int.max
            let deviceBits = hwState.flatMap { $0.isPhysicalFormatVerified ? Int($0.physicalBitsPerChannel) : nil } ?? sentBits
            outputTags.append(String(localized: "Rounded to \(min(sentBits, deviceBits))-bit"))
        }
        if context.isDirectHALOutput {
            if let hw = hwState, hw.isPhysicalFormatVerified {
                let kind = hw.isPhysicalSignedInteger ? "Int" : "Float"
                outputTags.append("Direct HAL \(hw.physicalBitsPerChannel)-bit \(kind)")
            } else {
                let fmtTag = context.directHALFormat == .int32Packed ? "Direct HAL 32-bit Int" : "Direct HAL 24-bit Int"
                outputTags.append(fmtTag)
            }
        }
        if context.isExclusiveModeActive { outputTags.append(String(localized: "Exclusive / Hog Mode")) }
        if isDoP { outputTags.append("DoP") }
        if showClippingWarning {
            if context.clippingMetrics.suggestedAttenuationDb < -0.05 {
                outputTags.append(
                    String(localized: "Clipping Warning (\(String(context.clippingMetrics.clippedSampleCount)) · \(shownNumber("%.1f", context.clippingMetrics.suggestedAttenuationDb)) dB)")
                )
            } else {
                outputTags.append(String(localized: "Clipping Warning (\(String(context.clippingMetrics.clippedSampleCount)))"))
            }
        }
        let outputSummary = "\(deviceName) • \(outputTags.joined(separator: " • "))"

        nodes.append(
            SignalPathNode(
                stage: "Output",
                title: deviceName,
                detail: outputTags.joined(separator: " • "),
                isLosslessStep: !isBluetooth && !isAirPlay && !losesBitsAtOutput
            )
        )

        // Determine final SignalQualityBadge with honest hardware verification:
        // .bitPerfect requires Direct HAL + Hog Mode + verified signed-integer physical format
        // + verified hardware rate match + <= 24-bit source + stereo + clean DSP.
        let isCleanButForVolume = !rgActive && !anyDSPActive && !hasFineTrim
            && (isSourceDSD ? isDoP : fitsFloat32) && !losesBitsAtOutput
        let isProcessingClean = isCleanButForVolume && isUnityVolume && !showClippingWarning
        let isStereo = (channels == 2)
        let isSourceBitDepthEligible = isSourceDSD ? context.isDoPActive : (effectiveBitDepth <= 24 && !isFloatSource)
        let isVerifiedRateMatch: Bool = {
            guard let hwRate = liveHardwareRate else { return false }
            let nominalOut = context.outputSampleRate > 0 ? context.outputSampleRate : decodedRate
            return abs(hwRate - decodedRate) < 1.0 && abs(hwRate - nominalOut) < 1.0
        }()
        let isPhysicalSignedIntVerified: Bool = {
            guard let hw = hwState, hw.isPhysicalFormatVerified, hw.isPhysicalSignedInteger else {
                return false
            }
            if context.isDoPActive {
                return hw.physicalBitsPerChannel >= 24 && hw.physicalChannels != 1
            }
            return hw.physicalBitsPerChannel >= UInt32(max(16, effectiveBitDepth)) && hw.physicalChannels != 1
        }()
        let isBitPerfectAtFullVolume = (
            (bitPerfectEnabled || context.isDoPActive) &&
            context.isDirectHALOutput &&
            context.isExclusiveModeActive &&
            isPhysicalSignedIntVerified &&
            isVerifiedRateMatch &&
            isSourceBitDepthEligible &&
            isStereo &&
            isCleanButForVolume &&
            isSourceLossless && !isBluetooth && !isAirPlay && !isResampling
        )

        let badge: SignalQualityBadge
        if !isSourceLossless || isBluetooth {
            badge = .lossy
        } else if isResampling {
            badge = .resampled
        } else if !isProcessingClean {
            badge = .enhanced
        } else if isAirPlay {
            badge = .unconfirmed
        } else if isBitPerfectAtFullVolume {
            badge = .bitPerfect
        } else {
            badge = .lossless
        }

        return SignalPathInfo(
            badge: badge,
            sourceSummary: sourceSummary,
            outputSummary: outputSummary,
            isResampling: isResampling,
            isExclusiveMode: context.isExclusiveModeActive,
            isDoPActive: context.isDoPActive,
            nodes: nodes,
            isBitPerfectAtFullVolume: isBitPerfectAtFullVolume
        )
    }

    private static func formatSampleRate(_ rate: Double) -> String {
        if rate >= 1_000_000 {
            return shownNumber("%.4f MHz", rate / 1_000_000.0)
        }
        let rounded = Int(clamped: rate.rounded())
        if rounded % 1000 == 0 {
            return "\(rounded / 1000) kHz"
        }
        return shownNumber("%.1f kHz", rate / 1000.0)
    }

    private static func defaultDecoderName(for format: AudioFormat, isDoP: Bool) -> String {
        if format.isDSD {
            return isDoP ? String(localized: "DSD DoP v1.1 Packer") : String(localized: "DSD-to-PCM FIR Decimator")
        }
        switch format {
        case .flac, .alac, .mp3, .aac, .wav, .aiff:
            return "Apple CoreAudio (ExtAudioFile)"
        default:
            return String(localized: "Built-in decoder")
        }
    }

    private static func transportDisplayName(_ transport: AudioTransportType) -> String {
        switch transport {
        case .builtIn: return String(localized: "Built-in")
        case .usb: return "USB DAC"
        case .bluetooth: return "Bluetooth"
        case .airPlay: return "AirPlay"
        case .hdmiDisplayPort: return "HDMI / DisplayPort"
        case .networkRenderer: return String(localized: "Network")
        case .virtual: return String(localized: "Virtual")
        case .other: return "CoreAudio"
        }
    }
}
