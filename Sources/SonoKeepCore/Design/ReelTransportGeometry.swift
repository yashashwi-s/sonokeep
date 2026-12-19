import Foundation

/// Logical deck coordinates, with positive y down. Snap only when projecting onto the display,
/// so rounding cannot change tape area or accumulate angular drift.
public struct ReelTransportGeometry: Sendable, Hashable {
    public struct Point: Sendable, Hashable {
        public let x: Double
        public let y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }

        public func snapped(scale: Double, displayScale: Double) -> Self {
            let density = max(1, displayScale)
            func project(_ value: Double) -> Double { (value * scale * density).rounded() / density }
            return Self(x: project(x), y: project(y))
        }
    }

    public struct TapeGuide: Sendable, Hashable {
        public let packContact: Point
        public let rollerEntry: Point
        public let rollerExit: Point
        public let headContact: Point
    }

    public static let width = 480.0
    public static let height = 304.0
    public static let supplyCenter = Point(x: 130, y: 108)
    public static let takeUpCenter = Point(x: 350, y: 108)
    public static let flangeRadius = 98.0
    public static let maximumPackRadius = 76.0
    public static let hubRadius = 30.0
    public static let axleRadius = 9.0
    public static let spokeCount = 3
    public static let leftRoller = Point(x: 80, y: 220)
    public static let rightRoller = Point(x: 400, y: 220)
    public static let rollerRadius = 8.0
    public static let headCenter = Point(x: 240, y: 230)
    public static let headWidth = 116.0
    public static let headHeight = 28.0
    public static let tapeWidth = 1.5
    public static let counterCenter = Point(x: 240, y: 278)
    public static let counterWidth = 148.0
    public static let counterHeight = 32.0
    public static let tapeSpeed = 56.0

    public let elapsed: Double
    public let progress: Double?
    public let supplyRadius: Double
    public let takeUpRadius: Double
    /// Both displacements are positive magnitudes. Rotate both reels counterclockwise
    /// for a tape path travelling left to right beneath the head.
    public let supplyAngleRadians: Double
    public let takeUpAngleRadians: Double
    public var counter: String { Self.formatTapeCounter(elapsed) }

    public init(elapsed: Double, duration: Double?) {
        let time = elapsed.isFinite ? max(0, elapsed) : 0
        self.elapsed = time
        let length = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let position = length.map { min(time, $0) } ?? 0
        progress = length.map { position / $0 }
        let p = progress ?? 0
        let h = Self.hubRadius
        let r = Self.maximumPackRadius
        let area = r * r - h * h
        supplyRadius = sqrt(h * h + area * (1 - p))
        takeUpRadius = sqrt(h * h + area * p)
        supplyAngleRadians = 2 * Self.tapeSpeed * position / (r + supplyRadius)
        takeUpAngleRadians = 2 * Self.tapeSpeed * position / (h + takeUpRadius)
    }

    public var supplyGuide: TapeGuide { Self.guide(radius: supplyRadius, mirrored: false) }
    public var takeUpGuide: TapeGuide { Self.guide(radius: takeUpRadius, mirrored: true) }

    private static func guide(radius: Double, mirrored: Bool) -> TapeGuide {
        // Outer tangent normal n satisfies dot(n, b-a) == ra-rb and |n| == 1.
        func tangent(_ a: Point, _ ra: Double, _ b: Point, _ rb: Double) -> (Point, Point) {
            let dx = b.x - a.x, dy = b.y - a.y
            let d2 = dx * dx + dy * dy
            let dr = ra - rb
            let span = sqrt(d2 - dr * dr)
            let nx = (dx * dr - dy * span) / d2
            let ny = (dy * dr + dx * span) / d2
            func contact(_ center: Point, _ r: Double) -> Point {
                let x = center.x + nx * r
                return Point(x: mirrored ? width - x : x, y: center.y + ny * r)
            }
            return (contact(a, ra), contact(b, rb))
        }
        let head = Point(x: headCenter.x - headWidth / 2, y: headCenter.y + headHeight / 2)
        let (pack, entry) = tangent(supplyCenter, radius, leftRoller, rollerRadius)
        let (exit, block) = tangent(leftRoller, rollerRadius, head, 0)
        return TapeGuide(packContact: pack, rollerEntry: entry, rollerExit: exit, headContact: block)
    }

    public static func formatTapeCounter(_ seconds: Double) -> String {
        let ticks = Int64(exactly: (max(0, seconds) * 10).rounded(.down)) ?? 0
        return String(format: "%02lld:%02lld:%02lld.%lld", ticks / 36000, ticks / 600 % 60,
                      ticks / 10 % 60, ticks % 10)
    }
}
