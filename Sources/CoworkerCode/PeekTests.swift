import AppKit

/// Checks of the picture at the head of the working line (Peek.swift), run with --units.
@MainActor
enum PeekTests {
    static func unitChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { report(name, ok, detail) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("peek-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let phone = picture(dir, "phone", 390, 844), desk = picture(dir, "desk", 1440, 900), page = picture(dir, "page", 390, 3900)
        what(check, phone, desk)
        sheets(check)
        drawn(check, phone, desk, page)
    }

    /// A picture file of that size: a page with a button on it.
    static func picture(_ dir: URL, _ name: String, _ w: Int, _ h: Int, dark: Bool = false) -> String {
        let img = NSImage(size: NSSize(width: w, height: h), flipped: true) { r in
            (dark ? NSColor(white: 0.08, alpha: 1) : .white).setFill(); r.fill()
            let x = r.width * 0.08, wide = r.width * 0.84, soft = NSColor(white: dark ? 0.24 : 0.86, alpha: 1)
            soft.setFill(); NSBezierPath(roundedRect: NSRect(x: x, y: 70, width: wide, height: 230), xRadius: 24, yRadius: 24).fill()
            for (i, k) in [0.7, 0.9, 0.5].enumerated() { NSBezierPath(roundedRect: NSRect(x: x, y: 345 + Double(i) * 55, width: wide * k, height: 24), xRadius: 12, yRadius: 12).fill() }
            NSColor(srgbRed: 0.04, green: 0.49, blue: 1, alpha: 1).setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: 540, width: wide, height: 90), xRadius: 45, yRadius: 45).fill()
            soft.setFill(); NSBezierPath(roundedRect: NSRect(x: x, y: 680, width: wide, height: 140), xRadius: 24, yRadius: 24).fill()
            return true
        }
        let u = dir.appendingPathComponent(name + ".png")
        if let t = img.tiffRepresentation, let p = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) { try? p.write(to: u) }
        return u.path
    }

    static func shot(_ tool: String, _ path: String) -> TItem { var t = ChecklistTests.call(tool, "{}", out: "ok"); t.meta["images"] = path; return t }

    private static func what(_ check: ChecklistTests.Check, _ phone: String, _ desk: String) {
        let s = AgentSession(provider: .claude, title: "p", accountId: "", cwd: "/tmp"), now = Date(), go = TItem(kind: .user, text: "go")
        func bash(_ ago: Double, _ status: String = "running") -> TItem {
            var t = ChecklistTests.call("Bash", #"{"command":"npm test"}"#)
            (t.at, t.status) = (now.addingTimeInterval(-ago), status)
            return t
        }
        func seen(_ items: [TItem]) -> Peek.What? { s.items = items; return Peek.of(s, now: now) }
        s.state = .running
        let a = shot("mcp__driver__screenshot", phone), b = shot("mcp__driver__screenshot", desk)
        check("peek: the newest picture of this turn", seen([go, a, b]) == .picture(desk) && seen([go, b, a]) == .picture(phone), "")
        check("peek: not one of the turn before", seen([a, TItem(kind: .result), go]) == nil && seen([a, go, bash(0.5)]) == nil, "")
        check("peek: it stays while the agent thinks and writes", seen([go, a, TItem(kind: .thinking, text: "x"), TItem(kind: .assistant, text: "y")]) == .picture(phone), "")
        check("peek: a short command leaves it there, a long one takes it away", seen([go, a, bash(0.5)]) == .picture(phone) && seen([go, a, bash(9)]) == nil && seen([go, a, bash(9, "done")]) == .picture(phone), "")
        var click = ChecklistTests.call("mcp__driver__click", "{}"), other = ChecklistTests.call("mcp__mail__search", "{}")
        (click.at, click.status, other.at, other.status) = (now.addingTimeInterval(-9), "running", now.addingTimeInterval(-9), "running")
        check("peek: a long click on the page in the picture keeps it, another program doesn't", seen([go, a, click]) == .picture(phone) && seen([go, a, other]) == nil, "")
        let few = (0..<Peek.most - 1).map { _ in bash(5, "done") }
        check("peek: gone after \(Peek.most) calls with nothing to show", seen([go, a] + few) == .picture(phone) && seen([go, a] + few + [bash(5, "done")]) == nil, "")
        var inner = shot("Read", desk); inner.parent = "agent"
        check("peek: an agent's own steps don't count", seen([go, a, inner]) == .picture(phone), "")
        check("peek: its list of steps doesn't either", seen([go, a] + (0..<9).map { _ in ChecklistTests.ours(#"{"advance":true}"#) }) == .picture(phone), "")
        var bad = b; bad.status = "failed"; bad.isError = true
        check("peek: no failed call, no file that is gone", seen([go, a, bad]) == .picture(phone) && seen([go, shot("Read", phone + ".gone")]) == nil, "")
        // What a command answered: when there is nothing better.
        func ran(_ out: String, _ status: String = "done", tool: String = "Bash") -> TItem {
            var t = ChecklistTests.call(tool, #"{"command":"cat notes"}"#, out: out)
            (t.at, t.status, t.isError) = (now.addingTimeInterval(-9), status, status == "failed")
            return t
        }
        let two = Peek.What.sheet([.init(inset: 0, letters: 3), .init(inset: 2, letters: 5)]), notes = ran("one\n  notes")
        check("peek: what a command read is a sheet too, also one that failed", seen([go, notes]) == two && seen([go, ran("one\n  notes", "failed")]) == two && seen([go, ran("one\n  notes", tool: "Grep")]) == two, "")
        check("peek: a picture among the last calls goes before it, an older one doesn't", seen([go, a, notes]) == .picture(phone) && seen([go, a] + (0..<Peek.most).map { _ in ran("one\n  notes") }) == two, "")
        check("peek: the newest answer with something in it", seen([go, ran("a\nb\nc"), notes, ran("ok"), ran("")]) == two && seen([go, ran("ok")]) == nil, "")
        check("peek: gone while the next one takes long, there while it is quick", seen([go, notes, bash(9)]) == nil && seen([go, notes, bash(0.5)]) == two, "")
        check("peek: a program's plain words are none", seen([go, ran("one\n  notes", tool: "mcp__mail__search")]) == nil, "")
        s.items = [go, a]
        s.state = .waiting
        check("peek: the paw while it waits for you", Peek.of(s, now: now) == nil, "")
        // Asked for at every streamed word.
        s.state = .running
        s.items = ChatFilesTests.rows(300) + [go, a] + few.dropLast() + [ran(String(repeating: "a line of it\n", count: 2000))]
        _ = Peek.of(s, now: now)
        let t0 = CFAbsoluteTimeGetCurrent()
        for _ in 0..<1000 { _ = Peek.of(s, now: now) }
        let each = (CFAbsoluteTimeGetCurrent() - t0) / 1000 * 1e6
        check("peek: costs next to nothing in a long chat", each < 500, String(format: "%.1f µs", each))
        s.state = .idle
    }

    private static func sheets(_ check: ChecklistTests.Check) {
        func marks(_ t: TItem) -> String { Peek.changed(t).map { ($0.mark == .added ? "+" : $0.mark == .removed ? "-" : " ") + "\($0.inset)/\($0.letters)" }.joined(separator: " ") }
        let edit = ChecklistTests.call("Edit", JSONText.encode(["file_path": "/a.swift", "old_string": "one\ntwo\nthree\n    old\nend", "new_string": "one\ntwo\nthree\n    new line\n\nend"] as JSON))
        check("peek: an edit shows what goes and comes between the lines that stay", marks(edit) == " 0/5 -4/3 +4/8 +0/0  0/3", marks(edit))
        let codex = ChecklistTests.call("Edit files", "update /a.swift", out: "--- a\n+++ b\n@@ -1 +1 @@\n far\n-old\n+newer\n near")
        check("peek: Codex's diff too", marks(codex) == "-0/3 +0/5  1/4", marks(codex))
        let write = ChecklistTests.call("Write", JSONText.encode(["file_path": "/a", "content": (0..<40).map { "line \($0)" }.joined(separator: "\n")] as JSON))
        check("peek: a new file is all new, and no longer than a sheet", Peek.changed(write).count == Peek.rows && Peek.changed(write).allSatisfy { $0.mark == .added }, "\(Peek.changed(write).count)")
        let much = ChecklistTests.call("Edit", JSONText.encode(["old_string": (0..<40).map { "o\($0)" }.joined(separator: "\n"), "new_string": "n"] as JSON))
        check("peek: much taken out leaves room for what comes", marks(much) == "-0/2 -0/2 -0/2 +0/1", marks(much))
        let read = Peek.read("     1→import AppKit\n     2→\n    13→    let a = 1\n14\tb")
        check("peek: what was read, without the numbers", read.map { "\($0.inset)/\($0.letters)" } == ["0/13", "0/0", "4/9", "0/1"], "\(read)")
        check("peek: numbers that belong to the text stay", Peek.read("2026 was long").first?.letters == 13, "")
        check("peek: one line is no sheet", Peek.look(ChecklistTests.call("Read", "{}", out: "Nothing changed")) == nil && Peek.look(ChecklistTests.call("Read", "{}", out: "a\nb")) != nil, "")
        let changes = Peek.answer(ChecklistTests.call("Bash", #"{"command":"git diff"}"#, out: "diff --git a/x b/x\nindex 1..2\n--- a/x\n+++ b/x\n@@ -1,2 +1,2 @@\n far\n-old\n+newer"))
        check("peek: a diff on the command line in its colors", changes == .sheet([.init(inset: 0, letters: 3, mark: .removed), .init(inset: 0, letters: 5, mark: .added)]), "\(String(describing: changes))")
        check("peek: a command's answer is not what comes first", Peek.look(ChecklistTests.call("Bash", #"{"command":"ls"}"#, out: "a\nb\nc")) == nil, "")
    }

    private static func drawn(_ check: ChecklistTests.Check, _ phone: String, _ desk: String, _ page: String) {
        let sizes = [phone, desk, page].map { PeekView.size(.picture($0)) }
        check("peek: narrow for a phone, wide for a desk, never wider than its place", sizes.map(\.width) == [16, 44, 16] && sizes.allSatisfy { $0.height == PeekView.tall }, "\(sizes)")
        let box = CGSize(width: 44, height: 28)
        check("peek: it fills its frame and has something to move", [CGSize(width: 1440, height: 900), CGSize(width: 390, height: 3900), CGSize(width: 3000, height: 200)].allSatisfy { let f = PeekView.fill($0, in: box); return f.width >= 43.9 && f.height >= 33.5 }, "")
        let v = PeekView()
        v.frame = CGRect(origin: .zero, size: PeekView.size(.sheet([])))
        v.show(.sheet((0..<14).map { Peek.Line(inset: $0 % 3, letters: 20 + $0) }))
        v.layout()
        let bars = v.layer?.sublayers?.first?.sublayers ?? []
        check("peek: a sheet has a bar for each line, inside its paper", bars.count == 14 && bars.allSatisfy { $0.frame.minX > 3.9 && $0.frame.maxX < 30.1 } && v.way > 20, "\(bars.count) \(v.way)")
        v.show(.sheet([Peek.Line(inset: 0, letters: 5), Peek.Line(inset: 0, letters: 9, mark: .added)]))
        v.layout()
        check("peek: the next one takes its place, and a short one stands", v.layer?.sublayers?.first?.sublayers?.count == 2 && v.way < 0.5, "\(v.way)")
    }
}
