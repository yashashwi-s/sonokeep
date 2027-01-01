import Foundation

/// Shuffle, repeat, the volume and the chosen output of the Mac app, from one start to the next. They stand in a small file
/// beside the library. Version 1.0.1 does not know it and leaves it alone.
public struct KeptPlayerSettings: Codable, Sendable, Equatable {
    public static let currentVersion = 1
    public static let fileName = "player-settings.json"
    /// For an output that has not been heard yet, and when the file can't be read: half of the slider, 30 dB below full level.
    public static let carefulVolume: Float = 0.5

    public private(set) var version = Self.currentVersion
    public var shuffleMode: ShuffleMode
    public var repeatMode: RepeatMode
    /// The volume the listener set last, whatever the output was.
    public var volume: Float
    public var isMuted: Bool
    /// The output picked in SonoKeep, also while it is not connected. Nil follows the output of the Mac.
    public var chosenOutputUID: String?
    /// The volume each output was last heard or set at.
    public var volumesByOutput: [String: Float]

    public init(
        shuffleMode: ShuffleMode = .off,
        repeatMode: RepeatMode = .off,
        volume: Float = 1,
        isMuted: Bool = false,
        chosenOutputUID: String? = nil,
        volumesByOutput: [String: Float] = [:]
    ) {
        self.shuffleMode = shuffleMode
        self.repeatMode = repeatMode
        self.volume = volume
        self.isMuted = isMuted
        self.chosenOutputUID = chosenOutputUID
        self.volumesByOutput = volumesByOutput
    }

    /// The volume to begin with at `uid`. Of all that is known the quietest wins: what the listener set last, and what this
    /// output was last heard at. Full level for a DAC must not reach headphones, and a low level for headphones stays low.
    /// An output that was never heard begins carefully, unless no other one was heard either.
    public func startVolume(atOutput uid: String?) -> Float {
        let heard = uid.flatMap { volumesByOutput[$0] } ?? (volumesByOutput.isEmpty ? volume : Self.carefulVolume)
        return min(Self.inRange(volume), Self.inRange(heard))
    }

    /// The chosen output if it is connected. Nil means the output of the Mac.
    public func output(among connectedUIDs: [String]) -> String? {
        chosenOutputUID.flatMap { connectedUIDs.contains($0) ? $0 : nil }
    }

    private static func inRange(_ volume: Float) -> Float {
        volume.isFinite ? max(0, min(1, volume)) : 0
    }

    // MARK: - File

    private struct Header: Decodable {
        var version: Int
    }

    public func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }

    /// Nil for a file that is damaged or comes from a newer SonoKeep.
    public init?(data: Data) {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decodeStored(Header.self, from: data), header.version == Self.currentVersion,
              let kept = try? decoder.decodeStored(Self.self, from: data) else { return nil }
        self = kept
    }

    /// Nil when nothing was kept yet. A file that can't be used says nothing about the volume, so it begins carefully.
    public static func read(from url: URL) -> KeptPlayerSettings? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (try? Data(contentsOf: url)).flatMap { Self(data: $0) } ?? Self(volume: carefulVolume)
    }
}
