import Foundation

/// The memory guard's rules, and the guard at work on processes of our own (`--units`), and in a chat of the real Claude
/// Code (`--agents scripted`, part "memory").
@MainActor
enum MemoryGuardTests {
    private static let gb: UInt64 = 1 << 30
    private static let mb: UInt64 = 1 << 20

    static func run(_ check: (String, Bool, String) -> Void) {
        typealias G = MemoryGuard
        func ends(_ children: [Int32: [Int32]], _ held: [Int32: Double], agents: [Int32] = [10], detached: [Int32] = [], full: Bool = false) -> [G.Order] {
            G.decide(G.Reading(children: children, held: held.mapValues { UInt64($0 * Double(gb)) }), agents: agents, detached: detached, limit: 24 * gb, macFull: full)
        }
        // 10 is a chat's CLI, 11 the shell of its command, 12 and 13 what that runs, 20 an MCP server.
        let two: [Int32: [Int32]] = [10: [11, 20], 11: [12, 13]]
        check("memory guard: under the limit everything goes on", ends(two, [10: 0.4, 11: 0, 12: 11, 13: 11, 20: 1]).isEmpty, "")
        let one = ends([10: [11, 20], 11: [12]], [10: 0.4, 11: 0.01, 12: 25, 20: 1])
        check("memory guard: a script over it goes, its shell and the chat stay", one.map(\.pid) == [12] && one.first?.why == .tooBig, "\(one)")
        let both = ends(two, [10: 0.4, 11: 0.01, 12: 13, 13: 13, 20: 1])
        check("memory guard: two copies in one command count together", both.map(\.pid) == [11] && both.first.map { $0.held > 26 * gb } == true, "\(both)")
        check("memory guard: of two commands only the big one goes", ends([10: [11, 12]], [10: 0.4, 11: 23, 12: 30]).map(\.pid) == [12], "")
        check("memory guard: a small one beside a big one in the same shell stays", ends(two, [12: 60, 13: 1]).map(\.pid) == [12], "")
        check("memory guard: a CLI that grew itself is ended as one", ends(two, [10: 25, 12: 1]) == [G.Order(pid: 10, why: .agent, held: 25 * gb)], "")
        check("memory guard: a command that left its chat counts too", ends([:], [30: 40], agents: [], detached: [30]).map(\.pid) == [30], "")
        // Ten builds of 3 GB: none is too big, together they are.
        let many: [Int32: [Int32]] = [10: Array(40...49)], small = Dictionary(uniqueKeysWithValues: (40...49).map { (Int32($0), $0 == 45 ? 3.5 : 3.0) })
        check("memory guard: many middling ones are left alone while the Mac has memory", ends(many, small).isEmpty, "")
        let full = ends(many, small, full: true)
        check("memory guard: when it has none left, the biggest goes, one at a time", full.map(\.pid) == [45] && { if case .macFull(let all) = full.first?.why { return all > 30 * gb }; return false }(), "\(full)")
        check("memory guard: not when something else filled the Mac", ends(many, [40: 4, 41: 3], full: true).isEmpty, "")
        // 26 Dec 2026: 55 GB in commands of 3 to 13 GB on a Mac with 48, and macOS not yet at its last.
        let crowd: [Int32: [Int32]] = [10: [11, 20], 11: [12], 15: [16, 17], 30: []], sizes: [Int32: Double] = [10: 0.4, 12: 12.7, 15: 0.3, 16: 12, 17: 11, 20: 1, 30: 9]
        let reading = G.Reading(children: crowd, held: sizes.mapValues { UInt64($0 * Double(gb)) }), sum = G.total(reading, agents: [10, 15], detached: [30])
        check("memory guard: all chats' commands are added up, without the chats' own agents", abs(Double(sum) / Double(gb) - 45.7) < 0.01, G.gb(sum))
        let over = G.decide(reading, agents: [10, 15], detached: [30], limit: 24 * gb, macFull: false, crowded: true)
        check("memory guard: too much together, and the biggest goes, one at a time", over.map(\.pid) == [12] && over.first?.why == .together(sum), "\(over)")
        check("memory guard: together they may use three quarters, never less than one alone, and no limit with Never",
              G.together(24 * gb, ram: 48 * gb) == 36 * gb && G.together(40 * gb, ram: 48 * gb) == 40 * gb && G.together(0, ram: 48 * gb) == 0, "")
        // 1 Jan 2027: 25 GB in browsers without a window, none over its limit and macOS not yet at its last.
        let pages: [Int32: [Int32]] = [10: [11], 11: [50], 50: [51, 52], 15: [60], 60: [61]], drawn: [Int32: Double] = [50: 0.3, 51: 6, 52: 2, 60: 0.3, 61: 9, 11: 0.1]
        let piled = G.decide(G.Reading(children: pages, held: drawn.mapValues { UInt64($0 * Double(gb)) }), agents: [10, 15], detached: [], limit: 24 * gb, macFull: false, browsers: [50, 60])
        check("memory guard: browsers piled up, and the biggest goes as a whole", piled.map(\.pid) == [60] && { if case .browsers(let all) = piled.first?.why { return all > 17 * gb && all < 18 * gb }; return false }(), "\(piled)")
        var busy = G.Reading(children: pages, held: drawn.mapValues { UInt64($0 * Double(gb)) })
        busy.held[70] = 20 * gb
        let bothLimits = G.decide(busy, agents: [10, 15], detached: [70], limit: 24 * gb, macFull: true, crowded: true, browsers: [50, 60])
        check("memory guard: when both totals are high, close one browser before touching other work", bothLimits == piled, "\(bothLimits)")
        busy.held[70] = 25 * gb
        let runaway = G.decide(busy, agents: [10, 15], detached: [70], limit: 24 * gb, macFull: true, crowded: true, browsers: [50, 60])
        check("memory guard: a single command past its own limit still goes first", runaway == [G.Order(pid: 70, why: .tooBig, held: 25 * gb)], "\(runaway)")
        check("memory guard: a browser is told from its helpers and from other programs",
              ["Google Chrome", "Google Chrome fo", "Chromium", "chrome-headless-", "chrome-headless-shell"].allSatisfy(G.isBrowser)
              && !["Google Chrome He", "Google Chrome Helper (Renderer)", "Chromium Helper", "node", "zsh"].contains(where: G.isBrowser), "")
        check("memory guard: only a browser nobody looks at counts",
              [["/x/Google Chrome", "--headless=new"], ["/x/Google Chrome", "--headless"], ["/x/Google Chrome", "--user-data-dir=/var/folders/a/T/p"], ["/x/chrome-headless-shell", "--a"]].allSatisfy(G.unseen)
              && ![["/x/Google Chrome"], ["/x/Google Chrome", "--remote-debugging-port=9222"], ["/x/Google Chrome", "--user-data-dir=/h/Library/Chrome"], ["/x/chrome-headless-shell", "--type=renderer"], []].contains(where: G.unseen), "")
        check("memory guard: the chats' browsers may hold a third while memory is short, and no limit with Never",
              G.browserShare(24 * gb, ram: 48 * gb) == 16 * gb && G.browserShare(0, ram: 48 * gb) == 0, "")
        func share(_ space: UInt64?) -> UInt64 { G.browserShare(24 * gb, ram: 48 * gb, lowDisk: G.lowDisk(space)) }
        check("memory guard: under 2 GB for swap tightens the browser limit, an unknown reading leaves it alone",
              share(0) == 4 * gb && share(2 * gb - 1) == 4 * gb && share(2 * gb) == 16 * gb && share(nil) == 16 * gb, "")
        check("memory guard: low disk never raises a small limit or enables a disabled one",
              G.browserShare(4 * gb, ram: 8 * gb, lowDisk: true) == 8 * gb / 3 && G.browserShare(0, lowDisk: true) == 0, "")
        check("memory guard: Never ends nothing", G.decide(G.Reading(children: two, held: [12: 100 * gb]), agents: [10], detached: [], limit: 0, macFull: true).isEmpty, "")
        check("memory guard: the setting is a part of this Mac's memory", G.limit(0.5, ram: 48 * gb) == 24 * gb && G.limit(0, ram: 48 * gb) == 0 && G.gb(24 * gb) == "24 GB", "")

        let id = UUID()
        let said = G.Stopped(pid: 1, chat: id, conversation: nil, command: "Python tools/hemview.py h0.jpg", held: 25 * gb + 300 * mb, limit: 24 * gb, why: .tooBig)
        check("memory guard: the chat says what was stopped", G.row(said) == "Stopped Python tools/hemview.py h0.jpg: it used 25.3 GB of memory, and a command may use 24 GB", G.row(said))
        check("memory guard: the agent is told that it isn't the user, and not to run it again as it is",
              G.note(said).hasPrefix("(From Coworker Code, not from the user.) ") && G.note(said).contains("137") && G.note(said).contains("Don't run it again as it is"), "")
        check("memory guard: a command is named on one line", G.words(["/opt/x/Python", "-c", "\nimport numpy as np,time\na=1"], name: "Python") == "Python -c import numpy as np,time a=1",
              G.words(["/opt/x/Python", "-c", "\nimport numpy as np,time\na=1"], name: "Python"))

        check("memory guard: a command is known again by the longest word of its line", G.mark(["/x/Python", "-u", "tools/hemview.py", "--out=a b"]) == "tools/hemview.py"
              && G.mark(["perl", "-e", "$x = \"a\" x 400000000; sleep 20"]) == "400000000;" && G.mark(["sleep", "20"]).isEmpty, G.mark(["perl", "-e", "$x = \"a\" x 400000000; sleep 20"]))
        real(check)
    }

    /// --memory-test: these checks and nothing else (a few seconds).
    static func alone() -> Never {
        var failed = 0
        run { name, ok, detail in
            if !ok { failed += 1 }
            SelfTest.log("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : ": " + detail)")
        }
        SelfTest.log(failed == 0 ? "ALL PASS" : "\(failed) FAILED")
        exit(failed == 0 ? 0 : 1)
    }

    /// Perl that holds this many megabytes for 20 seconds (it ends by itself if a check fails).
    static func perl(_ megabytes: Int) -> String { "/usr/bin/perl -e '$x = \"a\" x \(megabytes * 1_000_000); sleep 20'" }

    private static func sh(_ line: String, env: [String: String] = [:]) -> Process? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", line]
        p.environment = ProcessInfo.processInfo.environment.filter { $0.key != "DYLD_INSERT_LIBRARIES" }.merging(env) { $1 }
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        return (try? p.run()) == nil ? nil : p
    }

    /// The guard on real processes: shells stand in for the CLIs, and the limit is 200 MB.
    private static func real(_ check: (String, Bool, String) -> Void) {
        let limit = 200 * mb
        func perls(_ root: Int32) -> [Int32] { let t = ProcStats.Table.read(); return t.tree(root).filter { t.infos[$0]?.name.hasPrefix("perl") == true } }
        func wait(_ s: Double, _ f: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(s)
            while Date() < end { if f() { return true }; Thread.sleep(forTimeInterval: 0.05) }
            return f()
        }
        func held(_ p: Int32) -> UInt64 { ProcStats.usage(p)?.mem ?? 0 }
        func gone(_ p: Int32) -> Bool { ProcStats.info(p) == nil }
        /// Both have all they take, the first clearly more. Perl makes its text and then a copy of it: on a slow Mac the smaller
        /// one had both while the larger one had only the first, and the guard rightly ended the smaller.
        func grown(_ a: Int32, _ b: Int32) -> Bool {
            let x = held(a), y = held(b)
            guard x > 85 * mb, y > 55 * mb, x > y + 40 * mb else { return false }
            Thread.sleep(forTimeInterval: 0.3)
            return held(a) == x && held(b) == y
        }
        var made: [Process] = []
        defer { let t = ProcStats.Table.read(); for p in made where p.isRunning { ProcStats.signalTree(p.processIdentifier, SIGKILL, table: t) } }

        // One command too big, one that isn't, in a chat; and one of the terminal's.
        let g = MemoryGuard(), chat = UUID()
        guard let cli = sh("/bin/sh -c \"\(perl(320).replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "$", with: "\\$")); sleep 20\" & \(perl(40)) & \(perl(45)) & sleep 20"),
              let terminal = sh("\(perl(320)); true") else { check("memory guard: start test processes", false, ""); return }
        made = [cli, terminal]
        let up = wait(8) { perls(cli.processIdentifier).contains { held($0) > 300 * mb } && perls(cli.processIdentifier).filter { held($0) > 70 * mb }.count == 3 && perls(terminal.processIdentifier).contains { held($0) > 300 * mb } }
        let all = perls(cli.processIdentifier), big = all.first { held($0) > limit } ?? 0, small = all.filter { $0 != big }.min { held($0) < held($1) } ?? 0
        let shell = ProcStats.info(big)?.ppid ?? 0
        let got = g.look([cli.processIdentifier: chat], limit: limit, macFull: false)
        check("memory guard: a real command over the limit is found in its chat", up && got.map(\.pid) == [big] && got.first?.chat == chat && got.first?.command.hasPrefix("perl -e") == true && got.first?.why == .tooBig,
              "up \(up), \(got)")
        check("memory guard: it is gone, and the shell around it, the other command and the chat live",
              big > 0 && wait(3) { gone(big) } && small > 0 && !gone(small) && shell > 0 && !gone(shell) && cli.isRunning, "\(big) \(small) \(shell)")
        check("memory guard: what the user runs in the terminal panel is never touched", perls(terminal.processIdentifier).contains { held($0) > limit }, "")
        check("memory guard: the next reading has nothing to do", g.look([cli.processIdentifier: chat], limit: limit, macFull: false).isEmpty, "")
        // The Mac out of memory: after 3 seconds of it the biggest goes, one every 10 seconds, and only when the chats' commands
        // hold more than the limit together. Two are left, 80 and 90 MB.
        let t0 = ProcessInfo.processInfo.systemUptime + 100, both = perls(cli.processIdentifier).reduce(0) { $0 + held($1) }
        func look(_ t: Double, _ most: UInt64, full: Bool = true) -> [Int32] { g.look([cli.processIdentifier: chat], limit: most, macFull: full, now: t0 + t).map(\.pid) }
        let calm = [0.0, 2, 4].map { look($0, limit) }
        check("memory guard: a full Mac that the chats didn't fill costs them nothing", calm == [[], [], []] && both < limit && !gone(small), "\(calm) \(both)")
        let less = max(both, 20 * mb) - 20 * mb, larger = perls(cli.processIdentifier).first { $0 != small } ?? 0
        _ = look(5, less, full: false)
        let full = [10.0, 12, 14, 15].map { look($0, less) }
        check("memory guard: one that they did fill has the biggest ended, after 3 seconds and one at a time", full == [[], [], [larger], []] && wait(3) { gone(larger) } && !gone(small), "\(full) \(small) \(larger)")

        // Two chats, each command under its own limit, over the one for all of them: after 3 seconds the biggest goes, then it is enough.
        if let a = sh("\(perl(90)) & sleep 20"), let b = sh("\(perl(60)) & sleep 20") {
            made += [a, b]
            let c = MemoryGuard(), chats = [a.processIdentifier: UUID(), b.processIdentifier: UUID()]
            func mine(_ p: Process) -> Int32 { perls(p.processIdentifier).first ?? 0 }
            let up = wait(8) { grown(mine(a), mine(b)) }, big = mine(a), other = mine(b), most = max(held(big) + held(other), 20 * mb) - 20 * mb
            let t1 = ProcessInfo.processInfo.systemUptime + 200
            func ends(_ t: Double, _ m: UInt64) -> [MemoryGuard.Stopped] { c.look(chats, limit: limit, together: m, macFull: false, now: t1 + t) }
            let calm = [0.0, 4].flatMap { ends($0, 2 * most) }, peak = [5.0, 7].flatMap { ends($0, most) } + ends(7.5, 2 * most) + ends(9, most)
            check("memory guard: under the limit for all, or over it for a moment, everything goes on", up && calm.isEmpty && peak.isEmpty && !gone(big) && !gone(other), "\(up) \(calm) \(peak)")
            let got = ends(12.5, most)
            check("memory guard: over it for 3 seconds, the biggest of all chats is ended and its own chat told", got.map(\.pid) == [big] && got.first?.chat == chats[a.processIdentifier]
                  && { if case .together = got.first?.why { return true }; return false }() && got.first.map { MemoryGuard.row($0).contains("the biggest one") && MemoryGuard.note($0).contains("which you started") } == true, "\(got)")
            check("memory guard: the smaller one lives, and nothing more is ended", wait(3) { gone(big) } && [13.0, 17, 30].flatMap { ends($0, most) }.isEmpty && !gone(other), "")
        }

        // Browsers (perl stands in for them): over their share only counts while memory is short, and after 3 seconds.
        if let a = sh("\(perl(90)) & sleep 20"), let b = sh("\(perl(60)) & sleep 20") {
            made += [a, b]
            let c = MemoryGuard(), chats = [a.processIdentifier: UUID(), b.processIdentifier: UUID()]
            func mine(_ p: Process) -> Int32 { perls(p.processIdentifier).first ?? 0 }
            let up = wait(8) { grown(mine(a), mine(b)) }, big = mine(a), other = mine(b), most = max(held(big) + held(other), 20 * mb) - 20 * mb
            let t2 = ProcessInfo.processInfo.systemUptime + 300
            func ends(_ t: Double, _ short: Bool, _ m: UInt64? = nil, low: Bool = false) -> [MemoryGuard.Stopped] {
                c.look(chats, limit: limit, browserShare: m ?? most, macFull: false, short: short, lowDisk: low, browser: { $1.hasPrefix("perl") }, now: t2 + t)
            }
            let disk = [0.0, 4].flatMap { ends($0, false, low: true) } + [5.0, 7].flatMap { ends($0, true, low: true) }
            let recovered = [7.5, 9].flatMap { ends($0, true, 2 * most) } + ends(10, true, low: true)
            check("memory guard: low disk alone ends nothing and a recovery resets the three seconds", disk.isEmpty && recovered.isEmpty && !gone(big), "\(disk) \(recovered)")
            let calm = ends(12, true) + ends(12.5, false) + ends(13, true, low: true)
            check("memory guard: browsers go on while there is memory, under their share, or over it for a moment", up && calm.isEmpty && !gone(big) && !gone(other), "\(up) \(calm)")
            let got = ends(16.5, true, low: true)
            check("memory guard: both the chat and its agent hear about the shortage of swap space",
                  got.first.map { $0.lowDisk && MemoryGuard.row($0).contains("2 GB") && MemoryGuard.note($0).contains("swap") } == true, "\(got)")
            check("memory guard: piled up while memory is short, the biggest browser is ended and its own chat told", got.map(\.pid) == [big] && got.first?.chat == chats[a.processIdentifier]
                  && got.first.map { MemoryGuard.row($0).hasPrefix("Stopped an unseen browser (") && MemoryGuard.note($0).contains("one at a time") } == true, "\(got)")
            check("memory guard: the other browser lives", wait(3) { gone(big) } && [17.0, 21, 34].flatMap { ends($0, true) }.isEmpty && !gone(other), "")
        }

        // A command that leaves its chat, as with nohup and &: seen before, it is still the chat's.
        let h = MemoryGuard(), chat2 = UUID()
        if let c = sh("/bin/sh -c \"\(perl(320).replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "$", with: "\\$")) & sleep 1.2\"; sleep 20") {
            made.append(c)
            var p: Int32 = 0
            _ = wait(5) { p = perls(c.processIdentifier).first ?? 0; return p > 0 }
            _ = h.look([c.processIdentifier: chat2], limit: 100 * gb, macFull: false)
            let left = wait(6) { ProcStats.info(p)?.ppid == 1 && held(p) > 300 * mb }
            let got = h.look([c.processIdentifier: chat2], limit: limit, macFull: false)
            check("memory guard: a command that left its chat is still found, and still its chat's", left && got.map(\.pid) == [p] && got.first?.chat == chat2 && wait(3) { gone(p) }, "left \(left) \(got)")
            if p > 1, !gone(p) { kill(p, SIGKILL) }
        }
        // The app starts again while a chat's command goes on: the next run has it from the list the last one kept.
        let list = FileManager.default.temporaryDirectory.appendingPathComponent("chat-programs-\(UUID().uuidString).json"), chat3 = UUID()
        defer { try? FileManager.default.removeItem(at: list) }
        if let c = sh("\(perl(320)) & sleep 20") {
            made.append(c)
            var p: Int32 = 0
            _ = wait(5) { p = perls(c.processIdentifier).first ?? 0; return p > 0 }
            _ = MemoryGuard(kept: list).look([c.processIdentifier: chat3], limit: 100 * gb, macFull: false)
            let wrote = wait(5) { FileManager.default.fileExists(atPath: list.path) }
            kill(c.processIdentifier, SIGKILL)          // the shell alone: terminate() ends what it started as well
            let left = wait(6) { ProcStats.info(p)?.ppid == 1 && held(p) > 300 * mb }
            let without = MemoryGuard(ownPid: 999_999).look([:], limit: limit, macFull: false).map(\.pid)
            let got = MemoryGuard(ownPid: 999_999, kept: list).look([:], limit: limit, macFull: false)
            check("memory guard: a command that outlives the app is still its chat's in the next run", wrote && left && without.isEmpty && got.map(\.pid) == [p] && got.first?.chat == chat3 && wait(3) { gone(p) },
                  "wrote \(wrote), left \(left), \(without) \(got)")
            if p > 1, !gone(p) { kill(p, SIGKILL) }
        }
        // Gone before anyone saw it: macOS says whose it is, and its environment which conversation. Only where this
        // process answers for itself, as the app does; a check started from another app belongs to that one.
        if MemoryGuard.answersFor(getpid()) == getpid(), let c = sh("(\(perl(320)) &) ; sleep 20") {
            made.append(c)
            let k = MemoryGuard()
            var p: Int32 = 0
            let t = wait(6) { let t = ProcStats.Table.read(); p = (t.children[1] ?? []).first { t.infos[$0]?.name.hasPrefix("perl") == true && MemoryGuard.answersFor($0) == getpid() && held($0) > 300 * mb } ?? 0; return p > 0 }
            let got = k.look([c.processIdentifier: UUID()], limit: limit, macFull: false)
            check("memory guard: one that left before it was seen is found as well", t && got.map(\.pid) == [p] && wait(3) { gone(p) }, "\(t) \(got)")
            if p > 1, !gone(p) { kill(p, SIGKILL) }
        }
        earlyDetach(check)
        let e = sh("sleep 5; true", env: ["CLAUDE_CODE_SESSION_ID": "abc"])
        if let e { made.append(e) }
        let read = [1, 3, 8].map { n in
            let area = Array("/bin/x".utf8) + [UInt8](repeating: 0, count: n) + Array("x\0-a\0HOME=/h\0ID=abc\0\0more\0".utf8)
            return ProcStats.environment(area[...], argc: 2)
        }
        check("memory guard: an environment is read however long the program's path is", read.allSatisfy { $0 == ["HOME=/h", "ID=abc"] }, "\(read)")
        let own = ProcStats.environment(getpid())
        check("memory guard: a process's environment is read", own.contains { $0.hasPrefix("HOME=") } && !own.contains { $0.isEmpty }, "\(own.count) entries")

        // What it costs to look, on this Mac as it is now.
        let n = 20, start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<n { _ = g.look([cli.processIdentifier: chat], limit: limit * 100, macFull: false) }
        let each = Double(DispatchTime.now().uptimeNanoseconds - start) / Double(n) / 1e6
        check("memory guard: a look costs little", each < 40, String(format: "%.1f ms", each))
    }

    /// Two stand-ins with the same conversation leave before the first reading. macOS links only one to us.
    private static func earlyDetach(_ check: (String, Bool, String) -> Void) {
        typealias G = MemoryGuard
        let fm = FileManager.default, folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = folder.appendingPathComponent("programs.json"), chat = UUID(), thread = UUID().uuidString
        // macOS removes the environment from a system executable such as /usr/bin/perl.
        let command = "python3 -I -c 'import time; x = bytes([1]) * 12000000; time.sleep(20)' --headless=new"
        guard let parent = sh("\(command) & \(command) & sleep 20", env: ["CLAUDE_CODE_SESSION_ID": thread, "CODEX_THREAD_ID": thread]) else {
            check("memory guard: start detached programs", false, "")
            return
        }
        func wait(_ f: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(4)
            while Date() < end { if f() { return true }; Thread.sleep(forTimeInterval: 0.05) }
            return f()
        }
        var pair: [ProcStats.Info] = []
        defer {
            if parent.isRunning { ProcStats.signalTree(parent.processIdentifier, SIGKILL) }
            for i in pair where i.pid > 1 && ProcStats.info(i.pid)?.key == i.key { kill(i.pid, SIGKILL) }
            try? fm.removeItem(at: folder)
        }
        guard wait({
            let t = ProcStats.Table.read()
            pair = t.tree(parent.processIdentifier).compactMap { t.infos[$0] }.filter { $0.name.lowercased().hasPrefix("python") }
            return pair.count == 2 && pair.allSatisfy { (ProcStats.usage($0.pid)?.mem ?? 0) > 8 * mb }
        }), parent.isRunning else { check("memory guard: both stand-ins running", false, ""); return }
        let mine = pair[0], other = pair[1], app = getpid()
        kill(parent.processIdentifier, SIGKILL)
        guard wait({ pair.allSatisfy { ProcStats.info($0.pid)?.ppid == 1 } }) else {
            check("memory guard: both commands left their parent", false, "")
            return
        }
        let old = G(kept: file, responsibleFor: { $0 == mine.pid ? app : 0 })
        var known = G.Owners(conversations: [thread: chat])
        func saved() -> Set<String> {
            guard let d = try? Data(contentsOf: file), let all = try? JSONDecoder().decode([String: [String]].self, from: d) else { return [] }
            return Set(all[chat.uuidString] ?? [])
        }
        // The folder is missing for the first write. Retry exactly the same snapshot at the next interval.
        old.finish([:], owners: known)
        let missed = !fm.fileExists(atPath: file.path)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = old.look([:], limit: gb, macFull: false, owners: known, now: ProcessInfo.processInfo.systemUptime + 11)
        check("memory guard: retries a failed save and keeps only the detached command macOS identified", missed && wait { saved() == [mine.key] }, "")

        guard let server = sh("sleep 20; true"), let terminal = sh("sleep 20; true") else {
            check("memory guard: start server and terminal", false, "")
            return
        }
        defer { for p in [server, terminal] where p.isRunning { ProcStats.signalTree(p.processIdentifier, SIGKILL) } }
        guard let good = ProcStats.info(server.processIdentifier), let reused = ProcStats.info(terminal.processIdentifier) else {
            check("memory guard: read server and terminal identities", false, "")
            return
        }
        known.servers = [good.key: chat, "\(reused.pid):\(reused.started + 1)": chat]
        old.finish([:], owners: known)
        let final = saved()
        check("memory guard: the final save includes a newly restored server and ignores a reused pid",
              final.contains(good.key) && final.contains(mine.key) && !final.contains(reused.key) && !final.contains(other.key), "")
        let next = G(ownPid: 999_999, kept: file, responsibleFor: { _ in 0 })
        func read(_ now: Double) -> [G.Stopped] {
            next.look([:], limit: gb, browserShare: mb, macFull: false, short: true,
                      browser: { p, _ in G.unseen(ProcStats.args(p)) }, now: now)
        }
        let early = read(0) + read(2.9), stopped = read(3)
        check("memory guard: after a restart the detached browser counts even with no agent running",
              early.isEmpty && stopped.map(\.pid) == [mine.pid] && stopped.first?.chat == chat
              && { if case .browsers = stopped.first?.why { return true }; return false }()
              && wait { ProcStats.info(mine.pid) == nil } && ProcStats.info(other.pid)?.key == other.key, "\(stopped)")
    }
}

extension AgentsTest {
    /// The real Claude Code runs a command that grows too big: it is ended, the chat says so, and the agent hears why.
    static func memory(_ a: Account, _ cwd: String, _ bare: (AgentSession) -> Void, _ call: (String, JSON) -> String, _ asked: () -> String) async {
        let was = UserDefaults.standard.object(forKey: Prefs.memoryShare)
        UserDefaults.standard.set(Double(250 << 20) / Double(MemoryGuard.ram), forKey: Prefs.memoryShare)
        defer { UserDefaults.standard.set(was, forKey: Prefs.memoryShare) }
        MemoryGuard.shared.start()
        let s = memoryChat(a, cwd, bare)
        let t = Date()
        await store.send(s, call("Bash", ["command": MemoryGuardTests.perl(400) + "; echo exit $?", "description": "Grow"]))
        _ = await until(25) { !s.state.busy && s.items.contains { $0.kind == .note && $0.text.hasPrefix("Stopped perl") } }
        // By itself it ends after 20 seconds, and then with 0: a 137 is the guard's, also when a busy Mac took its time.
        let took = Date().timeIntervalSince(t)
        let rows = s.items.map { "[\($0.kind.rawValue)] \($0.text.clipped(120)) \(($0.toolOutput ?? "").clipped(80))" }
        check("memory guard: a chat's command that grows too big is ended while it runs", took < 25 && s.items.contains { ($0.toolOutput ?? "").contains("exit 137") }, "\(took) \(rows)")
        check("memory guard: the chat says so, once", s.items.filter { $0.kind == .note && $0.text.hasPrefix("Stopped perl -e") }.count == 1, "\(rows)")
        let heard = await until(15) { asked().contains("The memory guard ended a command you started") }
        check("memory guard: and its agent hears why, not as your words", heard && !s.items.contains { $0.kind == .user && $0.text.contains("memory guard") }, "\(rows)")
        check("memory guard: the chat is well and goes on", await until(15) { s.state == .idle } && !s.items.contains { $0.kind == .error }, "\(s.state)")
        await store.send(s, "[[SAY still here]]")
        check("memory guard: with your next message too", await until(20) { s.state == .idle && s.items.last { $0.kind == .assistant }?.text == "still here" }, "\(s.items.suffix(3).map(\.text))")

        // At rest when it happens (a command left running): not woken for it, told when it works again.
        let q = memoryChat(a, cwd, bare)
        await store.send(q, call("Bash", ["command": "nohup /bin/sh -c \"sleep 4; exec \(MemoryGuardTests.perl(410).replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "$", with: "\\$"))\" >/dev/null 2>&1 & echo left", "description": "Leave"]))
        _ = await until(20) { !q.state.busy }
        let turns = q.items.filter { $0.kind == .result }.count
        let noted = await until(20) { q.items.contains { $0.kind == .note && $0.text.hasPrefix("Stopped perl -e") } }
        try? await Task.sleep(for: .seconds(2))
        check("memory guard: a command that left the chat is ended too, and the chat is not woken for it", noted && q.state == .idle && q.items.filter { $0.kind == .result }.count == turns, "\(noted) \(q.state)")
        await store.send(q, "[[SLOW 12]]")
        let told = await until(25) { asked().contains("ended a command you started: `perl -e $x = \\\"a\\\" x 410000000") && q.state == .idle }
        check("memory guard: it hears of it when it works again", told, "\(q.items.suffix(4).map { $0.text.clipped(80) })")
    }
    private static func memoryChat(_ a: Account, _ cwd: String, _ f: (AgentSession) -> Void) -> AgentSession {
        let s = store.create(provider: .claude, cwd: cwd, accountId: a.id, title: "Test")
        s.persistent = false
        f(s)
        return s
    }
}
