/// Where in the ring a fade begins and ends, `.max` while unknown. The decoder writes it, everyone else asks what is heard.
final class HeardFade: Sendable {
    private let from = CompatAtomicUInt64(.max)
    private let to = CompatAtomicUInt64(.max)

    func reset() {
        from.store(.max, ordering: .releasing)
        to.store(.max, ordering: .releasing)
    }

    func note(isRunning: Bool, blockStart: UInt64, blockFrames: Int) {
        let isNoted = from.load(ordering: .relaxed) != .max && to.load(ordering: .relaxed) == .max
        if isRunning, !isNoted {
            to.store(.max, ordering: .releasing)
            from.store(blockStart, ordering: .releasing)
        } else if !isRunning, isNoted {
            to.store(blockStart &+ UInt64(max(0, blockFrames)), ordering: .releasing)
        }
    }

    /// `heard` counts the frames already played: when it is exactly where the fade begins, nothing of the fade was heard yet.
    func isAudible(at heard: UInt64) -> Bool {
        heard > from.load(ordering: .acquiring) && heard < to.load(ordering: .acquiring)
    }

    /// Whether any of the `frames` frames that end at `end` belongs to the fade.
    func touches(blockEndingAt end: UInt64, frames: Int) -> Bool {
        end > from.load(ordering: .acquiring) && end &- min(end, UInt64(max(0, frames))) < to.load(ordering: .acquiring)
    }
}
