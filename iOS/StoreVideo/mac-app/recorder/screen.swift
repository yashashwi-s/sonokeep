// The screen: a plain wall, the sharpest size this machine offers, and a recording with the pointer and the sound.
import AppKit
import AVFoundation
import ScreenCaptureKit

/// Writes down what happened when, in seconds of the recording: marks, clicks and keys. The edit reads it.
func note(_ kind: String, _ text: String) { Screen.note(kind, text) }

final class Box: @unchecked Sendable { var film: Film?, problem = "no answer", done = false }

enum Screen {
    static var film: Film?

    static var sharp: CGVirtualDisplay?

    /// 1280 by 800 points with 2560 by 1600 pixels, as the main screen. Machines with a sharp screen of their own keep it.
    /// It lives in a process of its own: a screen that comes and goes with every clip came back blurred.
    static func keep() -> Never {
        func tell(_ text: String) { print("[SCREEN] " + text); fflush(stdout) }
        if NSScreen.main?.backingScaleFactor == 2 { tell("ready, this machine has a sharp screen"); exit(0) }
        let about = CGVirtualDisplayDescriptor()
        about.queue = .main; about.name = "Clips"; about.maxPixelsWide = 2560; about.maxPixelsHigh = 1600
        about.sizeInMillimeters = CGSize(width: 300, height: 188); about.productID = 0x1234; about.vendorID = 0x3456; about.serialNum = 1
        let settings = CGVirtualDisplaySettings(); settings.hiDPI = 1
        settings.modes = [CGVirtualDisplayMode(width: 1280, height: 800, refreshRate: 60)]
        guard let made = CGVirtualDisplay(descriptor: about), made.apply(settings) else { tell("not possible on this machine"); exit(1) }
        sharp = made; RunLoop.main.run(until: Date().addingTimeInterval(2))
        let old = CGMainDisplayID(); var change: CGDisplayConfigRef?
        if old != made.displayID, CGBeginDisplayConfiguration(&change) == .success {
            CGConfigureDisplayOrigin(change, made.displayID, 0, 0); CGConfigureDisplayOrigin(change, old, 1280, 0)
            tell("moved, answer \(CGCompleteDisplayConfiguration(change, .forSession).rawValue)")
        }
        RunLoop.main.run(until: Date().addingTimeInterval(2)); tell("ready, main screen \(CGMainDisplayID()), ours \(made.displayID)")
        while true { RunLoop.main.run(until: Date().addingTimeInterval(3600)) }
    }

    static func prepare() {
        guard ProcessInfo.processInfo.environment["CI"] != nil else { // your own Mac: its screen and its wall stay as they are
            say("screen \(NSScreen.main!.frame.size), \(NSScreen.main!.backingScaleFactor) pixels a point"); return
        }
        let display = CGMainDisplayID(), all = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = (CGDisplayCopyAllDisplayModes(display, all) as? [CGDisplayMode]) ?? []
        say("\(modes.count) screen modes")
        let sharp = modes.filter { $0.pixelWidth == 2 * $0.width && $0.width >= 1280 && $0.width <= 1920 }
        let plain = modes.filter { $0.width <= 1920 && $0.height <= 1200 }
        if let best = (sharp.isEmpty ? plain : sharp).max(by: { $0.width * $0.height < $1.width * $1.height }) { CGDisplaySetDisplayMode(display, best, nil); pause(2) }
        let screen = NSScreen.main!
        say("screen \(screen.frame.size), \(screen.backingScaleFactor) pixels a point")
        let size = NSSize(width: 64, height: 64), wall = NSImage(size: size); wall.lockFocus()
        NSColor(srgbRed: 0.80, green: 0.79, blue: 0.76, alpha: 1).setFill(); NSRect(origin: .zero, size: size).fill(); wall.unlockFocus()
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wall.png")
        if let tiff = wall.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: file); try? NSWorkspace.shared.setDesktopImageURL(file, for: screen, options: [.imageScaling: NSImageScaling.scaleAxesIndependently.rawValue])
        }
    }

    static func record(_ name: String, _ area: CGRect?) -> Bool {
        stop(); let box = Box()
        Task.detached { do { box.film = try await Film(name, area) } catch { box.problem = "\(error)" }; box.done = true }
        let limit = Date().addingTimeInterval(30); while !box.done, Date() < limit { pause(0.05) }
        film = box.film
        if film == nil { say("FAIL the screen cannot be recorded: \(box.problem)") }
        return film != nil
    }
    static func stop() {
        guard let film else { return }; self.film = nil; let box = Box(); box.film = film
        Task.detached { await box.film?.finish(); box.done = true }
        let limit = Date().addingTimeInterval(60); while !box.done, Date() < limit { pause(0.05) }
    }
    static func note(_ kind: String, _ text: String) { film?.note(kind, text) }
}

final class Film: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let name: String, writer: AVAssetWriter, video: AVAssetWriterInput, audio: AVAssetWriterInput
    let queue = DispatchQueue(label: "film"); var stream: SCStream!
    var first: CMTime?, times: [Double] = [], idle = 0, dropped = 0, notes: [[String: Any]] = []

    init(_ name: String, _ area: CGRect?) async throws {
        self.name = name
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let display = content.displays.first { $0.displayID == CGMainDisplayID() } ?? content.displays[0]
        let scale = NSScreen.main!.backingScaleFactor, part = area ?? CGRect(x: 0, y: 0, width: display.width, height: display.height)
        let setup = SCStreamConfiguration()
        setup.sourceRect = part; setup.width = Int(part.width * scale); setup.height = Int(part.height * scale)
        setup.minimumFrameInterval = CMTime(value: 1, timescale: 60); setup.showsCursor = true; setup.queueDepth = 8
        setup.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange; setup.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        setup.colorSpaceName = CGColorSpace.itur_709; setup.capturesAudio = true; setup.sampleRate = 48000; setup.channelCount = 2
        let file = out.appendingPathComponent("\(name).mov"); try? FileManager.default.removeItem(at: file)
        writer = try AVAssetWriter(outputURL: file, fileType: .mov)
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: setup.width, AVVideoHeightKey: setup.height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 60_000_000, AVVideoMaxKeyFrameIntervalKey: 60, AVVideoAllowFrameReorderingKey: false]])
        audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        video.expectsMediaDataInRealTime = true; audio.expectsMediaDataInRealTime = true
        super.init()
        writer.add(video); writer.add(audio); writer.startWriting()
        stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: setup, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue); try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try await stream.startCapture()
        say("records \(name): \(setup.width)×\(setup.height) pixels")
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard buffer.isValid else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(buffer)
        if type == .screen {
            let info = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first
            guard let raw = info?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { idle += 1; return }
            if first == nil { first = time; writer.startSession(atSourceTime: time) }
            if video.isReadyForMoreMediaData, video.append(buffer) { times.append(CMTimeSubtract(time, first!).seconds) } else { dropped += 1 }
        } else if type == .audio, first != nil, time >= first!, audio.isReadyForMoreMediaData { audio.append(buffer) }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) { say("FAIL the recording stopped: \(error)") }

    func note(_ kind: String, _ text: String) {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        queue.async { self.notes.append(["t": self.first.map { CMTimeSubtract(now, $0).seconds } ?? 0, "kind": kind, "text": text]) }
    }
    func finish() async {
        try? await stream.stopCapture()
        let end = CMClockGetTime(CMClockGetHostTimeClock())
        queue.sync { video.markAsFinished(); audio.markAsFinished(); if first != nil { writer.endSession(atSourceTime: end) } }
        await writer.finishWriting()
        let length = first.map { CMTimeSubtract(end, $0).seconds } ?? 0
        let facts: [String: Any] = ["name": name, "seconds": length, "times": times, "idle": idle, "dropped": dropped, "notes": notes]
        if let data = try? JSONSerialization.data(withJSONObject: facts) { try? data.write(to: out.appendingPathComponent("\(name).json")) }
        say("\(name): \(String(format: "%.1f", length)) s, \(times.count) changed pictures, \(idle) without a change, \(dropped) lost, \(writer.status == .completed ? "saved" : "NOT SAVED \(String(describing: writer.error))")")
    }
}
