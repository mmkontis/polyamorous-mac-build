import AppKit

// Draws the Coworker Code icon (mark B, "Helmet", of docs/brand-marks/index.html): a one-color helmet on a dark
// macOS squircle. A dome with a flat base, a visor cut out of it, and two block cursors for eyes. No color.
// HelmetGlyph in Sources/CoworkerCode/Onboarding.swift draws the same shapes for the first-run window.
//
//   swift Resources/make-icon-helmet.swift <out.png> [dark|light]

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: make-icon-helmet.swift <out.png> [dark|light]"); exit(1) }
let light = args.count >= 3 && args[2] == "light"

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

let S = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Work top-down like a design tool: y grows downwards.
ctx.translateBy(x: 0, y: CGFloat(S)); ctx.scaleBy(x: 1, y: -1)
ctx.setShouldAntialias(true); ctx.interpolationQuality = .high

/// Rounded rect with Apple's continuous corners (the curve runs 1.53 r along each edge, no visible tangent break).
func continuousRect(_ r: CGRect, radius: CGFloat) -> CGPath {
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

// 1. Squircle on the standard 824 point grid with a soft drop shadow, filled top to bottom.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = continuousRect(tile, radius: 185)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.30).cgColor)
ctx.addPath(squircle); ctx.setFillColor(rgb(light ? 0xF4F5F8 : 0x16181C).cgColor); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(squircle); ctx.clip()
let fill = CGGradient(colorsSpace: cs, colors: (light ? [rgb(0xFFFFFF), rgb(0xE9EBF0)] : [rgb(0x262930), rgb(0x0C0D10)]).map(\.cgColor) as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(fill, start: CGPoint(x: 0, y: tile.minY), end: CGPoint(x: 0, y: tile.maxY), options: [])
// A thin rim just inside the edge (the stroke is clipped to its inner half).
ctx.addPath(squircle); ctx.setLineWidth(11)
ctx.setStrokeColor((light ? rgb(0x0E1015, 0.13) : rgb(0xFFFFFF, 0.15)).cgColor); ctx.strokePath()
ctx.restoreGState()

// 2. The helmet, on the page's 120 point grid (the tile is 6...114), 10% larger about the middle.
let glyph = CGMutablePath()
glyph.move(to: CGPoint(x: 29, y: 82))
glyph.addLine(to: CGPoint(x: 29, y: 61))
glyph.addArc(center: CGPoint(x: 60, y: 61), radius: 31, startAngle: .pi, endAngle: 0, clockwise: false)
glyph.addLine(to: CGPoint(x: 91, y: 82))
glyph.addQuadCurve(to: CGPoint(x: 85, y: 88), control: CGPoint(x: 91, y: 88))
glyph.addLine(to: CGPoint(x: 35, y: 88))
glyph.addQuadCurve(to: CGPoint(x: 29, y: 82), control: CGPoint(x: 29, y: 88))
glyph.closeSubpath()
glyph.addRoundedRect(in: CGRect(x: 36, y: 51, width: 48, height: 26), cornerWidth: 13, cornerHeight: 13)
glyph.addRoundedRect(in: CGRect(x: 46.5, y: 57.5, width: 6.5, height: 13), cornerWidth: 2, cornerHeight: 2)
glyph.addRoundedRect(in: CGRect(x: 67, y: 57.5, width: 6.5, height: 13), cornerWidth: 2, cornerHeight: 2)

let scale = tile.width / 108 * 1.1
ctx.saveGState()
ctx.translateBy(x: tile.midX, y: tile.midY); ctx.scaleBy(x: scale, y: scale); ctx.translateBy(x: -60, y: -60)
ctx.addPath(glyph)
ctx.setFillColor(rgb(light ? 0x0E1015 : 0xFFFFFF).cgColor)
ctx.fillPath(using: .evenOdd)
ctx.restoreGState()

let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[1]))
print("wrote \(args[1]) (\(light ? "light" : "dark"))")
