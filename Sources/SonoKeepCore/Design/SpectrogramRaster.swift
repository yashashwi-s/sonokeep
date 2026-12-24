import Foundation

/// The waterfall as one picture of whole points, in place of up to 3,072 separate shapes for every new column.
public enum SpectrogramRaster: Sendable {
    /// Colours for magnitudes 0 to 1 in 256 steps, interpolated between the palette's stops.
    public static func colors(for palette: LiveSpectrogramPalette) -> [StudioSRGB] { tables[palette] ?? [] }

    private static let tables = Dictionary(uniqueKeysWithValues: LiveSpectrogramPalette.allCases.map { palette in
        let stops = palette.stops.compactMap { stop in StudioSRGB(hex: stop.hex).map { (at: Double(stop.position), color: $0) } }
        return (palette, (0..<256).map { step -> StudioSRGB in
            let t = Double(step) / 255
            guard let first = stops.first, let last = stops.last else { return StudioSRGB(red: t, green: t, blue: t) }
            guard let next = stops.firstIndex(where: { t <= $0.at }) else { return last.color }
            guard next > 0 else { return first.color }
            let a = stops[next - 1], b = stops[next]
            let f = (t - a.at) / max(0.0001, b.at - a.at)
            func mix(_ part: KeyPath<StudioSRGB, Double>) -> Double {
                a.color[keyPath: part] + (b.color[keyPath: part] - a.color[keyPath: part]) * f
            }
            return StudioSRGB(red: mix(\.redComponent), green: mix(\.greenComponent), blue: mix(\.blueComponent))
        })
    })

    /// RGBA, top row first, `ceil(width) * ceil(height)` pixels. The newest row of `history` is the right-hand column,
    /// band 0 is at the bottom. Silence keeps the first colour.
    public static func pixels(_ history: SpectrogramHistoryBuffer, colors: [StudioSRGB], width: Double, height: Double) -> [UInt8] {
        guard colors.count == 256, width > 0, height > 0, width < 16_384, height < 16_384 else { return [] }
        let across = Int(width.rounded(.up)), down = Int(height.rounded(.up))
        let words = colors.map { UInt32(littleEndian: UInt32($0.r) | UInt32($0.g) << 8 | UInt32($0.b) << 16 | 0xFF00_0000) }
        let columnWidth = width / Double(history.maxFrames), bandHeight = height / Double(history.bandCount)
        let firstColumn = history.maxFrames - history.count
        let bandRows = (0..<history.bandCount).map { band -> Range<Int> in
            let bottom = height - Double(band) * bandHeight, top = height - Double(band + 1) * bandHeight
            let start = max(0, Int(top.rounded(.down)))
            return start..<max(start, min(down, start + max(1, Int((bottom - top).rounded(.up)))))
        }
        var bytes = [UInt8](repeating: 0, count: across * down * 4)
        bytes.withUnsafeMutableBytes { raw in
            let pixels = raw.bindMemory(to: UInt32.self)
            pixels.update(repeating: words[0])
            for index in 0..<history.count {
                let row = history.frame(at: index)
                let left = Int((Double(firstColumn + index) * columnWidth).rounded(.down))
                let right = min(across, max(left + 1, Int((Double(firstColumn + index + 1) * columnWidth).rounded(.up))))
                for band in 0..<row.count where row[band] > 0.004 {
                    let color = words[min(255, max(0, Int((row[band] * 255).rounded())))]
                    for y in bandRows[band] {
                        for x in left..<right { pixels[y * across + x] = color }
                    }
                }
            }
        }
        return bytes
    }
}
