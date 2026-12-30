import CoreGraphics
import Foundation

// Colors as the eye sees them, the one color a logo is remembered by, and many colors in one soft, still picture. The
// sidebar takes its color from the projects with these (ProjectLight.swift).

/// A color in OKLab: at the same `l` two colors look equally light, so words read the same on all of them, and what lies
/// between two of them never turns muddy.
struct OKLab: Equatable, Sendable {
    var l = 0.0, a = 0.0, b = 0.0

    init(l: Double, a: Double, b: Double) { (self.l, self.a, self.b) = (l, a, b) }
    /// `hue` in degrees.
    init(l: Double, chroma: Double, hue: Double) { self.init(l: l, a: chroma * cos(hue * .pi / 180), b: chroma * sin(hue * .pi / 180)) }
    /// From sRGB, 0 to 1.
    init(red: Double, green: Double, blue: Double) {
        func line(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let r = line(red), g = line(green), b = line(blue)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        self.init(l: 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                  a: 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                  b: 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    var chroma: Double { (a * a + b * b).squareRoot() }
    var hue: Double { let d = atan2(b, a) * 180 / .pi; return d < 0 ? d + 360 : d }

    /// In sRGB as it comes, a part under 0 or over 1 where sRGB can't show it.
    private var raw: (Double, Double, Double) {
        let l = pow(self.l + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(self.l - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(self.l - 0.0894841775 * a - 1.2914855480 * b, 3)
        return (4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
    }

    /// In sRGB, 0 to 1.
    var rgb: (red: Double, green: Double, blue: Double) {
        func curve(_ c: Double) -> Double { let c = min(1, max(0, c)); return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055 }
        let r = raw
        return (curve(r.0), curve(r.1), curve(r.2))
    }

    /// The same light and hue with as much of its color as a screen can show. Cut part by part, a pale blue turned cyan.
    var shown: OKLab {
        func fits(_ c: OKLab) -> Bool { let r = c.raw; return min(r.0, r.1, r.2) > -0.0005 && max(r.0, r.1, r.2) < 1.0005 }
        guard !fits(self) else { return self }
        var low = 0.0, high = 1.0
        for _ in 0..<14 { let k = (low + high) / 2; if fits(OKLab(l: l, a: a * k, b: b * k)) { low = k } else { high = k } }
        return OKLab(l: l, a: a * low, b: b * low)
    }

    /// The color a picture is remembered by: the hue most of its color has, strong colors counting more. None when it is
    /// black, white and gray.
    static func main(of picture: CGImage) -> OKLab? {
        let n = 32
        var bytes = [UInt8](repeating: 0, count: n * n * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let c = CGContext(data: &bytes, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: space,
                                                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.interpolationQuality = .medium
        c.draw(picture, in: CGRect(x: 0, y: 0, width: n, height: n))
        var bins = [Double](repeating: 0, count: 36), drawn = 0.0, dots: [(color: OKLab, much: Double)] = []
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let alpha = Double(bytes[i + 3]) / 255
            guard alpha > 0.3 else { continue }
            drawn += alpha
            func part(_ k: Int) -> Double { min(1, Double(bytes[i + k]) / 255 / alpha) }
            let color = OKLab(red: part(0), green: part(1), blue: part(2))
            guard color.chroma > 0.035 else { continue }
            dots.append((color, alpha * color.chroma))
            bins[Int(color.hue / 10) % 36] += alpha * color.chroma
        }
        // A few colored dots on a gray logo don't make it a colored one.
        guard Double(dots.count) > drawn * 0.03, let best = bins.indices.max(by: { near(bins, $0) < near(bins, $1) }) else { return nil }
        var sum = OKLab(l: 0, a: 0, b: 0), all = 0.0
        for d in dots {
            let off = abs(d.color.hue - Double(best * 10 + 5)), away = min(off, 360 - off)
            guard away <= 25 else { continue }
            sum.l += d.color.l * d.much; sum.a += d.color.a * d.much; sum.b += d.color.b * d.much; all += d.much
        }
        return all > 0 ? OKLab(l: sum.l / all, a: sum.a / all, b: sum.b / all) : nil
    }
    /// A hue with its two neighbors, for one that falls between two.
    private static func near(_ bins: [Double], _ i: Int) -> Double { bins[(i + 35) % 36] * 0.6 + bins[i] + bins[(i + 1) % 36] * 0.6 }
}

/// Many colors in one still picture: soft fields around its edge that run into each other and out into the paper.
enum ColorMesh {
    /// The hues in the order they lie in the picture: around the circle, from the widest gap between two of them on. So
    /// each runs into one close to it, and opposite ones, which would meet in gray, are far apart. In degrees; those closer
    /// than 14 to each other are one.
    static func order(_ hues: [Double]) -> [Double] {
        var h: [Double] = []
        for x in hues.sorted() where h.isEmpty || x - h[h.count - 1] >= 14 { h.append(x) }
        if h.count > 1, h[0] + 360 - h[h.count - 1] < 14 { h.removeLast() }
        guard h.count > 1 else { return h }
        func gap(_ i: Int) -> Double { i == 0 ? h[0] + 360 - h[h.count - 1] : h[i] - h[i - 1] }
        let first = h.indices.max { gap($0) < gap($1) }!
        return Array(h[first...]) + h[..<first].map { $0 + 360 }
    }

    /// A hue for each field. Only the hues there are, none made up between two: what lies between comes from their meeting.
    /// One alone gets its close neighbors, so that it lives too.
    static func spread(_ hues: [Double], over count: Int) -> [Double] {
        var h = order(hues)
        guard let one = h.first else { return [] }
        if h.count == 1 { h = [one - 24, one, one + 24] }
        return (0..<count).map { h[min(h.count - 1, Int((Double($0) + 0.5) / Double(count) * Double(h.count)))] }
    }

    /// A hue as it looks well this pale or this deep, at the lightness `l`. A pale yellow is khaki unless it is lighter than the
    /// rest, and a deep one is olive unless it leans to amber.
    static func tone(_ hue: Double, l light: Double, chroma: Double) -> OKLab {
        var h = hue.truncatingRemainder(dividingBy: 360)
        if h < 0 { h += 360 }
        /// How yellow it is, 0 to 1: most at 100 degrees, not at all from 50 down and from 150 up.
        let yellow = max(0, h < 100 ? (h - 50) / 50 : (150 - h) / 50)
        if light > 0.5 { return OKLab(l: light + 0.018 * yellow, chroma: chroma, hue: h < 100 ? h - 8 * yellow : h).shown }
        // Red to amber this deep is a heavy brown: less of it.
        let warm = max(0, 1 - abs(h - 50) / 70)
        return OKLab(l: light, chroma: chroma * (1 - 0.38 * warm - 0.12 * yellow), hue: h < 115 ? h - 34 * yellow : h).shown
    }

    /// A soft field of color: its middle and how far it reaches, in parts of the picture's width and height.
    struct Field { var x, y, wide, high: Double }
    /// Around the edge from the top right over the left side to the bottom right. Open at the right, where a list's words
    /// stand: there the paper shows, and the two ends of the row of hues never meet.
    static let fields = [Field(x: 0.86, y: -0.02, wide: 0.95, high: 0.30), Field(x: 0.02, y: 0.09, wide: 1.06, high: 0.35), Field(x: -0.08, y: 0.39, wide: 0.94, high: 0.33),
                         Field(x: -0.08, y: 0.68, wide: 0.90, high: 0.32), Field(x: 0.08, y: 0.97, wide: 1.06, high: 0.32), Field(x: 0.92, y: 1.04, wide: 0.92, high: 0.32)]

    /// `hues` in one picture for a tall, narrow place; it is stretched to it. `chroma`: how colorful, around the lightness `l`.
    static func picture(_ hues: [Double], l light: Double, chroma: Double, paper: OKLab, width: Int = 120, height: Int = 336) -> CGImage? {
        guard !hues.isEmpty else { return nil }
        let pools = zip(fields, spread(hues, over: fields.count)).enumerated().map { i, p in
            (at: p.0, color: tone(p.1, l: light + (i % 2 == 0 ? 0.004 : -0.004), chroma: chroma))
        }
        var bytes = [UInt8](repeating: 255, count: width * height * 4), seed: UInt32 = 0x9E37_79B9
        for row in 0..<height {
            for col in 0..<width {
                let u = (Double(col) + 0.5) / Double(width), v = (Double(row) + 0.5) / Double(height)
                // Bent a little, so the fields run into each other instead of standing there as discs.
                let x = u + 0.07 * sin(7.5 * v + 0.6), y = v + 0.022 * sin(3.1 * u + 9 * v)
                var l = 0.0, a = 0.0, b = 0.0, all = 1e-9, bare = 1.0
                for p in pools {
                    let dx = (x - p.at.x) / p.at.wide, dy = (y - p.at.y) / p.at.high, far = (dx * dx + dy * dy).squareRoot()
                    guard far < 1 else { continue }
                    let c = cos(far * .pi / 2), w = c * c
                    l += p.color.l * w; a += p.color.a * w; b += p.color.b * w; all += w; bare *= 1 - w
                }
                let on = (1 - bare) / all
                let c = OKLab(l: paper.l * bare + l * on, a: paper.a * bare + a * on, b: paper.b * bare + b * on).rgb, i = (row * width + col) * 4
                for (j, part) in [c.red, c.green, c.blue].enumerated() {
                    // Rounded up or down by chance, so that pale and dark colors don't step.
                    seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
                    bytes[i + j] = UInt8(min(255, max(0, part * 255 + Double(seed % 1000) / 1000)))
                }
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let data = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
