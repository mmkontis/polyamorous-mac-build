import AppKit

// Draws the Coworker Code icon: the Coworker robot on an orange macOS squircle, with a black face screen
// and glowing eyes and smile. It is the orange sibling of the blue Coworker icon.
//
//   swift Resources/make-icon-orange.swift <out.png> [variant]
//
// Variants: white-orange (default, the shipped icon), cream-white, white-white.

struct Variant {
    var shellTop: NSColor
    var shellBottom: NSColor
    var glow: NSColor      // eyes and smile
    var glowCore: NSColor  // brighter centre of the strokes
    var coreWidth: CGFloat // of the 34 point eye stroke
}

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

let variants: [String: Variant] = [
    "white-orange": Variant(shellTop: rgb(0xFFFFFF), shellBottom: rgb(0xEDE7E2), glow: rgb(0xFF7A2F), glowCore: rgb(0xFFA061), coreWidth: 18),
    "cream-white": Variant(shellTop: rgb(0xFFF8EF), shellBottom: rgb(0xEFDFCC), glow: rgb(0xFFA868), glowCore: rgb(0xFFF4E6), coreWidth: 24),
    "white-white": Variant(shellTop: rgb(0xFFFFFF), shellBottom: rgb(0xEDE7E2), glow: rgb(0xFF8A45), glowCore: rgb(0xFFF8F0), coreWidth: 24),
]

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: make-icon-orange.swift <out.png> [variant]"); exit(1) }
let name = args.count >= 3 ? args[2] : "white-orange"
guard let v = variants[name] else { print("unknown variant \(name): \(variants.keys.sorted())"); exit(1) }

let S = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Work top-down like a design tool: y grows downwards.
ctx.translateBy(x: 0, y: CGFloat(S)); ctx.scaleBy(x: 1, y: -1)
ctx.setShouldAntialias(true); ctx.interpolationQuality = .high

/// Superellipse |x/a|^n + |y/b|^n = 1, the shape macOS uses for app icons (n about 5).
func superellipse(cx: CGFloat, cy: CGFloat, a: CGFloat, b: CGFloat, n: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let steps = 720
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = cx + a * (c < 0 ? -1 : 1) * pow(abs(c), 2 / n)
        let y = cy + b * (s < 0 ? -1 : 1) * pow(abs(s), 2 / n)
        i == 0 ? p.move(to: CGPoint(x: x, y: y)) : p.addLine(to: CGPoint(x: x, y: y))
    }
    p.closeSubpath()
    return p
}

func linear(_ colors: [NSColor], _ locs: [CGFloat], from: CGPoint, to: CGPoint) {
    let g = CGGradient(colorsSpace: cs, colors: colors.map(\.cgColor) as CFArray, locations: locs)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func radial(_ colors: [NSColor], _ locs: [CGFloat], at c: CGPoint, radius: CGFloat) {
    let g = CGGradient(colorsSpace: cs, colors: colors.map(\.cgColor) as CFArray, locations: locs)!
    ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: radius, options: [])
}

func clip(_ p: CGPath, _ body: () -> Void) {
    ctx.saveGState(); ctx.addPath(p); ctx.clip(); body(); ctx.restoreGState()
}

/// Rounded rect with Apple's continuous corners (the curve runs 1.53 r along each edge, no visible tangent break).
func continuousRect(_ r: CGRect, radius: CGFloat) -> CGPath {
    // One corner, from the top edge round to the right edge: (distance from the right edge, distance from the top) / radius.
    let k: [(CGFloat, CGFloat)] = [(1.52866471, 0), (1.08849323, 0), (0.86840689, 0), (0.66993427, 0.06549600),
        (0.37820837, 0.16656140), (0.16656151, 0.37820884), (0.06549569, 0.66993493),
        (0, 0.86840701), (0, 1.08849299), (0, 1.52866483)]
    let corners: [(swap: Bool, map: (CGFloat, CGFloat) -> CGPoint)] = [
        (false, { CGPoint(x: r.maxX - $0 * radius, y: r.minY + $1 * radius) }),  // top right
        (true, { CGPoint(x: r.maxX - $0 * radius, y: r.maxY - $1 * radius) }),   // bottom right
        (false, { CGPoint(x: r.minX + $0 * radius, y: r.maxY - $1 * radius) }),  // bottom left
        (true, { CGPoint(x: r.minX + $0 * radius, y: r.minY + $1 * radius) }),   // top left
    ]
    let p = CGMutablePath()
    for (i, c) in corners.enumerated() {
        let pts = k.map { c.swap ? c.map($0.1, $0.0) : c.map($0.0, $0.1) }
        i == 0 ? p.move(to: pts[0]) : p.addLine(to: pts[0])
        for j in stride(from: 1, to: pts.count, by: 3) { p.addCurve(to: pts[j + 2], control1: pts[j], control2: pts[j + 1]) }
    }
    p.closeSubpath()
    return p
}

// 1. Squircle on the standard 824 point grid with a soft drop shadow.
let squircle = continuousRect(CGRect(x: 100, y: 100, width: 824, height: 824), radius: 185)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.30).cgColor)
ctx.addPath(squircle); ctx.setFillColor(rgb(0xE8743B).cgColor); ctx.fillPath()
ctx.restoreGState()

// Head, screen and body geometry (top-down coordinates).
let head = superellipse(cx: 512, cy: 468, a: 306, b: 298, n: 2.15)
let screen = superellipse(cx: 512, cy: 486, a: 240, b: 188, n: 2.9)
let body: CGPath = {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 408, y: 690))
    p.addLine(to: CGPoint(x: 408, y: 792))
    p.addCurve(to: CGPoint(x: 262, y: 872), control1: CGPoint(x: 408, y: 842), control2: CGPoint(x: 340, y: 852))
    p.addCurve(to: CGPoint(x: 150, y: 1000), control1: CGPoint(x: 196, y: 890), control2: CGPoint(x: 160, y: 940))
    p.addLine(to: CGPoint(x: 874, y: 1000))
    p.addCurve(to: CGPoint(x: 762, y: 872), control1: CGPoint(x: 864, y: 940), control2: CGPoint(x: 828, y: 890))
    p.addCurve(to: CGPoint(x: 616, y: 792), control1: CGPoint(x: 684, y: 852), control2: CGPoint(x: 616, y: 842))
    p.addLine(to: CGPoint(x: 616, y: 690))
    p.closeSubpath()
    return p
}()

clip(squircle) {
    // 2. Orange, lighter at the top.
    linear([rgb(0xF78C45), rgb(0xEC7536), rgb(0xDD5F27)], [0, 0.5, 1], from: CGPoint(x: 512, y: 100), to: CGPoint(x: 512, y: 924))
    // Soft halo behind the head, like the blue Coworker icon.
    radial([rgb(0xFFFFFF, 0.24), rgb(0xFFFFFF, 0.08), rgb(0xFFFFFF, 0)], [0, 0.55, 1], at: CGPoint(x: 512, y: 470), radius: 440)

    // 3. Body (neck and shoulders), cut by the squircle.
    clip(body) {
        linear([v.shellTop, v.shellBottom], [0, 1], from: CGPoint(x: 512, y: 760), to: CGPoint(x: 512, y: 924))
        // The head's shadow on the neck.
        linear([rgb(0x5A2A12, 0.28), rgb(0x5A2A12, 0)], [0, 1], from: CGPoint(x: 512, y: 748), to: CGPoint(x: 512, y: 846))
    }

    // 4. Head shell with a shadow onto the body and background.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: rgb(0x6B2E10, 0.35).cgColor)
    ctx.addPath(head); ctx.setFillColor(v.shellTop.cgColor); ctx.fillPath()
    ctx.restoreGState()
    clip(head) {
        linear([v.shellTop, v.shellTop, v.shellBottom], [0, 0.45, 1], from: CGPoint(x: 512, y: 170), to: CGPoint(x: 512, y: 766))
    }

    // 5. Black face screen, set into the shell.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 4), blur: 10, color: NSColor.black.withAlphaComponent(0.28).cgColor)
    ctx.addPath(screen); ctx.setFillColor(rgb(0x0E0E10).cgColor); ctx.fillPath()
    ctx.restoreGState()
    clip(screen) {
        linear([rgb(0x1C1C21), rgb(0x0E0E10), rgb(0x08080A)], [0, 0.55, 1], from: CGPoint(x: 512, y: 298), to: CGPoint(x: 512, y: 674))
        // Faint gloss across the top of the glass.
        let gloss = superellipse(cx: 492, cy: 322, a: 236, b: 92, n: 2.2)
        clip(gloss) {
            linear([rgb(0xFFFFFF, 0.10), rgb(0xFFFFFF, 0)], [0, 1], from: CGPoint(x: 512, y: 232), to: CGPoint(x: 512, y: 400))
        }
    }

    // 6. Smiling eyes and mouth, glowing on the black glass.
    let face = CGMutablePath()
    for ex in [CGFloat(406), 618] {
        face.move(to: CGPoint(x: ex - 48, y: 472))
        face.addArc(center: CGPoint(x: ex, y: 472), radius: 48, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
    }
    let smile = CGMutablePath()
    smile.move(to: CGPoint(x: 438, y: 562))
    smile.addQuadCurve(to: CGPoint(x: 586, y: 562), control: CGPoint(x: 512, y: 586))
    smile.addQuadCurve(to: CGPoint(x: 438, y: 562), control: CGPoint(x: 512, y: 652))
    smile.closeSubpath()

    func drawFace(_ color: NSColor, eyeWidth: CGFloat, smileStroke: CGFloat) {
        ctx.setStrokeColor(color.cgColor); ctx.setFillColor(color.cgColor)
        ctx.setLineCap(.round); ctx.setLineJoin(.round)
        ctx.setLineWidth(eyeWidth); ctx.addPath(face); ctx.strokePath()
        ctx.setLineWidth(smileStroke); ctx.addPath(smile); ctx.drawPath(using: .fillStroke)
    }
    clip(screen) {
        // Two glow passes, then the strokes themselves.
        for (blur, alpha) in [(CGFloat(46), CGFloat(0.55)), (CGFloat(18), CGFloat(0.85))] {
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: blur, color: v.glow.withAlphaComponent(alpha).cgColor)
            drawFace(v.glow, eyeWidth: 34, smileStroke: 16)
            ctx.restoreGState()
        }
        drawFace(v.glow, eyeWidth: 34, smileStroke: 16)
        // A lighter core inside the strokes, like a lit tube, with the same rim on eyes and smile.
        let rim = (34 - v.coreWidth) / 2
        drawFace(v.glowCore, eyeWidth: v.coreWidth, smileStroke: max(0.1, 16 - 2 * rim))
    }

    // 7. A thin light rim just inside the squircle edge.
    ctx.saveGState()
    ctx.addPath(squircle); ctx.setLineWidth(3); ctx.setStrokeColor(rgb(0xFFFFFF, 0.18).cgColor); ctx.strokePath()
    ctx.restoreGState()
}

let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[1]))
print("wrote \(args[1]) (\(name))")
