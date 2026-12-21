import SwiftUI
import SonoKeepCore

/// The same sample projection drives the live instrument and offscreen renders.
/// Empty log columns have no bin. Only measured columns contribute to the trace.
struct RidgeRenderer: View {
    let frame: BenchFrame
    let ink: WaveKReferencePalette
    let flat: Bool
    let selected: Int
    let fsPerDiv: Float
    let cursor: Double
    @Environment(\.colorSchemeContrast) var contrast

    var body: some View {
        Canvas { context, size in
            let scopeHeight = size.height * 0.33
            let waterfall = CGSize(width: size.width, height: size.height - scopeHeight - 24)
            guard waterfall.height > 0 else { return }
            let weight: CGFloat = contrast == .increased ? 2 : 1.5
            var grid = Path()
            for i in 0...10 {
                let x = size.width * CGFloat(i)/10
                grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: scopeHeight))
            }
            for i in 0...8 {
                let y = scopeHeight * CGFloat(i)/8
                grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(grid, with: .color(ink.steelReference.color.opacity(0.44)), lineWidth: 0.5)
            let spans = BenchGeometry.decimateMinMax(samples: frame.scopeSamples, pixelWidth: max(1, Int(size.width*2)))
            var scope = Path()
            let amplitude = scopeHeight / (8*CGFloat(fsPerDiv))
            for (i, span) in spans.enumerated() {
                let x = CGFloat(i) * size.width / CGFloat(max(1, spans.count-1))
                let top = CGPoint(x: x, y: scopeHeight/2-CGFloat(span.max)*amplitude)
                if i == 0 { scope.move(to: top) } else { scope.addLine(to: top) }
                scope.addLine(to: CGPoint(x: x, y: scopeHeight/2-CGFloat(span.min)*amplitude))
            }
            var upper = context
            upper.clip(to: Path(CGRect(x: 0, y: 0, width: size.width, height: scopeHeight)))
            upper.stroke(scope, with: .color(ink.primaryInk.color), lineWidth: weight)
            var lower = context
            lower.translateBy(x: 0, y: scopeHeight+12)
            let maxHz = min(20_000.0, max(40.0, frame.sampleRate / 2.0))
            let skew: CGFloat = flat ? 0.0 : CGFloat(BenchGeometry.defaultObliqueSkewFraction)
            let span: CGFloat = 1.0 - skew
            var wfGrid = Path()
            for tickHz in [20.0, 200.0, 2_000.0, maxHz] where tickHz <= maxHz + 1.0 {
                let frac = CGFloat(max(0.0, min(1.0, log(tickHz / 20.0) / log(maxHz / 20.0))))
                let frontX = waterfall.width * (frac * span)
                let backX = waterfall.width * (frac * span + skew)
                wfGrid.move(to: CGPoint(x: backX, y: 0))
                wfGrid.addLine(to: CGPoint(x: frontX, y: waterfall.height))
            }
            for step in 0...4 {
                let progress = CGFloat(step) / 4.0
                let gy = waterfall.height * progress
                let leftX = waterfall.width * (skew * (1.0 - progress))
                let rightX = leftX + waterfall.width * span
                wfGrid.move(to: CGPoint(x: leftX, y: gy))
                wfGrid.addLine(to: CGPoint(x: rightX, y: gy))
            }
            lower.stroke(wfGrid, with: .color(ink.steelReference.color.opacity(0.28)), lineWidth: 0.5)
            let width = max(2, Int(size.width))
            let rows = min(48, frame.waterfallRidges.count)
            for index in (0..<rows).reversed() {
                let bins = BenchGeometry.mapLinearBinsToLogColumns(magnitudesDB: frame.waterfallRidges[index],
                    sampleRate: frame.sampleRate, fftSize: frame.fftSize, columnCount: width)
                let shade = index == selected ? ink.celadonHigh.color : ink.primaryInk.color
                if flat {
                    let h = waterfall.height/CGFloat(rows)
                    let y = waterfall.height-h*CGFloat(index+1)
                    for case let reading? in bins {
                        let alpha = min(1, max(0, Double(reading.peakDB+100)/100))
                        let rect = CGRect(x: CGFloat(reading.columnIndex), y: y, width: 1, height: h)
                        lower.fill(Path(rect), with: .color(shade.opacity(alpha)))
                    }
                } else {
                    let polygon = BenchGeometry.obliqueRidgePolygon(ridgeDB: bins.map { $0?.peakDB ?? -100 },
                        rowIndex: index, totalRows: 48, plotSize: waterfall)
                    let trace = polygon.tracePoints.indices.compactMap { bins[$0] == nil ? nil : polygon.tracePoints[$0] }
                    guard let first = trace.first, let last = trace.last else { continue }
                    var path = Path()
                    path.addLines(trace)
                    var paper = path
                    paper.addLine(to: CGPoint(x: last.x, y: polygon.baselineY))
                    paper.addLine(to: CGPoint(x: first.x, y: polygon.baselineY))
                    paper.closeSubpath()
                    lower.fill(paper, with: .color(ink.instrumentPaper.color))
                    lower.stroke(path, with: .color(shade), lineWidth: index == selected ? weight+0.5 : 0.8)
                }
            }
            let x = size.width*cursor
            context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(ink.terracottaLow.color))
        }
        .accessibilityHidden(true)
    }
}
