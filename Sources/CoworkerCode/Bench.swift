import AppKit
import SwiftUI

/// `CoworkerCode --bench-switch`: how long opening each session takes (selection to drawn window), and how long one
/// save of every session takes. Run it on a copy of the data (COWORKER_CODE_SUPPORT) to compare builds.
@MainActor
enum SwitchBench {
    static func run() {
        let model = AppModel.shared
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { MainActor.assumeIsolated {
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width > 600 }) else {
                print("no window"); exit(1)
            }
            w.setContentSize(NSSize(width: 1320, height: 860))
            if ProcessInfo.processInfo.environment["BENCH_NOSIDEBAR"] != nil { model.showSidebar = false }
            let list = model.sessions.sessions.filter { !$0.side && !$0.isDraft }.sorted { $0.items.count > $1.items.count }
            var times: [(String, Int, Double)] = []
            @MainActor func open(_ i: Int, round: Int) {
                guard i < list.count else {
                    if round == 0 || ProcessInfo.processInfo.environment["BENCH_LOOP"] != nil && times.count < 200 { open(0, round: 1); return }
                    report(times, model: model)
                    return
                }
                let s = list[i]
                // From the previous session, as people switch (the first one comes from the Accounts page).
                if i == 0 { model.selection = .accounts; w.contentView?.layoutSubtreeIfNeeded(); w.displayIfNeeded() }
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    let t0 = CACurrentMediaTime()
                    model.selection = .session(s.id)
                    // Let SwiftUI apply the change, then force layout and drawing, then take the time.
                    DispatchQueue.main.async { MainActor.assumeIsolated {
                        w.contentView?.layoutSubtreeIfNeeded()
                        w.displayIfNeeded()
                        let ms = (CACurrentMediaTime() - t0) * 1000
                        if round == 1 { times.append((s.title, s.items.count, ms)) }
                        DispatchQueue.main.asyncAfter(deadline: .now() + (ProcessInfo.processInfo.environment["BENCH_LOOP"] == nil ? 0.25 : 0.02)) { MainActor.assumeIsolated { open(i + 1, round: round) } }
                    } }
                } }
            }
            open(0, round: 0)
        } }
    }

    static func report(_ times: [(String, Int, Double)], model: AppModel) {
        for (t, n, ms) in times { print(String(format: "%7.1f ms  %4d items  %@", ms, n, String(t.prefix(44)))) }
        let all = times.map(\.2).sorted()
        if !all.isEmpty {
            print(String(format: "switch: median %.1f ms, worst %.1f ms, %d sessions", all[all.count / 2], all.last!, all.count))
        }
        let t0 = CACurrentMediaTime()
        model.sessions.benchSave()
        print(String(format: "save of every session (on the main thread): %.1f ms", (CACurrentMediaTime() - t0) * 1000))
        exit(0)
    }
}

/// `CoworkerCode --cpu-probe`: opens a session that is working (the demo turn still on its test run) and reports the
/// app's CPU time over 10 seconds of doing nothing else: what animations and redraws cost while an agent works.
@MainActor
enum CPUProbe {
    static func cpuSeconds() -> Double {
        var u = rusage(); getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec) + Double(u.ru_utime.tv_usec) / 1e6 + Double(u.ru_stime.tv_sec) + Double(u.ru_stime.tv_usec) / 1e6
    }

    static func run() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { MainActor.assumeIsolated {
            if let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }) { w.setContentSize(NSSize(width: 1320, height: 860)) }
            AppModel.shared.selection = .session(Shots.demoChat(running: true).id)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated {
                let c0 = cpuSeconds(), t0 = Date()
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { MainActor.assumeIsolated {
                    let used = cpuSeconds() - c0, wall = Date().timeIntervalSince(t0)
                    print(String(format: "cpu while a session works: %.0f%% of one core (%.2f s over %.1f s)", used / wall * 100, used, wall))
                    exit(0)
                } }
            } }
        } }
    }
}

/// `CoworkerCode --stress` (on a copy of the data): opens every session twice, streams a long answer into one,
/// scrolls, and checks after each step that the window holds together: no view sticks out of the window (a page
/// wider than the window pushes the sidebar off its left edge), the transcript shows text, and memory stays bounded.
@MainActor
enum Stress {
    static var failures: [String] = []

    static func rss() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let r = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) } }
        return r == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : 0
    }

    /// Views reaching outside the window's content (beyond a couple of points).
    static func outside(_ w: NSWindow) -> [String] {
        guard let content = w.contentView else { return [] }
        var out: [String] = []
        func walk(_ v: NSView, depth: Int) {
            guard depth < 40, !v.isHidden, v.alphaValue > 0 else { return }
            let r = v.convert(v.bounds, to: nil)
            if r.width > 0, r.height > 0, (r.minX < -2 || r.maxX > content.bounds.width + 2), r.width < 20000,
               !(v.enclosingScrollView.map { $0 !== v && $0.documentView != nil && ($0.documentView === v || v.isDescendant(of: $0.documentView!)) } ?? false) {
                out.append("\(type(of: v)) x \(Int(r.minX))…\(Int(r.maxX)) of \(Int(content.bounds.width))")
            }
            for s in v.subviews { walk(s, depth: depth + 1) }
        }
        walk(content, depth: 0)
        return out
    }

    /// The transcript's scroll view: the tallest vertical scroll view in the window.
    static func transcriptScroll(_ w: NSWindow) -> NSScrollView? {
        if let sv = ScrollFollow.current?.transcriptScrollView(), sv.window === w { return sv }
        var best: NSScrollView?
        func walk(_ v: NSView) {
            if let sv = v as? NSScrollView, let doc = sv.documentView, doc.frame.height > (best?.documentView?.frame.height ?? 0),
               sv.frame.width > 300, !(sv.documentView is NSTextView), !sv.isHiddenOrHasHiddenAncestor { best = sv }
            for c in v.subviews { walk(c) }
        }
        if let c = w.contentView { walk(c) }
        return best
    }

    /// The visible scroll view whose frame is `f` (a SwiftUI frame in the window, top-left origin), within a few points.
    static func scrollView(at f: CGRect, in w: NSWindow) -> NSScrollView? {
        guard f.width > 0, let content = w.contentView else { return nil }
        var best: (NSScrollView, CGFloat)?
        func walk(_ v: NSView) {
            if let sv = v as? NSScrollView, sv.documentView != nil, !(sv.documentView is NSTextView), !sv.isHiddenOrHasHiddenAncestor {
                let r = sv.convert(sv.bounds, to: nil)
                let top = content.bounds.height - r.maxY
                let d = abs(r.minX - f.minX) + abs(top - f.minY) + abs(r.width - f.width) + abs(r.height - f.height)
                if d < (best?.1 ?? 12) { best = (sv, d) }
            }
            for c in v.subviews { walk(c) }
        }
        walk(content)
        return best?.0
    }

    /// Text drawn in the transcript area: the text views' characters, a rough "is anything there".
    static func textShown(_ w: NSWindow) -> Int {
        guard let content = w.contentView else { return 0 }
        var n = 0
        func walk(_ v: NSView) {
            if let t = v as? NSTextView, !t.isHidden, t.visibleRect.height > 0 { n += t.string.count }
            for s in v.subviews { walk(s) }
        }
        walk(content)
        return n
    }

    static func check(_ step: String, _ w: NSWindow) {
        w.contentView?.layoutSubtreeIfNeeded(); w.displayIfNeeded()
        let o = outside(w)
        if !o.isEmpty { failures.append("\(step): \(o.count) view(s) outside the window, e.g. \(o.prefix(2).joined(separator: "; "))") }
    }

    static func run() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { MainActor.assumeIsolated {
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }) else { print("no window"); exit(1) }
            let width = Double(ProcessInfo.processInfo.environment["STRESS_WIDTH"] ?? "") ?? 1180
            w.setContentSize(NSSize(width: width, height: 820))
            let model = AppModel.shared
            model.showSidebar = true
            if ProcessInfo.processInfo.environment["STRESS_DOCK"] != nil { model.openDock(.info) }
            let list = model.sessions.sessions.filter { !$0.side && !$0.isDraft }.sorted { $0.items.count > $1.items.count }
            let mem0 = rss()
            var flashed: Set<UUID> = []
            var sliding: Set<UUID> = []
            var flashes: [String] = []
            var steps: [() -> Void] = []
            let rounds = Int(ProcessInfo.processInfo.environment["STRESS_ROUNDS"] ?? "") ?? 2
            for round in 0..<rounds {
                for s in list {
                    steps.append {
                        model.selection = .session(s.id)
                    }
                    // The side panel slides in or out for 0.2 s when the sessions' layouts differ: check after it settles.
                    steps.append {}
                    steps.append {
                        if s.id == list.last?.id { print(String(format: "after round %d: %.0f MB", round + 1, rss())) }
                        // On a busy Mac the panel can still be on its way: looked at again when it must be there.
                        w.contentView?.layoutSubtreeIfNeeded(); w.displayIfNeeded()
                        if !outside(w).isEmpty { sliding.insert(s.id) }
                        if round == 0, s.items.contains(where: { $0.kind == .assistant && !$0.text.isEmpty }), textShown(w) == 0 { flashed.insert(s.id) }
                    }
                    // A session with messages must show some of its text: blank right away is a flash, blank half a
                    // second later is the bug.
                    steps.append {}; steps.append {}; steps.append {}; steps.append {}
                    steps.append {
                        if sliding.remove(s.id) != nil { check("round \(round + 1), \(s.title.prefix(40))", w) }
                        if round == 0, s.items.contains(where: { $0.kind == .assistant && !$0.text.isEmpty }), textShown(w) == 0 {
                            failures.append("blank transcript: \(s.title.prefix(50)) (\(s.items.count) items)")
                        } else if flashed.contains(s.id) { flashes.append(String(s.title.prefix(30))) }
                    }
                }
            }
            // A long answer streamed in, word by word, into the demo session, then finished.
            let demo = Shots.demoChat(running: true)
            steps.append { model.selection = .session(demo.id) }
            var live = TItem(kind: .assistant, text: ""); live.live = true
            steps.append { demo.append(live) }
            let words = (0..<1500).map { i in i % 120 == 119 ? "\n\n" : (i % 40 == 39 ? "\n- item \(i)" : "word\(i)") }
            // Halfway through, the reader scrolls up: the page must stay there while the answer keeps growing.
            var heldAt: CGFloat?
            for chunk in stride(from: 0, to: words.count, by: 25) {
                if chunk == 750 {
                    steps.append {
                        guard let sv = transcriptScroll(w) else { failures.append("no transcript scroll view"); return }
                        ScrollFollow.current?.userScrolledUp()          // as a wheel turn upward does
                        sv.contentView.scroll(to: NSPoint(x: 0, y: 40)); sv.reflectScrolledClipView(sv.contentView)
                        heldAt = sv.contentView.bounds.origin.y
                    }
                }
                steps.append {
                    let part = words[chunk..<min(words.count, chunk + 25)].joined(separator: " ")
                    demo.mutate(live.id) { $0.text += " " + part }
                }
            }
            steps.append {
                if let at = heldAt, let sv = transcriptScroll(w), abs(sv.contentView.bounds.origin.y - at) > 120 {
                    failures.append(String(format: "scrolled up while it wrote, but was pulled back down (%.0f to %.0f)", at, sv.contentView.bounds.origin.y))
                }
            }
            steps.append {
                demo.mutate(live.id) { $0.live = false }
                demo.append(TItem(kind: .result)); demo.state = .idle
            }
            steps.append { check("after streaming", w); if textShown(w) == 0 { failures.append("blank transcript after streaming") } }
            // A picture of one session at the end (STRESS_CAPTURE=<title prefix>), to see how it really draws.
            if let want = ProcessInfo.processInfo.environment["STRESS_CAPTURE"], let s = list.first(where: { $0.title.hasPrefix(want) }) {
                steps.append { model.selection = .session(s.id) }
                steps.append {}; steps.append {}; steps.append {}
                steps.append { Shots.capture(w, "/tmp/cc-stress-shot.png"); print("captured \(s.title.prefix(40)): text shown \(textShown(w)) chars") }
            }
            var i = 0
            @MainActor func next() {
                guard i < steps.count else {
                    let mem1 = rss()
                    print(String(format: "sessions: %d, steps: %d, memory: %.0f MB → %.0f MB", list.count, steps.count, mem0, mem1))
                    if !flashes.isEmpty { print("blank for a moment, then drawn: " + flashes.joined(separator: ", ")) }
                    if failures.isEmpty { print("STRESS PASS") } else { print("STRESS FAIL"); for f in failures.prefix(30) { print("  - " + f) } }
                    exit(failures.isEmpty ? 0 : 1)
                }
                steps[i](); i += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { MainActor.assumeIsolated { next() } }
            }
            next()
        } }
    }
}
