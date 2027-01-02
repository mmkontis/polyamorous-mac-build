import AppKit
import SwiftUI

// The moving marks of the cloud, of the same family as the small pages (LiveMark.swift): thin lines, and one amber thing that moves. They tell
// apart what looked alike: a chat that goes to the cloud, one that stays here and runs a command on a cloud computer or a GPU, and one in the cloud
// that gets something from this Mac (31 Dec 2026). Drawn on a sheet of 34 by 28; ~/Projects/Polyamorous/cloud-marks has them as a page.

@MainActor
enum CloudMarks {
    typealias Place = CloudHandoff.Place

    /// A chat on its way there or back, and nothing else to show of it.
    static func way(_ s: AgentSession) -> PageWork? {
        let cloud = CloudHandoff.shared
        if cloud.isLeaving(s) { return cloud.off.contains(s.id) ? .fromCloud : .toCloud }
        if cloud.records[s.id]?.recalled == true || cloud.returning.contains(s.id) { return .fromCloud }
        return s.state == .starting && cloud.beside(s) != nil ? .toCloud : nil
    }

    /// In place of a chat's sign for where it runs, while that changes.
    static func sign(_ s: AgentSession, _ p: Place) -> PageWork? {
        if let w = way(s) { return w }
        switch p {
        case .readying: return .toCloud
        case .back: return .fromCloud
        default: return nil
        }
    }
    /// Before the line over the text box, which says how far something on its way is.
    static func news(_ s: AgentSession, _ p: Place) -> PageWork? { sign(s, p) ?? (CloudHandoff.shared.bringing.contains(s.id) ? .fromMac : nil) }

    /// The working line of a chat on its way.
    static func line(_ s: AgentSession) -> Activity.Now? {
        guard let w = way(s) else { began[s.id] = nil; return nil }
        if began[s.id]?.mark != w { began[s.id] = (w, Date()) }
        let words = w == .fromCloud ? "Coming back to this Mac" : s.state == .starting ? "Starting in the cloud" : "Moving to the cloud"
        return Activity.Now(verb: "Moving", words: words, since: began[s.id]?.at, mark: w)
    }
    private static var began: [UUID: (mark: PageWork, at: Date)] = [:]

    /// A command of a chat in the cloud that gets a file from this Mac (CloudBring.swift): what the line says.
    nonisolated static func fetching(_ command: String?) -> String? {
        guard let c = command, let r = c.range(of: "/bin/bring.sh ") else { return nil }
        // After the run's number come the paths, in quotes or not.
        let rest = c[r.upperBound...].prefix { !"\n;&|".contains($0) }.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
        let names = rest.replacingOccurrences(of: "\"", with: "'").components(separatedBy: rest.contains("'") || rest.contains("\"") ? "'" : " ").map(\.trimmed).filter { $0.contains("/") || $0.contains(".") }
        switch names.count {
        case 0: return "Getting a file from this Mac"
        case 1: return "Getting “\((names[0] as NSString).lastPathComponent.clipped(48))” from this Mac"
        default: return "Getting \(names.count) files from this Mac"
        }
    }
}

/// A button of the chat's top line whose sign moves (QuietIcon has one that stands still).
struct MarkButton: View {
    let mark: PageWork
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            LiveMark(page: mark, size: LiveMark.small).frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Theme.hover : .clear)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }.help(help).accessibilityLabel(help)
    }
}

extension Theme {
    /// The outline of a mark without a page of its own. No light comes through it: what is behind a cloud is gone.
    static let rim = adaptive(light: hex(0x8B8B8F), dark: hex(0x747474))
}

/// A cloud of three circles on a flat foot, 24 by 16 at size one.
enum CloudShape {
    static func path(_ x: CGFloat, _ y: CGFloat, _ k: CGFloat) -> CGPath {
        let p = CGMutablePath()
        func at(_ a: CGFloat, _ b: CGFloat) -> CGPoint { CGPoint(x: x + a * k, y: y + b * k) }
        p.move(to: at(6, 15))
        // Where one circle meets the next.
        for (c, r, from, to) in [(at(6, 10), 5, CGFloat.pi / 2, 4.835375), (at(12.6, 7), 6.3, -2.824858, -0.126191), (at(18.6, 10.6), 4.4, -1.513969, .pi / 2)] as [(CGPoint, CGFloat, CGFloat, CGFloat)] {
            p.addArc(center: c, radius: r * k, startAngle: from, endAngle: to, clockwise: false)
        }
        p.closeSubpath()
        return p
    }
}

extension LiveMarkView {
    /// `moves`: false where the Mac shows less motion; then the picture that says the most stands still.
    func drawCloud(_ root: CALayer, paper: CGColor, ink: CGColor, lit: CGColor, moves: Bool) {
        let k = bounds.height / 28, small = bounds.width < 26, thin: CGFloat = small ? 1.9 : 1.3, sharp = window?.backingScaleFactor ?? 2
        var rim = ink
        effectiveAppearance.performAsCurrentDrawingAppearance { rim = NSColor(Theme.rim).cgColor }
        let all = CALayer()
        (all.anchorPoint, all.bounds, all.position) = (.zero, CGRect(x: 0, y: 0, width: 34, height: 28), CGPoint(x: (bounds.width - 34 * k) / 2, y: 0))
        all.transform = CATransform3DMakeScale(k, k, 1)
        root.addSublayer(all)

        @discardableResult
        func bar(_ x: CGFloat, _ y: CGFloat, _ wide: CGFloat, _ color: CGColor, tall: CGFloat? = nil, in l: CALayer? = nil) -> CALayer {
            let b = CALayer(), t = tall ?? (small ? 2.4 : 1.7)
            (b.anchorPoint, b.bounds, b.position) = (CGPoint(x: 0, y: 0.5), CGRect(x: 0, y: 0, width: wide, height: t), CGPoint(x: x, y: y))
            (b.cornerRadius, b.backgroundColor) = (t / 2, color)
            (l ?? all).addSublayer(b)
            return b
        }
        func outline(_ path: CGPath, fill: CGColor?, stroke: CGColor, wide: CGFloat, in l: CALayer? = nil) {
            let s = CAShapeLayer()
            (s.path, s.fillColor, s.strokeColor, s.lineWidth, s.lineCap, s.lineJoin, s.contentsScale) = (path, fill, stroke, wide, .round, .round, sharp)
            (l ?? all).addSublayer(s)
        }
        /// A layer whose middle, for growing and moving, is at a point; what is in it is measured from there.
        func group(_ at: CGPoint) -> CALayer {
            let g = CALayer()
            (g.anchorPoint, g.bounds, g.position) = (.zero, .zero, at)
            all.addSublayer(g)
            return g
        }
        func box(_ x: CGFloat, _ y: CGFloat, _ wide: CGFloat, _ tall: CGFloat, round: CGFloat, stroke: CGColor, thick: CGFloat, in l: CALayer) {
            outline(CGPath(roundedRect: CGRect(x: x, y: y, width: wide, height: tall), cornerWidth: round, cornerHeight: round, transform: nil), fill: paper, stroke: stroke, wide: thick, in: l)
        }
        func run(_ l: CALayer, _ key: String, _ values: [Any], _ times: [Double], _ secs: Double, even: Bool = false) {
            guard moves else { return }
            let a = CAKeyframeAnimation(keyPath: key)
            (a.values, a.keyTimes) = (values.map { ($0 as? Int).map { CGFloat($0) as Any } ?? ($0 as? Double).map { CGFloat($0) as Any } ?? $0 }, times.map { NSNumber(value: $0) })
            if !even { a.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: values.count - 1) }
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            l.add(LayerAnimView.forever(a, secs), forKey: key)
        }

        switch page {
        case .toCloud, .fromCloud:
            let up = page == .toCloud, secs = 2.8, near: CGFloat = 5.4, far: CGFloat = 17.5, tall: CGFloat = 10.5
            let sheet = group(CGPoint(x: 12, y: up ? 13.5 : 16)), rows = small ? 2 : 3
            box(0, 0, 10, tall, round: 1.9, stroke: rim, thick: small ? 1.4 : 0.9, in: sheet)
            for i in 0..<rows { bar(1.9, tall * CGFloat(i + 1) / CGFloat(rows + 1), 6.2 * [1, 0.62, 0.8][i], i == rows - 1 ? lit : ink, tall: small ? 1.9 : 1.4, in: sheet) }
            // In front of it: behind the cloud the page is gone.
            let cloud = group(CGPoint(x: 17, y: 9.5)), wide: CGFloat = 11.2
            outline(CloudShape.path(-12.4, -8, 1.03), fill: paper, stroke: rim, wide: thin, in: cloud)
            let line = bar(-5.6, 2.6, wide, lit, in: cloud)
            if up {
                run(sheet, "position.y", [far, far, near, near], [0, 0.1, 0.6, 1], secs)
                run(sheet, "opacity", [0, 1, 1, 0, 0], [0, 0.1, 0.6, 0.62, 1], secs)
                run(cloud, "transform.scale", [1, 1, 1.07, 1, 1], [0, 0.54, 0.66, 0.78, 1], secs)
                run(line, "bounds.size.width", [0, 0, wide, wide, wide], [0, 0.6, 0.82, 0.95, 1], secs)
                run(line, "opacity", [0, 0, 1, 1, 0], [0, 0.6, 0.62, 0.92, 1], secs)
            } else {
                run(sheet, "position.y", [near, near, far - 1.5, far - 1.5], [0, 0.24, 0.72, 1], secs)
                run(sheet, "opacity", [0, 0, 1, 1, 0], [0, 0.22, 0.24, 0.9, 1], secs)
                run(cloud, "transform.scale", [1, 1.07, 1, 1], [0, 0.2, 0.32, 1], secs)
                run(line, "bounds.size.width", [wide, wide, 0, 0, wide], [0, 0.12, 0.26, 0.9, 1], secs)
                run(line, "opacity", [1, 1, 0, 0, 1], [0, 0.22, 0.27, 0.88, 1], secs)
            }
        case .cloudComputer:
            // A cloud that is a screen on its foot.
            let secs = 3.4, x: CGFloat = 8.6, y: CGFloat = 12.2, s: CGFloat = small ? 2.4 : 2.1, long: CGFloat = small ? 7 : 9.5, from = x + 5.2, to = from + long + 1.2
            bar(11.2, 26.3, 11.6, rim, tall: thin)
            let foot = CGMutablePath(), sign = CGMutablePath()
            foot.move(to: CGPoint(x: 17, y: 20)); foot.addLine(to: CGPoint(x: 17, y: 26.3))
            outline(foot, fill: nil, stroke: rim, wide: thin)
            outline(CloudShape.path(0.9, -0.1, 1.34), fill: paper, stroke: rim, wide: thin)
            sign.move(to: CGPoint(x: x, y: y - s)); sign.addLine(to: CGPoint(x: x + s * 1.1, y: y)); sign.addLine(to: CGPoint(x: x, y: y + s))
            outline(sign, fill: nil, stroke: lit, wide: small ? 2.1 : 1.6)
            let typed = bar(from, y, long, ink), caret = bar(to, y, small ? 2 : 1.7, lit, tall: s * 2)
            caret.cornerRadius = 0.4
            run(typed, "bounds.size.width", [0, 0, long, long, 0], [0, 0.06, 0.36, 0.96, 1], secs)
            run(caret, "position.x", [from, from, to, to, from], [0, 0.06, 0.36, 0.96, 1], secs)
            if !small { run(bar(x, 16.9, 15, ink, tall: 1.6), "bounds.size.width", [0, 0, 15, 15, 0], [0, 0.46, 0.68, 0.95, 1], secs) }
        case .cloudGPU:
            // A graphics card in front of its cloud; its fans turn.
            let x: CGFloat = 5.2, y: CGFloat = 11.2, wide: CGFloat = 25.4, tall: CGFloat = 11.6, r: CGFloat = 3.9
            outline(CloudShape.path(3.6, -0.1, 1.12), fill: paper, stroke: rim, wide: thin)
            let holder = CGMutablePath()
            holder.move(to: CGPoint(x: x - 2.6, y: y - 1.4)); holder.addLine(to: CGPoint(x: x - 1, y: y - 1.4)); holder.addLine(to: CGPoint(x: x - 1, y: y + tall + 2.2))
            outline(holder, fill: nil, stroke: rim, wide: thin)
            bar(x + 4.4, y + tall + 2, small ? 9 : 10.4, rim, tall: small ? 2.4 : 1.9)
            box(x, y, wide, tall, round: 2.2, stroke: rim, thick: thin, in: all)
            for cx in [x + 6.7, x + wide - 6.7] {
                let at = CGPoint(x: cx, y: y + tall / 2), blades = CGMutablePath(), n = small ? 2 : 3, q: CGFloat = small ? 3.2 : 3
                if !small { outline(CGPath(ellipseIn: CGRect(x: at.x - r, y: at.y - r, width: r * 2, height: r * 2), transform: nil), fill: nil, stroke: ink, wide: 0.8) }
                for i in 0..<n {
                    let turn = CGAffineTransform(rotationAngle: CGFloat(i) * 2 * .pi / CGFloat(n))
                    blades.move(to: .zero, transform: turn)
                    blades.addQuadCurve(to: CGPoint(x: q * 0.62, y: -q * 0.78), control: CGPoint(x: q * 0.72, y: -q * 0.1), transform: turn)
                }
                let fan = group(at)
                outline(blades, fill: nil, stroke: lit, wide: small ? 2 : 1.35, in: fan)
                run(fan, "transform.rotation.z", [0, CGFloat.pi * 2], [0, 1], 1.5, even: true)
            }
        case .fromMac:
            // A light goes from the cloud to the laptop, and a file comes back.
            let secs = 3.6, wide: CGFloat = 14.6 - 6
            let mac = group(.zero)
            box(16.2, 12.6, 14.6, 10.2, round: 1.9, stroke: rim, thick: thin, in: mac)
            bar(13.6, 25.3, 19.8, rim, tall: small ? 2.3 : 1.8)
            let line = bar(19.2, 17.7, wide, lit, tall: small ? 2.4 : 1.8)
            run(line, "bounds.size.width", [0, 0, wide, wide, 0, 0], [0, 0.3, 0.46, 0.56, 0.66, 1], secs)
            run(line, "opacity", [0, 0, 1, 1, 0, 0], [0, 0.29, 0.31, 0.6, 0.66, 1], secs)
            /// The way between them, at an even or an easing pace.
            func way(_ t: Double) -> NSValue {
                let e = t * t * (3 - 2 * t), u = 1 - e, p = [CGPoint(x: 9.6, y: 8), CGPoint(x: 15, y: 3.2), CGPoint(x: 22.6, y: 4.4), CGPoint(x: 23.6, y: 11.6)], w = [u * u * u, 3 * u * u * e, 3 * u * e * e, e * e * e]
                return NSValue(point: CGPoint(x: zip(p, w).map { $0.x * $1 }.reduce(0, +), y: zip(p, w).map { $0.y * $1 }.reduce(0, +)))
            }
            func goes(_ l: CALayer, _ a: Double, _ b: Double, back: Bool) {
                let steps = (0...12).map { Double($0) / 12 }
                run(l, "position", [way(back ? 1 : 0)] + steps.map { way(back ? 1 - $0 : $0) } + [way(back ? 0 : 1)], [0] + steps.map { a + (b - a) * $0 } + [1], secs, even: true)
            }
            let light = group(CGPoint(x: 9.6, y: 8)), r: CGFloat = small ? 2.1 : 1.7, spot = bar(-r, 0, r * 2, lit, tall: r * 2, in: light)
            spot.cornerRadius = r
            let file = group(CGPoint(x: 23.6, y: 11.6))
            box(-2.6, -3.2, 5.2, 6.4, round: 1.1, stroke: lit, thick: small ? 1.7 : 1.2, in: file)
            if !small { bar(-1.2, -0.9, 2.4, lit, tall: 0.9, in: file); bar(-1.2, 0.9, 1.6, lit, tall: 0.9, in: file) }
            (light.opacity, file.opacity) = (0, 0)
            goes(light, 0.06, 0.3, back: false)
            run(light, "opacity", [0, 1, 1, 0, 0], [0, 0.06, 0.29, 0.32, 1], secs)
            goes(file, 0.6, 0.88, back: true)
            run(file, "opacity", [0, 0, 1, 1, 0, 0], [0, 0.58, 0.64, 0.86, 0.9, 1], secs)
            let cloud = group(CGPoint(x: 8.2, y: 7))
            outline(CloudShape.path(-7.6, -5.6, 0.64), fill: paper, stroke: rim, wide: thin, in: cloud)
            run(cloud, "transform.scale", [1, 1, 1.12, 1], [0, 0.82, 0.9, 1], secs)
        default: break
        }
    }
}

@MainActor
enum CloudMarkTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let run = "bash /home/user/.coworker-cloud/bin/bring.sh 0f3e-11 "
        let said = [run + "'/Users/me/lab/models/normal map.onnx'", run + "/Users/me/lab/a.bin", run + "'/Users/me/a.bin' '/Users/me/b.bin' && echo ok", run, "ls /home/user/.coworker-cloud/bin"].map(CloudMarks.fetching)
        var got = ChecklistTests.call("Bash", JSONText.encode(["command": run + "/Users/me/lab/a.bin", "description": "Fetch the model"] as JSON), out: "Here")
        let after = ToolStyle.chipText(got).bold
        got.status = "running"
        check("cloud marks: nor does its fold line say more", ToolStyle.groupSummary([got]) == "Getting “a.bin” from this Mac", ToolStyle.groupSummary([got]))
        check("cloud marks: and so is it in the line of what was done", after == "Got “a.bin” from this Mac" && ToolStyle.chipText(got).bold == "Getting “a.bin” from this Mac", after)
        check("cloud marks: a file got from this Mac is named", said == ["Getting “normal map.onnx” from this Mac", "Getting “a.bin” from this Mac", "Getting 2 files from this Mac", "Getting a file from this Mac", nil], "\(said)")

        let cloud = CloudHandoff.shared, s = AgentSession(provider: .claude, title: "unit: marks", accountId: "", cwd: "/tmp"), go = TItem(kind: .user, text: "go")
        defer { cloud.leaving.remove(s.id); cloud.off.remove(s.id); cloud.bringing.remove(s.id); cloud.putForTests(s.id, nil) }
        s.items = [go]
        check("cloud marks: a chat that stays has none", CloudMarks.way(s) == nil && CloudMarks.line(s) == nil && CloudMarks.sign(s, .mac) == nil && CloudMarks.sign(s, .cloud) == nil, "")
        cloud.leaving.insert(s.id)
        let goes = Activity.describe(s, elapsed: 3)
        check("cloud marks: on its way there its page goes into the cloud", goes.page == .toCloud && goes.words == "Moving to the cloud" && CloudMarks.sign(s, .readying) == .toCloud, goes.words)
        cloud.off.insert(s.id)
        let turns = Activity.describe(s, elapsed: 3)
        check("cloud marks: and out of it on its way back", turns.page == .fromCloud && turns.words == "Coming back to this Mac" && CloudMarks.sign(s, .back) == .fromCloud, turns.words)
        cloud.leaving.remove(s.id); cloud.off.remove(s.id)
        cloud.putForTests(s.id, CloudHandoff.Record(session: s.id, sid: "s", machine: "m", epoch: 1, cwd: "/tmp", transcript: "/tmp/none.jsonl", git: nil, started: Date(), mail: true))
        var get = ChecklistTests.call("Bash", JSONText.encode(["command": run + "/Users/me/lab/a.bin", "description": "Fetch the model"] as JSON))
        get.status = "running"
        s.items = [go, get]
        let gets = Activity.describe(s, elapsed: 3)
        check("cloud marks: a chat there that gets a file shows the way to this Mac", gets.page == .fromMac && gets.words == "Getting “a.bin” from this Mac", gets.words)
        cloud.bringing.insert(s.id)
        check("cloud marks: also before the line that says how far the file is, and nowhere else", CloudMarks.news(s, .cloud) == .fromMac && CloudMarks.sign(s, .cloud) == nil, "")
        cloud.returning.insert(s.id)
        check("cloud marks: its work on the way here shows too", CloudMarks.way(s) == .fromCloud && cloud.place(s) == .back && CloudPlace.news(.back, "Bringing back “lab”: 231 of 470 MB") != nil, "")
        cloud.returning.remove(s.id)
        cloud.putForTests(s.id, nil)
        s.items = [go] + ChecklistTests.away(Date().addingTimeInterval(-60), asked: Date().addingTimeInterval(-5))
        s.state = .running
        let runs = Activity.describe(s, elapsed: 60)
        check("cloud marks: a command on a cloud computer has that one", runs.page == .cloudComputer && runs.words == "Running the tests", "\(runs.page) \(runs.words)")
        s.state = .idle
        // Drawn, everything stays inside its place.
        for size in [CGSize(width: 34, height: PeekView.tall), LiveMark.small] {
            let out = [PageWork.toCloud, .fromCloud, .cloudComputer, .cloudGPU, .fromMac].filter { p in
                let v = LiveMarkView(p)
                v.frame = CGRect(origin: .zero, size: size)
                v.layoutSubtreeIfNeeded()
                func inside(_ l: CALayer) -> Bool {
                    if let s = l as? CAShapeLayer, let p = s.path, let root = v.layer { return root.bounds.insetBy(dx: -0.3, dy: -0.3).contains(l.convert(p.boundingBoxOfPath.insetBy(dx: -s.lineWidth / 2, dy: -s.lineWidth / 2), to: root)) }
                    return (l.sublayers ?? []).allSatisfy(inside)
                }
                return !(v.layer.map(inside) ?? false)
            }
            check("cloud marks: nothing is cut off, \(Int(size.width)) wide", out.isEmpty, out.map(\.rawValue).joined(separator: ", "))
        }
    }
}
