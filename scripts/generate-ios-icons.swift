// swift scripts/generate-ios-icons.swift <catalog> <contact-sheet.png>
import AppKit
import ImageIO
import UniformTypeIdentifiers

precondition(CommandLine.arguments.count == 3)
let catalog = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
func canvas(_ width: Int = 1024, _ height: Int = 1024, alpha: Bool = false) -> CGContext {
    let bitmapInfo = alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
    return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                     bytesPerRow: width * 4, space: cs, bitmapInfo: bitmapInfo)!
}
func write(_ image: CGImage, to url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    precondition(CGImageDestinationFinalize(dest))
}

// Shared geometry from package-app.sh. The mask is used only on the proof sheet.
func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: cs, components: [r, g, b, a])!
}

/// True Apple macOS Big Sur–Sequoia continuous-curvature squircle (cubic Bézier corner smoothing ≈ 0.6, r = 0.2237 * side).
func makeAppleSquirclePath(in rect: CGRect) -> CGPath {
    let w = rect.width
    let h = rect.height
    let x0 = rect.minX
    let y0 = rect.minY
    let x1 = rect.maxX
    let y1 = rect.maxY

    let r = min(w, h) * 0.2237
    let p = min(r * 1.528665, min(w, h) * 0.5)
    let c1 = r * 1.088493
    let c2 = r * 0.868407
    let c3 = r * 0.631494
    let c4 = r * 0.372824
    let c5 = r * 0.169060
    let c6 = r * 0.074911

    let path = CGMutablePath()
    path.move(to: CGPoint(x: x0 + p, y: y1))
    path.addLine(to: CGPoint(x: x1 - p, y: y1))

    // Top-right corner
    path.addCurve(to: CGPoint(x: x1 - c3, y: y1 - c6), control1: CGPoint(x: x1 - c1, y: y1), control2: CGPoint(x: x1 - c2, y: y1))
    path.addCurve(to: CGPoint(x: x1 - c6, y: y1 - c3), control1: CGPoint(x: x1 - c4, y: y1 - c5), control2: CGPoint(x: x1 - c5, y: y1 - c4))
    path.addCurve(to: CGPoint(x: x1, y: y1 - p), control1: CGPoint(x: x1, y: y1 - c2), control2: CGPoint(x: x1, y: y1 - c1))

    path.addLine(to: CGPoint(x: x1, y: y0 + p))

    // Bottom-right corner
    path.addCurve(to: CGPoint(x: x1 - c6, y: y0 + c3), control1: CGPoint(x: x1, y: y0 + c1), control2: CGPoint(x: x1, y: y0 + c2))
    path.addCurve(to: CGPoint(x: x1 - c3, y: y0 + c6), control1: CGPoint(x: x1 - c5, y: y0 + c4), control2: CGPoint(x: x1 - c4, y: y0 + c5))
    path.addCurve(to: CGPoint(x: x1 - p, y: y0), control1: CGPoint(x: x1 - c2, y: y0), control2: CGPoint(x: x1 - c1, y: y0))

    path.addLine(to: CGPoint(x: x0 + p, y: y0))

    // Bottom-left corner
    path.addCurve(to: CGPoint(x: x0 + c3, y: y0 + c6), control1: CGPoint(x: x0 + c1, y: y0), control2: CGPoint(x: x0 + c2, y: y0))
    path.addCurve(to: CGPoint(x: x0 + c6, y: y0 + c3), control1: CGPoint(x: x0 + c4, y: y0 + c5), control2: CGPoint(x: x0 + c5, y: y0 + c4))
    path.addCurve(to: CGPoint(x: x0, y: y0 + p), control1: CGPoint(x: x0, y: y0 + c2), control2: CGPoint(x: x0, y: y0 + c1))

    path.addLine(to: CGPoint(x: x0, y: y1 - p))

    // Top-left corner
    path.addCurve(to: CGPoint(x: x0 + c6, y: y1 - c3), control1: CGPoint(x: x0, y: y1 - c1), control2: CGPoint(x: x0, y: y1 - c2))
    path.addCurve(to: CGPoint(x: x0 + c3, y: y1 - c6), control1: CGPoint(x: x0 + c5, y: y1 - c4), control2: CGPoint(x: x0 + c4, y: y1 - c5))
    path.addCurve(to: CGPoint(x: x0 + p, y: y1), control1: CGPoint(x: x0 + c2, y: y1), control2: CGPoint(x: x0 + c1, y: y1))

    path.closeSubpath()
    return path
}

/// Smooth continuous anisotropic conical sheen across a pressed vinyl/master disc.
func drawAnisotropicSheen(ctx: CGContext, center: CGPoint, radius: CGFloat, peakAlpha: CGFloat, angleOffset: CGFloat = 0.68) {
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    let slices = 720
    let step = (2.0 * CGFloat.pi) / CGFloat(slices)
    for i in 0..<slices {
        let a0 = CGFloat(i) * step
        let a1 = a0 + step + 0.003
        let mid = a0 + step * 0.5
        let intensity = pow(max(0, cos(2.0 * (mid - angleOffset))), 4.5)
        if intensity < 0.004 { continue }
        let wedge = CGMutablePath()
        wedge.move(to: .zero)
        wedge.addArc(center: .zero, radius: radius, startAngle: a0, endAngle: a1, clockwise: false)
        wedge.closeSubpath()
        ctx.addPath(wedge)
        ctx.setFillColor(rgba(1, 1, 1, peakAlpha * intensity))
        ctx.fillPath()
    }
    ctx.restoreGState()
}

let paper = 0xF4F3EF, ink = 0x111214
func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    rgba(CGFloat(hex >> 16)/255, CGFloat(hex >> 8 & 255)/255, CGFloat(hex & 255)/255, alpha)
}
func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
func circle(_ r: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: -r, y: -r, width: 2*r, height: 2*r), transform: nil)
}
func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
}
extension CGContext {
    func layer(_ body: () -> Void) {
        saveGState()
        body()
        restoreGState()
    }
    func paint(_ path: CGPath, _ hex: Int, _ alpha: CGFloat = 1) {
        setFillColor(color(hex, alpha))
        addPath(path)
        fillPath()
    }
    func outline(_ path: CGPath, _ width: CGFloat, _ hex: Int, _ alpha: CGFloat = 1) {
        setStrokeColor(color(hex, alpha))
        setLineWidth(width)
        addPath(path)
        strokePath()
    }
    func raised(_ path: CGPath, _ hex: Int, _ x: CGFloat, _ y: CGFloat, _ blur: CGFloat, _ opacity: CGFloat) {
        layer {
            setShadow(offset: CGSize(width: x, height: y), blur: blur, color: color(0, opacity))
            paint(path, hex)
        }
    }
    func satin(_ path: CGPath, _ shades: [Int], _ start: CGPoint, _ end: CGPoint) {
        layer {
            addPath(path)
            clip()
            let stops: [CGFloat] = shades.count == 3 ? [0, 0.55, 1] : [0, 1]
            let gradient = CGGradient(colorsSpace: cs, colors: shades.map { color($0) } as CFArray, locations: stops)!
            drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
    }
    func grain(brushed: Bool = false) {
        var state: UInt64 = 21
        let pixels = data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            var noise = 0
            for x in 0..<width {
                if !brushed || x % 32 == 0 {
                    state = state &* 6364136223846793005 &+ 1
                    noise = Int(state >> 32) % 5 - 2
                }
                let offset = y * bytesPerRow + x * 4
                for i in offset..<(offset + 3) { pixels[i] = UInt8(clamping: Int(pixels[i]) + noise) }
            }
        }
    }
}

enum Style: String, CaseIterable {
    case primary, dark, tinted, braunDial, reelToReel, monochrome, vermilionSquare
    var title: String {
        switch self {
        case .primary: "SonoKeep"
        case .dark: "Dark"
        case .tinted: "Tinted"
        case .braunDial: "Studio Dial"
        case .reelToReel: "Reel to Reel"
        case .monochrome: "Monochrome"
        case .vermilionSquare: "Vermilion Dial"
        }
    }
}

func archive(_ c: CGContext, _ style: Style) {
    let mono = style == .monochrome, tinted = style == .tinted
    let dark = style == .dark || tinted
    let field = box(0, 0, 1024, 1024, 0)
    if style == .dark {
        // Apple HIG (iOS 18+): keep the Dark icon background transparent so the system dark backdrop shows through.
        c.clear(CGRect(x: 0, y: 0, width: 1024, height: 1024))
    } else if mono || tinted {
        c.paint(field, mono ? ink : 0x101010)
    } else {
        c.satin(field, [0xF4F3F1, 0xE2E2E2, 0xD0D1D2],
                point(512, 1024), point(512, 0))
    }
    // Expand the Mac's 824 pt chassis to the full iOS canvas.
    let s: CGFloat = 1024 * 1024 / 824
    c.translateBy(x: 512, y: 512)
    c.scaleBy(x: s, y: s)
    c.layer {
        c.translateBy(x: 0.055, y: 0)
        let r: CGFloat = 0.258
        let disc = circle(r)
        if mono {
            c.paint(disc, paper)
        } else {
            c.raised(disc, tinted ? 0x121212 : ink, 7, -20, 37, 0.30)
            let shades = dark ? [0x858585, 0x434343, 0x292929] : [0x323438, 0x1D1E21, 0x141517]
            c.satin(disc, shades, point(-0.4*r, r), point(0.4*r, -r))
            drawAnisotropicSheen(ctx: c, center: .zero, radius: r, peakAlpha: 0.17)
            c.outline(circle(r - 0.0011), 0.0022, 0xFFFFFF, dark ? 0.45 : 0.10)
        }
        for i in 5...9 {
            c.outline(circle(r * CGFloat(i)/10), 0.002, mono ? ink : 0xFFFFFF, mono ? 0.68 : 0.085)
        }
        let label = r * 0.365
        if mono || tinted {
            c.paint(circle(label), mono ? ink : 0xFFFFFF)
        } else {
            c.satin(circle(label), [0xF4652F, 0xDA4B1E], point(0, label), point(0, -label))
        }
        c.outline(circle(r * 0.145), 0.0024, 0, 0.22)
        c.paint(circle(r * 0.118), tinted ? 0x181818 : mono ? paper : 0xECEBEA)
    }
    c.translateBy(x: -0.312, y: -0.279)
    let sleeve = box(0, 0, 0.37, 0.558, 0.044)
    if mono {
        c.outline(sleeve, 0.026, ink)
        c.paint(sleeve, paper)
    } else {
        c.raised(sleeve, tinted ? 0x121212 : ink, 22, -17, 40, 0.38)
        let shades = dark ? [0xEFEFEF, 0xC9C9C9, 0xA8A8A8] : [0x3B3D41, 0x292B2E, 0x212226]
        c.satin(sleeve, shades, point(0, 0.558), point(0.37, 0))
        c.outline(sleeve, 0.0028, 0xFFFFFF, 0.16)
    }
    let mark = mono ? ink : dark ? 0x202020 : 0xFFFFFF
    c.paint(box(0.0544, 0, 0.0032, 0.558, 0), 0, mono ? 1 : 0.45)
    c.paint(box(0.0581, 0, 0.0022, 0.558, 0), 0xFFFFFF, 0.09)
    c.paint(box(0.098, 0.444, 0.114, 0.032, 0.016), dark || mono ? mark : 0xF2F3F4, mono ? 1 : 0.94)
    c.paint(box(0.098, 0.072, 0.168, 0.014, 0.007), mark, mono ? 1 : 0.25)
    c.paint(box(0.098, 0.098, 0.105, 0.014, 0.007), mark, mono ? 1 : 0.15)
}

func dial(_ c: CGContext, red: Bool) {
    c.paint(box(0, 0, 1024, 1024, 0), red ? 0xDF4622 : 0xEFECE6)
    c.grain()
    c.translateBy(x: 512, y: 512)
    if red {
        c.satin(circle(365), [0x922912, 0xFF8056], point(0, 365), point(0, -365))
        c.paint(circle(356), ink)
        c.satin(circle(338), [0x313235, 0x1B1C1F], point(-90, 338), point(90, -338))
        for r in [310, 295, 280, 265] { c.outline(circle(CGFloat(r)), 2, paper, 0.12) }
        c.paint(circle(128), paper)
        c.paint(circle(35), ink)
        c.rotate(by: -.pi/6)
        c.paint(box(-15, 212, 30, 126, 3), paper)
    } else {
        for i in 0..<60 {
            let major = i % 5 == 0
            c.paint(major ? box(-7, 342, 14, 68, 2) : box(-3, 370, 6, 40, 1), 0x262626)
            c.rotate(by: .pi/30)
        }
        c.satin(circle(314), [0x807D75, 0xFFFFFF], point(0, 314), point(0, -314))
        c.paint(circle(302), 0x252525)
        c.raised(circle(278), 0xB5B0A6, 3, -12, 23, 0.45)
        c.satin(circle(276), [0xFFFFFF, 0xB9B6AF], point(-120, 276), point(120, -276))
        c.satin(circle(262), [0xF7F5EF, 0xE1DED5], point(-90, 262), point(90, -262))
        c.rotate(by: .pi/3)
        c.translateBy(x: 0, y: 191)
        c.paint(circle(38), 0xE34824)
    }
}

func deck(_ c: CGContext) {
    c.paint(box(0, 0, 1024, 1024, 0), 0x1C1D20)
    c.grain(brushed: true)
    let tape = CGMutablePath()
    tape.move(to: point(132, 556))
    tape.addLine(to: point(250, 276))
    tape.addQuadCurve(to: point(295, 246), control: point(260, 246))
    tape.addLine(to: point(729, 246))
    tape.addQuadCurve(to: point(774, 276), control: point(764, 246))
    tape.addLine(to: point(892, 556))
    c.outline(tape, 19, 0x090909)
    c.outline(tape, 9, 0x856A57)
    for x: CGFloat in [295, 729] {
        c.layer {
            c.translateBy(x: x, y: 293)
            c.satin(circle(42), [0xEEEEEB, 0x77787A], point(0, 42), point(0, -42))
            c.paint(circle(24), ink)
            c.paint(circle(10), 0xB6B6B2)
        }
    }
    c.paint(box(396, 253, 232, 73, 12), 0x414246)
    c.paint(box(406, 316, 212, 5, 2), 0x939395)
    c.layer {
        c.translateBy(x: 512, y: 191)
        c.paint(circle(18), 0xF6B347)
    }
    for x: CGFloat in [286, 738] {
        c.layer {
            c.translateBy(x: x, y: 611)
            c.raised(circle(214), ink, 2, -10, 22, 0.6)
            c.satin(circle(211), [0xDDDCD8, 0x929395, 0xC3C4C3], point(-60, 211), point(60, -211))
            drawAnisotropicSheen(ctx: c, center: .zero, radius: 210, peakAlpha: 0.31)
            c.outline(circle(208), 3, paper, 0.65)
            c.outline(circle(194), 2, ink, 0.25)
            c.paint(circle(55), 0x303135)
            c.paint(circle(32), paper)
            c.paint(circle(15), ink)
            c.rotate(by: x < 512 ? 0.24 : -0.24)
            for _ in 0..<3 {
                let cut = CGMutablePath()
                cut.addArc(center: .zero, radius: 126, startAngle: 0.96, endAngle: .pi - 0.96, clockwise: false)
                c.setLineCap(.round)
                c.outline(cut, 100, paper, 0.5)
                c.outline(cut, 94, 0x171619)
                for r: CGFloat in [105, 117, 129, 141, 153] {
                    let winding = CGMutablePath()
                    winding.addArc(center: .zero, radius: r, startAngle: 0.74, endAngle: .pi - 0.74, clockwise: false)
                    c.outline(winding, 2, 0x59463A, 0.65)
                }
                c.rotate(by: 2 * .pi/3)
            }
        }
    }
}

func manifest(_ directory: URL, images: [[String: Any]]? = nil) throws {
    var json: [String: Any] = ["info": ["author": "xcode", "version": 1]]
    json["images"] = images
    let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: directory.appendingPathComponent("Contents.json"))
}

let proof = canvas(1540, 550)
proof.interpolationQuality = .high
try FileManager.default.createDirectory(at: catalog, withIntermediateDirectories: true)
try manifest(catalog)
var primaryEntries = [[String: Any]]()
for (index, style) in Style.allCases.enumerated() {
    let c = canvas(alpha: style == .dark)
    switch style {
    case .braunDial, .vermilionSquare: dial(c, red: style == .vermilionSquare)
    case .reelToReel: deck(c)
    default: archive(c, style)
    }
    let image = c.makeImage()!
    let variant = style == .dark || style == .tinted
    let primary = style == .primary || variant
    let name = primary ? "AppIcon" : "AppIcon-" + style.rawValue
    let directory = catalog.appendingPathComponent(name + ".appiconset")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let filename = (variant ? "AppIcon-" + style.title : name) + "-1024.png"
    write(image, to: directory.appendingPathComponent(filename))
    var entry: [String: Any] = ["filename": filename, "idiom": "universal", "platform": "ios", "size": "1024x1024"]
    if variant { entry["appearances"] = [["appearance": "luminosity", "value": style.rawValue]] }
    if primary { primaryEntries.append(entry) }
    try manifest(directory, images: primary ? primaryEntries : [entry])

    for row in 0...1 {
        let x = CGFloat(index * 220), y = CGFloat(row * 275)
        proof.paint(box(x, y, 220, 275, 0), row == 0 ? 0x303337 : 0xE2E4E7)
        let rect = CGRect(x: x+25, y: y+74, width: 170, height: 170)
        proof.layer {
            proof.addPath(makeAppleSquirclePath(in: rect))
            proof.clip()
            if style == .dark {
                // Simulate Apple's iOS 18 system dark icon gradient backdrop behind the transparent Dark icon.
                proof.satin(box(rect.minX, rect.minY, rect.width, rect.height, 0),
                            [0x313236, 0x1E1F22, 0x141517],
                            point(rect.midX, rect.maxY), point(rect.midX, rect.minY))
            }
            proof.draw(image, in: rect)
        }
        let label = NSAttributedString(string: style.title, attributes: [
            .font: NSFont.systemFont(ofSize: 17, weight: .medium),
            .foregroundColor: row == 0 ? NSColor.white : NSColor.black
        ])
        let line = CTLineCreateWithAttributedString(label)
        proof.textPosition = point(x + 110 - label.size().width/2, y + 34)
        CTLineDraw(line, proof)
    }
}
write(proof.makeImage()!, to: URL(fileURLWithPath: CommandLine.arguments[2]))
