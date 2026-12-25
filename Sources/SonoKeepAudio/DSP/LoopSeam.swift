/// Takes the click out of a repeating section. Its end and its start hardly ever fit together, so the last value before the
/// repeat fades into the music after it. The section keeps its length, and nothing gets louder than it was.
struct LoopSeam {
    static let seconds = 0.004

    private var last: (left: Float, right: Float) = (0, 0)
    private var from: (left: Float, right: Float) = (0, 0)
    private var frames = 1
    private var position = 1

    /// The music goes on somewhere else for another reason, which has its own fade.
    mutating func reset() { self = LoopSeam() }

    /// The last frame of everything that is played, also outside a section: playback can be behind its end already.
    mutating func played(left: Float, right: Float) { last = (left, right) }

    /// The next frames come from the start of the section.
    mutating func wrapped(sampleRate: Double) {
        from = last
        frames = max(1, Int(sampleRate * Self.seconds))
        position = 0
    }

    /// Every block of the section goes through here. `keepsSamples` is for bit-perfect and DSD output.
    mutating func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, count: Int, keepsSamples: Bool = false) {
        guard count > 0 else { return }
        if keepsSamples { position = frames }
        for i in 0..<min(count, frames - position) {
            position += 1
            let x = Float(position) / Float(frames + 1)
            let share = x * x * (3 - 2 * x)
            left[i] = from.left + (left[i] - from.left) * share
            right[i] = from.right + (right[i] - from.right) * share
        }
        played(left: left[count - 1], right: right[count - 1])
    }
}
