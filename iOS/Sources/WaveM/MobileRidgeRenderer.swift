import Foundation
import SwiftUI
import SonoKeepCore

private struct LogColumnMapKey: Hashable {
    let binCount: Int
    let fftSize: Int
    let width: Int
    let sampleRateBits: UInt64
}

private struct LogBinMapping {
    let binIndex: Int
    let columnIndex: Int
    let frequencyHz: Double
}

private final class LogColumnTableCache: @unchecked Sendable {
    static let shared = LogColumnTableCache()
    private let lock = NSLock()
    private var storage: [LogColumnMapKey: [LogBinMapping]] = [:]

    func mappings(binCount: Int, fftSize: Int, width: Int, sampleRate: Double) -> [LogBinMapping] {
        guard binCount > 1, fftSize >= 2, width > 0, sampleRate.isFinite, sampleRate > 0 else { return [] }
        let key = LogColumnMapKey(
            binCount: binCount,
            fftSize: fftSize,
            width: width,
            sampleRateBits: sampleRate.bitPattern
        )
        lock.lock()
        if let cached = storage[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let nyquist = sampleRate * 0.5
        let upperHz = min(nyquist, min(BenchGeometry.defaultMaxFrequencyHz, nyquist))
        let lowerHz = max(1e-3, min(BenchGeometry.defaultMinFrequencyHz, upperHz * 0.5))
        guard upperHz > lowerHz else { return [] }

        let binSpacing = sampleRate / Double(fftSize)
        let maxBin = min(binCount - 1, fftSize / 2)
        guard 1 <= maxBin else { return [] }
        let logSpan = log2(upperHz / lowerHz)

        var result: [LogBinMapping] = []
        result.reserveCapacity(maxBin)
        for k in 1...maxBin {
            let hz = Double(k) * binSpacing
            guard hz >= lowerHz, hz <= upperHz else { continue }
            let t = log2(hz / lowerHz) / logSpan
            let col = min(width - 1, max(0, Int((t * Double(width)).rounded(.down))))
            result.append(LogBinMapping(binIndex: k, columnIndex: col, frequencyHz: hz))
        }

        lock.lock()
        if storage.count >= 24 {
            storage.removeAll(keepingCapacity: true)
        }
        storage[key] = result
        lock.unlock()
        return result
    }
}

struct MobileRidgeRenderer: View {
    let frame: BenchFrame
    let flat: Bool
    let depth: Int
    let cursor: Double
    let ink: WaveKReferencePalette

    static func columns(_ bins: [Float], frame: BenchFrame, width: Int) -> [LogSpectrumColumnReading?] {
        guard !bins.isEmpty, width > 0 else { return [] }
        let mappings = LogColumnTableCache.shared.mappings(
            binCount: bins.count,
            fftSize: frame.fftSize,
            width: width,
            sampleRate: frame.sampleRate
        )
        var result = Array<LogSpectrumColumnReading?>(repeating: nil, count: width)
        for entry in mappings {
            let db = bins[entry.binIndex]
            guard db.isFinite else { continue }
            if let existing = result[entry.columnIndex] {
                if db > existing.peakDB {
                    result[entry.columnIndex] = LogSpectrumColumnReading(
                        columnIndex: entry.columnIndex,
                        peakDB: db,
                        peakFrequencyHz: entry.frequencyHz,
                        binIndex: entry.binIndex
                    )
                }
            } else {
                result[entry.columnIndex] = LogSpectrumColumnReading(
                    columnIndex: entry.columnIndex,
                    peakDB: db,
                    peakFrequencyHz: entry.frequencyHz,
                    binIndex: entry.binIndex
                )
            }
        }
        return result
    }

    static func interpolatedDB(
        from readings: [LogSpectrumColumnReading?],
        floorDB: Float = BenchGeometry.defaultMinDB
    ) -> [Float] {
        guard !readings.isEmpty else { return [] }
        var values = Array(repeating: floorDB, count: readings.count)
        var prevIndex: Int?
        var prevDB = floorDB
        for i in readings.indices {
            guard let reading = readings[i] else { continue }
            values[i] = reading.peakDB
            if let start = prevIndex, i - start > 1 {
                let span = Float(i - start)
                for j in (start + 1)..<i {
                    let t = Float(j - start) / span
                    values[j] = prevDB + (reading.peakDB - prevDB) * t
                }
            }
            prevIndex = i
            prevDB = reading.peakDB
        }
        return values
    }

    var body: some View {
        Canvas(opaque: true, rendersAsynchronously: true) { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(ink.instrumentPaper.color))
            let rows = frame.waterfallRidges
            let width = min(512, max(2, Int(size.width)))
            let h = size.height / CGFloat(max(1, rows.count))
            for index in rows.indices.reversed() {
                let readings = Self.columns(rows[index], frame: frame, width: width)
                let interpolated = Self.interpolatedDB(from: readings)
                if flat {
                    let y = size.height - CGFloat(index + 1) * h
                    let pitch = size.width / CGFloat(width)
                    if let first = readings.firstIndex(where: { $0 != nil }),
                       let last = readings.lastIndex(where: { $0 != nil }) {
                        for col in first...last {
                            let level = min(1, max(0, 1 + Double(interpolated[col]) / 100))
                            let box = CGRect(x: CGFloat(col) * pitch, y: y, width: pitch, height: h)
                            context.fill(Path(box), with: .color(ink.prussian.color.opacity(level)))
                        }
                    }
                    if depth == index {
                        context.stroke(Path(CGRect(x: 0, y: y, width: size.width, height: h)),
                                       with: .color(ink.terracottaLow.color), lineWidth: 1.5)
                    }
                } else {
                    let polygon = BenchGeometry.obliqueRidgePolygon(
                        ridgeDB: interpolated,
                        rowIndex: index,
                        totalRows: rows.count,
                        plotSize: size
                    )
                    var fill = Path()
                    fill.addLines(polygon.fillPolygon)
                    context.fill(fill, with: .color(ink.instrumentPaper.color))
                    var trace = Path()
                    var started = false
                    for (i, point) in polygon.tracePoints.enumerated() where readings[i] != nil {
                        if !started {
                            trace.move(to: point)
                            started = true
                        } else {
                            trace.addLine(to: point)
                        }
                    }
                    let color = index == depth ? ink.terracottaLow : index == 0 ? ink.primaryInk : ink.steelReference
                    context.stroke(trace, with: .color(color.color), lineWidth: index == depth ? 2 : 1)
                }
            }
            let age = Double(depth) / Double(max(1, rows.count - 1))
            let skew = flat ? 0 : BenchGeometry.defaultObliqueSkewFraction
            let x = size.width * (cursor * (1 - skew) + age * skew)
            context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(ink.terracottaLow.color))
        }
    }
}

struct BenchScopePrint: View {
    let samples: [Float]
    let scale: Float
    let ink: WaveKReferencePalette
    var body: some View {
        Canvas { context, size in
            let count = max(1, Int(size.width))
            let spans = BenchGeometry.decimateMinMax(samples: samples, pixelWidth: count)
            let mid = size.height / 2
            let amp = mid / CGFloat(max(0.01, scale) * 4)
            var path = Path()
            for (i, span) in spans.enumerated() {
                let x = CGFloat(i) * size.width / CGFloat(max(1, spans.count - 1))
                let start = CGPoint(x: x, y: mid - CGFloat(span.min) * amp)
                if i == 0 { path.move(to: start) } else { path.addLine(to: start) }
                path.addLine(to: CGPoint(x: x, y: mid - CGFloat(span.max)*amp))
            }
            var rules = Path()
            for i in 0...10 {
                let x = size.width * CGFloat(i)/10
                rules.move(to: CGPoint(x: x, y: 0))
                rules.addLine(to: CGPoint(x: x, y: size.height))
            }
            rules.move(to: CGPoint(x: 0, y: mid))
            rules.addLine(to: CGPoint(x: size.width, y: mid))
            context.stroke(rules, with: .color(ink.secondaryInk.color.opacity(0.4)), lineWidth: 0.5)
            context.stroke(path, with: .color(ink.celadonHigh.color), lineWidth: 1.5)
        }.clipped()
    }
}
