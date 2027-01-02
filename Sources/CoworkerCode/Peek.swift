import SwiftUI
import AppKit

// What the agent looks at, the size of a word, at the head of the working line: the newest screenshot or picture it got, or a
// sheet with the lines it changes or has just read, else with what its last command answered. When there is nothing to show, the small page of LiveMark.swift stands there.

@MainActor
enum Peek {
    /// A line of a sheet: how far in it begins and how long it is, in letters, and whether it comes or goes.
    struct Line: Hashable {
        enum Mark { case plain, added, removed }
        var inset: Int, letters: Int, mark = Mark.plain
    }

    enum What: Hashable {
        case picture(String)
        case sheet([Line])
    }

    /// A call with nothing to show takes the picture away only when it takes this long: most are over at once, and the mark flickered.
    static let patience: TimeInterval = 2
    /// So many calls later nobody is looking at it any more.
    static let most = 6

    /// The newest thing to show of this turn.
    static func of(_ s: AgentSession, now: Date = Date()) -> What? {
        guard s.state == .running else { return nil }
        var calls = 0, busy: TItem?, said: What?
        for t in s.latest(80).reversed() where t.parent == nil {
            if t.kind == .user || t.kind == .result { break }
            guard t.kind == .tool, !ToolStyle.isPlumbing(t.toolName), !Activity.leftBehind(t, s) else { continue }
            if let w = look(t) {
                // A long call hides what was before it, but for a click on the very page or screen in the picture.
                guard let busy else { return w }
                let here = ToolStyle.serverTool(busy.toolName)?.server
                return here != nil && here == ToolStyle.serverTool(t.toolName)?.server ? w : said
            }
            if t.status == "running", busy == nil, now.timeIntervalSince(t.at) >= patience { busy = t }
            // Agents read most files with commands. A picture, an edit or a file among the last calls goes before that.
            if said == nil, busy == nil { said = answer(t) }
            calls += 1
            if calls == most { break }
        }
        return said
    }

    /// Known answers, by the call and how far it is: the line asks for the same one every second.
    private static var known = RecentCache<String, What?>(120)

    static func look(_ t: TItem) -> What? {
        guard !t.isError, !["failed", "denied", "stopped", "pending"].contains(t.status ?? "") else { return nil }
        if let p = Attachments.paths(t).last {
            return Attachments.shape(p, key: Attachments.key(p, PeekView.pixels)) == nil ? nil : .picture(p)
        }
        let kind = ToolStyle.kind(t)
        guard kind == .edit || kind == .read else { return nil }
        let key = "\(t.id)|\(t.toolInput?.utf8.count ?? 0)|\(t.toolOutput?.utf8.count ?? 0)"
        if let k = known[key] { return k }
        let lines = kind == .edit ? changed(t) : read(t.toolOutput ?? "")
        let w: What? = lines.filter { $0.letters > 0 }.count > 1 ? .sheet(lines) : nil
        known[key] = .some(w)
        return w
    }

    /// What a command, a search or a page answered, also when it failed: that is what the agent reads next.
    static func answer(_ t: TItem) -> What? {
        guard [.command, .search, .web].contains(ToolStyle.kind(t)), t.status == "done" || t.status == "failed", let out = t.toolOutput else { return nil }
        let key = "answer|\(t.id)|\(out.utf8.count)"
        if let k = known[key] { return k }
        let head = String(out.prefix(6000))
        let lines = head.hasPrefix("diff ") || head.hasPrefix("@@ ") || head.contains("\n@@ ") ? diff(head) : read(head)
        let w: What? = lines.filter { $0.letters > 0 }.count > 1 ? .sheet(lines) : nil
        known[key] = .some(w)
        return w
    }

    // MARK: sheets

    /// Lines on a sheet: six are seen, the rest passes by.
    static let rows = 14

    private static func line(_ s: Substring, _ mark: Line.Mark = .plain) -> Line {
        var inset = 0
        for c in s.prefix(40) { if c == " " { inset += 1 } else if c == "\t" { inset += 4 } else { break } }
        let bare = s.prefix(200).drop { $0 == " " || $0 == "\t" }
        return Line(inset: inset, letters: bare.count, mark: mark)
    }

    private static func split(_ s: String?, _ most: Int = 200) -> [Substring] {
        (s ?? "").prefix(20_000).split(separator: "\n", maxSplits: most, omittingEmptySubsequences: false).prefix(most).map { $0 }
    }

    /// The head of what was read, without the numbers before its lines ("  12→text").
    static func read(_ out: String) -> [Line] {
        split(String(out.prefix(6000)), rows).map { l in
            let number = l.drop { $0 == " " }.prefix { $0.isNumber }
            guard !number.isEmpty, let after = l[number.endIndex...].first, after == "→" || after == "\t" else { return line(l) }
            return line(l[l.index(after: number.endIndex)...])
        }
    }

    /// A diff from its first change on, without its heads.
    static func diff(_ out: String) -> [Line] {
        split(out).filter { !$0.hasPrefix("+++") && !$0.hasPrefix("---") && !$0.hasPrefix("@@") && !$0.hasPrefix("diff ") && !$0.hasPrefix("index ") }
            .drop { !$0.hasPrefix("+") && !$0.hasPrefix("-") }.prefix(rows)
            .map { (l: Substring) -> Line in
                if l.hasPrefix("+") { return line(l.dropFirst(), .added) }
                return l.hasPrefix("-") ? line(l.dropFirst(), .removed) : line(l)
            }
    }

    /// What an edit takes out and puts in, after the line before it. Six lines are seen at first: some of both are among them.
    static func changed(_ t: TItem) -> [Line] {
        guard let j = t.toolInput.flatMap(JSONText.decode) else {
            return diff(t.toolOutput ?? "")          // Codex
        }
        if let new = j.s("content") ?? j.s("new_source") { return split(new, rows).map { line($0, .added) } }
        let edits = (j.a("edits") as? [JSON]) ?? [j]
        var out: [Line] = []
        for e in edits where out.count < rows {
            guard e.s("old_string") != nil || e.s("new_string") != nil else { continue }
            let old = split(e.s("old_string")), new = split(e.s("new_string"))
            let head = zip(old, new).prefix { $0 == $1 }.count
            let tail = zip(old.dropFirst(head).reversed(), new.dropFirst(head).reversed()).prefix { $0 == $1 }.count
            out += old[max(0, head - 1)..<head].map { line($0) }
            let gone = old[head..<(old.count - tail)], come = new[head..<(new.count - tail)]
            out += gone.prefix(come.isEmpty ? rows : 3).map { line($0, .removed) }
            out += come.map { line($0, .added) }
            out += new.suffix(tail).prefix(3).map { line($0) }
        }
        return Array(out.prefix(rows))
    }
}

/// The picture itself. It moves slowly up and down, by Core Animation alone (LayerAnimView): no frame of it reaches SwiftUI.
struct PeekMark: NSViewRepresentable {
    let what: Peek.What
    func makeNSView(context: Context) -> PeekView { let v = PeekView(); v.show(what); return v }
    func updateNSView(_ v: PeekView, context: Context) { v.show(what) }
    func sizeThatFits(_ p: ProposedViewSize, nsView: PeekView, context: Context) -> CGSize? { PeekView.size(what) }
}

final class PeekView: NSView {
    static let tall: CGFloat = 28
    /// As the small pictures elsewhere (Thumb), so one that was shown is there already.
    static let pixels = 480

    private(set) var what: Peek.What?
    private var picture: NSImage?
    private var drawn: (size: CGSize, scale: CGFloat)?
    private var fades = false
    private let moving = CALayer()
    /// How far it moves, for the checks.
    private(set) var way: CGFloat = 0

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        clipsToBounds = true
        layer?.addSublayer(moving)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func layout() { super.layout(); draw() }
    override func viewDidChangeEffectiveAppearance() { drawn = nil; needsLayout = true }
    override func viewDidChangeBackingProperties() { drawn = nil; needsLayout = true }

    /// As wide as the picture is, from a phone's to a desk's.
    static func size(_ w: Peek.What) -> CGSize {
        guard case .picture(let p) = w else { return CGSize(width: 34, height: tall) }
        let shape = Attachments.shape(p, key: Attachments.key(p, pixels)) ?? 1
        return CGSize(width: min(44, max(16, (tall * shape).rounded())), height: tall)
    }

    /// How large a picture is drawn: it fills the frame and is a little taller, so that there is something to move.
    static func fill(_ image: CGSize, in box: CGSize) -> CGSize {
        guard image.width > 0, image.height > 0 else { return box }
        let k = max(box.width / image.width, box.height / image.height), more: CGFloat = image.height * k < box.height * 1.2 ? 1.2 * box.height / (image.height * k) : 1
        return CGSize(width: image.width * k * more, height: image.height * k * more)
    }

    func show(_ w: Peek.What) {
        guard w != what else { return }
        what = w
        guard case .picture(let p) = w else { picture = nil; again(); return }
        let key = Attachments.key(p, Self.pixels)
        if let i = Attachments.ready(key) { picture = i; again(); return }
        // The one before stays until this one has been read.
        Task { [weak self] in
            let i = await Attachments.load(p, maxPixel: Self.pixels, key: key)
            guard let self, self.what == w else { return }
            self.picture = i
            self.again()
        }
    }

    private func again() {
        fades = drawn != nil && !LayerAnimView.still
        drawn = nil
        needsLayout = true
    }

    private func draw() {
        let scale = window?.backingScaleFactor ?? 2
        guard bounds.width > 0, let what, drawn == nil || drawn! != (bounds.size, scale) else { return }
        if case .picture = what, picture == nil { return }
        drawn = (bounds.size, scale)
        var paper = NSColor.white.cgColor, edge = paper, ink: [Peek.Line.Mark: CGColor] = [:]
        effectiveAppearance.performAsCurrentDrawingAppearance {
            paper = NSColor(Theme.solid).cgColor
            edge = NSColor(Theme.guide).cgColor
            ink = [.plain: NSColor(Theme.text3).withAlphaComponent(0.6).cgColor, .added: NSColor(Theme.done).cgColor, .removed: NSColor(Theme.failed).cgColor]
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = paper
        layer?.borderColor = edge
        layer?.borderWidth = 0.5
        if fades {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.25
            layer?.add(fade, forKey: "change")
            fades = false
        }
        moving.removeAllAnimations()
        moving.sublayers?.forEach { $0.removeFromSuperlayer() }
        moving.contents = nil
        var size = bounds.size
        switch what {
        case .picture:
            guard let picture else { break }
            size = Self.fill(picture.size, in: bounds.size)
            moving.contentsScale = scale
            moving.minificationFilter = .trilinear
            moving.contents = picture.cgImage(forProposedRect: nil, context: nil, hints: nil)
        case .sheet(let lines):
            let step: CGFloat = 4, top: CGFloat = 4.5, letter: CGFloat = 0.42
            size.height = max(bounds.height, top * 2 + CGFloat(lines.count) * step - 2)
            for (i, l) in lines.enumerated() where l.letters > 0 {
                let x = 4 + min(10, CGFloat(l.inset) * letter), bar = CALayer()
                bar.frame = CGRect(x: x, y: top + CGFloat(i) * step, width: min(bounds.width - 4 - x, max(2.5, CGFloat(l.letters) * letter)), height: 1.7)
                bar.cornerRadius = 0.85
                bar.backgroundColor = ink[l.mark]
                moving.addSublayer(bar)
            }
        }
        moving.anchorPoint = .zero
        moving.bounds = CGRect(origin: .zero, size: size)
        moving.position = CGPoint(x: (bounds.width - size.width) / 2, y: 0)
        // Three heights of a long page at most, no faster than a short one.
        way = min(size.height - bounds.height, bounds.height * 2)
        CATransaction.commit()
        guard way > 0.5, !LayerAnimView.still else { return }
        let pass = CAKeyframeAnimation(keyPath: "position.y")
        pass.values = [0, 0, -way, -way, 0]
        pass.keyTimes = [0, 0.15, 0.5, 0.65, 1]
        pass.timingFunctions = [.init(name: .linear), .init(name: .easeInEaseOut), .init(name: .linear), .init(name: .easeInEaseOut)]
        moving.add(LayerAnimView.forever(pass, 4 + Double(way) / 8), forKey: "pass")
    }
}
