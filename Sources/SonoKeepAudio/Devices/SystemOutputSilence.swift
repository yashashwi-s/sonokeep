import Foundation
#if os(macOS)
import AudioToolbox
import CoreAudio
#endif

/// Why nothing is heard from an output although SonoKeep plays to it: macOS keeps a mute and a volume of its own for
/// every output device, and applies them after the app is done.
public enum SystemOutputSilence: Equatable, Sendable {
    case muted
    case turnedDown

    /// From the device's mute and volume controls, main or per channel. A device without them is never silenced by macOS.
    static func from(mutes: [Bool], volumes: [Float]) -> SystemOutputSilence? {
        if !mutes.isEmpty, mutes.allSatisfy({ $0 }) { return .muted }
        if !volumes.isEmpty, volumes.allSatisfy({ $0 < 0.0005 }) { return .turnedDown }
        return nil
    }
}

#if os(macOS)
/// Watches the mute and volume that macOS applies to one output device. Writes only in `makeAudible` and `setLevel`.
final class SystemOutputLevelMonitor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "audio.sonokeep.system-output-level", qos: .utility)
    // Used on `queue` only.
    private var watched: (deviceID: AudioDeviceID, addresses: [AudioObjectPropertyAddress], block: AudioObjectPropertyListenerBlock)?

    /// Calls `onChange` with the present state and again whenever it changes.
    func watch(_ deviceID: AudioDeviceID?, onChange: @escaping @Sendable (SystemOutputSilence?, Float?) -> Void) {
        queue.async { [self] in
            unwatch()
            guard let deviceID, deviceID != kAudioObjectUnknown else {
                onChange(nil, nil)
                return
            }
            let block: AudioObjectPropertyListenerBlock = { _, _ in onChange(Self.silence(of: deviceID), Self.level(of: deviceID)) }
            let addresses = Self.controls(kAudioDevicePropertyMute, of: deviceID)
                + Self.controls(kAudioDevicePropertyVolumeScalar, of: deviceID)
            for var address in addresses {
                AudioObjectAddPropertyListenerBlock(deviceID, &address, queue, block)
            }
            watched = (deviceID, addresses, block)
            onChange(Self.silence(of: deviceID), Self.level(of: deviceID))
        }
    }

    private func unwatch() {
        guard let watched else { return }
        for var address in watched.addresses {
            AudioObjectRemovePropertyListenerBlock(watched.deviceID, &address, queue, watched.block)
        }
        self.watched = nil
    }

    /// Undoes the mute, and lifts a volume of zero to a quiet level.
    func makeAudible(_ deviceID: AudioDeviceID) {
        queue.async {
            for var address in Self.controls(kAudioDevicePropertyMute, of: deviceID) {
                var off: UInt32 = 0
                AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &off)
            }
            guard Self.silence(of: deviceID) == .turnedDown else { return }
            for var address in Self.controls(kAudioDevicePropertyVolumeScalar, of: deviceID) {
                var quiet: Float32 = 0.25
                AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &quiet)
            }
        }
    }

    /// The volume that the keyboard and Control Center show for this output, or `nil` when macOS cannot set one: many DACs and
    /// displays have only a knob of their own.
    static func level(of deviceID: AudioDeviceID) -> Float? {
        var address = mainVolume
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(deviceID, &address),
              AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr, settable.boolValue else { return nil }
        return read(deviceID, mainVolume, Float32(1))
    }

    func setLevel(_ level: Float, of deviceID: AudioDeviceID) {
        queue.async { Self.write(level, to: deviceID) }
    }

    /// Turns the output down by a factor of the sound's amplitude, so that what was quiet in the app stays as quiet when the app
    /// itself plays at full level from then on. Calls back when that is done.
    func lower(_ deviceID: AudioDeviceID, byGain gain: Float, then done: @escaping @Sendable () -> Void) {
        queue.async {
            defer { done() }
            guard gain < 1, let level = Self.level(of: deviceID) else { return }
            var wanted = level * max(0, gain)
            if gain > 0, let control = Self.controls(kAudioDevicePropertyVolumeScalar, of: deviceID).first {
                func converted(_ selector: AudioObjectPropertySelector, _ value: Float) -> Float? {
                    var address = control
                    address.mSelector = selector
                    guard AudioObjectHasProperty(deviceID, &address) else { return nil }
                    return Self.read(deviceID, address, value)
                }
                if let decibels = converted(kAudioDevicePropertyVolumeScalarToDecibels, level),
                   let scalar = converted(kAudioDevicePropertyVolumeDecibelsToScalar, decibels + 20 * log10(gain)), scalar.isFinite {
                    wanted = scalar
                }
            }
            // Never louder than before, whatever a driver answers.
            Self.write(min(level, wanted), to: deviceID)
        }
    }

    private static let mainVolume = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume, mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )

    private static func write(_ level: Float, to deviceID: AudioDeviceID) {
        guard level.isFinite else { return }
        var address = mainVolume
        var value = Float32(min(1, max(0, level)))
        AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    }

    static func silence(of deviceID: AudioDeviceID) -> SystemOutputSilence? {
        let mutes = controls(kAudioDevicePropertyMute, of: deviceID).compactMap { address -> Bool? in
            read(deviceID, address, UInt32(0)).map { $0 != 0 }
        }
        let volumes = controls(kAudioDevicePropertyVolumeScalar, of: deviceID).compactMap { address -> Float? in
            read(deviceID, address, Float32(1))
        }
        return .from(mutes: mutes, volumes: volumes)
    }

    /// The device's main control, or those of its two front channels when it has no main one.
    private static func controls(_ selector: AudioObjectPropertySelector, of deviceID: AudioDeviceID) -> [AudioObjectPropertyAddress] {
        let candidates = [kAudioObjectPropertyElementMain, 1, 2].map {
            AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: $0)
        }
        let present = candidates.filter { candidate in
            var address = candidate
            return AudioObjectHasProperty(deviceID, &address)
        }
        return present.first?.mElement == kAudioObjectPropertyElementMain ? Array(present.prefix(1)) : present
    }

    private static func read<Value>(_ deviceID: AudioDeviceID, _ address: AudioObjectPropertyAddress, _ initial: Value) -> Value? {
        var address = address
        var value = initial
        var size = UInt32(MemoryLayout<Value>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, $0)
        }
        return status == noErr ? value : nil
    }
}
#endif
