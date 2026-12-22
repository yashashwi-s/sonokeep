import Foundation
#if os(macOS)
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
/// Watches the mute and volume that macOS applies to one output device. Reads only, except for `makeAudible`.
final class SystemOutputLevelMonitor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "audio.sonokeep.system-output-level", qos: .utility)
    // Used on `queue` only.
    private var watched: (deviceID: AudioDeviceID, addresses: [AudioObjectPropertyAddress], block: AudioObjectPropertyListenerBlock)?

    /// Calls `onChange` with the present state and again whenever it changes.
    func watch(_ deviceID: AudioDeviceID?, onChange: @escaping @Sendable (SystemOutputSilence?) -> Void) {
        queue.async { [self] in
            unwatch()
            guard let deviceID, deviceID != kAudioObjectUnknown else {
                onChange(nil)
                return
            }
            let block: AudioObjectPropertyListenerBlock = { _, _ in onChange(Self.silence(of: deviceID)) }
            let addresses = Self.controls(kAudioDevicePropertyMute, of: deviceID)
                + Self.controls(kAudioDevicePropertyVolumeScalar, of: deviceID)
            for var address in addresses {
                AudioObjectAddPropertyListenerBlock(deviceID, &address, queue, block)
            }
            watched = (deviceID, addresses, block)
            onChange(Self.silence(of: deviceID))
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
