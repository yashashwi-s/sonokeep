import Foundation

/// The queue of a library from one start of the Mac app to the next: the songs by their IDs, which one is on the player and
/// how far it got. It stands in a file of its own beside the library. Version 1.0.1 does not know it and leaves it alone.
public struct KeptQueue: Sendable, Equatable {
    public static let currentVersion = 1

    public private(set) var queue: [UUID]
    /// The order to go back to when shuffle is switched off. Empty when it is the order of the queue.
    public private(set) var originalOrder: [UUID]
    public private(set) var currentIndex: Int?
    public private(set) var seconds: Double

    public init(queue: [UUID], originalOrder: [UUID] = [], currentIndex: Int?, seconds: Double) {
        self.queue = queue
        self.originalOrder = originalOrder == queue ? [] : originalOrder
        self.currentIndex = currentIndex.flatMap { queue.indices.contains($0) ? $0 : nil }
        self.seconds = self.currentIndex != nil && seconds.isFinite ? max(0, seconds) : 0
    }

    public var currentTrackID: UUID? { currentIndex.map { queue[$0] } }

    /// Without the songs that are gone from the library. When the one on the player is gone, the next one begins at 0:00.
    public func keeping(_ isInLibrary: (UUID) -> Bool) -> KeptQueue {
        var kept: [UUID] = []
        kept.reserveCapacity(queue.count)
        var place: Int?
        var isCurrentGone = false
        for (index, id) in queue.enumerated() {
            if index == currentIndex { place = kept.count }
            if isInLibrary(id) {
                kept.append(id)
            } else if index == currentIndex {
                isCurrentGone = true
            }
        }
        if let wanted = place, wanted >= kept.count { place = kept.isEmpty ? nil : kept.count - 1 }
        // Without one of the songs of the queue it is not its order.
        let order = originalOrder.filter(isInLibrary)
        let isComplete = Set(order).isSuperset(of: kept)
        return KeptQueue(
            queue: kept, originalOrder: isComplete ? order : [], currentIndex: place, seconds: isCurrentGone ? 0 : seconds
        )
    }

    // MARK: - File

    /// The IDs are packed, 16 bytes each. 200,000 songs as text would be many megabytes to take apart at the start.
    private struct File: Codable {
        var version: Int
        var queue: Data
        var originalOrder: Data
        var currentIndex: Int?
        var seconds: Double
    }

    private struct Header: Decodable {
        var version: Int
    }

    /// Every library has a queue of its own. The name follows from the folder of the library and is the same at every start.
    public static func fileName(forLibraryAt path: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in path.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return "play-queue-\(String(hash, radix: 16)).plist"
    }

    public func encoded() throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(File(
            version: Self.currentVersion, queue: Self.pack(queue), originalOrder: Self.pack(originalOrder),
            currentIndex: currentIndex, seconds: seconds
        ))
    }

    /// Nil for a file that is damaged or comes from a newer SonoKeep.
    public init?(data: Data) {
        let decoder = PropertyListDecoder()
        guard let header = try? decoder.decode(Header.self, from: data), header.version == Self.currentVersion,
              let file = try? decoder.decode(File.self, from: data),
              let queue = Self.unpack(file.queue), let order = Self.unpack(file.originalOrder) else { return nil }
        self.init(queue: queue, originalOrder: order, currentIndex: file.currentIndex, seconds: file.seconds)
    }

    private static func pack(_ ids: [UUID]) -> Data {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(ids.count * 16)
        for id in ids {
            withUnsafeBytes(of: id.uuid) { bytes.append(contentsOf: $0) }
        }
        return Data(bytes)
    }

    private static func unpack(_ data: Data) -> [UUID]? {
        guard data.count.isMultiple(of: 16) else { return nil }
        let bytes = [UInt8](data)
        var ids: [UUID] = []
        ids.reserveCapacity(bytes.count / 16)
        bytes.withUnsafeBytes { all in
            for start in stride(from: 0, to: all.count, by: 16) {
                var id: uuid_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
                withUnsafeMutableBytes(of: &id) {
                    $0.copyMemory(from: UnsafeRawBufferPointer(rebasing: all[start..<(start + 16)]))
                }
                ids.append(UUID(uuid: id))
            }
        }
        return ids
    }
}
