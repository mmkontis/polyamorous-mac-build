import AppKit
import SwiftUI

/// `--live-scroll` on a copy of the data folder: the reading-while-it-writes check with a real agent. It forks the
/// longest session, asks for a very long explanation, scrolls up with real scroll-wheel events while the answer
/// streams, queues a follow-up that goes out by itself, and samples the page every 0.4 s: pulled down, blank, the top
/// row jumping. Screenshots go to /tmp/cc-live. One long answer and a short one are spent (an Opus turn or two).
@MainActor
enum LiveScroll {
    static var failures: [String] = []
    static var notes: [String] = []

    static func run() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }) else { print("no window"); exit(1) }
            w.setContentSize(NSSize(width: 1280, height: 860))
            let model = AppModel.shared
            model.showDock = false
            let want = ProcessInfo.processInfo.environment["LIVE_SESSION"]
            let pool = model.sessions.sessions.filter { $0.provider == .claude && $0.engineId != nil && !$0.side && $0.kind != .fan }
            guard let base = (want.flatMap { t in pool.first { $0.title.hasPrefix(t) } }) ?? pool.max(by: { $0.items.count < $1.items.count }) else {
                print("no session to fork"); exit(1)
            }
            // Not a fork: a fork carries the whole conversation, and its agent acted on it (5 Dec 2026). A fresh agent
            // in /tmp, in plan mode with tools off, sees only the test prompt; the long history is copied in for the
            // page to draw, never sent.
            let fork = model.sessions.create(provider: .claude, cwd: NSTemporaryDirectory(), title: "Live scroll test")
            fork.config.permissionMode = "plan"
            fork.config.disallowedTools = "Bash,Edit,Write,NotebookEdit,Task,Agent,WebFetch,WebSearch,mcp__coworker-code"
            fork.items = base.items.filter { $0.meta["inherited"] != "1" }.suffix(400).map { var i = $0; i.live = false; return i }
            model.selection = .session(fork.id)
            print("drawing \(base.title)'s history (\(fork.items.count) rows) in a fresh session")
            try? FileManager.default.createDirectory(atPath: "/tmp/cc-live", withIntermediateDirectories: true)
            try? await Task.sleep(nanoseconds: 2_500_000_000)

            let prompt = "This is an automated rendering test of a chat app; just answer. Without using any tools, write a very long explanation (about 2500 words) of how a web browser renders a page, from the network request to pixels on screen. Use headings, numbered lists, bullet lists and one markdown table. Keep it in English."
            Task { await model.sessions.send(fork, prompt) }

            // Wait for the answer to be well under way.
            var waited = 0.0
            while waited < 180 {
                let live = fork.items.last { $0.kind == .assistant }?.text.count ?? 0
                if live > 2500 { break }
                try? await Task.sleep(nanoseconds: 500_000_000); waited += 0.5
            }
            print(String(format: "streaming after %.0f s", waited))
            Shots.capture(w, "/tmp/cc-live/1-streaming.png")

            // The reader scrolls up: what a wheel turn upward does (stop following), then the page moves up 2,500 points.
            // (Wheel events posted from inside the app never reached it.)
            guard let sv = Stress.transcriptScroll(w) else { print("no transcript scroll view"); exit(1) }
            ScrollFollow.current?.userScrolledUp()
            sv.contentView.scroll(to: NSPoint(x: 0, y: max(0, sv.contentView.bounds.origin.y - 2500)))
            sv.reflectScrolledClipView(sv.contentView)
            try? await Task.sleep(nanoseconds: 800_000_000)
            let y0 = sv.contentView.bounds.origin.y
            let top0 = ScrollMemory.top[fork.id]
            let following = ScrollFollow.current?.follow ?? true
            notes.append(String(format: "scrolled up to y=%.0f, top row %@, following=%@", y0, top0 ?? "?", following ? "yes" : "no"))
            if following { failures.append("the wheel scroll up did not stop following the end") }
            Shots.capture(w, "/tmp/cc-live/2-scrolled-up.png")

            // A follow-up that goes out by itself when the turn ends (the queue).
            model.sessions.enqueue(fork, "Now give me a one-line summary of all that.")

            var samples = 0, pulls = 0, blanks = 0, jumps = 0, idleFor = 0.0, shot = 3
            var lastTop = top0
            let start = Date()
            while Date().timeIntervalSince(start) < 420 {
                try? await Task.sleep(nanoseconds: 400_000_000)
                samples += 1
                let y = sv.contentView.bounds.origin.y
                if abs(y - y0) > 80 { pulls += 1; if pulls == 1 { failures.append(String(format: "the page moved while reading: y %.0f to %.0f", y0, y)) } }
                if inkShown(w, in: sv) < 0.004 { blanks += 1; if blanks == 1 { failures.append("the page went blank while reading") } }
                let top = ScrollMemory.top[fork.id]
                if let a = lastTop, let b = top, a != b { jumps += 1 }
                lastTop = top
                if samples % 25 == 0 { Shots.capture(w, "/tmp/cc-live/\(shot)-sample.png"); shot += 1 }
                let busy = fork.state.busy || !fork.upNext.isEmpty
                idleFor = busy ? 0 : idleFor + 0.4
                if idleFor > 3 { break }
            }
            Shots.capture(w, "/tmp/cc-live/\(shot)-end.png")
            if jumps > 3 { failures.append("the row at the top changed \(jumps) times while the reader stayed put") }
            let answers = fork.items.filter { $0.kind == .assistant && $0.meta["inherited"] != "1" }.count
            notes.append("samples \(samples), moved \(pulls), blank \(blanks), top-row changes \(jumps), answers \(answers), queue left \(fork.upNext.count)")
            print(notes.joined(separator: "\n"))
            if failures.isEmpty { print("LIVE PASS") } else { print("LIVE FAIL"); failures.forEach { print("  - " + $0) } }
            exit(failures.isEmpty ? 0 : 1)
        }
    }

    /// The last picture didn't have the window in it.
    static var away = false

    /// How much of the transcript's visible area has ink (text, cards), from the window's pixels: a blank page is under
    /// half a percent. (Counting text views missed the streaming answer, which SwiftUI draws.)
    static func inkShown(_ w: NSWindow, in sv: NSScrollView) -> Double {
        away = false
        guard let img = Shots.windowImage(w) else { return 1 }
        let rep = NSBitmapImageRep(cgImage: img)
        let scale = CGFloat(rep.pixelsWide) / max(1, w.frame.width)
        let r = sv.convert(sv.bounds, to: nil)
        let x0 = Int(r.minX * scale), x1 = Int(r.maxX * scale)
        let y0 = Int((w.frame.height - r.maxY) * scale) + 140, y1 = Int((w.frame.height - r.minY) * scale) - 40
        guard x1 > x0, y1 > y0 else { return 1 }
        // Nothing at all in the page's middle, not even its white: the window slides to another desktop just now.
        if let c = rep.colorAt(x: (x0 + x1) / 2, y: (y0 + y1) / 2), c.alphaComponent < 0.02 { away = true; return 1 }
        let bg = rep.colorAt(x: x0 + 8, y: (y0 + y1) / 2)?.usingColorSpace(.deviceRGB)
        var ink = 0, total = 0
        for y in stride(from: y0, to: y1, by: 6) {
            for x in stride(from: x0, to: x1, by: 6) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), let b = bg else { continue }
                total += 1
                if abs(c.redComponent - b.redComponent) + abs(c.greenComponent - b.greenComponent) + abs(c.blueComponent - b.blueComponent) > 0.35 { ink += 1 }
            }
        }
        return total == 0 ? 1 : Double(ink) / Double(total)
    }

    /// A real scroll-wheel event at a point in the window, as a trackpad sends (positive moves toward the top).
    static func wheel(up pixels: Int32, at p: NSPoint, in w: NSWindow) {
        let screen = w.convertPoint(toScreen: p)
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: pixels, wheel2: 0, wheel3: 0) else { return }
        e.location = CGPoint(x: screen.x, y: mainHeight - screen.y)
        e.postToPid(getpid())
    }
}
