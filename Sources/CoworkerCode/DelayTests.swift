import AppKit

/// Checks for Analytics › Delays (Delays.swift, DelayWatch.swift) with --units, alone with UNITS_ONLY=delays, and its pages of `--look-shots DIR usage`.
@MainActor
enum DelayTests {
    static func unitChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { report("delays: " + name, ok, detail) }
        let t0 = Date(timeIntervalSince1970: 1_798_450_000)
        func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }

        // The Mac's troubles begin and end, and one reading alone does neither.
        var m = MacTroubles()
        func r(_ s: Double, load: Double = 4, level: Int = 1, swap: UInt64 = 0, disk: UInt64 = 90 << 30) -> MacReading { MacReading(at: at(s), load: load, cores: 16, level: level, swap: swap, disk: disk) }
        _ = m.take(r(0, load: 200)); check("one high reading is no trouble yet", m.open.isEmpty)
        _ = m.take(r(10, load: 4)); _ = m.take(r(20, load: 200)); check("nor are two with a calm one between", m.open.isEmpty)
        _ = m.take(r(30, load: 547)); check("two in a row are: from the first of them, with the load", m.open[.load]?.at == at(20) && m.open[.load]?.detail == "load 547 on 16 cores", "\(String(describing: m.open[.load]))")
        _ = m.take(r(40, load: 90)); check("the most it had stays", m.open[.load]?.detail == "load 547 on 16 cores")
        _ = m.take(r(50, load: 40)); _ = m.take(r(60, load: 40)); _ = m.take(r(70, load: 20)); _ = m.take(r(80, load: 20))
        check("between the two lines it goes on", m.open[.load] != nil)
        let done = m.take(r(90, load: 20)).ended
        check("three calm readings end it", done.count == 1 && done[0].kind == .load && done[0].seconds == 70 && m.open.isEmpty, "\(done)")
        _ = m.take(r(100, level: 2, swap: 23 << 30)); _ = m.take(r(110, level: 2, swap: 23 << 30))
        check("full memory says what went to the disk", m.open[.memory]?.title == "Memory was full" && m.open[.memory]?.detail == "23.0 GB moved to the disk", "\(String(describing: m.open[.memory]))")
        _ = m.take(r(120, level: 4, swap: 24 << 30)); check("and that it ran out", m.open[.memory]?.title == "Memory ran out")
        _ = m.take(r(130, disk: 2 << 30)); _ = m.take(r(140, disk: 2 << 30)); check("a disk with 2 GB left is nearly full", m.open[.disk]?.detail == "2.0 GB free")
        check("sleep ends what was open", Set(m.close(at(150)).map(\.kind)) == [.disk, .memory] && m.open.isEmpty)

        // Memory that ran over to the disk while macOS calls it fine.
        func over(_ s: Double, _ gb: Double) -> MacReading { MacReading(at: at(s), load: 4, cores: 16, level: 1, swap: UInt64(gb * Double(1 << 30)), ram: 48 << 30, disk: 90 << 30) }
        _ = m.take(over(200, 8)); _ = m.take(over(210, 8)); check("8 GB of 48 on the disk is an ordinary day", m.open.isEmpty)
        _ = m.take(over(220, 12.7)); _ = m.take(over(230, 12.7))
        check("12.7 GB is full memory, also when macOS says that all is fine", m.open[.memory]?.title == "Memory was full" && m.open[.memory]?.detail == "\(ActivityFormat.mem(over(0, 12.7).swap)) moved to the disk", "\(String(describing: m.open[.memory]))")
        for i in 0..<4 { _ = m.take(over(240 + Double(i) * 10, 11)) }
        check("a little less is not the end of it", m.open[.memory] != nil)
        _ = m.take(over(300, 6)); _ = m.take(over(310, 6)); let gone = m.take(over(320, 6)).ended
        check("much less is", gone.map(\.kind) == [.memory] && m.open.isEmpty, "\(gone)")

        // The disk is full too, so nearly all of it stays in memory, pressed together.
        func tight(_ s: Double, _ gb: UInt64, _ swap: UInt64) -> MacReading { MacReading(at: at(s), load: 4, cores: 16, level: 1, swap: swap << 30, ram: 48 << 30, squeezed: gb << 30, disk: 1 << 30) }
        var n = MacTroubles()
        _ = n.take(tight(400, 12, 0)); _ = n.take(tight(410, 12, 0)); check("12 GB of 48 pressed together is an ordinary day", n.open[.memory] == nil)
        _ = n.take(tight(420, 30, 3)); _ = n.take(tight(430, 30, 3))
        check("30 GB pressed together is full memory, with little on the disk", n.open[.memory]?.detail == "30.0 GB pressed together, 3.0 GB moved to the disk", "\(String(describing: n.open[.memory]))")
        _ = n.take(tight(440, 17, 0)); _ = n.take(tight(450, 17, 0)); _ = n.take(tight(460, 17, 0)); check("17 GB is not the end of it", n.open[.memory] != nil)
        _ = n.take(tight(470, 10, 0)); _ = n.take(tight(480, 10, 0)); let eased = n.take(tight(490, 10, 0)).ended
        check("10 GB is", eased.map(\.kind) == [.memory], "\(eased)")
        var size = 0
        check("this Mac says how much is pressed together", sysctlbyname("vm.compressor_bytes_used", nil, &size, nil, 0) == 0 && size == 8 && DelayWatch.reading().squeezed < DelayWatch.reading().ram, "\(size)")

        // What a command is.
        func sig(_ c: String) -> String { DelayRules.signature(tool: "Bash", command: c) }
        check("a command is the same one whatever it works on", sig("./publish.sh build delays 2>&1 | tail -5") == "publish.sh build" && sig("cd ~/a/b && nice -n 10 ./publish.sh build other") == "publish.sh build", sig("cd ~/a/b && nice -n 10 ./publish.sh build other"))
        check("a variable, npx and a path before it don't count", sig("FOO=1 npx tsc --noEmit") == "tsc" && sig("/opt/homebrew/bin/node build.mjs") == "node build.mjs", sig("FOO=1 npx tsc --noEmit"))
        check("small steps around it don't either", sig("mkdir -p x; swift build -c release; echo done") == "swift build")
        check("a script is known by its file", sig("python3 -u bake.py --all") == "python bake.py" && sig("cd x; .venv/bin/python3.11 -W ignore a/look.py 3") == "python look.py" && sig("python3 a/look.py") == "python look.py"
              && sig("python3 -m http.server 80") == "python http.server", "\(sig("cd x; .venv/bin/python3.11 -W ignore a/look.py 3")) \(sig("python3 -m http.server 80"))")
        let typed = "python3 - <<'PY'\nimport json\nfor x in y: print(x)\nPY\nnode -e \"let a = 1; swift build\""
        check("one typed into the command has no name", sig(typed) == "" && sig("(node -e 'x')") == "" && sig("until [ -f x ]; do sleep 5; done") == "" && sig("for i in 1 2; do swift build; done") == "swift build", sig(typed))
        check("what comes after such a text still counts", sig("cat > a.txt <<EOF\nnpm test\nEOF\nswift build -c release") == "swift build" && sig("git commit -m \"npm test; swift build\"") == "git commit", sig("cat > a.txt <<EOF\nnpm test\nEOF\nswift build -c release"))
        check("a copy or a download depends on how much there is", sig("curl -s https://example.com/a") == "" && sig("rsync -a x y") == "")
        check("without a command it is the tool", DelayRules.signature(tool: "WebSearch", command: nil) == "WebSearch")

        // Slower than usual.
        check("34 minutes where 6 are usual is slow", DelayRules.slow(2036, [335, 478, 360]) == 360)
        check("two times are too few to know", DelayRules.slow(2036, [335, 478]) == nil)
        check("a few seconds more are not", DelayRules.slow(40, [10, 10, 10]) == nil && DelayRules.slow(500, [335, 478, 360]) == nil)

        // macOS's own processes, as top has them.
        let top = """
        Processes: 1012 total, 9 running, 1003 sleeping, 5120 threads
        UID  MEM    COMMAND
        202  38G    coreaudiod
        501  2831M- python3.11
        88   817M+  WindowServer
        0    1536M  mds_stores
        """
        check("a system service that holds too much is named, small ones and yours are not", DelayRules.held(top: top, not: 501) == [.init(name: "coreaudiod", held: 38 << 30), .init(name: "mds_stores", held: 1536 << 20)], "\(DelayRules.held(top: top, not: 501))")

        // Where it came from.
        let full = DelayEvent(.memory, at(0), until: at(3000), "Memory was full"), busy = DelayEvent(.load, at(100), until: at(2000), "Busy")
        var stop = DelayEvent(.memory, at(500), "Stopped swift-frontend"); stop.on = .step
        check("what the Mac had is the cause, the longest first", DelayRules.cause(at(0), at(2400), [busy, stop, full]) == [.memory, .load], "\(String(describing: DelayRules.cause(at(0), at(2400), [busy, stop, full])))")
        check("a moment of it is not", DelayRules.cause(at(2990), at(9000), [full, busy]) == nil)
        check("in words", DelayRules.words([.memory, .load]) == "memory was full and the Mac was overloaded")
        check("two waits at once count once", DelayRules.union([(at(0), at(100)), (at(50), at(120)), (at(200), at(210))]) == 130)

        // The app's log, with lines of 26 and 28 December.
        let log = """
        2026-12-26T11:55:37+02:00  [0.1.0 (72)]  The last run (pid 93188, 0.1.0 (72), started Sat 26 Dec, 01:16) ended without quitting, last seen alive Sat 26 Dec, 06:17: killed (force quit or kill -9) or crashed. It froze before: /x/hang-1.txt
        2026-12-27T12:36:46+02:00  [0.1.0 (75)]  The last run (pid 71230, 0.1.0 (75), started Sun 27 Dec, 03:26) ended without quitting, last seen alive Sun 27 Dec, 05:27: killed (force quit or kill -9) or crashed. Crash report: /x/CoworkerCode.ips
        2026-12-27T13:00:00+02:00  [0.1.0 (75)]  Quit: SIGTERM from pid 74674 (bash)
        2026-12-28T11:55:30+02:00  [0.1.0 (81)]  Memory guard: ended swift-frontend -frontend -c -filelist sources-1 -supplementary-output-… (pid 64462), 4.3 GB of 48.0 GB, together(39746223376)
        2026-12-28T13:00:50+02:00  [0.1.0 (81)]  The main thread has been blocked for 3 s; sampling it to hang-2026-12-28-130050.txt
        2026-12-28T13:00:52+02:00  [0.1.0 (81)]  The window moves again after 5 s (load 276)
        2026-12-28T13:01:12+02:00  [0.1.0 (81)]  The window moves again after 4 s (load 410)
        2026-12-28T13:15:03+02:00  [0.1.0 (81)]  The window moves again after 3 s (load 38)
        2026-12-28T13:20:10+02:00  [0.1.0 (81)]  Updates on: https://example.com/appcast.xml
        """
        let ev = DelayLog.events(DelayLog.lines(log)), fr = ev.filter { $0.kind == .freeze }, cr = ev.filter { $0.kind == .crash }
        check("a freeze and its end are one, those close together one entry", fr.count == 2 && fr[0].count == 2 && fr[0].seconds == 9 && fr[0].detail == "load up to 410" && fr[1].count == 1, "\(fr)")
        let long = DelayLog.events(DelayLog.lines("""
        2026-12-28T23:09:04+02:00  [0.1.0 (83)]  The window moves again after 7966 s (load 5)
        2026-12-28T23:09:04+02:00  [0.1.0 (83)]  The main thread has been blocked for 7965 s; sampling it to hang-2026-12-28-230903.txt
        2026-12-28T23:10:00+02:00  [0.1.0 (83)]  The window moves again after 4 s (load 5)
        """))
        check("a freeze that is in the log twice counts once", long.count == 1 && long[0].count == 2 && long[0].seconds == 7970, "\(long)")
        check("a killed run stands at the time it was last seen", cr.count == 3 && cr[0].title == "Polyamorous was ended or crashed" && cr[0].detail == "it had frozen before, back after 5h 38m", "\(cr.map { ($0.title, $0.detail ?? "") })")
        check("its clock time is read in the zone of its line", DelayLog.events(DelayLog.lines(log.replacingOccurrences(of: "+02:00", with: "-05:00"))).first { $0.kind == .crash }?.detail == "it had frozen before, back after 5h 38m"
              && DelayLog.zone("2026-12-26T11:55:37-05:30")?.secondsFromGMT() == -19800 && DelayLog.zone("2026-12-26T09:55:37Z") == nil)
        // The whole Mac went down: the app knows when, macOS why.
        let report = """
        {"bug_type":"210","timestamp":"2026-12-29 20:08:59.00 +0200","os_version":"macOS 26.6"}
        { "panicString" : "panic(cpu 1): watchdog timeout: no checkins from watchdogd in 93 seconds\\nCompressor Info: 38% of segments limit (OK) with 19 swapfiles and LOW swap space" }
        """
        let cut = """
        2026-12-29T16:47:02+02:00  [0.1.0 (86)]  The window moves again after 4 s (load 9)
        2026-12-29T20:09:28+02:00  [0.1.0 (86)]  The last run (pid 5914, 0.1.0 (86), started Tue 29 Dec, 12:26) ended without quitting, last seen alive Tue 29 Dec, 20:04: killed (force quit or kill -9) or crashed.
        """
        let mac = [MacCrash.event(report)].compactMap { $0 }, both = DelayLog.events(DelayLog.lines(cut), mac: mac).filter { $0.kind == .crash }
        check("a crash of the Mac is one entry, with the app's time and the Mac's reason", both.count == 1 && both[0].title == "The Mac crashed" && both[0].at == mac.first?.at.addingTimeInterval(-299)
              && both[0].detail == "memory ran over to the disk until no room was left, nothing answered any more, back after 5m", "\(both)")
        let other = DelayLog.events(DelayLog.lines(cut.replacingOccurrences(of: "20:09:28", with: "18:09:28").replacingOccurrences(of: "20:04", with: "18:04")), mac: mac).filter { $0.kind == .crash }
        check("the app's own end two hours before is another one", other.count == 2 && other.contains { $0.title == "Polyamorous was ended or crashed" } && other.contains { $0.title == "The Mac crashed" && $0.at == mac.first?.at }, "\(other)")
        let downs = DelayLog.events(DelayLog.lines(cut.replacingOccurrences(of: "or crashed.", with: "or crashed. The Mac went down with it."))).filter { $0.kind == .crash }
        check("without a report it still says that it was the Mac", downs.map(\.title) == ["The Mac went down"] && downs[0].detail == "it wasn't shut down, back after 5m", "\(downs)")
        let behind = DelayLog.events(DelayLog.lines("2026-12-30T01:45:47+02:00  [0.1.0 (86)]  The last run (pid 119, 0.1.0 (86), started Wed 30 Dec, 01:25) ended without quitting, last seen alive Wed 30 Dec, 01:59: killed (force quit or kill -9) or crashed."))
        check("a clock that is behind after a crash doesn't lose it", behind.count == 1 && behind[0].at == DelayLog.lines("2026-12-30T01:45:47+02:00  x").first?.at, "\(behind)")
        let reports = FileManager.default.temporaryDirectory.appendingPathComponent("delays-mac-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: reports) }
        for n in ["panic-full-1.panic", ".contents.panic", "other.ips"] { try? report.write(to: reports.appendingPathComponent(n), atomically: true, encoding: .utf8) }
        try? #"{"bug_type":"210","timestamp":"2026-12-29 20:07:10.00 +0200"}"#.write(to: reports.appendingPathComponent("panic-base-1.panic"), atomically: true, encoding: .utf8)
        let found = MacCrash.reports(reports)
        check("two reports of one crash are one", found.count == 1 && found[0].detail?.hasPrefix("memory ran over") == true, "\(found)")
        check("this Mac knows which start it is", Diagnostics.boot?.isEmpty == false)

        // A crash of the app: which report is its own, and what failed.
        func ips(_ pid: Int, _ time: String, _ frames: [(String, String)]) -> String {
            let images = frames.map { #"{"name":"\#($0.0)"}"# }.joined(separator: ","), calls = frames.indices.map { #"{"imageIndex":\#($0),"symbol":"\#(frames[$0].1)"}"# }.joined(separator: ",")
            return #"{"app_name":"CoworkerCode"}"# + "\n" + #"{"pid":\#(pid),"captureTime":"\#(time)","faultingThread":0,"usedImages":[\#(images)],"threads":[{"frames":[\#(calls)]}]}"#
        }
        let dragged = AppCrash.read(ips(8541, "2026-12-30 17:58:23.2595 +0200", [("AE", "AEDisposeDesc"), ("HIServices", "CoreDragMessageHandler"), ("CoreFoundation", "__CFRunLoopRun")]), file: "CoworkerCode-2.ips")
        let test = AppCrash.read(ips(5806, "2026-12-30 17:45:05.0000 +0200", [("libsystem_kernel.dylib", "__pthread_kill"), ("CoworkerCode", "main")]), file: "CoworkerCode-1.ips")
        check("a crash report says what failed", dragged?.why == "while something was dragged" && test?.why == "in its own code"
              && AppCrash.why([("WebKit", "WebKit::WebPageProxy::reset()"), ("WebKit", "WebKit::WebProcessPool::gpuProcessExited(int)")]) == "the graphics of a web page in it hung"
              && AppCrash.why([("AppKit", "-[NSView x]")]) == "in AppKit, a part of macOS" && AppCrash.why([]) == "macOS doesn't say where", "\(String(describing: dragged)) \(String(describing: test))")
        let ran = DelayLog.lines("2026-12-30T17:58:34+02:00  [0.1.0 (93)]  The last run (pid 8541, 0.1.0 (92), started Wed 30 Dec, 17:36) ended without quitting, last seen alive Wed 30 Dec, 17:58: killed (force quit or kill -9) or crashed. Crash report: /x/CoworkerCode-1.ips")
        let its = DelayLog.events(ran, apps: [dragged, test].compactMap { $0 })
        check("a crash has the reason of its own report, not of a test run's", its.count == 1 && its[0].title == "Polyamorous crashed" && its[0].detail == "while something was dragged" && its[0].at == dragged?.at, "\(its)")
        check("a test run's report alone makes no crash of the app", DelayLog.events(ran, apps: [test].compactMap { $0 }).map(\.title) == ["Polyamorous was ended or crashed"])

        check("a crash with a report is a crash", cr[1].title == "Polyamorous crashed" && cr[2].detail == "bash")
        check("a command ended for its memory says how much", ev.first { $0.kind == .memory }?.title == "Stopped swift-frontend, 4.3 GB", "\(ev.filter { $0.kind == .memory })")
        check("the log read twice gives the same entries", DelayLog.events(DelayLog.lines(log)) == ev && Set(ev.map(\.id)).count == ev.count)
        check("a script is named by its file", DelayLog.short("python -W ignore label.py ../work/x") == "python label.py" && DelayLog.short("Google Chrome Helper --type=gpu-process") == "Google Chrome Helper")

        // What the page adds up.
        let a = UUID(), b = UUID()
        func wait(_ c: UUID, _ from: Double, _ to: Double, _ title: String, _ on: DelayEvent.On, usual: Double? = nil, cause: [DelayEvent.Kind]? = nil) -> DelayEvent {
            var e = DelayEvent(.wait, at(from), until: at(to), title); (e.chat, e.chatTitle, e.on, e.usual, e.cause) = (c, "Chat", on, usual, cause); return e
        }
        let rep = DelayReport([wait(a, 0, 3600, "Build 83 is compiling; the release line is next", .work, cause: [.memory]), wait(b, 0, 1800, "Waits for its turn to be published", .work, cause: [.memory]),
                               wait(b, 1000, 3036, "Compile the app", .step, usual: 360), wait(a, 4000, 4100, "Waited for the model", .model), full, stop] + fr, from: at(-86400), to: at(90_000))
        check("chats' waits add up, each chat's once", rep.waited == 3600 + 3036 + 100 && rep.waits == 4 && rep.chats == 2, "\(rep.waited)")
        check("what was lost to slow steps is what came on top", rep.slow == 1 && rep.extra == 1676)
        check("what they waited for, the longest first, with what the Mac had", rep.causes.map(\.name) == ["Releases", "Builds", "The model's reply"] && rep.causes[0].seconds == 5400 && rep.causes[0].chats == 2 && rep.causes[0].mac == [.memory] && rep.causes[1].mac == nil, "\(rep.causes)")
        check("commands ended for memory are counted apart", rep.stopped == 1 && rep.full == 3000 && rep.froze == 3 && rep.crashes == 0)
        check("times in words", DelayWords.time(40) == "40 s" && DelayWords.time(2036) == "34 min" && DelayWords.time(5400) == "1h 30m" && DelayWords.usual(wait(a, 0, 2036, "", .step, usual: 360)) == "5.7× as long as usual", DelayWords.usual(wait(a, 0, 2036, "", .step, usual: 360)) ?? "")

        check("what goes on is said as such, a chat's own words stay", DelayWords.title(full, now: true) == "Memory is full" && DelayWords.title(rep.events.first { $0.on == .model }!, now: true) == "Waiting for the model"
              && DelayWords.title(wait(a, 0, 1, "It was first", .work), now: true) == "It was first" && DelayWords.title(full, now: false) == "Memory was full")
        check("days before it watched are not called calm", DelayFigures.none(from: at(-7 * 86400), since: at(0))?.hasPrefix("counted since ") == true && DelayFigures.none(from: at(0), since: at(-86400)) == nil && DelayFigures.none(from: at(0), since: nil) == "not counted yet")
        watching(check)
    }

    /// The watcher itself, on chats of its own and with a clock of its own.
    private static func watching(_ check: (String, Bool, String) -> Void) {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory() + "cc-delays-" + UUID().uuidString.prefix(6))
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let w = DelayWatch(folder: dir), store = AppModel.shared.sessions
        let s = store.create(provider: .claude, cwd: dir.path); s.title = "Harbor"
        defer { store.delete(s) }
        var clock = Date(), up = ProcessInfo.processInfo.systemUptime
        w.tick(clock, up: up, chats: [])
        func pass(_ secs: Double, asleep: Double = 0) { clock += secs + asleep; up += secs; w.tick(clock, up: up, chats: [s]) }
        let waits = { w.past.filter { $0.kind == .wait } }
        up += 1000; clock += 1000; w.tick(clock, up: up, chats: [])
        check("a clock that goes on as the Mac does is no sleep", !w.past.contains { $0.kind == .sleep }, "\(w.past)")

        // A command that takes twelve minutes where two are usual.
        w.learnForTests("swift build", [118, 120, 125])
        s.state = .running
        var tool = TItem(kind: .tool); (tool.toolName, tool.toolInput, tool.status, tool.at) = ("Bash", #"{"command":"swift build -c release","description":"Compile the app"}"#, "running", clock)
        s.append(tool)
        pass(5); check("a command that just began is no wait", w.now.filter { $0.kind == .wait }.isEmpty, "\(w.now)")
        for _ in 0..<71 { pass(10) }
        let live = w.now.first { $0.kind == .wait }
        check("while it runs too long it stands under now, with how long is usual", live?.title == "Compile the app" && live?.usual == 120 && live?.chatTitle == "Harbor", "\(w.now)")
        s.mutate(tool.id) { $0.status = "done" }
        pass(5)
        check("when it is over it is an entry", waits().count == 1 && waits()[0].usual == 120 && abs(waits()[0].seconds - 720) < 12 && waits()[0].chat == s.id, "\(waits())")

        // The Mac sleeps in the middle of the model's answer.
        pass(5); pass(5, asleep: 1200)
        let sleep = w.past.first { $0.kind == .sleep }
        check("a sleep is found by the clock", sleep.map { abs($0.seconds - 1200) < 2 } == true, "\(String(describing: sleep))")
        pass(5); s.append(TItem(kind: .assistant, text: "Done")); pass(5)
        check("a wait that was mostly sleep says so", waits().last?.on == .model && waits().last?.cause == [.sleep], "\(waits())")

        // Its goal waits, looks for a moment, and waits on.
        s.state = .idle
        var g = Goal(text: "Published"); g.state = .waiting; g.word = "Build 83 goes first"; s.goal = g
        for _ in 0..<40 { pass(10) }
        s.state = .running; pass(10); s.state = .idle; g.word = "Build 83 is in its checks"; s.goal = g
        for _ in 0..<40 { pass(10) }
        s.goal = nil; pass(10)
        let work = waits().filter { $0.on == .work }
        check("a goal that waits, looks and waits on is one entry", work.count == 1 && work[0].count == 2 && work[0].title == "Build 83 is in its checks" && work[0].seconds > 750, "\(work)")

        s.state = .running; pass(10); pass(10); s.state = .idle; pass(5)
        check("a pause before it is not the model's silence", waits().filter { $0.on == .model }.count == 1, "\(waits())")
        let before = w.past.count
        for _ in 0..<10 { pass(10) }
        check("a chat at rest waits for nothing", w.past.count == before && !w.now.contains { $0.kind == .wait }, "\(w.now)")
        // Claude Code marks a command as background work from its first second; the turn waits for it all the same.
        func call(_ name: String, _ input: String, _ meta: [String: String] = [:]) -> String {
            var t = TItem(kind: .tool); (t.toolName, t.toolInput, t.status, t.at) = (name, input, "running", clock)
            for (k, v) in meta { t.meta[k] = v }
            s.append(t); return t.id
        }
        func over(_ id: String) { s.mutate(id) { $0.status = "done" } }
        let steps = { waits().filter { $0.on == .step } }, silent = { waits().filter { $0.on == .model }.count }
        let had = steps().count, quiet = silent()
        s.state = .running
        let bake = call("Bash", #"{"command":"pnpm bake","description":"Bake the tiles"}"#, ["background": "1"]), look = call("Read", #"{"file_path":"/tmp/big.jpg"}"#)
        for _ in 0..<15 { pass(10) }
        let on = w.now.first { $0.kind == .wait }
        check("a command the turn waits for is not the model's silence", on?.on == .step && on?.title == "Bake the tiles", "\(w.now)")
        over(bake); over(look); pass(5)
        check("what stood behind it isn't blamed", steps().count == had + 1 && steps().last?.title == "Bake the tiles" && silent() == quiet && w.learned("Read").isEmpty && w.learned("pnpm bake") == [155],
              "\(steps().suffix(2)) \(w.learned("Read")) \(w.learned("pnpm bake"))")

        // Codex runs several at once: no second counts twice, and each has its own name.
        let one = call("Shell", "swift build -c release"), two = call("Shell", "npm test -- --all")
        for _ in 0..<30 { pass(10) }
        over(one)
        for _ in 0..<15 { pass(10) }
        over(two); pass(5)
        let both = Array(steps().suffix(2))
        check("two at once count once, each by its own name", steps().count == had + 3 && both.map(\.title) == ["swift build -c release", "npm test -- --all"] && abs(both.reduce(0) { $0 + $1.seconds } - 455) < 1
              && both[0].usual != nil && both[1].usual == nil && w.learned("npm test").isEmpty && w.learned("Shell").isEmpty, "\(both)")

        // Really left in the background: it has its answer, and the model goes on.
        let left = call("Bash", #"{"command":"pnpm dev","description":"Keep the site running","run_in_background":true}"#, ["background": "1", "resultUuid": "r"])
        for _ in 0..<12 { pass(10) }
        s.append(TItem(kind: .assistant, text: "It runs")); pass(5)
        check("one left in the background is no wait", steps().count == had + 3 && silent() == quiet + 1, "\(waits().suffix(2))")
        over(left); s.state = .idle; pass(5)

        var far = TItem(kind: .tool); far.toolName = "mcp__coworker-code__wait_for_session"
        check("a connector's call has a name people can read", DelayWatch.name(far) == "\(AppInfo.name) · waited for a chat", DelayWatch.name(far))

        // What the first builds with this page wrote down.
        var wrong = DelayEvent(.wait, clock, until: clock.addingTimeInterval(95), "Waited for the model"); (wrong.on, wrong.rules) = (.model, nil)
        var right = DelayEvent(.wait, clock, until: clock.addingTimeInterval(400), "Waited for your answer"); (right.on, right.rules) = (.you, nil)
        let old = dir.appendingPathComponent("old.jsonl")
        try? [wrong, right].compactMap { (try? JSONEncoder.iso.encode($0)).map { String(decoding: $0, as: UTF8.self) } }.joined(separator: "\n").write(to: old, atomically: true, encoding: .utf8)
        check("waits the first builds misjudged are left out", DelayWatch.read(old, now: clock).map(\.on) == [.you], "\(DelayWatch.read(old, now: clock))")

        // The Mac fills up and goes down: what was seen last has to be on the disk already.
        let sick = MacReading(at: clock, load: 4, cores: 16, level: 1, swap: 0, ram: 48 << 30, squeezed: 30 << 30, disk: 90 << 30)
        w.take(sick); w.take(sick); w.flush()
        check("a trouble is on the disk as it begins", DelayWatch.read(dir.appendingPathComponent("delays.jsonl"), now: clock).contains { $0.kind == .memory && $0.detail == "30.0 GB pressed together" }, "\(w.now)")

        // A turn that ends with an error.
        w.runForTests()
        for text in ["API Error: 529 Overloaded\nTry again in a moment.", "API Error: 529 Overloaded", "The sign-in has expired"] { w.failed(s, .error(text)) }
        let errors = w.past.filter { $0.kind == .error }
        check("a chat's error is an entry with its chat, the same one again adds to it", errors.count == 2 && errors.contains { $0.title == "API Error: 529 Overloaded" && $0.count == 2 && $0.chat == s.id && $0.chatTitle == "Harbor" }
              && errors.contains { $0.title == "The sign-in has expired" && $0.count == 1 }, "\(errors)")
        w.flush()
        let back = DelayWatch.read(dir.appendingPathComponent("delays.jsonl"), now: clock)
        check("it is all on the disk, each entry once", back.filter { MacTroubles.kinds.contains($0.kind) == false }.count == w.past.filter { !MacTroubles.kinds.contains($0.kind) }.count && back.contains { $0.on == .work && $0.count == 2 }, "\(back.count) of \(w.past.count)")
        check("after 90 days it is gone", DelayWatch.read(dir.appendingPathComponent("delays.jsonl"), now: clock.addingTimeInterval(91 * 86400)).isEmpty, "")
        let real = DelayWatch.reading()
        check("this Mac can be read", real.cores > 0 && real.disk > 0 && real.disk < .max && [1, 2, 4].contains(real.level), "\(real)")
    }

    // MARK: pictures

    /// A made-up day like 28 December: a full Mac, chats in line for a release, freezes.
    static func demo(calm: Bool = false) {
        // DELAYS_LOG=<a copy of exits.log>: what it really has.
        if let p = ProcessInfo.processInfo.environment["DELAYS_LOG"], let t = try? String(contentsOfFile: p, encoding: .utf8) {
            DelayWatch.shared.setForTests(past: DelayLog.events(DelayLog.lines(t)), now: []); return
        }
        let now = Date(), day = Calendar.current.startOfDay(for: now), len = max(3600, now.timeIntervalSince(day))
        func at(_ p: Double) -> Date { day.addingTimeInterval(len * p) }
        let ids = AppModel.shared.sessions.sessions.prefix(4).map(\.id), names = ["Booking page", "Opening hours", "Tide table", "Boat pictures"]
        func wait(_ c: Int, _ a: Double, _ b: Double, _ title: String, _ on: DelayEvent.On, usual: Double? = nil, cause: [DelayEvent.Kind]? = nil) -> DelayEvent {
            var e = DelayEvent(.wait, at(a), until: at(b), title)
            (e.chat, e.chatTitle, e.on, e.usual, e.cause) = (ids.indices.contains(c) ? ids[c] : UUID(), names[c], on, usual.map { e.seconds / $0 }, cause); return e
        }
        var past = [wait(0, 0.62, 0.74, "Build 83 goes first, this one is next in line", .work, cause: [.memory, .load]), wait(1, 0.6, 0.74, "Waits for its turn to be published", .work, cause: [.memory]),
                    wait(2, 0.64, 0.7, "Compile the app", .step, usual: 5.7, cause: [.load]), wait(3, 0.5, 0.52, "Waited for the model", .model), wait(2, 0.8, 0.83, "Run every check", .step, usual: 3, cause: [.memory]),
                    wait(1, 0.4, 0.44, "Waited for your answer", .you), DelayEvent(.sleep, at(0.2), until: at(0.36), "The Mac slept"),
                    DelayEvent(.memory, at(0.58), until: at(0.76), "Memory was full", detail: "23.5 GB moved to the disk"), DelayEvent(.load, at(0.61), until: at(0.73), "The Mac had too much to do", detail: "load 547 on 16 cores"),
                    DelayEvent(.crash, at(0.765), "The Mac crashed", detail: "memory ran over to the disk until no room was left, back after 4m")]
        var stop = DelayEvent(.memory, at(0.63), "Stopped swift-frontend, 4.3 GB", detail: "all chats' commands held too much together"); stop.on = .step
        var err = DelayEvent(.error, at(0.55), "API Error: 529 Overloaded. Try again in a moment."); (err.chat, err.chatTitle, err.count) = (ids.first, names[0], 3)
        for (i, n) in [(0.66, 41), (0.69, 25), (0.71, 27)] { var f = DelayEvent(.freeze, at(i), until: at(i + 0.01), seconds: Double(n) * 4, "The window stood still \(n) times", detail: "load up to 410"); f.count = n; past.append(f) }
        past += [stop, err]
        var mem = DelayEvent(.memory, now.addingTimeInterval(-1500), "Memory was full", detail: "23.2 GB moved to the disk"); mem.chatTitle = "python ×81 5.0 GB, node ×188 3.6 GB"
        var slow = DelayEvent(.wait, now.addingTimeInterval(-1260), "Compile the app"); (slow.chat, slow.chatTitle, slow.on, slow.usual, slow.cause) = (ids.last, names[3], .step, 380, [.memory])
        DelayWatch.shared.setForTests(past: past, now: calm ? [] : [mem, slow])
    }

    static func pages() -> [LookShots.Page] {
        let m = AppModel.shared, d = UserDefaults.standard
        func page(_ name: String, _ range: UsageRange = .today, calm: Bool = false, size: NSSize = NSSize(width: 1240, height: 1320)) -> LookShots.Page {
            LookShots.Page(name: name, size: size, wait: 2.5) {
                demo(calm: calm)
                d.set(range.rawValue, forKey: UsageRange.key); d.set(true, forKey: UsageView.part); d.set("", forKey: "delaysKind")
                m.projectFocus = nil; m.selection = .analytics
            }
        }
        return [page("delays"), page("delays-calm", .week, calm: true), page("delays-narrow", size: NSSize(width: 860, height: 1320))]
    }
}
