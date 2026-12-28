import SwiftUI

// The graphics cards of a machine (MachinesView.swift), drawn from the side and above, each model with a shape of its own: an H100 is
// an open module with its memory around the chip, an H200 has its cooler on, a GH200 two chips on one board, a T4 is short with green
// stripes. All of it is drawn here, in millimetres, so it is sharp at every size and there is no picture to load.
// With a reading the drawing is live: the chip (or the light on the card's edge) glows as it works, and the memory beside an open
// chip lights up as it fills. The numbers next to it say the same, so nothing is told by colour alone.

// MARK: - Which one it is

struct GPUCard: Hashable {
    enum Shape: String, CaseIterable {
        case h100, h200, gh200, b200, gb200, a100, v100, mi300              // modules
        case h100pcie, h200nvl, a100pcie, l40s, a10, l4, t4                 // server cards, without a fan
        case rtx5090, rtx4090, rtx3090, geforce, pro6000, ada6000, a6000    // with fans
        case plain
    }
    var shape: Shape
    /// What is printed on it: "H100", "RTX 4080".
    var label: String

    /// From what nvidia-smi says ("NVIDIA H100 80GB HBM3", "NVIDIA GeForce RTX 4090") or Slurm ("nvidia_gh200_144g_hbm3e").
    init(_ name: String) {
        let w = name.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init)
        func has(_ l: String...) -> String? { l.first { w.contains($0) } }
        // A slot card says so; the same chip as a module says SXM, or names its kind of memory.
        let slot = has("pcie", "nvl") != nil
        func up(_ s: String) -> String { s.uppercased() }
        if let m = has("gb200", "gb300") { self.init(.gb200, up(m)) }
        else if has("gh200") != nil { self.init(.gh200, "GH200") }
        else if let m = has("b200", "b300", "b100") { self.init(.b200, up(m)) }
        else if has("h200") != nil { self.init(slot ? .h200nvl : .h200, "H200") }
        else if let m = has("h100", "h800", "h20") { self.init(slot ? .h100pcie : .h100, up(m)) }
        else if let m = has("a100", "a800") { self.init(slot ? .a100pcie : .a100, up(m)) }
        else if has("a30") != nil { self.init(.a100pcie, "A30") }
        else if !slot, has("v100") != nil { self.init(.v100, "V100") }
        else if let m = has("l40s", "l40", "a40") { self.init(.l40s, up(m)) }
        else if let m = has("a10g", "a10") { self.init(.a10, up(m)) }
        else if let m = has("l4", "a2") { self.init(.l4, up(m)) }
        else if has("t4", "t4g") != nil { self.init(.t4, "T4") }
        else if let m = w.first(where: { $0.hasPrefix("mi") && Int($0.dropFirst(2).prefix(3)) != nil }) { self.init(.mi300, up(m)) }
        else if w.contains("rtx"), w.contains("pro"), let n = w.first(where: { Int($0) != nil && $0.count == 4 }) { self.init(.pro6000, "PRO " + n) }
        else if w.contains("ada"), let n = w.first(where: { Int($0) != nil && $0.count == 4 }) { self.init(.ada6000, "RTX " + n) }
        else if let m = w.first(where: { $0.range(of: #"^a[2456][05]00$"#, options: .regularExpression) != nil }) { self.init(.a6000, up(m)) }
        else if let n = w.first(where: { $0.range(of: #"^(rtx)?[4568]000$"#, options: .regularExpression) != nil }) { self.init(.a6000, "RTX " + n.suffix(4)) }
        else if let n = w.first(where: { $0.range(of: #"^(rtx|gtx)?([1-6]0[1-9]0|16[56]0)(ti|d)?$"#, options: .regularExpression) != nil }) {
            let d = String(n.filter(\.isNumber)), kind = d.hasPrefix("1") ? "GTX " : "RTX "
            let big = (Int(d.suffix(2)) ?? 0) >= 70          // the smaller ones never came in the maker's own shape
            self.init(big && d.hasPrefix("50") ? .rtx5090 : big && d.hasPrefix("40") ? .rtx4090 : big && d.hasPrefix("30") ? .rtx3090 : .geforce, kind + d)
        } else { self.init(.plain, w.first { $0.range(of: #"^[akmptv][0-9]{1,3}[a-z]?$"#, options: .regularExpression) != nil }.map(up) ?? "GPU") }
    }

    init(_ shape: Shape, _ label: String) { (self.shape, self.label) = (shape, label) }
}

// MARK: - The view

struct GPUArt: View {
    let card: GPUCard
    /// How busy it is, 0 to 100, and how full its memory, 0 to 1. Nil: just the card.
    var use: Double?
    var memory: Double?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { c, size in Iso.draw(card, in: c, size, dark: scheme == .dark, use: use, memory: memory) }
            .accessibilityHidden(true)
    }
}

// MARK: - The pen

/// A colour that can be mixed.
struct Tone {
    var r, g, b: Double
    init(_ hex: Int) { r = Double(hex >> 16 & 255) / 255; g = Double(hex >> 8 & 255) / 255; b = Double(hex & 255) / 255 }
    private init(_ r: Double, _ g: Double, _ b: Double) { (self.r, self.g, self.b) = (r, g, b) }
    func mix(_ o: Tone, _ t: Double) -> Tone { Tone(r + (o.r - r) * t, g + (o.g - g) * t, b + (o.b - b) * t) }
    func up(_ t: Double) -> Tone { mix(Tone(0xFFFFFF), t) }
    func down(_ t: Double) -> Tone { mix(Tone(0x000000), t) }
    var c: Color { Color(.sRGB, red: r, green: g, blue: b) }
    func a(_ o: Double) -> Color { c.opacity(o) }
}

/// What a body is made of: its three sides in the light, which comes from above and a little from the left.
struct Stuff {
    let top: Tone, left: Tone, right: Tone
    init(_ t: Tone, _ l: Tone, _ r: Tone) { (top, left, right) = (t, l, r) }
    init(_ t: Int) { let x = Tone(t); self.init(x, x.down(0.28), x.down(0.5)) }

    static let gold = Stuff(Tone(0xDCC79E), Tone(0xB49A6C), Tone(0x8E774E))
    static let pale = Stuff(Tone(0xE6D8BA), Tone(0xC0AC84), Tone(0x998562))
    static let silver = Stuff(Tone(0xD3D7DC), Tone(0xA3A9B1), Tone(0x7F858D))
    static let copper = Stuff(Tone(0xD98A5B), Tone(0xB06A40), Tone(0x8A4F2E))
    static let coal = Stuff(Tone(0x3B3E44), Tone(0x282A2F), Tone(0x1C1E22))
    static let night = Stuff(Tone(0x2A2C31), Tone(0x1E2024), Tone(0x141518))
    static let gun = Stuff(Tone(0x8B9097), Tone(0x646970), Tone(0x494D53))
    static let chip = Stuff(Tone(0x50545B), Tone(0x34373C), Tone(0x25272B))
}

/// Draws solid things seen from the side and above. x goes down to the right, y down to the left, z up; you see the top, the side
/// that looks to the left (its y is the highest) and the one that looks to the right (its x is the highest). What is further back is
/// drawn first.
struct Iso {
    var c: GraphicsContext
    let s: Double, o: CGPoint
    let dark: Bool
    /// Big enough for the small parts.
    let fine: Bool
    var use: Double?, memory: Double?

    static let cos = 0.8660254

    func at(_ x: Double, _ y: Double, _ z: Double) -> CGPoint { CGPoint(x: o.x + (x - y) * Self.cos * s, y: o.y + ((x + y) / 2 - z) * s) }

    /// On top of something, z high: right is x, down is y.
    func top(_ z: Double) -> CGAffineTransform { let p = at(0, 0, z); return CGAffineTransform(a: Self.cos * s, b: s / 2, c: -Self.cos * s, d: s / 2, tx: p.x, ty: p.y) }
    /// On the side that looks to the left: right is x, down is down, from the height z.
    func left(_ y: Double, _ z: Double) -> CGAffineTransform { let p = at(0, y, z); return CGAffineTransform(a: Self.cos * s, b: s / 2, c: 0, d: s, tx: p.x, ty: p.y) }
    /// On the side that looks to the right: right is away from you, down is down, from the corner at y.
    func right(_ x: Double, _ y: Double, _ z: Double) -> CGAffineTransform { let p = at(x, y, z); return CGAffineTransform(a: Self.cos * s, b: -s / 2, c: 0, d: s, tx: p.x, ty: p.y) }

    func on(_ t: CGAffineTransform, _ body: (GraphicsContext) -> Void) { var g = c; g.concatenate(t); body(g) }

    /// Dark things need a little more light on a dark window.
    func lit(_ t: Tone) -> Tone { dark ? t.up(max(0, 0.13 - (t.r + t.g + t.b) / 3 * 0.2)) : t }

    /// One point on the screen, in millimetres.
    var hair: Double { 1 / s }

    static func corner(_ x: Double, _ y: Double, _ w: Double, _ d: Double, _ r: Double) -> [CGPoint] {
        guard r > 0 else { return [CGPoint(x: x, y: y), CGPoint(x: x + w, y: y), CGPoint(x: x + w, y: y + d), CGPoint(x: x, y: y + d)] }
        var l: [CGPoint] = []
        for (cx, cy, a) in [(x + w - r, y + r, -90.0), (x + w - r, y + d - r, 0), (x + r, y + d - r, 90), (x + r, y + r, 180)] {
            for i in 0...7 { let t = (a + Double(i) * 90 / 7) * .pi / 180; l.append(CGPoint(x: cx + r * Foundation.cos(t), y: cy + r * sin(t))) }
        }
        return l
    }

    static func path(_ l: [CGPoint]) -> Path { Path { $0.addLines(l); $0.closeSubpath() } }

    /// A body: this outline, from the height z, this high.
    func solid(_ l: [CGPoint], _ z: Double, _ h: Double, _ m: Stuff, sheen: Double = 0.1, rim: Double = 0.35) {
        for i in l.indices {
            let a = l[i], b = l[(i + 1) % l.count], nx = b.y - a.y, ny = a.x - b.x, n = (nx * nx + ny * ny).squareRoot()
            guard n > 0, nx + ny > 0.0001 * n else { continue }
            let tone = lit(m.right).mix(lit(m.left), min(1, max(0, (ny / n + 0.15) / 1.15)))
            let q = Path { p in p.addLines([at(a.x, a.y, z + h), at(b.x, b.y, z + h), at(b.x, b.y, z), at(a.x, a.y, z)]); p.closeSubpath() }
            c.fill(q, with: .color(tone.c)); c.stroke(q, with: .color(tone.c), lineWidth: 0.4)
        }
        let p = Self.path(l), r = p.boundingRect, t = lit(m.top)
        on(top(z + h)) { g in
            g.fill(p, with: .linearGradient(Gradient(colors: [t.up(sheen).c, t.c, t.down(sheen * 0.9).c]), startPoint: r.origin, endPoint: CGPoint(x: r.maxX, y: r.maxY)))
            g.stroke(p, with: .color(t.up(rim).a(0.8)), lineWidth: 0.6 * hair)
        }
    }

    func box(_ x: Double, _ y: Double, _ z: Double, _ w: Double, _ d: Double, _ h: Double, _ m: Stuff, r: Double = 0, sheen: Double = 0.08, rim: Double = 0.25) {
        solid(Self.corner(x, y, w, d, r), z, h, m, sheen: sheen, rim: rim)
    }

    /// Small parts in rows, the furthest first.
    func grid(_ x: Double, _ y: Double, _ z: Double, across: Int, down: Int, _ w: Double, _ d: Double, _ h: Double, gap: Double, _ m: Stuff) {
        for j in 0..<down { for i in 0..<across { box(x + Double(i) * (w + gap), y + Double(j) * (d + gap), z, w, d, h, m, sheen: 0.12, rim: 0.2) } }
    }

    func text(_ s: String, _ t: CGAffineTransform, _ x: Double, _ y: Double, _ size: Double, _ colour: Color, anchor: UnitPoint = .leading, weight: Font.Weight = .bold) {
        on(t) { g in g.draw(Text(s).font(.system(size: size, weight: weight, design: .rounded)).foregroundColor(colour), at: CGPoint(x: x, y: y), anchor: anchor) }
    }

    // MARK: light

    static let green = Tone(0x86D91A), amber = Tone(0xFFC94D)

    /// How strongly it glows: not at all when it does nothing.
    var glow: Double { use.map { $0 < 1 ? 0 : 0.3 + 0.7 * min(1, $0 / 100) } ?? 0.45 }

    /// Light that comes out of a shape on a side.
    func shine(_ p: Path, _ t: CGAffineTransform, _ colour: Tone, _ much: Double, wide: Double = 7) {
        guard much > 0.01 else { return }
        c.drawLayer { l in
            l.addFilter(.blur(radius: wide * s))
            l.fill(p.applying(t), with: .color(colour.a((dark ? 0.75 : 0.6) * much)))
        }
    }

    /// The light on a card's edge, on the side that looks to the left.
    func strip(_ x: Double, _ y: Double, _ z: Double, _ w: Double, _ h: Double = 2.6, _ colour: Tone = green) {
        // Never thinner than you can see: on a small drawing it is wider than it would be.
        let h = max(h, 1.9 * hair), p = Path(roundedRect: CGRect(x: x, y: 0, width: w, height: h), cornerRadius: h / 2), t = left(y, z)
        shine(p, t, colour, glow, wide: max(4, 1.6 * hair))
        on(t) { g in g.fill(p, with: .color(colour.mix(Tone(0x3A3D42), 1 - max(0.12, glow)).up(0.25 * glow).c)) }
    }

    // MARK: parts

    /// An open chip on its carrier, in a metal frame: the dies in the middle, the memory over and under them.
    /// `blank`: how many places for memory have none.
    func package(_ x: Double, _ y: Double, _ z: Double, _ w: Double, _ d: Double, frame: Stuff, dies: Int = 1, stacks: Int = 3, blank: Int = 0, colours: [Int] = [0x4E8F3A, 0xC9B84A, 0x7FB04B, 0x7A5CA8], ram: Stuff = .chip) {
        box(x, y, z, w, d, 5, frame, r: 3, sheen: 0.16, rim: 0.5)
        let e = 5.0, up = z + 5, inner = CGRect(x: x + e, y: y + e, width: w - 2 * e, height: d - 2 * e)
        on(top(up)) { g in g.fill(Path(roundedRect: inner, cornerRadius: 1.5), with: .color(lit(Tone(0x15171A)).c)) }
        let rd = inner.height * 0.235, gap = 1.8, rw = (inner.width - 5 - gap * Double(stacks - 1)) / Double(stacks), x0 = inner.minX + 2.5
        // As many are lit as the memory is full, the last one in part.
        let full = memory.map { min(1, max(0, $0)) * Double(stacks * 2 - blank) }
        func stack(_ i: Int, _ yy: Double) {
            let none = i >= stacks * 2 - blank, part = full.map { none ? 0 : min(1, max(0, $0 - Double(i))) } ?? 0
            let m = none ? Stuff(Tone(0x2A2C30), Tone(0x202226), Tone(0x191B1E)) : Stuff(ram.top.mix(Self.amber, 0.78 * part), ram.left.mix(Self.amber.down(0.35), 0.7 * part), ram.right.mix(Self.amber.down(0.5), 0.7 * part))
            let xx = x0 + Double(i % stacks) * (rw + gap)
            box(xx, yy, up, rw, rd, 2.2, m, sheen: 0.14, rim: none ? 0.1 : 0.4)
        }
        for i in 0..<stacks { stack(i, inner.minY + 1.5) }
        let dy = inner.minY + rd + 3.5, dd = inner.height - 2 * rd - 7, dw = (inner.width - 5 - (dies > 1 ? 1.2 : 0)) / Double(dies)
        for k in 0..<dies {
            let r = CGRect(x: x0 + Double(k) * (dw + 1.2), y: dy, width: dw, height: dd), p = Path(r)
            box(r.minX, r.minY, up, r.width, r.height, 1.4, Stuff(0x3A4A2A))
            let dim = use.map { $0 < 1 ? 0.45 : 0 } ?? 0
            on(top(up + 1.4)) { g in
                g.fill(p, with: .linearGradient(Gradient(colors: colours.map { Tone($0).up(0.18 * glow).mix(Tone(0x55595F), dim).c }), startPoint: r.origin, endPoint: CGPoint(x: r.maxX, y: r.maxY)))
                if fine {
                    // The blocks of the chip.
                    let n = max(4, Int((r.width / 4.4).rounded())), rows = max(3, Int((r.height / 4.4).rounded()))
                    let lines = Path { l in
                        for i in 1..<n { let xx = r.minX + r.width * Double(i) / Double(n); l.move(to: CGPoint(x: xx, y: r.minY)); l.addLine(to: CGPoint(x: xx, y: r.maxY)) }
                        for i in 1..<rows { let yy = r.minY + r.height * Double(i) / Double(rows); l.move(to: CGPoint(x: r.minX, y: yy)); l.addLine(to: CGPoint(x: r.maxX, y: yy)) }
                    }
                    g.stroke(lines, with: .color(.black.opacity(0.28)), lineWidth: 0.5)
                }
                g.stroke(p, with: .color(.white.opacity(0.35)), lineWidth: 0.6 * hair)
            }
            if use != nil { shine(Path(r.insetBy(dx: 1, dy: 1)), top(up + 1.4), Self.green, glow, wide: 6) }
        }
        for i in stacks..<(stacks * 2) { stack(i, inner.maxY - 1.5 - rd) }
    }

    /// The model on a bare board, where the maker prints it too.
    func printed(_ s: String, _ x: Double, _ y: Double, _ size: Double = 14) { text(s, top(4), x, y, size, .white.opacity(0.85), weight: .heavy) }

    /// A hole for a screw with its ring of copper.
    func ring(_ x: Double, _ y: Double, _ z: Double, _ r: Double = 3.4, _ colour: Tone = Tone(0xC0714A)) {
        on(top(z)) { g in
            g.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: .color(lit(colour).c))
            g.fill(Path(ellipseIn: CGRect(x: x - r * 0.52, y: y - r * 0.52, width: 1.04 * r, height: 1.04 * r)), with: .color(Tone(0x0E0F11).c))
        }
    }

    /// A fan set into the top.
    func fan(_ x: Double, _ y: Double, _ z: Double, _ r: Double, blades: Int, blade: Tone, hub: Tone, ring: Tone?) {
        on(top(z)) { g in
            func disc(_ q: Double) -> Path { Path(ellipseIn: CGRect(x: x - q, y: y - q, width: 2 * q, height: 2 * q)) }
            g.fill(disc(r), with: .color(Tone(dark ? 0x08090A : 0x101114).c))
            for i in 0..<blades {
                let a = Double(i) / Double(blades) * 2 * .pi, turn = 2 * .pi / Double(blades)
                func q(_ rr: Double, _ t: Double) -> CGPoint { CGPoint(x: x + rr * Foundation.cos(a + t), y: y + rr * sin(a + t)) }
                let p = Path { p in
                    p.move(to: q(r * 0.26, 0)); p.addQuadCurve(to: q(r * 0.94, turn * 0.85), control: q(r * 0.66, turn * 0.02))
                    p.addQuadCurve(to: q(r * 0.94, turn * 1.55), control: q(r * 0.985, turn * 1.2)); p.addQuadCurve(to: q(r * 0.26, turn * 0.78), control: q(r * 0.62, turn * 0.72)); p.closeSubpath()
                }
                // Light from above on the left.
                let k = 0.5 - 0.5 * Foundation.cos(a + turn * 0.8 - 0.25 * .pi)
                g.fill(p, with: .color(lit(blade).up(0.02 + 0.2 * k).c)); g.stroke(p, with: .color(.black.opacity(0.35)), lineWidth: 0.5 * hair)
            }
            g.fill(disc(r * 0.29), with: .linearGradient(Gradient(colors: [lit(hub).up(0.35).c, lit(hub).down(0.2).c]), startPoint: CGPoint(x: x - r * 0.3, y: y - r * 0.3), endPoint: CGPoint(x: x + r * 0.3, y: y + r * 0.3)))
            g.stroke(disc(r * 0.29), with: .color(.white.opacity(0.18)), lineWidth: 0.6 * hair)
            if let ring { g.stroke(disc(r), with: .color(lit(ring).c), lineWidth: max(1.4, 0.8 * hair)) }
        }
    }

    /// The gold contacts that go into the slot, on the side that looks to the left.
    func contacts(_ x: Double, _ y: Double, _ z: Double, _ w: Double) {
        box(x, y, z, w, 8, 2, Stuff(Tone(0x2F4A34), Tone(0x223726), Tone(0x1A2A1D)))
        let n = max(6, Int(w / (fine ? 4 : 9)))
        on(top(z + 2)) { g in
            for i in 0..<n where i != n / 5 { g.fill(Path(CGRect(x: x + 1.5 + Double(i) * (w - 3) / Double(n), y: y + 1.6, width: (w - 3) / Double(n) * 0.62, height: 6.4)), with: .color(Tone(0xE9BE55).c)) }
        }
    }

    /// The plate that is screwed to the computer's back: behind the card, at its far end.
    func bracket(_ d: Double, _ h: Double, _ m: Stuff = .silver) {
        box(-4, -5, -4, 3, d + 16, h + 11, m, rim: 0.5)
    }

    // MARK: - The cards

    /// Length, depth and height in millimetres, with the plate at the back of a card, and how much of the place it takes: a small card
    /// looks smaller.
    static func room(_ s: GPUCard.Shape) -> (Double, Double, Double, Double) {
        switch s {
        case .h100, .v100: (176, 96, 16, 1)
        case .a100: (156, 100, 16, 1)
        case .h200: (150, 92, 66, 1)
        case .b200: (176, 112, 16, 1)
        case .mi300: (170, 104, 18, 1)
        case .gh200: (250, 108, 16, 1)
        case .gb200: (270, 136, 16, 1)
        case .h100pcie, .h200nvl, .a100pcie, .l40s: (267, 126, 52, 1)
        case .a10: (267, 126, 32, 1)
        case .l4, .t4: (169, 84, 30, 0.84)
        case .rtx5090, .pro6000: (304, 152, 52, 1)
        case .rtx4090, .rtx3090: (304, 152, 70, 1)
        case .geforce: (244, 132, 54, 0.95)
        case .ada6000, .a6000: (267, 126, 52, 1)
        case .plain: (240, 126, 48, 0.95)
        }
    }

    static func draw(_ card: GPUCard, in c: GraphicsContext, _ size: CGSize, dark: Bool, use: Double? = nil, memory: Double? = nil) {
        let (l, d, h, part) = room(card.shape), wide = (l + d) * cos, high = (l + d) / 2 + h + 9          // the shadow falls a little under it
        guard size.width > 4, size.height > 4 else { return }
        let s = min(size.width / wide, size.height / high) * 0.96 * part
        let i = Iso(c: c, s: s, o: CGPoint(x: size.width / 2 - (l - d) / 2 * cos * s, y: size.height / 2 - (high / 2 - h) * s), dark: dark, fine: s * l > 100, use: use, memory: memory)
        // What it stands on: only its shadow.
        i.c.drawLayer { g in
            g.addFilter(.blur(radius: 6 * s))
            g.fill(path([i.at(6, 8, -5), i.at(l + 5, 8, -5), i.at(l + 5, d + 4, -5), i.at(6, d + 4, -5)]), with: .color(.black.opacity(dark ? 0.5 : 0.24)))
        }
        switch card.shape {
        case .h100: i.h100(card.label)
        case .h200: i.h200(card.label)
        case .gh200: i.gh200(card.label)
        case .b200: i.b200(card.label)
        case .gb200: i.gb200(card.label)
        case .a100: i.a100(card.label)
        case .v100: i.v100(card.label)
        case .mi300: i.mi300(card.label)
        case .h100pcie: i.server(card.label, .gold, ribs: true, cap: true)
        case .h200nvl: i.server(card.label, .pale, ribs: true, cap: true, bridge: true)
        case .a100pcie: i.server(card.label, .gold, plugs: true)
        case .l40s: i.server(card.label, .pale, rail: 20)              // its lower half is dark
        case .a10: i.server(card.label, .gold, h: 20, rail: 5)
        case .l4: i.short(card.label, .gold, stripes: false)
        case .t4: i.short(card.label, .silver, stripes: true)
        case .rtx5090: i.founders(card.label, h: 40, frame: .gun, fans: 2, ink: Tone(0xE9ECEF))
        case .pro6000: i.founders(card.label, h: 40, frame: .coal, fans: 2, ink: Tone(0xD9BE86))
        case .rtx4090: i.founders(card.label, h: 58, frame: .gun, fans: 1, ink: Tone(0xE9ECEF))
        case .rtx3090: i.founders(card.label, h: 54, frame: Stuff(Tone(0xCFC8BC), Tone(0x9E978B), Tone(0x79736A)), fans: 1, ink: Tone(0xE9ECEF), first: true)
        case .geforce: i.partner(card.label)
        case .ada6000: i.blower(card.label, .night, gold: true)
        case .a6000: i.blower(card.label, Stuff(Tone(0x6B7078), Tone(0x4B4F56), Tone(0x363A3F)), gold: false)
        case .plain: i.plain(card.label)
        }
    }

    // MARK: modules

    func h100(_ name: String) {
        box(0, 0, 0, 176, 96, 4, Stuff(Tone(0x34373C), Tone(0x232529), Tone(0x191B1E)), r: 3, rim: 0.4)
        for (x, y) in [(50.0, 8.0), (124, 8), (50, 88), (124, 88)] { ring(x, y, 4) }
        grid(6, 8, 4, across: 3, down: 6, 11, 9.6, 6, gap: 2, .chip)
        printed(name, 7, 86)
        grid(60, 4, 4, across: 4, down: 1, 11, 9, 7, gap: 3, Stuff(0xA08E72))
        package(56, 16, 4, 62, 62, frame: .gun, blank: 1)
        grid(60, 82, 4, across: 4, down: 1, 11, 9, 7, gap: 3, Stuff(0xA08E72))
        grid(132, 30, 4, across: 3, down: 5, 11, 9.6, 6, gap: 2, .chip)
        box(133, 7, 4, 36, 17, 4, Stuff(0x5B6048)); if fine { grid(136, 10, 8, across: 4, down: 2, 6, 4.5, 2, gap: 2, .silver) }
    }

    func a100(_ name: String) {
        box(0, 0, 0, 156, 100, 4, Stuff(Tone(0x2E4066), Tone(0x1F2C49), Tone(0x162036)), r: 3, rim: 0.4)
        for (x, y) in [(42.0, 8.0), (114, 8), (42, 92), (114, 92)] { ring(x, y, 4) }
        grid(6, 14, 4, across: 1, down: 6, 9, 9.6, 6, gap: 2.4, .chip)
        box(18, 16, 4, 9, 68, 7, Stuff(0xE0B24C), r: 1); if fine { grid(19.5, 19, 11, across: 1, down: 10, 6, 4.4, 0.8, gap: 2, Stuff(0xF3D486)) }
        box(52, 3, 4, 52, 9, 7, Stuff(0xE0B24C), r: 1)
        package(46, 16, 4, 64, 68, frame: Stuff(Tone(0xAEBBD0), Tone(0x7E8CA5), Tone(0x606C83)), blank: 1, colours: [0xC98B3C, 0xE2C35A, 0x9CB565, 0xB07A9E], ram: Stuff(0x6F87AE))
        box(52, 88, 4, 52, 9, 7, Stuff(0xE0B24C), r: 1)
        box(119, 16, 4, 9, 68, 7, Stuff(0xE0B24C), r: 1); if fine { grid(120.5, 19, 11, across: 1, down: 10, 6, 4.4, 0.8, gap: 2, Stuff(0xF3D486)) }
        grid(134, 14, 4, across: 1, down: 6, 13, 9.6, 6, gap: 2.4, .chip)
        printed(name, 7, 92, 12)
    }

    func v100(_ name: String) {
        box(0, 0, 0, 176, 96, 4, Stuff(Tone(0x3F5A41), Tone(0x2B402D), Tone(0x1F2F21)), r: 3, rim: 0.4)
        for (x, y) in [(6.0, 6.0), (170, 6), (6, 90), (170, 90)] { ring(x, y, 4, 3.4, Tone(0xD0D4D8)) }
        grid(16, 16, 4, across: 2, down: 4, 14, 14, 9, gap: 2.6, .silver)
        package(56, 14, 4, 64, 68, frame: .silver, stacks: 2, colours: [0x8C6BB1, 0xC9A64A, 0x5E9A62, 0x3E7CA8], ram: Stuff(0x7A7F87))
        grid(128, 16, 4, across: 2, down: 4, 14, 14, 9, gap: 2.6, .silver)
        printed(name, 16, 88, 12)
    }

    func b200(_ name: String) {
        box(0, 0, 0, 176, 112, 4, Stuff(Tone(0x2C3336), Tone(0x1D2326), Tone(0x14191B)), r: 3, rim: 0.4)
        for (x, y) in [(6.0, 7.0), (170, 7), (141, 104), (170, 105)] { ring(x, y, 4) }
        grid(6, 16, 4, across: 2, down: 7, 9, 9.6, 6, gap: 2, .chip)
        grid(40, 4, 4, across: 7, down: 1, 11, 8, 6, gap: 3, .copper)
        package(32, 16, 4, 112, 80, frame: .gold, dies: 2, stacks: 4, colours: [0x3F8F4A, 0xB9C24F, 0x4FA38C, 0x6C62B0])
        grid(40, 100, 4, across: 7, down: 1, 11, 8, 6, gap: 3, .copper)
        grid(150, 16, 4, across: 2, down: 7, 9, 9.6, 6, gap: 2, .chip)
        printed(name, 4, 104, 11)
    }

    /// The CPU of a superchip: a wide frame with a small die, its memory in rows over and under it.
    func grace(_ x: Double, _ y: Double, _ d: Double, _ name: String) {
        grid(x + 4, y, 4, across: 5, down: 1, 13, 10, 4, gap: 2.4, .chip)
        box(x, y + 13, 4, 84, d - 26, 5, .gun, r: 3, sheen: 0.16, rim: 0.5)
        on(top(9)) { g in g.fill(Path(roundedRect: CGRect(x: x + 5, y: y + 18, width: 74, height: d - 36), cornerRadius: 1.5), with: .color(lit(Tone(0x22252A)).c)) }
        let r = CGRect(x: x + 24, y: y + d / 2 - 13, width: 36, height: 26)
        box(r.minX, r.minY, 9, r.width, r.height, 1.6, Stuff(0x35503A))
        on(top(10.6)) { g in
            g.fill(Path(r), with: .linearGradient(Gradient(colors: [0x2F8F86, 0x58A95F, 0xC0B24F].map { Tone($0).c }), startPoint: r.origin, endPoint: CGPoint(x: r.maxX, y: r.maxY)))
            if fine { g.stroke(Path { l in
                for i in 1..<9 { l.move(to: CGPoint(x: r.minX + 4 * Double(i), y: r.minY)); l.addLine(to: CGPoint(x: r.minX + 4 * Double(i), y: r.maxY)) }
                for i in 1..<6 { l.move(to: CGPoint(x: r.minX, y: r.minY + 4.4 * Double(i))); l.addLine(to: CGPoint(x: r.maxX, y: r.minY + 4.4 * Double(i))) }
            }, with: .color(.black.opacity(0.28)), lineWidth: 0.5) }
        }
        text(name, top(9), x + 42, y + d / 2 + 21, 11, .white.opacity(0.8), anchor: .center, weight: .heavy)
        grid(x + 4, y + d - 10, 4, across: 5, down: 1, 13, 10, 4, gap: 2.4, .chip)
    }

    func gh200(_ name: String) {
        box(0, 0, 0, 250, 108, 4, Stuff(Tone(0x34373C), Tone(0x232529), Tone(0x191B1E)), r: 3, rim: 0.4)
        for (x, y) in [(8.0, 8.0), (128, 8), (242, 8), (8, 100), (128, 100), (242, 100)] { ring(x, y, 4) }
        grid(5, 18, 4, across: 1, down: 6, 9, 9.6, 6, gap: 2.6, .chip)
        grace(24, 8, 92, name)
        grid(146, 6, 4, across: 5, down: 1, 11, 9, 6, gap: 3, .copper)
        package(144, 20, 4, 70, 68, frame: .gun)
        grid(146, 92, 4, across: 5, down: 1, 11, 9, 6, gap: 3, .copper)
        grid(222, 18, 4, across: 2, down: 6, 9.6, 9.6, 6, gap: 2.6, .chip)
    }

    func gb200(_ name: String) {
        box(0, 0, 0, 270, 136, 4, Stuff(Tone(0x2C3336), Tone(0x1D2326), Tone(0x14191B)), r: 3, rim: 0.4)
        for (x, y) in [(8.0, 8.0), (128, 8), (262, 8), (8, 128), (128, 128), (262, 128)] { ring(x, y, 4) }
        grid(6, 30, 4, across: 1, down: 6, 9, 9.6, 6, gap: 2.6, .chip)
        package(146, 5, 4, 112, 58, frame: .gold, dies: 2, stacks: 4, colours: [0x3F8F4A, 0xB9C24F, 0x4FA38C, 0x6C62B0])
        grace(24, 22, 92, name)
        package(146, 72, 4, 112, 58, frame: .gold, dies: 2, stacks: 4, colours: [0x3F8F4A, 0xB9C24F, 0x4FA38C, 0x6C62B0])
    }

    func mi300(_ name: String) {
        box(0, 0, 0, 170, 104, 4, Stuff(Tone(0x55585D), Tone(0x3B3E42), Tone(0x2A2C30)), r: 3, rim: 0.4)
        grid(6, 4, 4, across: 11, down: 1, 11, 8, 8, gap: 3.4, Stuff(0x8A8E94))
        grid(4, 16, 4, across: 1, down: 5, 9, 11, 8, gap: 3.4, Stuff(0x8A8E94))
        package(34, 17, 4, 88, 70, frame: Stuff(Tone(0xEDEFF2), Tone(0xB9BDC3), Tone(0x93979D)), dies: 2, stacks: 4, colours: [0x2D8FA5, 0x4FB7A0, 0x9CCB6B, 0x2F7FA8])
        on(top(4).translatedBy(x: 139, y: 50).rotated(by: -.pi / 2)) { g in g.draw(Text(name).font(.system(size: 13.5, weight: .heavy, design: .rounded)).foregroundColor(.white.opacity(0.9)), at: .zero, anchor: .center) }
        grid(157, 16, 4, across: 1, down: 5, 9, 11, 8, gap: 3.4, Stuff(0x8A8E94))
        grid(6, 92, 4, across: 11, down: 1, 11, 8, 8, gap: 3.4, Stuff(0x8A8E94))
    }

    /// With its cooler on, as it sits in a server: a tower of fins on a copper base, under a gold plate.
    func h200(_ name: String) {
        box(0, 0, 0, 150, 92, 4, Stuff(Tone(0x34373C), Tone(0x232529), Tone(0x191B1E)), r: 3, rim: 0.4)
        for y in [6.0, 78] { box(3, y, 4, 9, 9, 7, Stuff(0xA08E72)); box(138, y, 4, 9, 9, 7, Stuff(0xA08E72)) }
        let base = Path(CGRect(x: 14, y: 0, width: 122, height: 4))
        box(12, 6, 4, 126, 80, 6, .copper, r: 1, rim: 0.5)
        // It has no open chip to see, so the light comes out from under the fins.
        let light = use == nil ? 0.25 : glow
        shine(base, left(86, 10), Self.green, light, wide: max(5, 2 * hair))
        on(left(86, 10)) { g in g.fill(Path(CGRect(x: 12, y: 0, width: 126, height: 6)), with: .color(Self.green.up(0.2).a(0.85 * light))) }
        box(8, 4, 10, 134, 84, 50, .night, rim: 0.3)
        // The fins, on the two sides you see and between the plate and the ends.
        let step = fine ? 3.1 : 7.0
        on(left(88, 60)) { g in
            g.stroke(Path { p in for x in stride(from: 8 + step, to: 142, by: step) { p.move(to: CGPoint(x: x, y: 1)); p.addLine(to: CGPoint(x: x, y: 50)) } }, with: .color(lit(Tone(0x5C6067)).c), lineWidth: step * 0.36)
            g.fill(Path(CGRect(x: 8, y: 22, width: 134, height: 3.4)), with: .color(lit(Tone(0x17181B)).c))
        }
        on(right(142, 88, 60)) { g in g.stroke(Path { p in for z in stride(from: step, to: 50, by: step) { p.move(to: CGPoint(x: 2, y: z)); p.addLine(to: CGPoint(x: 82, y: z)) } }, with: .color(lit(Tone(0x3A3D42)).c), lineWidth: step * 0.3) }
        on(top(60)) { g in g.stroke(Path { p in for x in stride(from: 8 + step, to: 142, by: step) { p.move(to: CGPoint(x: x, y: 5)); p.addLine(to: CGPoint(x: x, y: 87)) } }, with: .color(lit(Tone(0x5C6067)).c), lineWidth: step * 0.36) }
        box(22, 9, 60, 106, 74, 4, .pale, r: 4, sheen: 0.3, rim: 0.7)
        for (x, y) in [(29.0, 16.0), (121, 16), (29, 76), (121, 76)] { ring(x, y, 64, 2.8, Tone(0x9A8257)) }
        text(name, top(64), 75, 47, 33, Tone(0x3A3122).c, anchor: .center, weight: .heavy)
    }

    // MARK: server cards

    /// A long card without a fan: a metal shell on a dark rail, open at the end where the air goes in.
    func server(_ name: String, _ shell: Stuff, h: Double = 40, rail: Double = 9, ribs: Bool = false, cap: Bool = false, bridge: Bool = false, plugs: Bool = false) {
        bracket(111, h)
        box(0, 0, 0, 267, 111, rail, .night)
        box(0, 0, rail, 267, 111, h - rail, shell, r: 1.5, sheen: 0.22, rim: 0.6)
        // The open end.
        on(right(267, 111, h)) { g in
            let e = 4.0, n = 3, w = (111 - e * Double(n + 1)) / Double(n)
            for k in 0..<n { g.fill(Path(roundedRect: CGRect(x: e + Double(k) * (w + e), y: e * 0.8, width: w, height: h - e * 1.6), cornerRadius: 1.5), with: .color(Tone(0x0D0E10).c)) }
            if fine { g.stroke(Path { p in for x in stride(from: 8.0, to: 108, by: 4) { p.move(to: CGPoint(x: x, y: 4)); p.addLine(to: CGPoint(x: x, y: h - 4)) } }, with: .color(.white.opacity(0.1)), lineWidth: 0.8) }
        }
        if ribs {
            let step = fine ? 4.6 : 9.0, to = cap ? 214.0 : 262, dark = shell.left.down(0.12)
            on(top(h)) { g in g.stroke(Path { p in for y in stride(from: step, to: 110, by: step) { p.move(to: CGPoint(x: 4, y: y)); p.addLine(to: CGPoint(x: to, y: y)) } }, with: .color(dark.a(0.75)), lineWidth: step * 0.3) }
            on(left(111, h)) { g in g.stroke(Path { p in for z in stride(from: step, to: h - rail, by: step) { p.move(to: CGPoint(x: 4, y: z)); p.addLine(to: CGPoint(x: to, y: z)) } }, with: .color(shell.left.down(0.3).a(0.7)), lineWidth: step * 0.3) }
        }
        if cap {
            // The black end piece, with the name on it.
            on(top(h)) { g in g.fill(Path(CGRect(x: 214, y: 0, width: 53, height: 111)), with: .linearGradient(Gradient(colors: [lit(Tone(0x3B3E44)).c, lit(Tone(0x1D1F23)).c]), startPoint: CGPoint(x: 214, y: 0), endPoint: CGPoint(x: 267, y: 111))) }
            on(left(111, h)) { g in g.fill(Path(CGRect(x: 214, y: 0, width: 53, height: h)), with: .color(lit(Tone(0x24262A)).c)) }
            on(top(h).translatedBy(x: 240, y: 55).rotated(by: -.pi / 2)) { g in g.draw(Text(name).font(.system(size: 31, weight: .heavy, design: .rounded)).foregroundColor(shell.top.up(0.2).c), at: .zero, anchor: .center) }
        } else {
            text(name, top(h), 250, 60, 46, shell.right.down(0.45).a(0.92), anchor: .trailing, weight: .heavy)
        }
        if plugs { for x in [40.0, 78, 116] { on(top(h)) { g in g.fill(Path(roundedRect: CGRect(x: x, y: 4, width: 28, height: 9), cornerRadius: 2), with: .color(lit(Tone(0x1C1E22)).c)) } } }
        if bridge { box(52, 12, h, 78, 80, 7, Stuff(Tone(0x24262A), Tone(0x17181B), Tone(0x0E0F11)), r: 4, sheen: 0.28, rim: 0.5) }
        contacts(44, 111, 3, 88)
        strip(150, 111, h - (h > 30 ? 13 : 7), 52)
    }

    /// A card of half the height and length, for servers with little room.
    func short(_ name: String, _ shell: Stuff, stripes: Bool) {
        bracket(69, 18, stripes ? .coal : .silver)
        box(0, 0, 0, 169, 69, 5, .night)
        box(0, 0, 5, 169, 69, 13, shell, r: 1.5, sheen: 0.24, rim: 0.6)
        if stripes {
            on(top(18)) { g in
                let green = Tone(0x76B900)
                for (a, b) in [(9.0, 6.0), (60, 63)] {
                    let p = Path { p in p.addLines([CGPoint(x: 46, y: a), CGPoint(x: 150, y: a), CGPoint(x: 156, y: b), CGPoint(x: 40, y: b)]); p.closeSubpath() }
                    g.stroke(p, with: .color(green.up(0.2 * glow).c), style: StrokeStyle(lineWidth: 4.4, lineJoin: .round))
                }
                g.stroke(Path { p in for y in stride(from: 16.0, to: 56, by: fine ? 5 : 9) { p.move(to: CGPoint(x: 46, y: y)); p.addLine(to: CGPoint(x: 152, y: y)) } }, with: .color(Tone(0x4B5058).a(0.75)), lineWidth: 1.4)
            }
            text(name, top(18), 21, 36, 25, Tone(0x24272B).c, anchor: .center, weight: .heavy)
        } else {
            if fine { on(top(18)) { g in g.stroke(Path { p in for x in stride(from: 6.0, to: 166, by: 5) { p.move(to: CGPoint(x: x, y: 1)); p.addLine(to: CGPoint(x: x, y: 5)); p.move(to: CGPoint(x: x, y: 64)); p.addLine(to: CGPoint(x: x, y: 68)) } }, with: .color(shell.right.a(0.7)), lineWidth: 1.5) } }
            text(name, top(18), 150, 36, 38, shell.right.down(0.45).a(0.92), anchor: .trailing, weight: .heavy)
        }
        on(right(169, 69, 18)) { g in g.fill(Path(roundedRect: CGRect(x: 4, y: 3, width: 61, height: 10), cornerRadius: 1.5), with: .color(Tone(0x0D0E10).c)) }
        contacts(26, 69, 2, 72)
        strip(108, 69, 13, 40)
    }

    // MARK: cards with fans

    /// The maker's own GeForce: a metal frame that crosses in the middle, a dark panel or a fan on each side of it.
    func founders(_ name: String, h: Double, frame: Stuff, fans: Int, ink: Tone, first: Bool = false) {
        bracket(137, h)
        box(0, 0, 0, 304, 137, h, frame, r: 16, sheen: 0.2, rim: 0.7)
        // Between the two rails of the frame you see the fins.
        on(left(137, h)) { g in
            let r = CGRect(x: 20, y: h * 0.17, width: 264, height: h * 0.66), p = Path(roundedRect: r, cornerRadius: 4)
            g.fill(p, with: .color(lit(Tone(0x15161A)).c))
            g.stroke(Path { q in for x in stride(from: 26.0, to: 282, by: fine ? 4.4 : 9) { q.move(to: CGPoint(x: x, y: r.minY + 1)); q.addLine(to: CGPoint(x: x, y: r.maxY - 1)) } }, with: .color(lit(Tone(0x43474D)).c), lineWidth: fine ? 1.5 : 2.6)
            g.fill(Path(roundedRect: CGRect(x: 92, y: r.minY, width: 120, height: r.height), cornerRadius: 3), with: .color(lit(Tone(0x1C1E22)).c))
        }
        // The two panels point at the middle; over and under it the fins show again.
        let e = 7.0, w = 304.0, d = 137.0, mid = w / 2, y = d / 2
        func panel(_ m: Bool) -> Path {
            let l = [CGPoint(x: e + 9, y: e), CGPoint(x: mid - 38, y: e), CGPoint(x: mid - 5, y: y), CGPoint(x: mid - 38, y: d - e), CGPoint(x: e + 9, y: d - e), CGPoint(x: e, y: d - e - 9), CGPoint(x: e, y: e + 9)]
            return Self.path(m ? l.map { CGPoint(x: w - $0.x, y: $0.y) } : l)
        }
        on(top(h)) { g in
            for (a, b) in [(e, y - 9), (d - e, y + 9)] {
                let p = Self.path([CGPoint(x: mid - 28, y: a), CGPoint(x: mid + 28, y: a), CGPoint(x: mid, y: b)])
                g.fill(p, with: .color(lit(Tone(0x15161A)).c))
                if fine { var k = g; k.clip(to: p); k.stroke(Path { q in for x in stride(from: mid - 28, to: mid + 28, by: 4) { q.move(to: CGPoint(x: x, y: 0)); q.addLine(to: CGPoint(x: x, y: d)) } }, with: .color(lit(Tone(0x43474D)).c), lineWidth: 1.3) }
            }
            for m in [false, true] {
                g.fill(panel(m), with: .linearGradient(Gradient(colors: [lit(Tone(0x34373C)).c, lit(Tone(0x191B1E)).c]), startPoint: .zero, endPoint: CGPoint(x: w, y: d)))
                g.stroke(panel(m), with: .color(frame.top.up(0.45).a(0.75)), lineWidth: 0.8 * hair)
            }
        }
        let silver = Tone(0x7D8289)
        if fans == 2 {
            for x in [66.0, 238] { fan(x, y, h, 54, blades: 7, blade: Tone(0x3A3D43), hub: Tone(0x26282C), ring: nil) }
        } else {
            let at = first ? 70.0 : 234
            fan(at, y, h, 57, blades: first ? 9 : 7, blade: first ? Tone(0x5A5D62) : Tone(0x3F4349), hub: first ? silver : Tone(0x33363B), ring: first ? Tone(0xB5AEA2) : Tone(0x777C83))
            let words = name.split(separator: " ").map(String.init), x = first ? 238.0 : 66, ty = top(h)
            text(words.first ?? "", ty, x, y - 17, 21, ink.a(0.85), anchor: .center, weight: .semibold)
            text(words.dropFirst().joined(separator: " "), ty, x, y + 11, 39, ink.c, anchor: .center, weight: .heavy)
        }
        contacts(50, 137, 4, 90)
        // The name on the edge is what lights up on these.
        let t = left(137, h), size = h > 50 ? 23.0 : 19, p = Path(CGRect(x: 104, y: h / 2 - size * 0.28, width: 96, height: size * 0.56))
        if use != nil { shine(p, t, frame.top.r < 0.35 ? Self.amber : Self.green, glow * 0.8, wide: 6) }
        text(name, t, 152, h / 2, size, ink.mix(Tone(0x6A6E74), use.map { $0 < 1 ? 0.7 : 0 } ?? 0.1).c, anchor: .center, weight: .heavy)
    }

    /// The smaller GeForce cards, as the board makers build them: a plastic shroud with two fans.
    func partner(_ name: String) {
        bracket(117, 42)
        box(0, 0, 0, 244, 117, 9, .night)
        box(4, 3, 9, 236, 111, 14, Stuff(Tone(0x63676E), Tone(0x484B51), Tone(0x33363A)))
        on(left(114, 23)) { g in g.stroke(Path { p in for x in stride(from: 8.0, to: 238, by: fine ? 4.4 : 9) { p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: 13)) } }, with: .color(.black.opacity(0.45)), lineWidth: fine ? 1.5 : 3) }
        let l = [CGPoint(x: 12, y: 0), CGPoint(x: 226, y: 0), CGPoint(x: 244, y: 20), CGPoint(x: 244, y: 97), CGPoint(x: 226, y: 117), CGPoint(x: 12, y: 117), CGPoint(x: 0, y: 105), CGPoint(x: 0, y: 12)]
        solid(l, 23, 19, Stuff(Tone(0x4A4E55), Tone(0x33363B), Tone(0x24262A)), sheen: 0.14, rim: 0.4)
        for x in [62.0, 182] { fan(x, 58.5, 42, 50, blades: 9, blade: Tone(0x5B6068), hub: Tone(0x3B3F45), ring: Tone(0x2B2D31)) }
        contacts(44, 117, 3, 82)
        let t = left(117, 42)
        text(name, t, 122, 9.5, 15, Tone(0xE9ECEF).c, anchor: .center, weight: .heavy)
        strip(178, 117, 34, 46)
    }

    /// A workstation card: closed, with one fan at the end that blows along gold fins.
    func blower(_ name: String, _ body: Stuff, gold: Bool) {
        bracket(111, 40)
        box(0, 0, 0, 267, 111, 40, body, r: 2.5, sheen: 0.2, rim: 0.5)
        let metal = gold ? Tone(0xD9BE86) : Tone(0xC9CDD3)
        on(left(111, 40)) { g in
            // The window over the fins, with its wave.
            let p = Path { p in
                p.move(to: CGPoint(x: 28, y: 6)); p.addLine(to: CGPoint(x: 206, y: 6)); p.addLine(to: CGPoint(x: 206, y: 24))
                p.addCurve(to: CGPoint(x: 116, y: 18), control1: CGPoint(x: 176, y: 26), control2: CGPoint(x: 152, y: 14)); p.addCurve(to: CGPoint(x: 28, y: 25), control1: CGPoint(x: 86, y: 21), control2: CGPoint(x: 62, y: 28)); p.closeSubpath()
            }
            g.fill(p, with: .color(Tone(0x17140E).c))
            var k = g; k.clip(to: p)
            k.stroke(Path { q in for x in stride(from: 29.0, to: 206, by: fine ? 3.6 : 7) { q.move(to: CGPoint(x: x, y: 5)); q.addLine(to: CGPoint(x: x, y: 30)) } }, with: .linearGradient(Gradient(colors: [metal.up(0.25).c, metal.down(0.3).c]), startPoint: CGPoint(x: 0, y: 6), endPoint: CGPoint(x: 0, y: 26)), lineWidth: fine ? 1.9 : 3.6)
        }
        // The fan, at the end that is nearer.
        let x = 211.0, y = 55.0
        on(top(40)) { g in
            func disc(_ q: Double) -> Path { Path(ellipseIn: CGRect(x: x - q, y: y - q, width: 2 * q, height: 2 * q)) }
            g.fill(disc(43), with: .color(lit(body.left).c)); g.stroke(disc(43), with: .color(metal.c), lineWidth: 1.8)
            g.fill(disc(38), with: .color(Tone(0x0B0C0D).c))
            let n = fine ? 44 : 24
            g.stroke(Path { p in for i in 0..<n { let a = Double(i) / Double(n) * 2 * .pi; p.move(to: CGPoint(x: x + 24 * Foundation.cos(a), y: y + 24 * sin(a))); p.addLine(to: CGPoint(x: x + 36.5 * Foundation.cos(a + 0.16), y: y + 36.5 * sin(a + 0.16))) } }, with: .color(Tone(0x7B8087).c), lineWidth: 1.6)
            g.fill(disc(23), with: .linearGradient(Gradient(colors: [Tone(0x777C84).c, Tone(0x1D1F23).c, Tone(0x4C5057).c]), startPoint: CGPoint(x: x - 20, y: y - 20), endPoint: CGPoint(x: x + 20, y: y + 20)))
            g.stroke(disc(23), with: .color(.white.opacity(0.2)), lineWidth: 0.6 * hair)
        }
        let words = name.split(separator: " ").map(String.init)
        if words.count > 1 {
            text(words[0], top(40), 86, 36, 21, metal.a(0.9), anchor: .center, weight: .semibold); text(words[1], top(40), 86, 64, 38, metal.c, anchor: .center, weight: .heavy)
        } else { text(name, top(40), 86, 56, 38, metal.c, anchor: .center, weight: .heavy) }
        on(right(267, 111, 40)) { g in g.fill(Path(roundedRect: CGRect(x: 76, y: 8, width: 24, height: 22), cornerRadius: 1.5), with: .color(Tone(0x0D0E10).c)) }
        contacts(44, 111, 3, 88)
        strip(212, 111, 24, 40)
    }

    /// One it doesn't know: a card, and nothing it would only guess.
    func plain(_ name: String) {
        bracket(111, 36)
        box(0, 0, 0, 240, 111, 8, .night)
        box(0, 0, 8, 240, 111, 28, .gun, r: 3, sheen: 0.18, rim: 0.5)
        on(top(36)) { g in g.stroke(Path { p in for x in stride(from: 14.0, to: 118, by: fine ? 7 : 12) { p.move(to: CGPoint(x: x, y: 14)); p.addLine(to: CGPoint(x: x, y: 97)) } }, with: .color(lit(Stuff.gun.right).a(0.8)), lineWidth: 3) }
        text(name, top(36), 178, 57, 42, Tone(0xF2F4F6).c, anchor: .center, weight: .heavy)
        contacts(44, 111, 3, 82)
        strip(150, 111, 26, 52)
    }
}
