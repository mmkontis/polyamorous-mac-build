import AppKit
import SwiftUI

/// `CoworkerCode --bench-weight` on a copy of the data (COWORKER_CODE_SUPPORT): what the app costs and how long it
/// makes you wait, in about a minute. Launch, memory, opening the longest chats, dragging the window's edge, a reply
/// streaming into a long chat, and doing nothing. Every part reports the longest the main thread went without
/// answering, which is what a freeze is. Takes no focus, and uses the second display when there is one.
///
/// WEIGHT_ONLY=launch,switch,resize,stream,idle runs some parts; WEIGHT_CHATS sets how many chats (default 8).
@MainActor
enum WeightBench {
    /// Physical footprint, the number Activity Monitor shows as Memory.
    static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return r == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    /// Megabytes this process has written to disk since it started.
    static func written() -> Double {
        var u = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &u) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return r == 0 ? Double(u.ri_logical_writes) / 1_048_576 : 0
    }

    static func sinceLaunch() -> Double {
        var kp = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0 else { return 0 }
        let t = kp.kp_proc.p_un.__p_starttime
        return Date().timeIntervalSince1970 - (Double(t.tv_sec) + Double(t.tv_usec) / 1e6)
    }

    /// The first moment the main thread answered with the window up, set by `run`.
    static var firstWindow = 0.0

    static func run() {
        setvbuf(stdout, nil, _IOLBF, 0)
        NSApp.setActivationPolicy(.accessory)
        let only = Set((ProcessInfo.processInfo.environment["WEIGHT_ONLY"] ?? "launch,switch,resize,stream,idle").split(separator: ",").map(String.init))
        Task { @MainActor in
            while NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }) == nil { try? await Task.sleep(for: .seconds(0.02)) }
            firstWindow = sinceLaunch()
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }) else { exit(1) }
            place(w, width: 1320)
            let model = AppModel.shared
            model.showDock = false
            model.showSidebar = true
            model.railPage = .chats
            model.projectFocus = nil
            let meter = StallMeter(every: 0.005)
            meter.start()
            if only.contains("launch") {
                try? await Task.sleep(for: .seconds(5))
                print(String(format: "launch  window after %.2f s, longest freeze %.2f s, memory %.0f MB, written %.0f MB, %d chats",
                             firstWindow, meter.worst, footprint(), written(), model.sessions.sessions.count))
            }
            let n = Int(ProcessInfo.processInfo.environment["WEIGHT_CHATS"] ?? "") ?? 8
            let long = Array(model.sessions.sessions.filter { !$0.side && !$0.isDraft && $0.archivedAt == nil }
                .sorted { size($0) > size($1) }.prefix(n))
            guard let first = long.first else { print("no chats"); exit(1) }

            if only.contains("switch") { await switching(long, w, meter) }
            if only.contains("scroll") { await scrollingUp(Array(long.prefix(3)), w, meter) }
            if only.contains("resize") { await resizing(Array(long.prefix(4)), w, meter) }
            if only.contains("stream") { await streaming(first, w, meter) }
            if let dir = ProcessInfo.processInfo.environment["WEIGHT_SHOTS"] {
                for (i, s) in long.prefix(3).enumerated() {
                    for dock in [false, true] {
                        model.selection = .session(s.id)
                        model.showDock = dock
                        try? await Task.sleep(for: .seconds(1.6))
                        Shots.capture(w, "\(dir)/\(i)-\(dock ? "dock" : "page").png")
                    }
                }
            }
            if only.contains("leave") {
                // Every chat left, and nothing kept: what stays in memory was not let go of.
                model.selection = .accounts
                try? await Task.sleep(for: .seconds(2))
                model.sessions.letGo(idle: 0, keep: 0)
                try? await Task.sleep(for: .seconds(1))
                print(String(format: "leave   memory %.0f MB with every chat closed, %d chats still loaded", footprint(), model.sessions.loadedChats))
                if ProcessInfo.processInfo.environment["WEIGHT_HOLD"] != nil { try? await Task.sleep(for: .seconds(25)) }
            }
            if only.contains("idle") {
                model.selection = .session(first.id)
                try? await Task.sleep(for: .seconds(3))
                let c0 = CPUProbe.cpuSeconds(), w0 = written()
                try? await Task.sleep(for: .seconds(5))
                print(String(format: "idle    %.1f%% of a core, %.1f MB written in 5 s, memory %.0f MB",
                             (CPUProbe.cpuSeconds() - c0) / 5 * 100, written() - w0, footprint()))
            }
            exit(0)
        }
    }

    /// A chat's length without assuming its rows are in memory.
    static func size(_ s: AgentSession) -> Int { s.rowCount }

    static func place(_ w: NSWindow, width: CGFloat) {
        let screen = NSScreen.screens.first { $0 != NSScreen.main } ?? NSScreen.main
        let f = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        w.setFrame(NSRect(x: f.minX + 20, y: f.maxY - 880, width: min(width, f.width - 40), height: min(860, f.height)), display: true)
        w.orderFrontRegardless()
    }

    /// Each stretch the main thread was busy for, in milliseconds (WEIGHT_PASSES=1): one long pass, or the same work
    /// done several times over.
    @MainActor enum Passes {
        static let on = ProcessInfo.processInfo.environment["WEIGHT_PASSES"] != nil
        static var list: [Double] = []
        private static var woke = CACurrentMediaTime()
        static func watch() {
            guard on else { return }
            let o = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity([.afterWaiting, .beforeWaiting]).rawValue, true, .max) { _, what in
                MainActor.assumeIsolated {
                    let now = CACurrentMediaTime()
                    if what == .afterWaiting { woke = now } else if now - woke > 0.004 { list.append((now - woke) * 1000) }
                }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
        }
    }

    /// Opening the longest chats one after another: until the end is in view, and the longest freeze on the way.
    static func switching(_ list: [AgentSession], _ w: NSWindow, _ meter: StallMeter) async {
        var opened: [Double] = [], froze: [Double] = [], missed = 0, atOnce = 0
        Passes.watch()
        for round in 0..<2 {
            for s in list {
                meter.reset()
                Passes.list = []
                let t0 = CACurrentMediaTime()
                AppModel.shared.selection = .session(s.id)
                try? await Task.sleep(for: .seconds(0.001))
                if ScrollFollow.current?.bottomVisible == true { atOnce += 1 }
                var there = false
                while CACurrentMediaTime() - t0 < 4 {
                    if ScrollFollow.current?.bottomVisible == true { there = true; break }
                    try? await Task.sleep(for: .seconds(0.01))
                }
                let took = CACurrentMediaTime() - t0
                try? await Task.sleep(for: .seconds(0.5))
                if !there { missed += 1 }
                if Passes.on, round == 1 { print("  busy  " + Passes.list.map { String(format: "%.0f", $0) }.joined(separator: " + ") + " ms") }
                if round == 0 { print(String(format: "  open  %5.0f ms, freeze %5.0f ms  %4d rows  %@", took * 1000, meter.worst * 1000, size(s), String(s.title.prefix(40)))) }
                opened.append(took * 1000); froze.append(meter.worst * 1000)
            }
        }
        let o = opened.sorted(), f = froze.sorted()
        print(String(format: "switch  median %.0f ms, worst %.0f ms; freezes median %.0f ms, worst %.0f ms; %d of %d never showed the end, %d were there at once; memory %.0f MB",
                     o[o.count / 2], o.last!, f[f.count / 2], f.last!, missed, opened.count, atOnce, footprint()))
    }

    /// From the end of a chat up to its first message, as a fast reader goes: the rows before the drawn ones must come
    /// by themselves, there must be text on screen all the way, and a line you are looking at must move by exactly
    /// what was scrolled (rows added above it must not push it).
    static func scrollingUp(_ list: [AgentSession], _ w: NSWindow, _ meter: StallMeter) async {
        for s in list {
            AppModel.shared.selection = .session(s.id)
            try? await Task.sleep(for: .seconds(1))
            guard let f = ScrollFollow.current, let sv = f.transcriptScrollView(), let doc = sv.documentView else { print("no transcript"); continue }
            let clip = sv.contentView
            let first = s.items.first { $0.parent == nil && ($0.kind == .user || $0.kind == .assistant) && !$0.text.trimmed.isEmpty }?.text.trimmed ?? ""
            let opened = doc.frame.height
            func texts() -> [FittingTextView] {
                var out: [FittingTextView] = [], stack: [NSView] = [doc]
                while let v = stack.popLast() { if let t = v as? FittingTextView { if !t.visibleRect.isEmpty { out.append(t) } } else { stack += v.subviews } }
                return out
            }
            func y(_ v: NSView) -> CGFloat { v.convert(v.bounds, to: nil).maxY }
            f.userScrolledUp()
            meter.reset()
            var steps = 0, jumps = 0, worst: CGFloat = 0, blank = 0, stuck = 0
            let t0 = CACurrentMediaTime()
            while CACurrentMediaTime() - t0 < 14, stuck < 25 {
                let mark = texts().min { abs(y($0) - clip.convert(clip.bounds, to: nil).midY) < abs(y($1) - clip.convert(clip.bounds, to: nil).midY) }
                let before = mark.map(y) ?? 0, from = clip.bounds.minY, by = min(360, max(0, from))
                clip.scroll(to: NSPoint(x: 0, y: from - by)); sv.reflectScrolledClipView(clip)
                try? await Task.sleep(for: .milliseconds(12))
                steps += 1
                stuck = by < 1 ? stuck + 1 : 0
                if let m = mark, m.window != nil {
                    let off = abs((before - y(m)) - by)
                    if off > 2 { jumps += 1; worst = max(worst, off) }
                }
                if texts().isEmpty, by > 0 { blank += 1 }
            }
            let top = texts().contains { t in first.isEmpty || t.string.filter { !$0.isWhitespace }.hasPrefix(String(first.filter { !$0.isWhitespace && !"*`#_".contains($0) }.prefix(12))) }
            print(String(format: "  up    %4d steps, %d jumps (worst %.0f pt), %d without text, page grew %.0f to %.0f pt, longest freeze %.0f ms, first message %@, memory %.0f MB  %@",
                         steps, jumps, worst, blank, opened, doc.frame.height, meter.worst * 1000, top ? "reached" : "NOT reached", footprint(), String(s.title.prefix(30))))
        }
    }

    /// The window's edge dragged in and out in small steps, as a hand does (about 60 a second when the app keeps up).
    static func resizing(_ list: [AgentSession], _ w: NSWindow, _ meter: StallMeter) async {
        var all: [Double] = [], after: [Double] = [], lost = 0
        for s in list {
            AppModel.shared.selection = .session(s.id)
            try? await Task.sleep(for: .seconds(1.5))
            let base = w.frame
            var steps: [Double] = []
            NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: w)
            let t0 = CACurrentMediaTime()
            for k in 0..<60 where CACurrentMediaTime() - t0 < 8 {
                let off = CGFloat(k < 30 ? k : 60 - k) * 11
                let t = CACurrentMediaTime()
                var f = base; f.size.width = base.width - off
                w.setFrame(f, display: true)
                w.contentView?.layoutSubtreeIfNeeded()
                w.displayIfNeeded()
                await Task.yield()
                try? await Task.sleep(for: .milliseconds(4))
                steps.append((CACurrentMediaTime() - t) * 1000)
            }
            w.setFrame(base, display: true)
            NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: w)
            meter.reset()
            try? await Task.sleep(for: .seconds(1.5))
            after.append(meter.worst * 1000)
            let end = ScrollFollow.current?.bottomVisible ?? false
            if !end { lost += 1 }
            let v = steps.sorted()
            print(String(format: "  drag  median %5.0f ms a step, worst %5.0f ms, then froze %5.0f ms, end %@  %4d rows  %@", v[v.count / 2], v.last!, meter.worst * 1000,
                         end ? "kept" : "LOST", size(s), String(s.title.prefix(36))))
            all += steps
        }
        let v = all.sorted()
        print(String(format: "resize  median %.0f ms a step (%.0f a second), 95%% under %.0f ms, worst %.0f ms; freeze after up to %.0f ms; %d of %d lost their place",
                     v[v.count / 2], 1000 / v[v.count / 2], v[Int(Double(v.count) * 0.95)], v.last!, after.max() ?? 0, lost, list.count))
    }

    /// A reply streaming into a long chat, 30 pieces a second for 6 seconds, saves included.
    static func streaming(_ s: AgentSession, _ w: NSWindow, _ meter: StallMeter) async {
        AppModel.shared.selection = .session(s.id)
        try? await Task.sleep(for: .seconds(1.5))
        s.state = .running
        var it = TItem(kind: .assistant, text: ""); it.live = true
        s.append(it)
        meter.reset()
        let c0 = CPUProbe.cpuSeconds(), w0 = written(), t0 = CACurrentMediaTime()
        var n = 0
        while CACurrentMediaTime() - t0 < 6 {
            s.mutate(it.id) { $0.text += n % 40 == 39 ? "\n\n- a new point about the work\n" : "more words of the reply " }
            n += 1
            if n % 30 == 0 { AppModel.shared.sessions.saveNow() }
            try? await Task.sleep(for: .milliseconds(33))
        }
        AppModel.shared.sessions.flushSaves()
        let wall = CACurrentMediaTime() - t0
        print(String(format: "stream  %.0f%% of a core, %.1f MB written, %d of 180 pieces kept up, longest freeze %.0f ms, memory %.0f MB",
                     (CPUProbe.cpuSeconds() - c0) / wall * 100, written() - w0, n, meter.worst * 1000, footprint()))
        s.items.removeAll { $0.id == it.id }
        s.state = .idle
    }
}
