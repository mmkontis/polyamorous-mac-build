import AppKit

// A project's own picture (its site's icon, or one you chose) in one color (docs/quiet/SPEC.md, Sidebar): with Look › Project
// icons: Gray every project is in the same gray. The shape is what stands out from the picture's ground, read from its edge; a picture
// with no clear shape (a photo, a line of tiny words) gives none, and the project shows two letters instead.

enum OneColor {
    /// The grid it is worked out on: enough for 20 points on any screen.
    static let side = 72

    /// The shape as an alpha mask on a square, or nil when it would be mush. Off the main thread.
    static func mask(_ picture: CGImage) -> CGImage? {
        guard let p = Pixels(picture) else { return nil }
        let shape = p.alpha.map { $0 > 0.5 ? $0 : 0 }
        guard let found = p.standsOut(from: shape, depth: 0).map(clean), readable(found) else { return nil }
        return image(found)
    }

    /// How much of a picture is drawn at all, 0 to 1.
    static func drawn(_ picture: CGImage) -> Float { Pixels(picture).map { covered($0.alpha) } ?? 0 }

    /// How much of the square a mask covers, 0 to 1.
    static func covered(_ m: [Float]) -> Float { m.reduce(0, +) / Float(m.count) }

    /// Under 6 % (of the square around it: it is drawn that large) it is a few hairs, over 70 % of the picture a blot; mostly half tones is a photo; a wide strip is a word, too small to read.
    private static func readable(_ m: [Float]) -> Bool {
        let c = covered(m)
        guard c <= 0.7, let b = box(m), max(b.width, b.height) >= CGFloat(side) / 5, c * Float(m.count) >= 0.06 * Float(max(b.width, b.height) * max(b.width, b.height)) else { return false }
        let ink = m.filter { $0 > 0.15 }.count, half = m.filter { $0 > 0.15 && $0 < 0.8 }.count
        let w = Float(b.width), h = Float(b.height)
        return Float(half) / Float(ink) < 0.55 && max(w, h) / min(w, h) <= 2.4
    }

    /// Without the crumbs a picture's own soft edge leaves around the mark.
    private static func clean(_ m: [Float]) -> [Float] {
        var out = m, seen = [Bool](repeating: false, count: m.count)
        let few = max(3, m.filter { $0 > 0.15 }.count / 60)
        for start in m.indices where m[start] > 0.15 && !seen[start] {
            var part = [start], next = 0
            seen[start] = true
            while next < part.count {
                let i = part[next], x = i % side
                next += 1
                for (j, near) in [(i - 1, x > 0), (i + 1, x < side - 1), (i - side, i >= side), (i + side, i + side < m.count)] where near && !seen[j] && m[j] > 0.15 {
                    seen[j] = true
                    part.append(j)
                }
            }
            if part.count < few { for i in part { out[i] = 0 } }
        }
        return out
    }

    /// The rectangle its ink stands in.
    private static func box(_ m: [Float]) -> CGRect? {
        var x0 = side, x1 = -1, y0 = side, y1 = -1
        for y in 0..<side { for x in 0..<side where m[y * side + x] > 0.15 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
        return x1 < x0 ? nil : CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
    }

    /// Cut to its ink and centered, a dense shape a little smaller than one of lines, so all marks weigh about the same.
    private static func image(_ m: [Float]) -> CGImage? {
        guard let b = box(m) else { return nil }
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        for i in 0..<m.count { bytes[i * 4 + 3] = UInt8(max(0, min(1, m[i])) * 255) }
        let space = CGColorSpaceCreateDeviceRGB(), info = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let all = bytes.withUnsafeMutableBytes({ CGContext(data: $0.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space, bitmapInfo: info)?.makeImage() }),
              let cut = all.cropping(to: b),
              let out = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info) else { return nil }
        let dense = m.reduce(0, +) / Float(b.width * b.height)
        let room = CGFloat(side) * (dense > 0.62 ? 0.72 : dense > 0.4 ? 0.8 : 0.86), k = room / max(b.width, b.height)
        out.interpolationQuality = .high
        out.draw(cut, in: CGRect(x: (CGFloat(side) - b.width * k) / 2, y: (CGFloat(side) - b.height * k) / 2, width: b.width * k, height: b.height * k))
        return out.makeImage()
    }

    /// The picture on the grid.
    private struct Pixels {
        var rgb: [SIMD3<Float>] = [], alpha: [Float] = []
        private var n: Int { OneColor.side }

        init?(_ img: CGImage) {
            let n = OneColor.side, w = CGFloat(img.width), h = CGFloat(img.height)
            guard w > 0, h > 0 else { return nil }
            var bytes = [UInt8](repeating: 0, count: n * n * 4)
            let drawn = bytes.withUnsafeMutableBytes { b -> Bool in
                guard let c = CGContext(data: b.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                let k = CGFloat(n) / max(w, h)
                c.interpolationQuality = .high
                c.draw(img, in: CGRect(x: (CGFloat(n) - w * k) / 2, y: (CGFloat(n) - h * k) / 2, width: w * k, height: h * k))
                return true
            }
            guard drawn else { return nil }
            rgb.reserveCapacity(n * n); alpha.reserveCapacity(n * n)
            for i in 0..<(n * n) {
                let a = Float(bytes[i * 4 + 3]) / 255
                alpha.append(a)
                rgb.append(a < 0.02 ? .zero : SIMD3(Float(bytes[i * 4]), Float(bytes[i * 4 + 1]), Float(bytes[i * 4 + 2])) / (255 * a))
            }
        }

        /// What stands out inside `shape`. A full square or disc is a ground with something on it: its color is read along
        /// its edge (a slope of colors too), and what differs from it is the mark. Any other shape is the mark itself.
        func standsOut(from shape: [Float], depth: Int) -> [Float]? {
            guard let b = OneColor.box(shape) else { return nil }
            let solid = shape.map { $0 > 0.5 }, count = solid.filter { $0 }.count
            guard depth < 3, Double(count) / Double(b.width * b.height) >= 0.68, count >= n * n / 5 else { return shape }
            guard let ground = Ground(self, solid) else { return nil }
            var far = [Float](repeating: 0, count: n * n), some: [Float] = []
            some.reserveCapacity(count)
            for i in 0..<(n * n) where solid[i] {
                let d = rgb[i] - ground.at(i % n, i / n)
                far[i] = (d * d).sum().squareRoot()
                some.append(far[i])
            }
            some.sort()
            let most = some[min(some.count - 1, some.count * 985 / 1000)]
            // Nothing on it: a plain blot says nothing in gray, unless it is itself what stood out of the picture.
            guard most > 0.14 else { return depth == 0 ? nil : shape }
            var mark = [Float](repeating: 0, count: n * n)
            for i in 0..<(n * n) where solid[i] { mark[i] = max(0, min(1, (far[i] / most - 0.2) / 0.28)) * alpha[i] }
            // Only a little on it, two eyes in a face: the face is the mark, with the eyes left open.
            if OneColor.covered(mark) < 0.06, OneColor.covered(shape) <= 0.7 { return zip(shape, mark).map { max(0, $0 - $1) } }
            // A disc on a white square has its own letter inside: looked for once more, and kept when there is enough of it.
            if let inner = standsOut(from: mark, depth: depth + 1), OneColor.covered(inner) >= 0.06 || OneColor.covered(mark) > 0.7 { return inner }
            return mark
        }
    }

    /// The color a shape's edge has, as a plane over the picture. None when the edge has no one color, as in a photo.
    private struct Ground {
        private var o = SIMD3<Float>.zero, dx = SIMD3<Float>.zero, dy = SIMD3<Float>.zero
        func at(_ x: Int, _ y: Int) -> SIMD3<Float> { o + dx * Self.unit(x) + dy * Self.unit(y) }
        private static func unit(_ v: Int) -> Float { Float(v) / Float(OneColor.side) - 0.5 }

        init?(_ p: Pixels, _ solid: [Bool]) {
            let n = OneColor.side
            // Two in from the edge, where a thin outline and the soft last pixel are over.
            func inside(_ s: [Bool]) -> [Bool] {
                var o = s
                for y in 0..<n { for x in 0..<n where s[y * n + x] {
                    if x == 0 || y == 0 || x == n - 1 || y == n - 1 || !s[y * n + x - 1] || !s[y * n + x + 1] || !s[(y - 1) * n + x] || !s[(y + 1) * n + x] { o[y * n + x] = false }
                } }
                return o
            }
            let two = inside(inside(solid)), three = inside(two)
            let edge = (0..<(n * n)).filter { two[$0] && !three[$0] }
            guard edge.count > 24 else { return nil }
            // It starts from the middle color of the edge, so a mark that touches it doesn't count.
            func middle(_ k: Int) -> Float { let v = edge.map { p.rgb[$0][k] }.sorted(); return v[v.count / 2] }
            o = SIMD3(middle(0), middle(1), middle(2))
            var share: Float = 0
            for reach in [Float(0.34), 0.2] {
                let near = edge.filter { let d = p.rgb[$0] - at($0 % n, $0 / n); return (d * d).sum().squareRoot() < reach }
                share = Float(near.count) / Float(edge.count)
                guard share > 0.55 else { return nil }
                fit(p, near)
            }
        }

        /// Least squares for color = o + dx * x + dy * y.
        private mutating func fit(_ p: Pixels, _ at: [Int]) {
            var sx: Float = 0, sy: Float = 0, sxx: Float = 0, sxy: Float = 0, syy: Float = 0
            var c = SIMD3<Float>.zero, cx = SIMD3<Float>.zero, cy = SIMD3<Float>.zero
            for i in at {
                let x = Self.unit(i % OneColor.side), y = Self.unit(i / OneColor.side), v = p.rgb[i]
                sx += x; sy += y; sxx += x * x; sxy += x * y; syy += y * y
                c += v; cx += v * x; cy += v * y
            }
            let m = Float(at.count)
            let vx = sxx - sx * sx / m, vy = syy - sy * sy / m, vxy = sxy - sx * sy / m, det = vx * vy - vxy * vxy
            guard det > 0.001 else { (o, dx, dy) = (c / m, .zero, .zero); return }
            let ax = cx - c * (sx / m), ay = cy - c * (sy / m)
            dx = (ax * vy - ay * vxy) / det
            dy = (ay * vx - ax * vxy) / det
            o = c / m - dx * (sx / m) - dy * (sy / m)
        }
    }
}
