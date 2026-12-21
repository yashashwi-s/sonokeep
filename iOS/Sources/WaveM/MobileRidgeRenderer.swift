import SwiftUI
import SonoKeepCore

struct MobileRidgeRenderer: View {
    let frame: BenchFrame
    let flat: Bool
    let depth: Int
    let cursor: Double
    let ink: WaveKReferencePalette

    static func columns(_ bins: [Float], frame: BenchFrame, width: Int) -> [LogSpectrumColumnReading?] {
        BenchGeometry.mapLinearBinsToLogColumns(magnitudesDB: bins, sampleRate: frame.sampleRate,
                                                fftSize: frame.fftSize, columnCount: width)
    }

    var body: some View {
        Canvas(opaque: true, rendersAsynchronously: true) { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(ink.instrumentPaper.color))
            let rows = frame.waterfallRidges
            let width = min(512, max(2, Int(size.width)))
            let h = size.height / CGFloat(max(1, rows.count))
            for index in rows.indices.reversed() {
                let readings = Self.columns(rows[index], frame: frame, width: width)
                if flat {
                    let y = size.height - CGFloat(index + 1) * h
                    let pitch = size.width / CGFloat(width)
                    for case let column? in readings {
                        let level = min(1, max(0, 1 + Double(column.peakDB)/100))
                        let box = CGRect(x: CGFloat(column.columnIndex)*pitch, y: y, width: pitch, height: h)
                        context.fill(Path(box), with: .color(ink.prussian.color.opacity(level)))
                    }
                    if depth == index {
                        context.stroke(Path(CGRect(x: 0, y: y, width: size.width, height: h)),
                                       with: .color(ink.terracottaLow.color), lineWidth: 1.5)
                    }
                } else {
                    let polygon = BenchGeometry.obliqueRidgePolygon(ridgeDB: readings.map { $0?.peakDB ?? -100 },
                        rowIndex: index, totalRows: rows.count, plotSize: size)
                    var fill = Path()
                    fill.addLines(polygon.fillPolygon)
                    context.fill(fill, with: .color(ink.instrumentPaper.color))
                    var trace = Path()
                    for (i, point) in polygon.tracePoints.enumerated() where readings[i] != nil {
                        if i == 0 || readings[i-1] == nil { trace.move(to: point) }
                        else { trace.addLine(to: point) }
                    }
                    let color = index == depth ? ink.terracottaLow : index == 0 ? ink.primaryInk : ink.steelReference
                    context.stroke(trace, with: .color(color.color), lineWidth: index == depth ? 2 : 1)
                }
            }
            let age = Double(depth)/Double(max(1, rows.count-1))
            let skew = flat ? 0 : BenchGeometry.defaultObliqueSkewFraction
            let x = size.width * (cursor * (1-skew) + age * skew)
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
