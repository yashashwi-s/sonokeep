import Foundation
import XCTest
@testable import SonoKeepCore

final class WaveHReferenceLabTests: XCTestCase {
    // MARK: Cassette shell geometry

    func testCassettePackAreaIsConservedAndEndpointsSwap() {
        let h = CassetteShellState.defaultHubRadius, R = CassetteShellState.defaultMaxPackRadius
        let invariant = h * h + R * R
        for duration in [1.0, 61.5, 240.0, 2700.0] {
            for step in 0...200 {
                let t = duration * Double(step) / 200
                let shell = CassetteShellState(elapsedSeconds: t, durationSeconds: duration)
                XCTAssertEqual(shell.supplyRadius * shell.supplyRadius + shell.takeupRadius * shell.takeupRadius,
                               invariant, accuracy: 1e-9)
                XCTAssertTrue((h...R).contains(shell.supplyRadius))
                XCTAssertTrue((h...R).contains(shell.takeupRadius))
                XCTAssertEqual(shell.progress, t / duration, accuracy: 1e-12)
            }
            let start = CassetteShellState(elapsedSeconds: 0, durationSeconds: duration)
            XCTAssertEqual(start.supplyRadius, R, accuracy: 1e-12)
            XCTAssertEqual(start.takeupRadius, h, accuracy: 1e-12)
            XCTAssertEqual(start.supplySprocketAngle, 0)
            XCTAssertEqual(start.takeupSprocketAngle, 0)
            let end = CassetteShellState(elapsedSeconds: duration, durationSeconds: duration)
            XCTAssertEqual(end.supplyRadius, h, accuracy: 1e-9)
            XCTAssertEqual(end.takeupRadius, R, accuracy: 1e-9)
            XCTAssertEqual(end.supplyAngularVelocity, 0)
            // Past the end and before the start clamp.
            XCTAssertEqual(CassetteShellState(elapsedSeconds: duration + 50, durationSeconds: duration), end)
            XCTAssertEqual(CassetteShellState(elapsedSeconds: -4, durationSeconds: duration), start)
        }
        // Halfway in area is not halfway in radius.
        let half = CassetteShellState(elapsedSeconds: 50, durationSeconds: 100)
        XCTAssertEqual(half.supplyRadius, half.takeupRadius, accuracy: 1e-12)
        XCTAssertEqual(half.takeupRadius, (invariant / 2).squareRoot(), accuracy: 1e-12)
        XCTAssertEqual(half.takeupRadiusFraction, half.takeupRadius / R, accuracy: 1e-12)
        XCTAssertEqual(half.hubRadiusFraction, h / R, accuracy: 1e-12)
    }

    func testSprocketAnglesAreContinuousMonotonicAndMatchTapeSpeed() {
        let v = CassetteShellState.tapeSpeedMillimetersPerSecond
        let duration = 300.0
        var previous = CassetteShellState(elapsedSeconds: 0, durationSeconds: duration)
        let dt = 0.05
        for step in 1...Int(duration / dt) {
            let t = Double(step) * dt
            let shell = CassetteShellState(elapsedSeconds: t, durationSeconds: duration)
            let dSupply = shell.supplySprocketAngle - previous.supplySprocketAngle
            let dTakeup = shell.takeupSprocketAngle - previous.takeupSprocketAngle
            XCTAssertGreaterThan(dSupply, 0)
            XCTAssertGreaterThan(dTakeup, 0)
            // Continuity: no step larger than the fastest hub can turn in dt.
            XCTAssertLessThanOrEqual(dTakeup, v / CassetteShellState.defaultHubRadius * dt + 1e-9)
            // Closed form matches the instantaneous rate v / r at the midpoint.
            let mid = CassetteShellState(elapsedSeconds: t - dt / 2, durationSeconds: duration)
            XCTAssertEqual(dSupply / dt, v / mid.supplyRadius, accuracy: 1e-4 * v / mid.supplyRadius)
            XCTAssertEqual(dTakeup / dt, v / mid.takeupRadius, accuracy: 1e-4 * v / mid.takeupRadius)
            previous = shell
        }
        // Both packs pass the same tape between the same radii, so each hub ends with the same total rotation.
        let end = CassetteShellState(elapsedSeconds: duration, durationSeconds: duration)
        XCTAssertEqual(end.supplySprocketAngle, end.takeupSprocketAngle, accuracy: 1e-9)

        // Tooth phase repeats every 60°.
        let pitch = CassetteShellState.toothPitch
        XCTAssertEqual(pitch, .pi / 3, accuracy: 1e-15)
        XCTAssertEqual(CassetteShellState.toothPhase(pitch * 7 + 0.1), 0.1, accuracy: 1e-12)
        XCTAssertEqual(CassetteShellState.toothPhase(-0.1), pitch - 0.1, accuracy: 1e-12)
        XCTAssertEqual(CassetteShellState.toothPhase(.nan), 0)
        XCTAssertTrue((0..<pitch).contains(end.takeupToothPhase))

        // Unknown duration: packs rest, hubs still turn at the rest radii.
        let live = CassetteShellState(elapsedSeconds: 10, durationSeconds: 0)
        XCTAssertEqual(live.progress, 0)
        XCTAssertEqual(live.takeupRadius, CassetteShellState.defaultHubRadius)
        XCTAssertEqual(live.takeupSprocketAngle, v * 10 / CassetteShellState.defaultHubRadius, accuracy: 1e-9)
        XCTAssertEqual(CassetteShellState(elapsedSeconds: .nan, durationSeconds: .infinity).supplySprocketAngle, 0)
    }

    // MARK: Tape type, side and designation

    private func track(_ format: AudioFormat, rate: Int = 44_100, bits: Int = 16, lossless: Bool = false,
                       disc: Int? = nil, duration: Double = 240) -> Track {
        Track(filePath: "/music/a.\(format.defaultFileExtension)", format: format, sampleRate: rate, bitDepth: bits,
              durationSeconds: duration, isLossless: lossless, title: "A", album: "B", discNumber: disc)
    }

    func testTapeTypeClassification() {
        XCTAssertEqual(CassetteTapeType.classify(track: track(.dsf, rate: 2_822_400, bits: 1)), .typeIVMetal)
        XCTAssertEqual(CassetteTapeType.classify(track: track(.dff, rate: 5_644_800, bits: 1)), .typeIVMetal)
        XCTAssertEqual(CassetteTapeType.classify(track: track(.flac, rate: 96_000, bits: 24)), .typeIVMetal)
        XCTAssertEqual(CassetteTapeType.classify(track: track(.flac, rate: 44_100, bits: 24)), .typeIVMetal)
        XCTAssertEqual(CassetteTapeType.classify(track: track(.alac, rate: 88_200, bits: 16)), .typeIVMetal)
        XCTAssertEqual(CassetteTapeType.classify(track: track(.wav, rate: 48_000, bits: 16)), .typeIIChrome)
        for format in [AudioFormat.flac, .alac, .wav, .aiff, .ape, .wavpack] {
            XCTAssertEqual(CassetteTapeType.classify(track: track(format)), .typeIIChrome, format.rawValue)
        }
        for format in [AudioFormat.mp3, .aac, .ogg, .opus, .wma, .unknown] {
            XCTAssertEqual(CassetteTapeType.classify(track: track(format)), .typeINormal, format.rawValue)
            // Lossy decoders reporting 24-bit / 96 kHz output are still lossy sources.
            XCTAssertEqual(CassetteTapeType.classify(track: track(format, rate: 96_000, bits: 24)), .typeINormal)
        }
        XCTAssertEqual(CassetteTapeType.classify(track: track(.unknown, lossless: true)), .typeIIChrome)
        XCTAssertEqual(CassetteTapeType.typeIVMetal.shellLabel, "METAL")
        XCTAssertEqual(CassetteTapeType.typeINormal.equalizationLabel, "120 µs")
    }

    func testSideDesignationAndDeckLabels() {
        XCTAssertEqual(CassetteSide.forDisc(nil), .a)
        XCTAssertEqual(CassetteSide.forDisc(0), .a)
        XCTAssertEqual(CassetteSide.forDisc(1), .a)
        XCTAssertEqual(CassetteSide.forDisc(2), .b)
        XCTAssertEqual(CassetteSide.forDisc(3), .a)
        XCTAssertEqual(CassetteSide.b.label, "Side B")

        XCTAssertEqual(CassetteDesignation.forProgram(seconds: 0), .c90)
        XCTAssertEqual(CassetteDesignation.forProgram(seconds: .nan), .c90)
        XCTAssertEqual(CassetteDesignation.forProgram(seconds: 45 * 60), .c60)
        XCTAssertEqual(CassetteDesignation.forProgram(seconds: 60 * 60), .c60)
        XCTAssertEqual(CassetteDesignation.forProgram(seconds: 60 * 60 + 1), .c90)
        XCTAssertEqual(CassetteDesignation.forProgram(seconds: 90 * 60), .c90)
        XCTAssertEqual(CassetteDesignation.forProgram(seconds: 95 * 60), .c120)
        XCTAssertEqual(CassetteDesignation.c120.label, "C-120")
        XCTAssertEqual(CassetteDesignation.c90.minutesPerSide, 45)

        let deck = CassetteDeckGeometry(track: track(.flac, disc: 2, duration: 240), elapsedSeconds: 65,
                                        programSeconds: 80 * 60)
        XCTAssertEqual(deck.tapeType, .typeIIChrome)
        XCTAssertEqual(deck.side, .b)
        XCTAssertEqual(deck.designation, .c90)
        XCTAssertEqual(deck.shell.durationSeconds, 240)
        XCTAssertEqual(deck.tapeLabel, "C-90 · Type II · Chrome")
        XCTAssertEqual(deck.runtimeLabel, "Side B · 01:05 / 04:00")
        // Without an album runtime the track length picks the tape.
        XCTAssertEqual(CassetteDeckGeometry(track: track(.mp3), elapsedSeconds: 0).designation, .c60)
        XCTAssertEqual(CassetteDeckGeometry(track: track(.mp3, duration: 0), elapsedSeconds: 3).runtimeLabel,
                       "Side A · 00:03")
        XCTAssertEqual(CassetteDeckGeometry.formatCounter(3725), "1:02:05")
        XCTAssertEqual(CassetteDeckGeometry.formatCounter(-3), "00:00")
        XCTAssertEqual(CassetteDeckGeometry.formatCounter(.infinity), "00:00")
    }

    // MARK: Spectrogram history

    func testSpectrogramHistoryOrderingCapacityAndReset() {
        var buffer = SpectrogramHistoryBuffer()
        XCTAssertEqual(buffer.maxFrames, 64)
        XCTAssertEqual(buffer.bandCount, 48)
        XCTAssertTrue(buffer.isEmpty)
        XCTAssertNil(buffer.latest)
        XCTAssertEqual(buffer.orderedFrames, [])

        for i in 0..<70 {
            buffer.append(bands: Array(repeating: Float(i) / 100, count: 48))
        }
        XCTAssertTrue(buffer.isFull)
        XCTAssertEqual(buffer.count, 64)
        let frames = buffer.orderedFrames
        XCTAssertEqual(frames.count, 64)
        XCTAssertEqual(frames.first, Array(repeating: Float(6) / 100, count: 48))
        XCTAssertEqual(frames.last, Array(repeating: Float(69) / 100, count: 48))
        XCTAssertEqual(buffer.latest, frames.last)
        for (index, row) in frames.enumerated() {
            XCTAssertEqual(row[0], Float(index + 6) / 100)
        }

        var small = SpectrogramHistoryBuffer(maxFrames: 3, bandCount: 4)
        small.append(bands: [2, -1, .nan, 0.5, 0.9]) // clamp, sanitise, truncate
        small.append(bands: [0.25]) // pad
        XCTAssertEqual(small.orderedFrames, [[1, 0, 0, 0.5], [0.25, 0, 0, 0]])
        small.append(bands: [0.1, 0.1, 0.1, 0.1])
        small.append(bands: [0.2, 0.2, 0.2, 0.2])
        XCTAssertEqual(small.orderedFrames, [[0.25, 0, 0, 0], [0.1, 0.1, 0.1, 0.1], [0.2, 0.2, 0.2, 0.2]])
        XCTAssertEqual(small.frame(at: 0), [0.25, 0, 0, 0])
        small.reset()
        XCTAssertTrue(small.isEmpty)
        XCTAssertEqual(small.orderedFrames, [])
        small.append(bands: [0.3])
        XCTAssertEqual(small.orderedFrames, [[0.3, 0, 0, 0]])
        XCTAssertEqual(SpectrogramHistoryBuffer(maxFrames: 0, bandCount: 0).maxFrames, 1)
    }

    func testSpectrogramPaletteEntitlement() {
        XCTAssertEqual(LiveSpectrogramPalette.allCases.filter { !$0.isStudioPass }, [.analyticalMonochrome])
        for palette in LiveSpectrogramPalette.allCases {
            XCTAssertEqual(palette.resolved(hasStudioPass: true), palette)
            XCTAssertEqual(palette.resolved(hasStudioPass: false), .analyticalMonochrome)
            let stops = palette.stops
            XCTAssertEqual(stops.first?.position, 0)
            XCTAssertEqual(stops.last?.position, 1)
            XCTAssertEqual(stops.map(\.position), stops.map(\.position).sorted())
            XCTAssertTrue(stops.allSatisfy { $0.hex.count == 7 && $0.hex.hasPrefix("#") })
        }
    }

    // MARK: Stereo vector points

    func testStereoVectorPointRotationAndCodable() throws {
        XCTAssertEqual(StereoVectorPoint(left: 0.5, right: 0.5).x, 0)
        XCTAssertEqual(StereoVectorPoint(left: 0.5, right: 0.5).y, 0.70710678, accuracy: 1e-7)
        XCTAssertEqual(StereoVectorPoint(left: 0.5, right: -0.5).x, 0.70710678, accuracy: 1e-7)
        XCTAssertEqual(StereoVectorPoint(left: 0.5, right: -0.5).y, 0)
        XCTAssertEqual(StereoVectorPoint(left: 1, right: 1), StereoVectorPoint(x: 0, y: 1))
        let point = StereoVectorPoint(x: 0.25, y: -0.5)
        XCTAssertEqual(try JSONDecoder().decode(StereoVectorPoint.self, from: JSONEncoder().encode(point)), point)
    }

    // MARK: Stage style and meter face entitlements

    func testCassetteStageAndNewMeterFacesAreStudioPassWithFreeFallback() throws {
        XCTAssertEqual(StudioStageStyle.cassetteDeck.displayName, "Cassette Deck")
        XCTAssertEqual(StudioStageStyle.cassetteDeck.systemImage, "recordingtape.circle")
        XCTAssertFalse(StudioStageStyle.cassetteDeck.summary.isEmpty)
        XCTAssertTrue(StudioStageStyle.cassetteDeck.isStudioPass)
        XCTAssertTrue(StudioStageStyle.allCases.contains(.cassetteDeck))
        XCTAssertEqual(StudioStageStyle.allCases.filter { !$0.isStudioPass }, [.standard])

        XCTAssertEqual(StudioMeterFace.sapphireGlass.displayName, "Sapphire Glass")
        XCTAssertEqual(StudioMeterFace.phosphorScope.displayName, "Phosphor Scope")
        XCTAssertTrue(StudioMeterFace.sapphireGlass.isStudioPass)
        XCTAssertTrue(StudioMeterFace.phosphorScope.isStudioPass)
        XCTAssertEqual(StudioMeterFace.allCases.filter { !$0.isStudioPass }, [.standard])
        XCTAssertTrue(StudioMeterFace.allCases.allSatisfy { !$0.summary.isEmpty })

        // Raw values are the persisted identifiers.
        XCTAssertEqual(StudioStageStyle(rawValue: "cassetteDeck"), .cassetteDeck)
        XCTAssertEqual(StudioMeterFace(rawValue: "sapphireGlass"), .sapphireGlass)
        XCTAssertEqual(StudioMeterFace(rawValue: "phosphorScope"), .phosphorScope)

        for face in [StudioMeterFace.sapphireGlass, .phosphorScope] {
            let paid = StudioAppearancePreferences(stageStyle: .cassetteDeck, meterFace: face)
            let profile = StudioProfileDocument(name: "Reference Lab", sharedAppearance: paid)
            let decoded = try JSONDecoder().decode(StudioProfileDocument.self, from: JSONEncoder().encode(profile))
            XCTAssertEqual(decoded.sharedAppearance.stageStyle, .cassetteDeck)
            XCTAssertEqual(decoded.sharedAppearance.meterFace, face)
            for platform in [StudioPlatformScope.macOS, .iOS, .iPadOS, .all] {
                XCTAssertEqual(decoded.paidFeatures(for: platform), [.stageStyle, .meterFace])
            }
            for mobile in [true, false] {
                let free = paid.resolvedForEntitlement(hasStudioPass: false, isMobile: mobile)
                XCTAssertEqual(free.stageStyle, .standard)
                XCTAssertEqual(free.meterFace, .standard)
                XCTAssertTrue(free.usedStudioPassFeatures.isEmpty)
                XCTAssertEqual(paid.resolvedForEntitlement(hasStudioPass: true, isMobile: mobile).stageStyle, .cassetteDeck)
            }
        }

        // Profiles written before Wave H still decode unchanged.
        let json = #"{"id":"10000000-0000-0000-0000-000000000002","name":"G5","sharedAppearance":{"stageStyle":"reelToReel","meterFace":"blackLaboratory"}}"#
        let legacy = try JSONDecoder().decode(StudioProfileDocument.self, from: Data(json.utf8))
        XCTAssertEqual(legacy.sharedAppearance.stageStyle, .reelToReel)
        XCTAssertEqual(legacy.sharedAppearance.meterFace, .blackLaboratory)
        let wave = #"{"id":"10000000-0000-0000-0000-000000000003","name":"H","sharedAppearance":{"stageStyle":"cassetteDeck","meterFace":"phosphorScope"}}"#
        let modern = try JSONDecoder().decode(StudioProfileDocument.self, from: Data(wave.utf8))
        XCTAssertEqual(modern.sharedAppearance.stageStyle, .cassetteDeck)
        XCTAssertEqual(modern.sharedAppearance.meterFace, .phosphorScope)
    }
}
