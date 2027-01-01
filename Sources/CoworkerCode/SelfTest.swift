import AppKit
import SwiftUI
import WebKit

/// Developer checks, run from a shell:
///   CoworkerCode --shot DIR                    renders Limits, Accounts and the newest session, light and dark, to PNGs
///   CoworkerCode --rail-shots DIR              renders every rail page, the list hidden and full screen (RailView.swift)
///   CoworkerCode --selftest claude|codex NAME  runs one real turn on that account, then a fork, and prints the transcript
@MainActor
enum SelfTest {
    static func handleArguments() -> Bool {
        let args = CommandLine.arguments
        Lifecycle.keepYours(args)
        if let i = args.firstIndex(of: "--shot"), i + 1 < args.count {
            Shots.run(dir: args[i + 1])
            return true
        }
        if let i = args.firstIndex(of: "--rail-shots"), i + 1 < args.count {
            Shots.rail(dir: args[i + 1])
            return true
        }
        if let i = args.firstIndex(of: "--agytest"), i + 1 < args.count {
            Task { await agyTest(folder: args[i + 1]) }
            return true
        }
        if args.contains("--lidguard") { Task { print(await LidGuard.report()); exit(0) }; return true }
        if args.contains("--sleeptest") { Task { await CloudTests.sleepTest() }; return true }
        if args.contains("--handofftest") { Task { await CloudTests.handoffTest() }; return true }
        if args.contains("--units") { units(); return true }
        if let i = args.firstIndex(of: "--screen-look"), i + 4 < args.count { let a = Array(args[(i + 1)...]); Task { await ScreenTests.live(a) }; return true }     // ScreenTests.swift
        if let i = args.firstIndex(of: "--guest-check"), i + 1 < args.count { let t = args[i + 1]; Task { if t == "host" { await GuestTests.host() } else { await GuestTests.live(t) } }; return true }   // GuestTests.swift
        if args.contains("--memory-test") { MemoryGuardTests.alone() }        // the memory guard on real processes, by itself
        if let i = args.firstIndex(of: "--add-project-shot"), i + 1 < args.count { AddWorkspacePanel.shot(dir: args[i + 1]); return true }
        if let i = args.firstIndex(of: "--admin-shot"), i + 1 < args.count { AdminInboxShot.run(dir: args[i + 1], seed: args.contains("--seed")); return true }
        if let i = args.firstIndex(of: "--needs-you-shot"), i + 1 < args.count { let d = args[i + 1]; Task { await NeedsYouTests.shots(dir: d) }; return true }
        if let i = args.firstIndex(of: "--chat-shots"), i + 1 < args.count { let d = args[i + 1]; Task { await ChatShots.run(dir: d) }; return true }
        if let i = args.firstIndex(of: "--look-shots"), i + 1 < args.count {
            let d = args[i + 1], part = i + 2 < args.count && !args[i + 2].hasPrefix("-") ? args[i + 2] : nil
            Task { await LookShots.run(dir: d, part: part) }
            return true
        }
        if let i = args.firstIndex(of: "--page-gifts"), i + 1 < args.count { PageGiftsRun.run(args[i + 1], i + 2 < args.count ? Int(args[i + 2]) ?? 150 : 150); exit(0) }
        if args.contains("--window-test") { WindowClicks.run(); return true }
        if let i = args.firstIndex(of: "--described") { ChatTagTests.look(Array(args[(i + 1)...])); return true }
        if let i = args.firstIndex(of: "--tag-test") { ChatTagTests.run(dir: i + 1 < args.count ? args[i + 1] : nil); return true }     // ChatTagTests.swift
        if args.contains("--cloud-click") { CloudClicks.run(); return true }      // CloudClicks.swift
        if let i = args.firstIndex(of: "--branch-test") { BranchClicks.run(dir: i + 1 < args.count ? args[i + 1] : nil); return true }   // BranchClicks.swift
        if args.contains("--ten-pages") { TenPages.run(); return true }             // TenPagesRun.swift
        if args.contains("--bench-switch") { SwitchBench.run(); return true }
        if args.contains("--bench-weight") { WeightBench.run(); return true }      // WeightBench.swift
        if args.contains("--switch-end") { SwitchEnd.run(); return true }
        if args.contains("--rail-drag-test") { RailDragTest.run(); return true }
        if args.contains("--rail-project-drag-test") { RailProjectDragTest.run(); return true }
        if args.contains("--crew-live") { EmployeeTests.live(); return true }
        if args.contains("--crew-hire") { EmployeeTests.hired(); return true }
        if args.contains("--crew-test") { EmployeeTests.run(); return true }    // EmployeeTests.swift
        if args.contains("--move-drag-test") { args.contains("accounts") ? AccountDragTest.run() : MoveDragTest.run(); return true }      // MoveDragTest.swift, AccountDragTest.swift
        if args.contains("--slim-test") { SlimListTest.run(); return true }      // SlimListTest.swift
        if args.contains("--terminal-test") { TerminalTest.run(); return true }
        if args.contains("--cpu-probe") { CPUProbe.run(); return true }
        if args.contains("--stress") { Stress.run(); return true }
        if args.contains("--live-scroll") { LiveScroll.run(); return true }
        if args.contains("--render-torture") { RenderTorture.run(); return true }
        if args.contains("--migrate-check") {
            // On a copy of the data: the old sessions.json moves to one file per session, and reads back the same.
            let store = AppModel.shared.sessions
            print("rows in memory after launch: \(store.loadedChats) of \(store.sessions.count) chats, \(Int(WeightBench.footprint())) MB")
            let before = store.sessions.filter { !$0.isDraft }.map { "\($0.id)|\($0.items.count)|\($0.title)" }.sorted()
            store.saveNow(); store.flushSaves()
            let files = (try? FileManager.default.contentsOfDirectory(atPath: store.dir.path))?.filter { $0.hasSuffix(".json") }.count ?? 0
            let again = SessionStore().sessions.map { "\($0.id)|\($0.items.count)|\($0.title)" }.sorted()
            print("sessions: \(before.count), files written: \(files), read back the same: \(again == before)")
            print("chats with their rows in memory: \(store.loadedChats)")
            let t0 = CACurrentMediaTime(); store.saveNow()
            let t1 = CACurrentMediaTime(); store.flushSaves()
            let t2 = CACurrentMediaTime(); store.saveNow()
            let t3 = CACurrentMediaTime()
            print(String(format: "a save with nothing changed: %.1f ms on the main thread (then %.1f ms waiting for the queue; a third save %.1f ms)", (t1 - t0) * 1000, (t2 - t1) * 1000, (t3 - t2) * 1000))
            exit(again == before ? 0 : 1)
        }
        if args.contains("--recover-check") {
            // On a copy of the data: chats an older build cut get their beginning back from the CLI's transcripts.
            Task {
                let store = AppModel.shared.sessions
                await AppModel.shared.accounts.refresh()
                let cutOnes = store.sessions.filter { $0.rowCount == ChatFiles.oldLimit }
                let was = Dictionary(uniqueKeysWithValues: cutOnes.map { ($0.id, ($0.outline.asks, $0.items.map(\.id))) })
                for s in cutOnes { s.unloadRows() }
                let t = CACurrentMediaTime()
                let n = await store.recoverCut(pause: 0)
                print(String(format: "%d chats at the old limit, %d got their beginning back in %.1f s; %.0f MB, %d in memory", cutOnes.count, n, CACurrentMediaTime() - t, WeightBench.footprint(), store.loadedChats))
                store.saveNow(); store.flushSaves()
                let fresh = SessionStore()
                var bad = 0
                for s in cutOnes {
                    guard let r = fresh.session(s.id), let (asks, ids) = was[s.id] else { bad += 1; continue }
                    let total = r.rowCount
                    await r.loadEarlier(until: nil)
                    let all = r.items, unique = Set(all.map(\.id)).count == all.count
                    let inOrder = zip(all.dropLast(ids.count), all.dropFirst().dropLast(ids.count)).allSatisfy { $0.at <= $1.at.addingTimeInterval(5) }
                    let same = Array(all.suffix(ids.count).map(\.id)) == ids
                    let ok = unique && same && all.count == total && !r.hasEarlier && r.outline.asks >= asks
                    if !ok { bad += 1 }
                    print("\(ok ? "ok  " : "BAD ") \(s.kind.rawValue): 1500 -> \(total) rows, your messages \(asks) -> \(r.outline.asks), begins with \(all.first?.kind.rawValue ?? "-")"
                          + "\(unique ? "" : ", rows twice")\(same ? "" : ", its own rows moved")\(inOrder ? "" : ", out of order")\(all.count == total ? "" : ", counted \(all.count)")")
                }
                print(bad == 0 ? "ALL PASS" : "\(bad) BAD")
                exit(bad == 0 ? 0 : 1)
            }
            return true
        }
        if let i = args.firstIndex(of: "--agents") { Task { await AgentsTest.run(Array(args[(i + 1)...])) }; return true }
        if let i = args.firstIndex(of: "--triggers") { Task { await TriggersTest.run(Array(args[(i + 1)...])) }; return true }
        if args.contains("--linear-probe") {
            // Real Linear through the Humanlike MCP: connect, list one project's open issues, print what came back.
            Task {
                let hub = LinearHub.shared
                await hub.connect(force: true)
                print("connected:", hub.connected ?? false, "workspace:", hub.workspaceName ?? "-", "teams:", hub.teams, "projects:", hub.liveProjects.map(\.name))
                let w = Workspace(name: "HumanlikeAI", path: "/tmp/HumanlikeAI")
                if let s = hub.scope(for: w) {
                    await hub.refresh(s, force: true)
                    let list = hub.issues[s] ?? []
                    print("scope:", s, "open issues:", list.count)
                    for i in list.prefix(5) { print("  ", i.id, i.statusType, "p\(i.priority)", i.title.clipped(60)) }
                }
                await hub.refresh(LinearHub.personal, force: true)
                print("my tasks (no project):", hub.issues[LinearHub.personal]?.count ?? 0, "error:", hub.error ?? "none")
                HumanlikeMCP.shared.stop()
                exit(0)
            }
            return true
        }
        if let i = args.firstIndex(of: "--sheet-shots"), i + 1 < args.count { let d = args[i + 1]; Task { await Shots.sheets(dir: d) }; return true }
        if args.contains("--scenarios") {
            Task { await scenarios() }
            return true
        }
        if args.contains("--vpstest") {
            Task { await vpsTest() }
            return true
        }
        if args.contains("--fanmech") {
            Task { await fanMechanics() }
            return true
        }
        if args.contains("--codexvps-local") {
            Task { await codexVPSLocal() }
            return true
        }
        if args.contains("--vps-device-probe") {
            Task { await vpsDeviceProbe() }
            return true
        }
        if args.contains("--accounts") {
            Task {
                let model = AppModel.shared
                await model.accounts.refresh()
                for a in model.accounts.accounts {
                    let i = model.accounts.auth[a.id]
                    log("\(a.provider.short) \(a.name) (\(Paths.tilde(a.home))): \(i?.signedIn == true ? "signed in" : "signed out") \(i?.email ?? a.email ?? "") \(i?.note.map { "· " + $0.clipped(160) } ?? "")")
                }
                exit(0)
            }
            return true
        }
        if args.contains("--workaside-test") { Task { await WorkAsideTests.real() }; return true }     // WorkAsideTests.swift
        if args.contains("--sidechat-test") { Task { await sideChatTest() }; return true }     // BrowserBench.swift
        if args.contains("--subsession-test") { Task { await subSessionTest() }; return true }  // SubSessions.swift
        if let i = args.firstIndex(of: "--pr-test") {
            // The pull request a folder's branch has (or the branch given after the folder), as the sidebar reads it.
            let folder = i + 1 < args.count ? args[i + 1] : FileManager.default.currentDirectoryPath
            let given = i + 2 < args.count ? args[i + 2] : nil
            Task {
                let b = await PRStore.branch(of: folder)
                let name = given ?? b?.name
                log("folder \(folder): branch \(b?.name ?? "none (not a repo, detached or the default branch)")")
                if let name, let gh = Shell.which("gh") {
                    let pr = await PRStore.lookup(gh: gh, folder: folder, branch: name)
                    log(pr.map { "\(name): #\($0.number) \($0.stateWord), \($0.symbol): \($0.title)" } ?? "\(name): no pull request")
                }
                exit(0)
            }
            return true
        }
        if args.contains("--speech-test") { Task { await speechTest() }; return true }            // ReadAloud.swift
        if args.contains("--selection-test") { Task { await selectionTest() }; return true }
        if args.contains("--bubble-select-test") { Task { await bubbleSelectTest() }; return true }      // Selection.swift
        if let i = args.firstIndex(of: "--set-speech-key") {
            // The Azure Speech key comes on stdin (never on the command line); the region is the next argument.
            let region = i + 1 < args.count ? args[i + 1] : "northeurope"
            let key = (readLine(strippingNewline: true) ?? "").trimmed
            guard !key.isEmpty, SecretStore.set(MicrosoftVoice.keyAccount, key) else { log("No key on stdin, nothing saved"); exit(1) }
            UserDefaults.standard.set(region, forKey: MicrosoftVoice.regionKey)
            log("Saved the Azure Speech key in the Keychain, region \(region)")
            exit(0)
        }
        if args.contains("--browser-bench") { Task { await browserBench() }; return true }
        if let i = args.firstIndex(of: "--panel-shots"), i + 1 < args.count { let d = args[i + 1]; Task { await panelShots(dir: d) }; return true }
        if let i = args.firstIndex(of: "--new-claude-profile"), i + 1 < args.count {
            let email = i + 2 < args.count ? args[i + 2] : nil
            Task { await newClaudeProfile(name: args[i + 1], email: email) }
            return true
        }
        if let i = args.firstIndex(of: "--demo"), i + 1 < args.count {
            Task { await demo(folder: args[i + 1]) }
            return true
        }
        if let i = args.firstIndex(of: "--selftest"), i + 1 < args.count {
            let provider = Provider(rawValue: args[i + 1]) ?? .claude
            let name = i + 2 < args.count ? args[i + 2] : nil
            Task { await run(provider, accountName: name) }
            return true
        }
        return false
    }

    static func log(_ s: String) {
        if s.hasPrefix("PASS") || s.hasPrefix("FAIL") { SlowChecks.note(s) }
        FileHandle.standardOutput.write((s + "\n").data(using: .utf8)!)
    }

    static func run(_ provider: Provider, accountName: String?) async {
        let model = AppModel.shared
        await model.accounts.refresh()
        await model.usage.refreshAll()
        for a in model.accounts.accounts {
            let snap = model.usage.snapshots[a.id]
            let w = snap?.windows.map { "\($0.label) \(Int($0.used))%" }.joined(separator: ", ") ?? "-"
            log("account \(a.provider.rawValue) \(a.name) signedIn=\(model.accounts.isSignedIn(a.id)) limits=[\(w)] err=\(snap?.error ?? "")")
        }
        let target = model.accounts.accounts(for: provider).first { $0.name.lowercased() == accountName?.lowercased() && model.accounts.isSignedIn($0.id) }
        let s = model.sessions.create(provider: provider, cwd: NSTemporaryDirectory(), accountId: target?.id ?? "", title: "Self-test")
        await model.sessions.send(s, "Reply with exactly the word PINEAPPLE and nothing else.")
        await waitIdle(s, seconds: 120)
        dump(s, "turn 1")
        if let snap = model.usage.snapshots[s.accountId] {
            log("limits after turn: " + snap.windows.map { "\($0.label) \(String(format: "%.1f", $0.used))% resets \(Dates.clock($0.resetsAt))" }.joined(separator: ", ") + " source=\(snap.source)")
        }
        let f = model.sessions.fork(s)
        await model.sessions.send(f, "What single word did you reply with before? Answer with that word only.")
        await waitIdle(f, seconds: 120)
        dump(f, "fork")
        log("route note: \(s.routeNote ?? "-")")
        s.engine?.stop(); f.engine?.stop()
        model.sessions.delete(s)
        model.sessions.saveNow()
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        exit(0)
    }

    /// Offline checks: artifact tags, Antigravity limits, modes and tool names.
    /// Jobs with triggers, conditions and waits (JobFlow.swift), driven with fixed times.
    static func jobFlowChecks(_ check: (String, Bool, String) -> Void) {
        let cal = Calendar.current
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))! }
        let t0 = at(5, 14)   // Sat 5 Dec 2026, 14:00
        // A job saved before triggers loads unchanged and runs as before.
        let old = #"[{"prompt":"Run the daily sweep.","everyHours":6,"nextRun":"2026-12-05T07:00:00Z","enabled":true,"provider":"claude","id":"9BA1D497-1371-41A5-BAAC-257E3C4A40E0","lastSession":"3D489485-39BF-4248-84F4-6ECA62364342","lastRun":"2026-12-04T13:50:00Z","cwd":"/tmp","minute":0,"model":"","title":"Daily sweep","schedule":"daily","hour":9}]"#
        let loaded = (try? JSONDecoder.iso.decode([Job].self, from: Data(old.utf8))) ?? []
        let oj = loaded.first
        check("an old jobs.json still loads", loaded.count == 1 && oj?.title == "Daily sweep" && oj?.schedule == .daily && oj?.hour == 9 && oj?.lastSession != nil, "\(loaded.count)")
        check("an old job has no triggers and reads as before", oj.map { !$0.hasFlow && $0.summary == "Every day at 09:00" && $0.lines.count == 1 } ?? false, "")
        if var j = oj {
            check("an old job's next run is its next 09:00", j.plannedNext(t0) == at(6, 9), "\(String(describing: j.plannedNext(t0)))")
            j.beginMain(at(6, 9)); j.finish(.done, label: nil, at(6, 9, 5))
            check("an old job keeps running after a run", j.finishedAt == nil && j.nextRun == at(7, 9) && j.due(at(7, 9)) == .main, "\(String(describing: j.nextRun))")
            let back = (try? JSONDecoder.iso.decode([Job].self, from: JSONEncoder.iso.encode([j]))) ?? []
            check("a job with progress saves and loads back the same", back.first == j, "")
        }
        // Next-run calculation.
        var d = Job(title: "d", prompt: "p", cwd: "/tmp")
        check("daily 09:00 from Sat 14:00 is Sun 09:00", d.plannedNext(t0) == at(6, 9), "")
        d.startAt = at(8, 9)
        check("a start at 09:00 on a run time is the first run", d.plannedNext(t0) == at(8, 9), "")
        d.startAt = at(8, 10)
        check("a start after the run time waits for the next day", d.plannedNext(t0) == at(9, 9), "")
        d.startAt = nil; d.schedule = .weekdays
        check("weekdays from a Saturday is Monday", d.plannedNext(t0) == at(7, 9), "")
        var e6 = Job(title: "e", prompt: "p", cwd: "/tmp"); e6.schedule = .every; e6.everyHours = 6; e6.startAt = at(6, 8)
        check("every few hours with a start runs first at the start", e6.plannedNext(t0) == at(6, 8), "")
        // Drives a job like the store's tick does, every outcome the same, until nothing is due.
        func drive(_ j: inout Job, from: Date, outcome: (Int) -> JobOutcome, limit: Int = 40) -> [String] {
            var log: [String] = []
            var now = from
            j.refreshNext(from)
            for _ in 0..<limit {
                guard let next = j.plannedNext(now) else { break }
                now = max(now, next)
                switch j.due(now) {
                case .main?: j.beginMain(now); log.append("run"); now += 300; j.finish(outcome(j.runCount ?? 0), label: nil, now)
                case .step?: let q = j.beginStep(now); log.append(q?.kind ?? "?"); now += 300; j.finish(.done, label: nil, now)
                case .end?: j.expire(now); log.append("end")
                case nil: now += 60
                }
            }
            return log
        }
        // A run limit stops the job.
        var lim = Job(title: "l", prompt: "p", cwd: "/tmp"); lim.maxRuns = 3
        let limLog = drive(&lim, from: t0, outcome: { _ in .done })
        check("a run limit of 3 runs three times, then the job is done", limLog == ["run", "run", "run"] && lim.isFinished && lim.endReason == "run limit" && lim.due(at(20, 9)) == nil, "\(limLog)")
        // An end date stops the job, between runs.
        var ed = Job(title: "e", prompt: "p", cwd: "/tmp"); ed.schedule = .every; ed.everyHours = 6; ed.endAt = t0 + 20 * 3600
        let edLog = drive(&ed, from: t0, outcome: { _ in .done })
        check("an end date stops the job after the runs before it", edLog == ["run", "run", "run", "end"] && ed.isFinished && ed.endReason == "end date", "\(edLog)")
        // "In 2 days, do X" fires once.
        var one = Job(title: "o", prompt: "p", cwd: "/tmp"); one.once = true; one.startAt = t0 + 2 * 86400; one.refreshNext(t0)
        check("a one-shot isn't due before its time", one.due(t0 + 86400) == nil && one.plannedNext(t0) == t0 + 2 * 86400, "")
        check("a one-shot is due at its time", one.due(t0 + 2 * 86400) == .main, "")
        let oneLog = drive(&one, from: t0, outcome: { _ in .done })
        check("a one-shot runs once, then is done", oneLog == ["run"] && one.isFinished && one.runCount == 1 && one.due(t0 + 30 * 86400) == nil, "\(oneLog)")
        check("a one-shot reads as one sentence", one.whenPhrase.hasPrefix("Once, ") && one.lines.count == 1, one.whenPhrase)
        // The ElevenLabs case: daily for a week, met, not met, timeout.
        func grant() -> Job {
            var g = Job(title: "Grant reply", prompt: "Check the inbox for a reply from ElevenLabs.", cwd: "/tmp")
            g.endAt = t0 + 7 * 86400
            g.condition = "ElevenLabs replied to the grant email"
            g.ifMet = JobStep(prompt: "Summarize the reply and draft an answer.")
            g.onTimeout = JobStep(prompt: "Draft a polite follow-up.")
            return g
        }
        var met = grant()
        let metLog = drive(&met, from: t0, outcome: { $0 == 2 ? .met : .notMet })
        check("met on the second day: the if met step runs, then the job stops", metLog == ["run", "run", "if met"] && met.isFinished && met.endReason == "met", "\(metLog)")
        check("after met, the timeout branch reads as skipped", met.lines.first { $0.kind == "on timeout" }?.state == .skipped && met.lines.first { $0.kind == "if met" }?.state == .done, "")
        var never = grant()
        let neverLog = drive(&never, from: t0, outcome: { _ in .notMet })
        check("no reply all week: seven checks, the end, then the timeout step", neverLog == ["run", "run", "run", "run", "run", "run", "run", "end", "on timeout"] && never.isFinished, "\(neverLog)")
        var mid = grant()
        mid.beginMain(at(6, 9)); mid.finish(.met, label: "they replied", at(6, 9, 4))
        check("a met run queues the if met step at once and says so", mid.queue?.first?.kind == "if met" && mid.due(at(6, 9, 4)) == .step && mid.status(at(6, 9, 4)) == "Next: If ElevenLabs replied to the grant email" && mid.lastLabel == "they replied", mid.status(at(6, 9, 4)))
        check("the current step is marked in the sentences", mid.lines.map(\.state) == [.done, .current, .skipped], "\(mid.lines.map(\.state))")
        var notMet = Job(title: "n", prompt: "p", cwd: "/tmp"); notMet.once = true; notMet.condition = "the build is green"
        notMet.ifNotMet = JobStep(prompt: "Open an issue."); notMet.ifMet = JobStep(prompt: "Say so.")
        let nmLog = drive(&notMet, from: t0, outcome: { _ in .notMet })
        check("not met picks the if not met branch", nmLog == ["run", "if not met"] && notMet.isFinished, "\(nmLog)")
        // A then step waits its time.
        var chain = Job(title: "c", prompt: "p", cwd: "/tmp"); chain.once = true
        chain.then = [JobStep(prompt: "Step two", waitMinutes: 2 * 1440)]
        chain.beginMain(t0); chain.finish(.done, label: nil, t0 + 600)
        check("a then step waits 2 days after the run before it", chain.queue?.first?.at == t0 + 600 + 2 * 86400 && chain.due(t0 + 86400) == nil && chain.due(t0 + 600 + 2 * 86400) == .step, "")
        check("a wait shows as a countdown", chain.status(t0 + 600) == "Waiting 2d, then: Step two", chain.status(t0 + 600))
        // Outcomes from a run's answer.
        let o1 = Job.parseOutcome("They replied on 6 Dec.\n\n**Outcome: met** · they replied on 6 Dec")
        let o2 = Job.parseOutcome("Nothing new.\nOutcome: not met · no reply yet")
        let o3 = Job.parseOutcome("All clear: nothing yet.\n\n`outcome - NOT MET`")
        check("outcomes are read from the answer's last lines", o1?.0 == .met && o1?.1 == "they replied on 6 Dec" && o2?.0 == .notMet && o2?.1 == "no reply yet" && o3?.0 == .notMet, "\(String(describing: o1)) \(String(describing: o2)) \(String(describing: o3))")
        check("an answer without an outcome has none", Job.parseOutcome("The outcome looks good.\nMet them today.") == nil, "")
        // Waits and times as agents write them.
        check("waits parse: 2d, 3h, 90m, 1w, in 2 days", JobFlow.minutes("2d") == 2880 && JobFlow.minutes("3h") == 180 && JobFlow.minutes("90m") == 90 && JobFlow.minutes("1w") == 10080 && JobFlow.minutes("in 2 days") == 2880 && JobFlow.minutes("soon") == nil, "")
        check("a date without a time means 09:00 local", JobFlow.date("2026-12-08", now: t0) == at(8, 9) && JobFlow.date("2026-12-08T10:30", now: t0) == at(8, 10, 30), "")
        // create_job's arguments for the ElevenLabs case.
        var mj = Job(title: "Grant reply", prompt: "Check you@example.com for a reply from grants@example.com.", cwd: "/tmp")
        let args: JSON = ["schedule": "daily", "time": "09:00", "until": "7d", "condition": "ElevenLabs replied to the grant email",
                          "if_met": "Summarize their reply and draft an answer. Do not send it.",
                          "on_timeout": "Draft a short, polite follow-up. Do not send it.",
                          "then": [["prompt": "Remind me", "wait": "2d"]]]
        let err = CoworkerMCP.jobFlow(&mj, args, now: t0)
        check("create_job builds the reply watch in one call", err == nil && mj.endAt == t0 + 7 * 86400 && mj.hasCondition && mj.ifMet != nil && mj.onTimeout != nil && mj.then?.first?.waitMinutes == 2880 && mj.nextRun == at(6, 9), err ?? "")
        let heads = mj.lines.map(\.head)
        check("it reads as sentences", heads.first?.hasPrefix("Every day at 09:00 until ") == true && heads.first?.hasSuffix("or until ElevenLabs replied to the grant email") == true
              && heads.contains("If ElevenLabs replied to the grant email") && heads.contains { $0.hasPrefix("If not by ") } && heads.contains("Then, after 2 days"), "\(heads)")
        var bad = Job(title: "b", prompt: "p", cwd: "/tmp")
        check("a branch without a condition is refused", CoworkerMCP.jobFlow(&bad, ["schedule": "daily", "if_met": "x"], now: t0) != nil, "")
        var once2 = Job(title: "b", prompt: "p", cwd: "/tmp")
        check("create_job once in 2 days", CoworkerMCP.jobFlow(&once2, ["schedule": "once", "start": "2d"], now: t0) == nil && once2.once == true && once2.nextRun == t0 + 2 * 86400, "")
        let req = (try? JSONDecoder.iso.decode(JobRequest.self, from: JSONEncoder.iso.encode(JobRequest(op: "upsert", job: mj))))?.job
        check("a job with steps goes through the inbox whole", req == mj, "")
        // A plain job's text, to make sure the model wording has no long dashes.
        let words = (mj.lines.map { $0.head + $0.body } + [mj.outcomeRule, mj.stepPrompt(JobQueued(kind: "on timeout", step: mj.onTimeout!))]).joined()
        check("no long dashes in what jobs say", !words.contains("\u{2014}") && !words.contains("\u{2013}"), "")
    }

    static func units() {
        var fails = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if !ok { fails += 1 }
            log("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : ": " + detail)")
        }
        // UNITS_ONLY=pages: files, pages and the pages of servers alone.
        if ProcessInfo.processInfo.environment["UNITS_ONLY"] == "pages" {
            PageShotsTests.unitChecks { check($0, $1, $2) }
            FilePageTests.unitChecks { check($0, $1, $2) }
            BrowserHandsTests.unitChecks { check($0, $1, $2) }
            log(fails == 0 ? "\nAll unit checks passed." : "\n\(fails) unit check(s) failed.")
            exit(fails == 0 ? 0 : 1)
        }
        if ProcessInfo.processInfo.environment["UNITS_ONLY"] == "aside" {
            WorkAsideTests.unitChecks { check($0, $1, $2) }
            log(fails == 0 ? "\nAll unit checks passed." : "\n\(fails) unit check(s) failed.")
            exit(fails == 0 ? 0 : 1)
        }
        // UNITS_ONLY=pictures: chats that keep each picture once.
        if ProcessInfo.processInfo.environment["UNITS_ONLY"] == "pictures" {
            if let homes = ProcessInfo.processInfo.environment["ONE_PICTURE_HOMES"] { OnePictureTests.real(homes.split(separator: ":").map(String.init)) { log($0) } }
            else { OnePictureTests.unitChecks { check($0, $1, $2) } }
            log(fails == 0 ? "\nAll unit checks passed." : "\n\(fails) unit check(s) failed.")
            exit(fails == 0 ? 0 : 1)
        }
        // UNITS_ONLY=usage: what was used and what it is worth.
        if ProcessInfo.processInfo.environment["UNITS_ONLY"] == "usage" {
            UsageTests.unitChecks { check($0, $1, $2) }
            log(fails == 0 ? "\nAll unit checks passed." : "\n\(fails) unit check(s) failed.")
            exit(fails == 0 ? 0 : 1)
        }
        // UNITS_ONLY=delays: what slows the work down.
        if ProcessInfo.processInfo.environment["UNITS_ONLY"] == "delays" {
            DelayTests.unitChecks { check($0, $1, $2) }
            log(fails == 0 ? "\nAll unit checks passed." : "\n\(fails) unit check(s) failed.")
            exit(fails == 0 ? 0 : 1)
        }
        // UNITS_ONLY=limits: usage limits, goals and what goes on by itself.
        if ProcessInfo.processInfo.environment["UNITS_ONLY"] == "limits" {
            LimitSwitchTests.unitChecks { check($0, $1, $2) }; AccountOrderTests.unitChecks { check($0, $1, $2) }; GuestTests.unitChecks { check($0, $1, $2) }
            GoalTests.unitChecks { check($0, $1, $2) }
            log(fails == 0 ? "\nAll unit checks passed." : "\n\(fails) unit check(s) failed.")
            exit(fails == 0 ? 0 : 1)
        }
        Onboarding.unitChecks { check($0, $1, $2) }   // first, while the scratch data folder is still empty
        JobStarter.unitChecks { check($0, $1, $2) }
        MemoryGuardTests.run { check($0, $1, $2) }
        do {
            typealias L = LidGuard
            var i = L.Input(busy: true)
            check("lid guard: an agent working arms it", L.decide(i) == .arm)
            i.armed = true; i.lidClosed = true; i.closedFor = 60
            check("lid guard: lid closed under 3 minutes waits", L.decide(i) == .wait)
            i.closedFor = 180
            check("lid guard: after 3 minutes it finishes", L.decide(i) == .finish)
            i.untilDone = true; i.closedFor = 7200
            check("lid guard: until the work is done it waits as long as that takes", L.decide(i) == .wait)
            i.busy = false
            check("lid guard: and finishes when nothing is left", L.decide(i) == .finish)
            i.busy = true; i.untilDone = false
            i.closedFor = 10; i.onBattery = true; i.battery = 3
            check("lid guard: 3% on battery finishes at once", L.decide(i) == .finish)
            i.battery = 4; i.busy = false
            check("lid guard: every turn done finishes (sleeps early)", L.decide(i) == .finish)
            i.busy = true; i.externalDisplay = true; i.closedFor = 999
            check("lid guard: clamshell with a display does nothing", L.decide(i) == .none)
            i = L.Input(busy: true, armed: true, onBattery: true, battery: 2)
            check("lid guard: low battery with the lid open disarms", L.decide(i) == .disarm)
            i = L.Input(helper: false, busy: true)
            check("lid guard: no helper, no arming", L.decide(i) == .none)
            i = L.Input(enabled: false, busy: true, armed: true)
            check("lid guard: turned off while armed disarms", L.decide(i) == .disarm)
            i = L.Input(busy: false, armed: false, lidClosed: true)
            check("lid guard: lid closed while not armed leaves sleep alone", L.decide(i) == .none)
        }
        let reply = "Here it is.\n\n<artifact path=\"/tmp/a.svg\" title=\"Sun\"/>\n\nAnd:\n<artifact path='x'/><artifact title=\"Page\" path=\"~/b.html\"></artifact>\n<artifact path=\"/tmp/a.svg\"/> done"
        let pieces = Artifacts.pieces(reply)
        let shape = pieces.map { p -> String in
            switch p { case .text(_, let t): return "t:" + t; case .file(_, let r): return "f:" + r.path + "|" + (r.title ?? "") }
        }
        check("artifact tags cut the reply in order, each file once",
              shape == ["t:Here it is.", "f:/tmp/a.svg|Sun", "t:And:", "f:\(Paths.home)/b.html|Page", "t:done"], "\(shape)")
        let single = Artifacts.pieces("<artifact path='/tmp/c.png' title='C'/>")
        check("single quotes work too", { if case .file(_, let r) = single.first { return r.path == "/tmp/c.png" && r.title == "C" }; return false }(), "\(single)")
        let live = Artifacts.pieces("Writing it <artifact path=\"/tmp/a")
        check("a tag still streaming in is hidden", live.count == 1 && { if case .text(_, let t) = live[0] { return t == "Writing it" }; return false }(), "\(live)")
        check("plain replies stay one piece", Artifacts.pieces("no tags").count == 1)
        check("svg draws natively, pdf in PDFKit, html in a web view",
              ArtifactRef(path: "/a.svg").kind == .image && ArtifactRef(path: "/a.pdf").kind == .pdf && ArtifactRef(path: "/a.html").kind == .web)
        let rule = AgentPrompts.tables
        check("tables: a comparison begins with a table, under any output style", rule.contains("begin the answer with a markdown table") && rule.contains("==value==") && rule.contains("output style")
              && !rule.contains("\u{2014}") && !rule.contains("\u{2013}"), "")
        check("every agent is told to embed, not open", AgentPrompts.artifacts.contains("<artifact path=") && AgentPrompts.artifacts.contains("unless the user asks"))

        let usage = JSONText.decode(#"{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","window":"weekly","remaining_fraction":0.56,"reset_time":"2026-12-10T11:01:15Z"},{"id":"gemini-5h","window":"5h","remaining_fraction":0.99,"reset_time":"2026-12-04T03:41:10Z"}]},{"name":"Claude and GPT models","buckets":[{"id":"3p-weekly","window":"weekly","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}]}]}}}"#) ?? [:]
        let w = UsageMonitor.parseAntigravity(usage)
        check("agy usage becomes limit windows", w.map(\.label) == ["Week · Gemini", "5h · Gemini", "Week · Claude/GPT"], "\(w.map(\.label))")
        check("used is 1 minus the fraction left", abs((w.first?.used ?? 0) - 44) < 0.01 && w.first?.minutes == 10080, "\(w.first.map { "\($0.used)" } ?? "-")")
        check("an untouched bucket has no reset time", w.last?.resetsAt == nil && w.first?.resetsAt != nil)

        check("bypass runs in agy's auto mode", AntigravityEngine.agyMode("bypassPermissions") == "auto" && AntigravityEngine.bypass("bypassPermissions"))
        check("Claude's modes map to agy's", AntigravityEngine.agyMode("acceptEdits") == "accept-edits" && AntigravityEngine.agyMode("plan") == "plan"
              && AntigravityEngine.agyMode("default") == "default" && !AntigravityEngine.bypass("auto"))
        check("efforts map to thinking levels", AntigravityEngine.thoughtLevel("max") == "xhigh" && AntigravityEngine.thoughtLevel("") == "" && AntigravityEngine.thoughtLevel("medium") == "medium")
        check("agy tools get plain names", AntigravityEngine.toolLabel(name: "run_command", kind: "execute") == "Shell"
              && AntigravityEngine.toolLabel(name: "", kind: "edit") == "Edit" && AntigravityEngine.toolLabel(name: "make_thing", kind: "other") == "Make Thing")
        check("gemini models belong to Antigravity", ModelCatalog.provider(of: "gemini-4-carbon") == .antigravity && ModelCatalog.provider(of: "gpt-6.2-sol") == .codex
              && ModelCatalog.provider(of: "claude-opus-5-5") == .claude)
        check("only Claude and Codex get extra profiles", Provider.addableCases == [.claude, .codex])

        // Sub-sessions a chat starts (SubSessions.swift): the model picked from the brief.
        func pick(_ p: String, model: String? = nil, provider: String? = nil, effort: String? = nil, parent: Provider = .claude) -> ModelChooser.Choice? {
            try? ModelChooser.choose(prompt: p, model: model, provider: provider, effort: effort, parent: parent)
        }
        check("reading and checking picks Sonnet", pick("Check what reset times each AI provider exposes and report back.")?.model == ModelCatalog.sonnet,
              pick("Check what reset times each AI provider exposes and report back.").map { "\($0.model): \($0.reason)" } ?? "-")
        check("told to change nothing picks Sonnet", pick("Read the README and summarize it. Do not change any files.")?.model == ModelCatalog.sonnet)
        check("writing code picks Opus", pick("Implement a dark mode toggle in Settings and add tests.")?.model == ModelCatalog.opus)
        check("a fix before a check still picks Opus", pick("Fix the failing unit test, then check the build passes.")?.model == ModelCatalog.opus)
        check("checking a build is not building", pick("Check whether the build passes on main.")?.model == ModelCatalog.sonnet)
        check("research that ends in a report picks Sonnet", pick("Research how other apps show sub-sessions and write a short report.")?.model == ModelCatalog.sonnet)
        check("hard reasoning picks Fable", pick("Find the root cause of the race condition in the inbox watcher.")?.model == ModelCatalog.fable)
        check("a brief that only names a file about architecture isn't hard reasoning", pick("Add the settings toggle that docs/architecture/settings.md describes, with tests.")?.model == ModelCatalog.opus,
              pick("Add the settings toggle that docs/architecture/settings.md describes, with tests.").map { "\($0.model): \($0.reason)" } ?? "-")
        check("a model the chat names wins", pick("Implement X", model: "sonnet")?.model == ModelCatalog.sonnet && pick("Implement X", model: "opus")?.model == ModelCatalog.opus
              && pick("List files", model: "Fable 5.2")?.model == "claude-fable-5-2" && pick("List files", model: "claude-haiku-5-5")?.model == "claude-haiku-5-5"
              && pick("Implement X", model: "Opus 5.5")?.model == "claude-opus-5-5")
        check("a GPT model runs on Codex, a Gemini one on Antigravity", pick("x", model: "gpt-6.2-sol")?.provider == .codex && pick("x", model: "neon")?.provider == .antigravity)
        check("an unknown model is refused", pick("x", model: "nonsense 9") == nil)
        check("a Codex chat's sub-session stays on Codex, effort by task",
              pick("List the files here", parent: .codex).map { $0.provider == .codex && $0.model.isEmpty && $0.effort == "low" } == true
              && pick("Refactor the parser", parent: .codex)?.effort == "medium")
        check("provider codex with auto", pick("Implement it", provider: "codex").map { $0.provider == .codex && $0.effort == "medium" } == true)
        check("an effort the chat gives is kept, a wrong one dropped", pick("List files", effort: "high")?.effort == "high" && pick("List files", effort: "huge")?.effort == "medium")

        // The card in the chat finds its sub-session from the start_session result, on Claude and Codex.
        let sid = UUID()
        var call = TItem(kind: .tool)
        call.toolName = "mcp__coworker-code__start_session"
        call.toolOutput = "Started “Count files” on Sonnet 5.5, medium effort: reading and checking. Id: \(sid.uuidString)\nIt works on its own."
        var codexCall = call
        codexCall.toolName = "coworker-code.start_session"
        codexCall.toolOutput = #"[{"type":"text","text":"Started. Id: "# + sid.uuidString.lowercased() + #"\nIt works"}]"#
        var other = call
        other.toolName = "mcp__coworker-code__get_session"
        check("the card finds the sub-session the call started", SubSessionLink.id(call) == sid && SubSessionLink.id(codexCall) == sid && SubSessionLink.id(other) == nil)

        // The one line under the card: what it does while it works, how it ended once done.
        let busy = AgentSession(provider: .claude, title: "t", accountId: "", cwd: "/tmp")
        var bash = TItem(kind: .tool)
        bash.toolName = "Bash"
        bash.toolInput = #"{"command":"codex app-server --listen stdio://","description":"Probing Codex app-server rate limits for default profile"}"#
        busy.items = [TItem(kind: .user, text: "go"), bash]
        busy.state = .running
        check("while it works the line says what it is doing", busy.liveStatus == "Probing Codex app-server rate limits for default profile", busy.liveStatus)
        busy.items.append(TItem(kind: .assistant, text: "## Found 3 files\n\na.txt, b.txt, c.md"))
        busy.state = .idle
        check("once done the line is its report's first line", busy.liveStatus == "Found 3 files", busy.liveStatus)
        busy.state = .failed("Claude Code CLI not found.\nmore")
        check("a failure says why", busy.liveStatus == "Failed: Claude Code CLI not found.", busy.liveStatus)

        let req = SessionRequest(op: "start", id: sid, parent: UUID(), title: "T", prompt: "P", provider: .codex, model: "", effort: "low", tier: "light", reason: "r")
        let back = (try? JSONEncoder.iso.encode(req)).flatMap { try? JSONDecoder.iso.decode(SessionRequest.self, from: $0) }
        let old = try? JSONDecoder.iso.decode(SessionRequest.self, from: Data(#"{"op":"start","id":"\#(sid.uuidString)","req":"r","root":true,"cwd":"/tmp"}"#.utf8))
        check("a request without the newer fields is read as before", old?.id == sid && old?.goal == nil && old?.permission == nil && old?.blockedTools == nil && old?.quiet == nil)
        let newer = try? JSONDecoder.iso.decode(SessionRequest.self, from: Data(#"{"op":"start","id":"\#(sid.uuidString)","req":"r","goal":false,"permission":"whatever","blockedTools":["WebFetch"],"quiet":true}"#.utf8))
        check("one with them too, also with a word the app doesn't know", newer?.goal == false && newer?.permission == "whatever" && newer?.blockedTools == ["WebFetch"] && newer?.quiet == true)
        check("a start request survives the inbox", back?.id == sid && back?.provider == .codex && back?.effort == "low" && back?.req == req.req)

        // Answers: next-step buttons, the footer, read aloud's words.
        let sug = NextSteps.split("Done, the parser works.\n\nNext steps:\n- <suggest>Add tests for the parser</suggest>\n<suggest>Ship it</suggest>")
        check("tagged next steps become buttons and leave the text", sug.steps == ["Add tests for the parser", "Ship it"] && sug.text == "Done, the parser works.", "\(sug.steps) | \(sug.text)")
        let inline = NextSteps.split("I can also <suggest>run the linter</suggest> if you like.")
        check("a tag inside a sentence keeps its words there", inline.text == "I can also run the linter if you like." && inline.steps == ["run the linter"], inline.text)
        check("a tag still streaming is hidden", NextSteps.split("Almost.\n<suggest>Run the te").text == "Almost.")
        let sited = NextSteps.split("Ready.\n<suggest site=\"gmail.com\">Send the email</suggest>\n<suggest>File THE-12 again</suggest>\n<suggest>Run the tests</suggest>")
        check("next steps: a site gives the button its tool's icon, words do too", sited.steps == ["Send the email", "File THE-12 again", "Run the tests"]
              && StepIcon.site(for: "Send the email", given: sited.sites["Send the email"]) == "mail.google.com" && sited.sites == ["Send the email": "gmail.com"] && StepIcon.site(for: "File THE-12 again") == "linear.app"
              && StepIcon.site(for: "Run the tests") == nil && StepIcon.symbol(for: "Run the tests") == "checkmark.circle"
              && NextSteps.split("Almost.\n<suggest site=\"gma").text == "Almost.")
        let told = "Ready.\n<suggest site=\"gmail.com\" about=\"To Alex, with the report\">Send the email</suggest>\n<suggest>Run the tests</suggest>"
        check("next steps: a line about what will happen", NextSteps.abouts(told) == ["Send the email": "To Alex, with the report"] && NextSteps.split(told).steps == ["Send the email", "Run the tests"]
              && NextSteps.split(told).text == "Ready." && NextSteps.split(told).sites == ["Send the email": "gmail.com"], "\(NextSteps.abouts(told))")
        // An old ultra effort (gone 25 Dec 2026): Max on the CLI plus the ultracode keyword, Claude only.
        check("ultra runs Claude at max and Codex at its own ultra",
              ModelCatalog.cliEffort("ultra", .claude) == "max" && ModelCatalog.cliEffort("ultra", .codex) == "ultra" && ModelCatalog.cliEffort("high", .claude) == "high")
        check("ultra adds the ultracode keyword once, only on Claude",
              ModelCatalog.withUltracode("Fix it", SessionConfig(effort: "ultra"), provider: .claude) == "Fix it\n\nultracode"
              && ModelCatalog.withUltracode("Fix it ultracode", SessionConfig(effort: "ultra"), provider: .claude) == "Fix it ultracode"
              && ModelCatalog.withUltracode("Fix it", SessionConfig(effort: "max"), provider: .claude) == "Fix it"
              && ModelCatalog.withUltracode("Fix it", SessionConfig(effort: "ultra"), provider: .codex) == "Fix it")
        // Suggested next steps: the model's JSON, with or without prose around it.
        let ps = SuggestionStore.parse("Here:\n[{\"title\":\"Ship it\",\"detail\":\"tests pass\",\"prompt\":\"Open a PR\"},{\"title\":\"\",\"detail\":\"\",\"prompt\":\"x\"}]")
        check("suggestions parse and drop empty ones", ps?.map(\.title) == ["Ship it"], "\(String(describing: ps))")
        check("a reply with no JSON gives no suggestions", SuggestionStore.parse("Sorry, no idea.") == nil)
        // The repo line's name.
        check("the repo is named after origin, else the main checkout",
              GitInfo.repoName(origin: "git@github.com:mmkontis/HumanlikeAI.git", commonDir: "", root: "/x") == "mmkontis/HumanlikeAI"
              && GitInfo.repoName(origin: "https://github.com/acme/site", commonDir: "", root: "/x") == "acme/site"
              && GitInfo.repoName(origin: "", commonDir: "/Users/me/Projects/App/.git", root: "/tmp/wt") == "App")
        // Background agents (recorded from claude 2.1.325): the turn ends while the agent works, then the CLI starts
        // a turn of its own to report it.
        let bg = AgentSession(provider: .claude, title: "bg", accountId: "", cwd: "/tmp")
        let be = ClaudeEngine(session: bg)
        bg.state = .running
        for l in [
            #"{"type":"assistant","message":{"id":"m1","content":[{"type":"tool_use","id":"tu1","name":"Agent","input":{"description":"Run sleep","subagent_type":"general-purpose"}}]}}"#,
            #"{"type":"system","subtype":"task_started","task_id":"t1","tool_use_id":"tu1","description":"Run sleep"}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tu1","content":"Async agent launched successfully."}]}}"#,
            #"{"type":"assistant","parent_tool_use_id":"tu1","message":{"id":"m2","content":[{"type":"tool_use","id":"tu2","name":"Bash","input":{"command":"sleep 25"}}]}}"#,
            #"{"type":"assistant","message":{"id":"m3","content":[{"type":"text","text":"launched"}]}}"#,
            #"{"type":"result","subtype":"success","duration_ms":3000,"num_turns":1,"total_cost_usd":0.01}"#,
        ] { be.replay(l) }
        let bgChip = { (id: String) in bg.items.first { $0.id == id }?.status }
        check("a background agent stays running after the turn ends", bgChip("tu1") == "running" && bgChip("tu2") == "running" && bg.state == .idle,
              "\(String(describing: bgChip("tu1"))) \(String(describing: bgChip("tu2"))) \(bg.state)")
        be.replay(#"{"type":"system","subtype":"task_progress","task_id":"t1","tool_use_id":"tu1","description":"Reading out.txt"}"#)
        check("its chip shows what it is doing", ToolStyle.chipText(bg.items.first { $0.id == "tu1" }!).tail.contains("Reading out.txt"))
        be.replay(#"{"type":"system","subtype":"task_notification","task_id":"t1","tool_use_id":"tu1","status":"completed","summary":"Slept and printed done"}"#)
        be.replay(#"{"type":"system","subtype":"init","session_id":"s1","tools":[]}"#)
        check("when it ends the chip is done with its summary, and the CLI's own turn shows as running",
              bgChip("tu1") == "done" && bg.items.first { $0.id == "tu1" }?.toolOutput == "Slept and printed done" && bg.state == .running,
              "\(String(describing: bgChip("tu1"))) \(bg.state)")
        // Bug reports: the first line is the title, the rest and the context go in the description.
        let br = BugReport(text: "Send button stays gray\nAfter pasting an image.", context: [.init(name: "Session", value: "Fix CSV (Claude Code)"), .init(name: "Clicked", value: "Send\nnow")])
        check("a bug's first line is its title", br.title == "Send button stays gray" && BugReport(text: "  ", context: []).title == "Bug from \(AppInfo.name)")
        let md = br.markdown(shotURL: "https://uploads.linear.app/x.png")
        check("the description has the rest, the context on one line each, then the picture",
              md.hasPrefix("After pasting an image.\n\n---\n**Reported from \(AppInfo.name)**") && md.contains("- **Clicked:** Send now") && md.hasSuffix("![Window](https://uploads.linear.app/x.png)"), md)
        let inp = Linear.issueInput(title: "T", description: "D", teamId: "team1", labelIds: [])
        check("an issue without a Bug label sends no labelIds", inp["labelIds"] == nil && inp["teamId"] as? String == "team1"
              && (Linear.issueInput(title: "T", description: "D", teamId: "t", labelIds: ["l"])["labelIds"] as? [String]) == ["l"])
        // The working line says what the agent does.
        let wk = AgentSession(provider: .claude, title: "w", accountId: "", cwd: "/tmp")
        wk.state = .running
        var cmd = TItem(id: "c1", kind: .tool); cmd.toolName = "Bash"; cmd.toolInput = #"{"command":"swift test"}"#; cmd.status = "running"
        wk.items = [TItem(kind: .user, text: "go"), cmd]
        check("a running command reads as Running, its command kept for the click", Activity.describe(wk, elapsed: 3).verb == "Running" && Activity.describe(wk, elapsed: 3).detail == "swift test")
        var liveThink = TItem(kind: .thinking); liveThink.live = true
        wk.items = [TItem(kind: .user, text: "go"), liveThink]
        check("live thinking reads as Thinking", Activity.describe(wk, elapsed: 3).verb == "Thinking")
        check("a live page beside all of it", Activity.describe(wk, elapsed: 3).glyph == .live)
        check("a sleep counts down and keeps its command for the click",
              Activity.sleepSeconds(command: "sleep 25 && echo done") == 25 && Activity.sleepSeconds(command: "sleep 2m") == 120
              && Activity.sleepSeconds(command: "npm run sleep") == nil && Activity.countdown(23.2) == "0:24")
        // A session saved mid-turn comes back marked as cut off, so it can continue; an idle one doesn't.
        let mid = AgentSession(provider: .claude, title: "mid", accountId: "", cwd: "/tmp")
        mid.state = .running
        let reloaded = AgentSession(record: mid.record)
        mid.state = .idle
        check("a turn cut off by the app closing is remembered", reloaded.wasInterrupted && !AgentSession(record: mid.record).wasInterrupted)
        check("an older save is read as cut off only with a recent message and no end of turn",
              AgentSession.looksCutOff([TItem(kind: .user, text: "go"), TItem(kind: .assistant, text: "on it")], updated: Date())
              && !AgentSession.looksCutOff([TItem(kind: .user, text: "go"), TItem(kind: .result)], updated: Date())
              && !AgentSession.looksCutOff([TItem(kind: .user, text: "go")], updated: Date().addingTimeInterval(-9000)))
        // Each session keeps its own side panel tabs.
        check("panel tabs round-trip through their saved keys",
              [DockTab.browser, .files, .info, .skills, .chat(mid.id)].allSatisfy { DockTab(key: $0.key) == $0 } && DockTab(key: "chat:nope") == nil)
        // open_session finds the project the way people name it.
        let wsList = [Workspace(name: "HumanlikeAI", path: "/p/HumanlikeAI"), Workspace(name: "Univation Platform", path: "/p/Univation-Platform"),
                      Workspace(name: "Univation Play", path: "/p/Univation-Play"), Workspace(name: "Assistant", path: "/a", assistant: true)]
        check("projects match by name, folder, spacing and a unique start",
              CoworkerMCP.match("humanlike", wsList)?.name == "HumanlikeAI" && CoworkerMCP.match("univation-platform", wsList)?.name == "Univation Platform"
              && CoworkerMCP.match("Univation Platform", wsList)?.name == "Univation Platform" && CoworkerMCP.match("univation", wsList) == nil
              && CoworkerMCP.match("play", wsList)?.name == "Univation Play" && CoworkerMCP.match("nothing", wsList) == nil)
        // Orphaned CLIs are found by the session id in their MCP config (Claude's JSON, Codex's -c overrides).
        check("a CLI's session id is read from its command line",
              Lifecycle.sessionId(inCommand: #"claude -p --mcp-config {"mcpServers":{"coworker-code":{"env":{"COWORKER_SESSION":"1BDFF24F-1856-4BE9-9ECA-D11D2BACEDC0","COWORKER_DEPTH":"0"}}}}"#)?.uuidString == "1BDFF24F-1856-4BE9-9ECA-D11D2BACEDC0"
              && Lifecycle.sessionId(inCommand: #"codex app-server -c mcp_servers.coworker-code.env.COWORKER_SESSION="8FB6CA98-7850-484A-B46D-199309A919AA""#)?.uuidString == "8FB6CA98-7850-484A-B46D-199309A919AA"
              && Lifecycle.sessionId(inCommand: "claude -p --model opus") == nil)
        check("a developer run never continues or cleans up sessions", Lifecycle.developerRun && !Lifecycle.isPrimary)
        // Linear: a workspace finds its project by name; issues read from the Linear MCP's answer.
        let lp = [LinearProject(id: "P-THE-1", name: "Univation Platform", team: "THE", status: "backlog"),
                  LinearProject(id: "P-THE-2", name: "HumanlikeAI", team: "THE", status: "backlog")]
        check("a workspace matches its Linear project by name, spaces and case aside",
              LinearHub.match(Workspace(name: "Univation-Platform", path: "/x/Univation-Platform"), in: lp)?.id == "P-THE-1"
              && LinearHub.match(Workspace(name: "Site", path: "/x/HumanlikeAI"), in: lp)?.id == "P-THE-2"
              && LinearHub.match(Workspace(name: "Other", path: "/x/other"), in: lp) == nil)
        let li = LinearHub.parseIssue(["id": "THE-84", "title": "LinkedIn tier", "status": "In Progress", "statusType": "started", "priority": ["value": 1, "name": "Urgent"], "url": "https://linear.app/x"], project: nil)
        check("an issue reads its id, state and priority", li?.id == "THE-84" && li?.priority == 1 && li?.statusType == "started" && li?.open == true)
        check("open issues sort in progress first, then by priority",
              [LinearIssue(id: "a", title: "", status: "", statusType: "backlog", priority: 1),
               LinearIssue(id: "b", title: "", status: "", statusType: "started", priority: 4),
               LinearIssue(id: "c", title: "", status: "", statusType: "backlog", priority: 0)].sorted { $0.rank < $1.rank }.map(\.id) == ["b", "a", "c"])
        // Moving a session copies its own folder (subagents' transcripts) with it.
        let mcRoot = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mc-\(UUID().uuidString)")
        let mcSrc = mcRoot.appendingPathComponent("a/sid"), mcDst = mcRoot.appendingPathComponent("b/sid")
        try? FileManager.default.createDirectory(at: mcSrc.appendingPathComponent("subagents"), withIntermediateDirectories: true)
        try? "agent".write(to: mcSrc.appendingPathComponent("subagents/agent-1.jsonl"), atomically: true, encoding: .utf8)
        SessionStore.mergeCopy(mcSrc, into: mcDst)
        check("a moved session takes its subagents' transcripts", (try? String(contentsOf: mcDst.appendingPathComponent("subagents/agent-1.jsonl"), encoding: .utf8)) == "agent")
        try? FileManager.default.removeItem(at: mcRoot)
        // Background work keeps the working line up after the turn ends.
        let bgw = AgentSession(provider: .claude, title: "b", accountId: "", cwd: "/tmp")
        bgw.background = 1
        check("work left running in the background still shows", Activity.describe(bgw, elapsed: 5).verb == "Working in the background")
        // Tables in replies.
        let tsegs = MarkdownText.segments("Biggest:\n\n| What | Size |\n|---|--:|\n| Downloads | 25 GB |\n| `a|b` code | 1 GB |\n\nPick one.")
        check("a markdown table becomes its own segment between the text", tsegs.map(\.table) == [false, true, false] && tsegs.first?.text == "Biggest:", "\(tsegs.map(\.text))")
        let tt = tsegs.count > 1 ? MarkdownTable.parse(tsegs[1].text) : nil
        check("its header, rows and right-aligned column read; a pipe in code stays in its cell",
              tt?.header == ["What", "Size"] && tt?.rows == [["Downloads", "25 GB"], ["`a|b` code", "1 GB"]] && tt?.align == [.leading, .trailing], "\(String(describing: tt))")
        check("a table copies as CSV", tt?.csv == "What,Size\nDownloads,25 GB\na|b code,1 GB", tt?.csv ?? "")
        check("pipes without a |---| line stay text", MarkdownText.segments("a | b\n| c |").allSatisfy { !$0.table })
        let pageId = UUID()
        check("the open page is remembered across launches",
              [SidebarItem.accounts, .analytics, .skills, .mcps, .jobs, .workspaces, .session(pageId), .fan(pageId)].allSatisfy { SidebarItem(key: $0.key) == $0 }
              && SidebarItem(key: "session:nope") == nil)
        // A table wider than the reply shares the width; a narrow one keeps its own.
        let wide = MarkdownTable(header: ["", "A. Keep the MCP route", "B. Switch to the direct API"],
                                 rows: [["Drawbacks", String(repeating: "No code change and it already works. ", count: 4), String(repeating: "Branded page and a direct connection. ", count: 4)],
                                        ["Effort", "None", "Medium to large"]], align: [.leading, .leading, .leading])
        let ww = TableCard.columnWidths(wide, available: 760, textSize: 15)
        check("a wide table fits the reply, and no column is narrower than its longest word", abs(ww.reduce(0, +) - 758) < 2 && ww[0] >= 9.2 * 15 * 0.53 + 26 - 1 && ww[1] > ww[0], "\(ww)")
        // No word breaks in the middle: each gets what it is drawn in, at every text size, also in a header and a marked cell.
        var tight: [String] = []
        for size in [13.0, 15, 17, 20] {
            for w in ["Wednesday", "Recommended", "WebAssembly", "MacBook", "WWW", "minimum", "Τετάρτη", "ΣΥΝΟΜΙΛΙΑ", "**Wednesday**", "==Wednesday==", "GitHub"] {
                let word = w.filter { !"*=".contains($0) }, strong = word != w
                for (head, cell) in [("Day", w), (w, "x")] {
                    let need = (word as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size - 1, weight: strong || cell == "x" ? .semibold : .regular)]).width + 24
                    let got = TableCard.columnWidths(MarkdownTable(header: [head, "Bookings"], rows: [[cell, "44"]], align: [.leading, .leading]), available: 700, textSize: size)[0]
                    if got < need { tight.append("\(w) \(size): \(got) of \(need)") }
                }
            }
        }
        check("tables: no word breaks in the middle for want of a point", tight.isEmpty, tight.joined(separator: ", "))
        let narrow = TableCard.columnWidths(MarkdownTable(header: ["File", "Tests"], rows: [["a.swift", "3"]], align: [.leading, .trailing]), available: 760, textSize: 15)
        check("a narrow table keeps its natural width", narrow.reduce(0, +) < 300, "\(narrow)")
        // Quitting reaches each engine's own terminate() (it was once only a protocol-extension default).
        final class FakeEngine: Engine {
            var calls: [String] = []
            var isAlive: Bool { true }
            func start(resume: String?, fork: Bool) async throws {}
            func send(_ text: String, images: [String]) {}
            func interrupt() {}
            func respond(permission itemId: String, allow: Bool, always: Bool) {}
            func setMode(_ mode: String) {}
            func stop() { calls.append("stop") }
            func terminate() { calls.append("terminate") }
        }
        let fe = FakeEngine()
        let feHolder: Engine? = fe
        feHolder?.terminate()
        check("terminate() through an Engine? reaches the engine's own", fe.calls == ["terminate"], "\(fe.calls)")
        // A resume that failed is not tried again on the next launch.
        let fr = AgentSession(provider: .claude, title: "fr", accountId: "", cwd: "/tmp")
        fr.wasInterrupted = true; fr.resuming = true; fr.state = .failed("no account")
        check("a failed resume is not saved as cut off again", AgentSession(record: fr.record).wasInterrupted == false)
        fr.resuming = false; fr.state = .idle
        check("a session not yet continued stays cut off", AgentSession(record: fr.record).wasInterrupted)
        // The selectable text counts the same words read aloud speaks, so the mark lands on the word being read.
        let selBlocks = MarkdownText.blocks("Intro **bold** words.\n\n1. First item here\n2. Second\n- a bullet point\n\n## Heading two")
        let (selText, selWords) = SelectableBlocks.build(selBlocks, size: 15)
        let spokenWords = selBlocks.reduce(0) { $0 + ReadAloud.wordRanges(MarkdownText.drawn($1)).count }
        check("the selectable text and read aloud count the same words", selWords.count == spokenWords, "\(selWords.count) vs \(spokenWords)")
        check("a bullet's dot isn't a word, a number is", (selText.string as NSString).substring(with: selWords[3]) == "1." && !selWords.contains { (selText.string as NSString).substring(with: $0) == "•" })
        // A job's run that found nothing stays quiet; one that found something lights its row.
        let jt = AgentSession(provider: .claude, title: "Daily sweep", accountId: "", cwd: "/tmp")
        jt.items = [TItem(kind: .user, text: "sweep"), TItem(kind: .assistant, text: "All clear: nothing new in the inbox."), TItem(kind: .result)]
        let jt2 = AgentSession(provider: .claude, title: "Daily sweep", accountId: "", cwd: "/tmp")
        jt2.items = [TItem(kind: .assistant, text: "2 newsletters need a manual unsubscribe."), TItem(kind: .result)]
        check("a job's run is quiet only when it says All clear", JobStore.allClear(jt) && !JobStore.allClear(jt2))
        // Quotes go as cards and are sent ahead of the message; the bubble shows them as quotes, titles skip them.
        let sentQ = ComposerBus.withQuotes(["Committed before the cut.\nSecond line."], "Why did it stop?")
        check("quotes are sent as markdown quotes before the message", sentQ == "> Committed before the cut.\n> Second line.\n\nWhy did it stop?", sentQ)
        let (qs, qrest) = QuotedText.split(sentQ)
        check("a sent message splits back into its quotes and its text", qs == ["Committed before the cut.\nSecond line."] && qrest == "Why did it stop?", "\(qs) | \(qrest)")
        check("a title is what was typed, not the quote", SessionStore.titleFrom(sentQ) == "Why did it stop?" && SessionStore.titleFrom("> Merged. Next step") == "Merged. Next step")
        check("project sites: known sites by project, hosts read", ProjectSite.suggested(for: "Univation-Platform") == "https://theunivation.com"
              && ProjectSite.suggested(for: "/Users/x/founderlike") == "https://founderlike.com" && ProjectSite.suggested(for: "Models Training") == nil
              && ProjectSite.host("dikio.gr") == "dikio.gr" && ProjectSite.host("https://humanlike.co/app") == "humanlike.co")
        // Read from here: a word's place in the text maps to its index in what is read, and seeking goes on from it.
        do {
            let v = FittingTextView(frame: .zero)
            v.readWords = [NSRange(location: 0, length: 5), NSRange(location: 6, length: 5), NSRange(location: 12, length: 3)]
            v.readBase = 40
            check("read from here: a character maps to its spoken word", v.readIndex(at: 7) == 41 && v.readIndex(at: 13) == 42)
            let r = ReadAloud.shared
            r.preview("one two three four five six", key: "seek-test", offsets: ["x": 0], word: 0, sessionId: UUID())
            r.seek(to: 3)
            check("read from here: seeking goes on from that word", r.word == 3 && r.wordBase == 3)
            r.stop()
        }
        // Text marked in an artifact page gets the Add to chat popup.
        do {
            let url = URL(fileURLWithPath: NSTemporaryDirectory() + "cc-select.html")
            try? "<html><body><p id=x>Hello artifact world</p></body></html>".write(to: url, atomically: true, encoding: .utf8)
            let win = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
            win.contentView = NSHostingView(rootView: ArtifactWeb(url: url).frame(width: 600, height: 400))
            win.orderFront(nil)
            func web(_ v: NSView) -> WKWebView? { (v as? WKWebView) ?? v.subviews.lazy.compactMap(web).first }
            var tries = 0
            while tries < 40, (web(win.contentView!)?.isLoading ?? true) { RunLoop.current.run(until: Date().addingTimeInterval(0.1)); tries += 1 }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            web(win.contentView!)?.evaluateJavaScript("var r=document.createRange();r.selectNodeContents(document.getElementById('x'));var s=getSelection();s.removeAllRanges();s.addRange(r);document.dispatchEvent(new MouseEvent('mouseup'))")
            tries = 0
            while tries < 30, !SelectionPopup.shared.visible { RunLoop.current.run(until: Date().addingTimeInterval(0.1)); tries += 1 }
            check("artifact pages: marked text gets Add to chat", SelectionPopup.shared.visible && SelectionPopup.shared.shownText == "Hello artifact world")
            SelectionPopup.shared.hide()
            win.orderOut(nil)
        }
        // File links: relative paths and ":37" are found in the chat's folder, not handed to Finder.
        do {
            let root = NSTemporaryDirectory() + "cc-links-\(UUID().uuidString.prefix(6))"
            try? FileManager.default.createDirectory(atPath: root + "/.git", withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(atPath: root + "/app/src/deep", withIntermediateDirectories: true)
            try? "class Main {}\n".write(toFile: root + "/app/src/deep/MainActivity.java", atomically: true, encoding: .utf8)
            try? "<p>x</p>".write(toFile: root + "/app/index.html", atomically: true, encoding: .utf8)
            let a = FileLinks.resolve("src/deep/MainActivity.java:37", cwd: root + "/app")
            let b = FileLinks.resolve("app/index.html", cwd: root + "/app")             // from the repo's root
            let c = FileLinks.resolve("MainActivity.java:12:4", cwd: root)               // a bare name, found below
            check("file links: relative, repo-root and bare names resolve, with their line",
                  a?.0.hasSuffix("/app/src/deep/MainActivity.java") == true && a?.1 == 37
                  && b?.0.hasSuffix("/app/index.html") == true && c?.1 == 12 && c?.0.hasSuffix("MainActivity.java") == true
                  && FileLinks.resolve("nope/missing.txt", cwd: root) == nil && FileLinks.isText(root + "/app/index.html"))
            // A chat that works in a worktree writes its links from there; the project has files of the same names.
            let tree = root + "/.claude/worktrees/one"
            try? FileManager.default.createDirectory(atPath: tree + "/app", withIntermediateDirectories: true)
            for f in [tree + "/app/index.html", tree + "/app/new.html", tree + "/README.md", root + "/README.md"] { try? "x".write(toFile: f, atomically: true, encoding: .utf8) }
            var call = TItem(kind: .tool), later = TItem(kind: .tool)
            call.toolInput = "{\"command\":\"cd \(tree)/app && ls\\nswift build\"}"
            later.toolInput = "{\"file_path\":\"\(root)/app/index.html\"}"
            let worked = FileLinks.worked(in: [call, TItem(kind: .assistant, text: "Look at [it](app/new.html)."), later], before: "app/new.html")
            check("file links: the folders a chat worked in before it wrote the link", worked == [tree + "/app"], "\(worked)")
            func opens(_ link: String, _ worked: [String]) -> String? { FileLinks.resolve(link, cwd: root, worked: worked)?.0 }
            let opened: [String?] = [opens("app/index.html:3", worked), opens("app/new.html", worked), opens("app/new.html", []), opens("README.md", worked)]
            let meant: [String?] = ["\(tree)/app/index.html", "\(tree)/app/new.html", nil, "\(root)/README.md"]
            check("file links: one from a worktree opens the file there, a bare name the chat's own", opened == meant, "\(opened)")
            try? FileManager.default.removeItem(atPath: root)
        }
        // Back and Forward (an exclusivity crash on 5 Dec 2026): they move through the pages opened.
        do {
            let m = AppModel.shared, was = m.selection
            m.selection = .jobs; m.selection = .accounts; m.selection = .skills
            m.goBack()
            let a = m.selection
            m.goBack()
            let b = m.selection
            m.goForward()
            check("back and forward: they move through the pages without crashing", a == .accounts && b == .jobs && m.selection == .accounts)
            m.selection = was
        }
        // Carousel names, and a full-page picture closing when another chat opens.
        do {
            check("carousel: a picture without a title is named by its file", ArtifactWidgets.fileWords("/x/uika_mobile-30deg.png") == "uika mobile 30deg")
            let m = AppModel.shared, was = m.selection
            m.fullArtifact = ArtifactRef(path: "/tmp/a.png")
            m.selection = .jobs
            check("full page: switching to another chat or page closes it", m.fullArtifact == nil)
            ScreenMiddle.shared.show(UUID(), ScreenSeen(place: .safari, name: "Safari"))
            m.selection = .accounts
            check("screen in the middle: another chat or page closes it", ScreenMiddle.shared.now == nil)
            ScreenMiddle.shared.show(UUID(), ScreenSeen(place: .safari, name: "Safari"), window: UUID())
            m.selection = .jobs
            check("screen in the middle: one in a chat's own window stays", ScreenMiddle.shared.now != nil)
            ScreenMiddle.shared.close()
            m.selection = was
        }
        // Tool lines in words: a command shows its description, a failure a plain reason.
        do {
            var t = TItem(kind: .tool); t.toolName = "Bash"
            t.toolInput = #"{"command":"cd /x && swift build -c release 2>&1 | grep -E error","description":"Rebuild the app"}"#
            check("tool lines: a command shows what it is for", ToolStyle.chipText(t).bold == "Rebuild the app" && ToolStyle.summary(t) == "Rebuild the app"
                  && Activity.describe(t) == "Rebuild the app")
            check("tool lines: failures in plain words", ToolStyle.friendlyError("<tool_use_error>Blocked: sleep 45 followed by: cd /x</tool_use_error>") == "blocked by Claude Code (a long wait)"
                  && ToolStyle.friendlyError("Exit code 2\nmake: *** error") == "it ended with code 2")
        }
        // A side transcript remains visible when the main transcript switches to the simplified layout.
        let mainPane = UUID(), sidePane = UUID()
        check("both visible transcripts simplify on a layout stall",
              LoopBreaker.pendingChats(selection: .session(mainPane), visibleDock: .chat(sidePane), alreadySimplified: []) == [mainPane, sidePane])
        check("a simplified main chat does not mask a newly opened side chat",
              LoopBreaker.pendingChats(selection: .session(mainPane), visibleDock: .chat(sidePane), alreadySimplified: [mainPane]) == [sidePane])
        check("a hidden side chat stays in its original layout",
              LoopBreaker.pendingChats(selection: .session(mainPane), visibleDock: nil, alreadySimplified: [mainPane]).isEmpty)
        // Only a layout that has been at it for 3 s is stuck, not one that waits long for something else.
        var stall = LoopBreaker.Stall()
        /// Asks ten times a second from `from` on, and says after how many seconds it is called stuck.
        func stuck(ping: Double, from: Double, for secs: Double) -> Double? {
            for i in 0...Int(secs * 10) where stall.loops(ping: ping, stalled: from + Double(i) / 10) { return Double(i) / 10 }
            return nil
        }
        check("a layout after a minute's wait for the Mac is not stuck", stuck(ping: 10, from: 60, for: 2.9) == nil)
        check("a layout that goes on asking for over 3 s is", stuck(ping: 10, from: 63, for: 1) != nil)
        check("a ping in between starts it over", stuck(ping: 80, from: 0.1, for: 2.9) == nil && stuck(ping: 80, from: 3.1, for: 1) != nil)
        check("one long wait between two rows is no loop", stuck(ping: 90, from: 0.1, for: 0.5) == nil && stuck(ping: 90, from: 10.6, for: 1) == nil)

        // Measuring a message's height never touches the shown text's layout (the freeze of 5 Dec 2026) and is cached.
        do {
            let v = FittingTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 10))
            v.textContainer?.lineFragmentPadding = 0
            v.textStorage?.setAttributedString(NSAttributedString(string: String(repeating: "word ", count: 400), attributes: [.font: NSFont.systemFont(ofSize: 15)]))
            v.textChanged()
            let before = v.textContainer?.containerSize.width
            let narrow = v.height(for: 200), wide = v.height(for: 800), again = v.height(for: 200)
            check("text height: measured on a scratch copy and cached", narrow > wide && narrow == again && v.textContainer?.containerSize.width == before)
        }
        // Failed API calls: one line updated in place (no empty Thinking rows), stopped after 10 tries, waiting for the network.
        do {
            let r = AgentSession(provider: .claude, title: "Retry test", accountId: "", cwd: "/tmp")
            r.items = [TItem(kind: .user, text: "go")]
            let e = ClaudeEngine(session: r)
            for i in 1...3 { r.append(TItem(kind: .thinking)); e.apiRetry(["attempt": Double(i)]) }
            let notes = r.items.filter { $0.kind == .note }
            check("retries: one line that counts, empty Thinking rows dropped", notes.count == 1 && notes[0].text.contains("try 3 of 10")
                  && !r.items.contains { $0.kind == .thinking })
            for i in 4...10 { r.append(TItem(kind: .thinking)); e.apiRetry(["attempt": Double(i)]) }
            check("retries: after 10 tries it stops and waits for the network", r.netPaused
                  && r.items.filter { $0.kind == .note }.count == 1 && r.items.last?.text.contains("Couldn't reach the API") == true)
            r.append(TItem(kind: .assistant, text: "back"))
            e.apiRetry(["attempt": 1])
            check("retries: a new run of failures after progress starts a new line", r.items.filter { $0.kind == .note }.count == 2)
        }
        // Quit guard: only the ⌘Q key asks; the card arms for a second ⌘Q and Esc or Stay disarms it.
        do {
            let cmdQ = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
                                        characters: "q", charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12)
            let plainQ = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                          characters: "q", charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12)
            check("quit guard: ⌘Q asks, a plain q or a click doesn't", QuitGuard.isCommandQ(cmdQ) && !QuitGuard.isCommandQ(plainQ) && !QuitGuard.isCommandQ(nil))
            // The Greek keyboard: with Command a key says its Latin letter, without it another one (";" on Q, "ψ" on C).
            func greek(_ held: String, _ alone: String, _ code: UInt16) -> NSEvent? {
                NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
                                 characters: held, charactersIgnoringModifiers: alone, isARepeat: false, keyCode: code)
            }
            check("quit guard: ⌘Q asks on a Greek keyboard too", QuitGuard.isCommandQ(greek("q", ";", 12)) && QuitGuard.isCommandQ(greek(";", ";", 12)) && !QuitGuard.isCommandQ(greek("w", "ς", 13)))
            let letters: [String?] = [greek("c", "ψ", 8), greek("ψ", "ψ", 8), greek("v", "ω", 9), greek("χ", "χ", 7)].map { e in e.flatMap { SideKeys.letter($0) } }
            check("keys: ⌘C and ⌘V are themselves on a Greek keyboard too", letters == ["c", "c", "v", nil], "\(letters)")
            QuitGuard.arm()
            let armed = QuitGuard.armed && AppModel.shared.quitConfirm
            QuitGuard.disarm()
            check("quit guard: the card arms for 4 seconds and Stay or Esc disarms it", armed && !QuitGuard.armed && !AppModel.shared.quitConfirm)
        }
        // The two sides of the window have keys of their own (SideKeys.swift).
        do {
            func side(_ m: NSEvent.ModifierFlags, _ code: UInt16, _ c: String?) -> SideKeys.Side? { SideKeys.side(m, keyCode: code, characters: c) }
            check("sides: ⌃B is the left one, ⌃⇧B the right one", side(.control, 11, "b") == .left && side([.control, .shift], 11, "B") == .right)
            check("sides: the keys they had still work", side([.control, .command], 1, "s") == .left && side([.option, .command], 34, "i") == .right)
            check("sides: on a Greek keyboard too", side(.control, 11, "β") == .left && side([.control, .shift], 11, "Β") == .right && side([.option, .command], 34, "ι") == .right)
            check("sides: with Caps Lock on, and by the letter where it lies elsewhere", side([.control, .capsLock], 11, "B") == .left && side(.control, 45, "b") == .left && side(.control, 11, "x") == nil)
            check("sides: a plain b, a page's bold, the browser's, the bug's and bug mode's keys stay what they are", side([], 11, "b") == nil && side(.shift, 11, "B") == nil && side(.command, 11, "b") == nil && side([.command, .shift], 11, "B") == nil
                  && side([.command, .option], 11, "b") == nil && side([.command, .control], 11, "b") == nil && side(.control, 1, "s") == nil)
        }
        // Drafts: what was typed and not sent stays per session, on disk; sending (an empty box) clears it.
        do {
            let ds = DraftStore.shared, a = UUID(), b = UUID()
            ds.set(a, text: "half a thought", quotes: ["> quoted"], images: [])
            ds.set(b, text: "other session", quotes: [], images: [])
            ds.flush(wait: true)
            let saved = (try? JSONDecoder.iso.decode([UUID: DraftStore.Draft].self, from: Data(contentsOf: ds.file))) ?? [:]
            check("drafts: each session keeps its own, written to disk", ds.get(a)?.text == "half a thought" && ds.get(a)?.quotes == ["> quoted"]
                  && ds.get(b)?.text == "other session" && saved[a]?.text == "half a thought")
            ds.set(a, text: "  ", quotes: [], images: [])
            check("drafts: an emptied box (sent) has no draft", ds.get(a) == nil && ds.get(b) != nil)
            ds.set(b, text: "", quotes: [], images: []); ds.flush()
        }
        // Richer tables: media in cells, numbers read for sorting and alignment, wide tables keep readable columns.
        do {
            let m1 = TableMedia.find("[sample](/tmp/a b/x.wav)")
            let m2 = TableMedia.find("`~/Downloads/clip.mp4` take 2")
            let m3 = TableMedia.find("/tmp/shot.png")
            check("tables: audio, video and image paths in a cell become players", m1?.kind == .audio && m1?.path == "/tmp/a b/x.wav"
                  && m2?.kind == .video && m2?.path.hasSuffix("/Downloads/clip.mp4") == true && m2?.rest == "take 2" && m3?.kind == .image
                  && TableMedia.find("see /tmp/notes.txt") == nil && TableMedia.find("someone/16M") == nil)
            check("tables: units count when a column is sorted", TableCard.worth("25 min")! < TableCard.worth("3 h")! && TableCard.worth("4 to 5 h")! > TableCard.worth("55 min")! && TableCard.worth("900 MB")! < TableCard.worth("2 GB")!
                  && TableCard.worth("900K")! < TableCard.worth("1.2M")! && TableCard.number(".426") == 0.426 && TableCard.number("\u{2212}3") == -3 && TableCard.worth("46") == 46)
            check("tables: a sentence that begins with a number isn't a figure", TableCard.figure("1,694 MB") && TableCard.figure("11.2% (own claim)") && !TableCard.figure("3 of the chats that were moved lost their last message"))
            let won = MarkdownTable(header: ["Voice", "Price"], rows: [["A", "==$0.006=="], ["`a == b`", "2"], ["x == y", "3"]], align: [.leading, .leading])
            check("tables: the marks of a winner aren't copied or read aloud", won.csv == "Voice,Price\nA,$0.006\na == b,2\nx == y,3" && MarkdownTable.unmarked("==$0.006==").marked && !MarkdownTable.unmarked("`a == b == c`").marked, won.csv)
            let md = "| Voice | Price |\n|---|---|\n| A | ==$0.006== |", mixed = "Take ==this== one.\n\n" + md + "\n\n```\n| x | ==y== |\n```"
            check("tables: nor by the copy of a whole reply or a selection", AnswerFooter.plainReply(mixed) == mixed.replacingOccurrences(of: "==$0.006==", with: "$0.006")
                  && won.markdownText.contains("| A | $0.006 |") && won.markdownText.contains("x == y"), AnswerFooter.plainReply(mixed))
            func up(_ a: String, _ b: String) -> Bool { (TableCard.worth(a) ?? -1) < (TableCard.worth(b) ?? -2) }
            check("tables: short units count too, and $5m, 7B and 7 B are what they say", up("45s", "5m") && up("5m", "2h") && up("512M", "16G") && up("16G", "2T") && up("$900k", "$5m") && up("7 B", "2 KB") && up("900M", "7B") && up("500 g", "1.2 kg") && up("80 cm", "2 m"))
            check("tables: a winner may hold a = or code, and two comparisons side by side are none", MarkdownTable.unmarked("==CRF=18==") == ("CRF=18", true) && MarkdownTable.unmarked("==`a=1`==").text == "`a=1`"
                  && MarkdownTable.unmarkedTables("| x==1 | y==2 |") == "| x==1 | y==2 |" && MarkdownTable.unmarked("a==b and c==d") == ("a==b and c==d", false) && MarkdownTable.unmarked("==a== ms, ==b==").text == "a ms, b")
            func order(_ cells: [String], up: Bool = true) -> [String] { TableCard.sorted(cells.map { [$0] }, by: 0, ascending: up).map { $0[0] } }
            check("tables: dates, times and versions sort too", order(["2026-12-25", "2026-12-03"]) == ["2026-12-03", "2026-12-25"] && order(["14:40", "14:05"]) == ["14:05", "14:40"]
                  && order(["2.1.9", "2.1.358"], up: false) == ["2.1.358", "2.1.9"] && order(["1 h 20 min", "1 h 5 min"]) == ["1 h 5 min", "1 h 20 min"] && order(["9", "n/a", "10"]) == ["9", "10", "n/a"])
            let labels = "**Impact:** high\n**Fix:** wrap it\nand test it\n\nOne sentence cut\nin two."
            check("notes: short label lines stay lines of their own", MarkdownText.unwrapped(labels) == "**Impact:** high\n**Fix:** wrap it and test it\n\nOne sentence cut in two.", MarkdownText.unwrapped(labels).debugDescription)
            func drawn(_ s: String) -> String { String(MarkdownText.inline(s).characters) }
            let about = ["~75", "about ~0.05 to ~$10 (~2-3x)", "~$5/h", "an /optional part, /variable or /etcetera", "~", "~ 5"]
            check("text: ~75 is about 75 and no folder, and /optional no path", about.allSatisfy { drawn($0) == $0 && MarkdownText.inline($0).runs.allSatisfy { $0.link == nil } }, "\(about.map(drawn))")
            let home = (NSHomeDirectory() as NSString).lastPathComponent + "/"
            check("text: a path is one still", drawn("in ~/ now") == "in " + home + " now" && drawn("in /tmp.") == "in tmp/." && drawn("(~/)") == "(" + home + ")", "\(drawn("in ~/ now")) \(drawn("in /tmp.")) \(drawn("(~/)"))")
            check("tables: from microseconds to trillions", up("0.9 \u{B5}s", "5 ms") && up("1 GiB", "2 TiB") && up("1 billion", "2 trillion") && up("$1 M", "$2 B"))
            let online = "The shop is online:\n\n<artifact kind=\"page\" url=\"https://shop.pages.dev/\" title=\"Shop\"/>"
            check("copy: an online page keeps its link", AnswerFooter.plainReply(online) == "The shop is online:\n\n[Shop](https://shop.pages.dev/)", AnswerFooter.plainReply(online))
            let board = NSPasteboard(name: .init("cc-table-test"))
            won.copy(to: board)
            check("tables: copied as cells, and as text", board.string(forType: .html)?.contains("<td>$0.006</td>") == true && board.string(forType: .tabularText)?.hasPrefix("Voice\tPrice\nA\t$0.006") == true && board.string(forType: .string) == won.csv)
            board.releaseGlobally()
            let three = MarkdownTable(header: ["Model", "What it is good at", "Price per hour"], rows: [["MAI-Transcribe", "Greek and long recordings with several speakers", "$0.36"]], align: [.leading, .leading, .leading])
            check("tables: three columns fit in a side panel", TableCard.columnWidths(three, available: 360, textSize: 17).reduce(0, +) <= 361, "\(TableCard.columnWidths(three, available: 360, textSize: 17))")
            let wordy = MarkdownTable(header: ["Voice", "Delay", "Notes"], rows: [["Astra", "95 to 110 ms", String(repeating: "many words about it ", count: 14)]], align: [.leading, .leading, .leading])
            let alone = TableCard.columnWidths(MarkdownTable(header: ["Delay"], rows: [["95 to 110 ms"]], align: [.leading]), available: 760, textSize: 15)[0]
            check("tables: a number and its unit stay on one line beside a wordy column", abs(TableCard.columnWidths(wordy, available: 760, textSize: 15)[1] - alone) < 1)
            // Every mix of long and short columns: all of it fits, and none is narrower than its longest word.
            let mixes = (0..<40).map { n in MarkdownTable(header: ["Model", "Notes", "Where", "Cost"], rows: [[String(repeating: "word ", count: 1 + n % 7), String(repeating: "longer words ", count: 1 + n % 11), String(repeating: "place ", count: 1 + n % 5), "$\(n)"]], align: Array(repeating: .leading, count: 4)) }
            let least = 4 * 15 * 0.53 + 26.0
            check("tables: shared widths fill the room and none is cut short", mixes.allSatisfy { m in let w = TableCard.columnWidths(m, available: 560, textSize: 15); return w.reduce(0, +) <= 559 && w.allSatisfy { $0 >= least - 1 } })
            check("tables: numbers are read past units, words with numbers are words", TableCard.number("0.07 s") == 0.07
                  && TableCard.number("1,694 MB") == 1694 && TableCard.number("==11.2%== (own claim)") == 11.2 && TableCard.number("~89,600") == 89600
                  && TableCard.number("Greek only") == nil && TableCard.number("Restricted (CC BY-NC 4.0)") == nil && TableCard.blank("n/a"))
            let wide = MarkdownTable(header: ["Model", "Params", "Greek WER", "Emotion control", "Greek gen time", "RTF Greek", "RTF English", "Peak RAM", "Commercial use"],
                                     rows: [["Piper rapunzelina-medium", "[someone/piper-greek](https://huggingface.co/x) 16M", "n/a", "none", "0.07 s", "0.010", "0.011", "378 MB", "Yes"]],
                                     align: Array(repeating: .leading, count: 9))
            let w = TableCard.columnWidths(wide, available: 700, textSize: 15)
            check("tables: a wide table keeps readable columns and scrolls", w.reduce(0, +) > 700 && w[1] >= 12 * 15 * 0.53 + 26 - 0.5 && w[3] >= 12 * 15 * 0.53 + 26 - 0.5)
            // Pictures and films in cells: in their own shape, as wide as the words beside them leave room for.
            func media(_ header: [String], _ row: [String], _ wishes: [Int: CGFloat]) -> [CGFloat] {
                TableCard.columnWidths(MarkdownTable(header: header, rows: [row], align: Array(repeating: .leading, count: header.count)), available: 760, textSize: 15, wishes: wishes)
            }
            let two = media(["Model", "Before", "After"], ["Turbo", "/tmp/a.mp4", "/tmp/b.mp4"], [1: 520, 2: 520]), long = media(["What", "Shot"], [String(repeating: "many words in a row ", count: 20), "/tmp/a.png"], [1: 520])
            check("tables: two films share what the words leave, evenly", abs(two.reduce(0, +) - 758) < 2 && abs(two[1] - two[2]) < 1 && two[1] > 250, "\(two)")
            check("tables: beside long words a picture has its even part, and all fits", abs(long.reduce(0, +) - 758) < 2 && long[1] > 200, "\(long)")
            check("tables: a small picture asks for no more than it is", media(["What", "Icon"], ["x", "/tmp/i.png"], [1: 32])[1] < 170, "")
            let square = NSTemporaryDirectory() + "cc-square.mp4"
            try? Data([1]).write(to: URL(fileURLWithPath: square))
            FileSizes.shared.note(square, FileStamp.of(URL(fileURLWithPath: square)), shape: CGSize(width: 1080, height: 1350))
            let film = TableMedia(kind: .video, path: square, rest: "").size(240)
            check("tables: a film stands in its own shape, not in a box of 16:9", film == CGSize(width: 240, height: 300), "\(film)")
            let lightOnly = URL(fileURLWithPath: NSTemporaryDirectory() + "cc-light.html"), darkAware = URL(fileURLWithPath: NSTemporaryDirectory() + "cc-dark.html")
            try? "<style>body{color:#111}</style>".write(to: lightOnly, atomically: true, encoding: .utf8)
            try? "<meta name=color-scheme content=\"light dark\">".write(to: darkAware, atomically: true, encoding: .utf8)
            check("html cards: a light-only page gets a white page, a dark-aware one stays see-through",
                  !ArtifactWeb.handlesDark(lightOnly) && ArtifactWeb.handlesDark(darkAware))
        }
        // Show in Side Panel: a widget leaves the full page for the panel's artifact tab.
        do {
            let m = AppModel.shared
            let wasTabs = m.dockTabs, wasTab = m.dockTab, wasShown = m.showDock
            let ref = ArtifactRef(path: "/tmp/a.png", title: "Panel test")
            m.fullArtifact = ref
            ArtifactWidgets.showInPanel(ref)
            check("side panel: the widget moves there from the full page", m.fullArtifact == nil && m.dockArtifact?.title == "Panel test"
                  && m.dockTab == .artifact && m.showDock && DockTab(key: DockTab.artifact.key) == nil)
            // Its answers go to the chat it was in, when that is out of memory and another one is open.
            let wasOpen = m.selection, tag = #"kind="choose" files="/tmp/a.png,/tmp/b.png" question="Which \#(UUID().uuidString)?""#
            let from = m.sessions.create(provider: .claude, cwd: "/tmp", title: "Covers"), other = m.sessions.create(provider: .claude, cwd: "/tmp", title: "Other")
            from.items = [TItem(kind: .user, text: "Covers"), TItem(kind: .assistant, text: "Two:\n<artifact \(tag)/>")]
            other.items = [TItem(kind: .user, text: "Hi")]
            m.sessions.saveNow(all: true); m.sessions.flushSaves()
            m.selection = .session(from.id)
            let choose = ArtifactRef(path: "/tmp/a.png", widget: .choose, paths: ["/tmp/a.png", "/tmp/b.png"], source: tag)
            ArtifactWidgets.showInPanel(choose)
            m.selection = .session(other.id)
            from.unloadRows()
            check("side panel: a widget's answer goes to its own chat, not the open one", ArtifactWidgets.owner(of: choose) === from, ArtifactWidgets.owner(of: choose)?.title ?? "-")
            m.sessions.delete(from)
            check("side panel: with that chat gone, to none", ArtifactWidgets.owner(of: choose) == nil && ArtifactWidgets.owner(of: ArtifactRef(path: "/tmp/a.png")) === other, "")
            m.selection = wasOpen
            m.sessions.delete(other)
            m.closeDockTab(.artifact); m.dockArtifact = nil
            (m.dockTabs, m.dockTab, m.showDock) = ([.files, .tasks], .files, true)
            m.closeDockTab(.files)
            check("side panel: a tab closed with another left keeps it open", m.showDock && m.dockTabs == [.tasks] && m.dockTab == .tasks, "")
            m.closeDockTab(.tasks)
            check("side panel: its only tab closed closes it", !m.showDock && m.dockTabs.isEmpty, "\(m.showDock)")
            m.dockTabs = wasTabs; m.dockTab = wasTab; m.showDock = wasShown
        }
        // Diagnostics: a heartbeat left by a dead run is logged as a kill; a quit removes it; a frozen main thread is sampled.
        do {
            try? FileManager.default.removeItem(at: Diagnostics.log)
            let dead = Diagnostics.Run(pid: 99999, started: Date().addingTimeInterval(-600), beat: Date().addingTimeInterval(-30), version: "test")
            try? JSONEncoder.iso.encode(dead).write(to: Diagnostics.runFile)
            Diagnostics.checkLastRun()
            Diagnostics.flush()
            let logged = (try? String(contentsOf: Diagnostics.log, encoding: .utf8)) ?? ""
            check("diagnostics: a run that never quit is written down", logged.contains("pid 99999") && logged.contains("ended without quitting")
                  && !FileManager.default.fileExists(atPath: Diagnostics.runFile.path))
            try? Data("{}".utf8).write(to: Diagnostics.runFile)
            Diagnostics.cleanExit("quit")
            check("diagnostics: quitting leaves no heartbeat behind", !FileManager.default.fileExists(atPath: Diagnostics.runFile.path))
            Diagnostics.termSender = getpid()
            check("diagnostics: a SIGTERM's sender is named", Diagnostics.senderName().contains("CoworkerCode"))
            Diagnostics.termSender = 0
            Diagnostics.start(watchOnly: true)
            Thread.sleep(forTimeInterval: 6.5)      // the main thread frozen on purpose
            // sample(1) takes 3 s and then writes a report of a few megabytes: on a busy Mac (load 11, 8 Dec 2026)
            // that ran past 12 s, and the check failed though the report was there. At a load of 170 (26 Dec 2026) 30 s weren't enough.
            let deadline = Date().addingTimeInterval(120)
            var sampled = false
            while Date() < deadline {
                let files = (try? FileManager.default.contentsOfDirectory(atPath: Diagnostics.hangs.path)) ?? []
                if files.contains(where: { ((try? String(contentsOf: Diagnostics.hangs.appendingPathComponent($0), encoding: .utf8)) ?? "").contains("Call graph") }) { sampled = true; break }
                RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            }
            check("diagnostics: a frozen main thread is sampled to hangs/", sampled)
        }
        // ⌘Return queue (Queue.swift): held while it works, all together after it, paused by a failure or a stop.
        do {
            let st = AppModel.shared.sessions
            let q = AgentSession(provider: .claude, title: "Queue test", accountId: "", cwd: "/tmp")
            q.state = .running
            st.enqueue(q, "first"); st.enqueue(q, "second"); st.enqueue(q, "third")
            st.moveQueuedUp(q, q.upNext[2].id)
            check("queue: held in order, and moving one up reorders", q.upNext.map(\.text) == ["first", "third", "second"])
            st.moveQueuedDown(q, q.upNext[0].id)
            check("queue: moving one down reorders", q.upNext.map(\.text) == ["third", "first", "second"])
            func m(_ t: String, _ pics: [String] = []) -> QueuedMessage { QueuedMessage(text: t, images: pics) }
            func when(_ i: Int, _ l: [QueuedMessage], paused: Bool = false) -> String { UpNextList.when(i, of: l, busy: true, paused: paused) }
            check("queue: a line says when it goes, and that the others go with it", when(1, q.upNext) == "Sends after this turn, together with the others."
                  && when(0, q.upNext, paused: true) == "Sends once you resume, together with the others." && when(0, [m("one")]) == "Sends after this turn.", when(1, q.upNext))
            let mixed = [m("a"), m("b"), m("/compact keep the plan"), m("c")]
            check("queue: a command goes alone, and what stands behind it after that", (0..<4).map { QueuedMessage.together(Array(mixed.dropFirst($0))) } == [2, 1, 1, 1] && QueuedMessage.together([]) == 0
                  && when(3, mixed) == "Sends after the command above it.", when(3, mixed))
            check("queue: a path is no command", ["/clear", " /humanlike:deploy now", "/loop\n5m"].allSatisfy { m($0).isCommand } && !["/Users/me/a.txt is wrong", "/ or not", "/tmp/x", "see /clear", ""].contains { m($0).isCommand })
            let all = QueuedMessage.joined([m("fix this", ["/1.png"]), m("and the docs"), m("", ["/2.png", "/3.png"])]), alone = m("as it is", ["/1.png"])
            check("queue: together, each message names its own pictures", all.text == "fix this (picture 1)\n\nand the docs\n\n(pictures 2 and 3)" && all.images == ["/1.png", "/2.png", "/3.png"] && QueuedMessage.joined([alone]) == alone, all.text)
            st.moveQueuedUp(q, q.upNext[1].id)
            st.updateQueued(q, q.upNext[0].id, "  first, edited  ")
            check("queue: a line edited in place keeps its place", q.upNext[0].text == "first, edited" && q.upNext.count == 3)
            st.updateQueued(q, q.upNext[0].id, "first")
            st.sendNextQueued(q)
            check("queue: nothing goes out while the turn runs", q.upNext.count == 3)
            q.state = .failed("boom")
            st.upNextAfterTurn(q)
            check("queue: a failed turn pauses it", q.upNextPaused && q.upNext.count == 3)
            st.removeQueued(q, q.upNext[1].id)
            let back = AgentSession(record: q.record)
            check("queue: saved with the session, paused state too", back.upNext.map(\.text) == ["first", "second"] && back.upNextPaused)
            st.removeQueued(q, q.upNext[0].id); st.removeQueued(q, q.upNext[0].id)
            check("queue: emptying it clears the pause", q.upNext.isEmpty && !q.upNextPaused)
            // Its pictures are part of it: an emptied line kept them, or went and took them along.
            st.enqueue(q, "look", images: ["/1.png", "/2.png"])
            let id = q.upNext[0].id
            st.updateQueued(q, id, " ")
            let kept = q.upNext.first
            st.removeQueuedPicture(q, id, "/1.png")
            let one = q.upNext.first?.images
            st.removeQueuedPicture(q, id, "/2.png")
            check("queue: a message can be only pictures, and goes with the last one", kept?.text == "" && kept?.line == "2 pictures" && one == ["/2.png"] && q.upNext.isEmpty, "\(String(describing: kept))")
        }
        // Short names (Names.swift): the model's answer is read and trimmed to 3 words; without a model, filler goes.
        let named = SessionNamer.parse("Sure: {\"1\": \"Pharos email\", \"2\": \"“Jobs triggers and waits.”\"}")
        check("short names: the model's JSON is read", named?["1"] == "Pharos email" && named?["2"] != nil)
        check("short names: at most 3 words, no quotes or end dot", SessionNamer.clean(named?["2"] ?? "") == "Jobs triggers and")
        check("short names: the fallback drops filler words", SessionNamer.fallback("I want you to research, if possible, the newest MAI transcribe models") == "Newest MAI transcribe"
              && SessionNamer.fallback("Check if via my Cloudflare API key we can deploy") == "Cloudflare API key")
        check("short names: the prompt asks for 1 to 3 words and carries the message", SessionNamer.prompt([(id: "1", ask: "Draft the kickoff email", title: "Draft the kickoff email")]).contains("1 to 3 words")
              && SessionNamer.prompt([(id: "1", ask: "Draft the kickoff email", title: "x")]).contains("Draft the kickoff email"))
        do {
            let r = AgentSession(provider: .claude, title: "Draft the kickoff email for Alex", accountId: "", cwd: "/tmp")
            r.items = [TItem(kind: .user, text: "Draft the kickoff email for Alex")]
            let mine = AgentSession(provider: .claude, title: "My name", accountId: "", cwd: "/tmp"); mine.items = r.items; mine.titleBy = "user"
            let given = AgentSession(provider: .claude, title: "Branding", accountId: "", cwd: "/tmp"); given.items = r.items
            let run = AgentSession(provider: .claude, title: "Unsubscribe sweep · 09:00", accountId: "", cwd: "/tmp"); run.items = r.items
            check("short names: a typed title wants a name, a renamed one and old job runs never",
                  SessionNamer.wants(r) && !SessionNamer.wants(mine) && !SessionNamer.wants(run))
            check("short names: a short title an agent gave is kept", SessionNamer.alreadyShort(given) && !SessionNamer.alreadyShort(r))
            // A first message that says nothing (a link): the model wrote "Untitled", and that was its name for good.
            check("short names: a word that says there is none isn't one", ["Untitled", "Unclear input", "Session continuation.", "Image", "\"No title\"", ""].allSatisfy { SessionNamer.clean($0) == nil }
                  && SessionNamer.clean("Image compression") == "Image compression" && SessionNamer.clean("Chat export") == "Chat export")
            let none = AgentSession(provider: .claude, title: "Unclear input", accountId: "", cwd: "/tmp"); none.titleBy = "ai"
            none.items = [TItem(kind: .user, text: "https://example.com")]
            let mail = AgentSession(provider: .claude, title: "Pharos email", accountId: "", cwd: "/tmp"); mail.items = r.items; mail.titleBy = "ai"
            check("short names: a chat called that wants a name again, one with a name doesn't", SessionNamer.wants(none) && !SessionNamer.alreadyShort(none) && !SessionNamer.wants(mail))
            let link = SessionNamer.later(none)
            none.items.append(TItem(kind: .user, text: "Compare the two voices"))
            let wrote = SessionNamer.later(none)
            none.goal = Goal(text: "The voices are compared")
            check("short names: what you wrote last helps to name it, and its goal more", link == nil && wrote == "Compare the two voices" && SessionNamer.later(none) == "The voices are compared"
                  && SessionNamer.prompt([(id: "1", ask: "https://example.com", title: "")], later: ["1": "The voices are compared"]).contains("\"later\":\"The voices are compared\""))
            mine.title = "Renamed"
            let back = AgentSession(record: mine.record)
            check("short names: who named it is saved", back.titleBy == "user" && back.title == "Renamed")
        }
        // Link marks: providers from real MX answers (4 Dec 2026), inbox links, icon choice, words unchanged.
        check("MX answers read lowest preference first", LinkMeta.parseMX("10 alt1.aspmx.l.google.com.\n1 smtp.google.com.\n") == ["smtp.google.com", "alt1.aspmx.l.google.com"])
        check("mail providers come from MX hosts",
              MailProvider.from(mx: ["smtp.google.com"], domain: "humanlike.co") == .googleWorkspace
              && MailProvider.from(mx: ["gmail-smtp-in.l.google.com"], domain: "gmail.com") == .gmail
              && MailProvider.from(mx: ["github-com.mail.protection.outlook.com"], domain: "github.com") == .microsoft365
              && MailProvider.from(mx: ["outlook-com.olc.protection.outlook.com"], domain: "outlook.com") == .outlook
              && MailProvider.from(mx: ["mail.protonmail.ch"], domain: "proton.me") == .proton
              && MailProvider.from(mx: ["mta6.am0.yahoodns.net"], domain: "yahoo.com") == .yahoo
              && MailProvider.from(mx: [], domain: "example.invalid") == .none)
        check("a Google address opens its own inbox", MailProvider.googleWorkspace.inboxURL(for: "you@example.com")?.absoluteString == "https://mail.google.com/mail/u/?authuser=you@example.com")
        check("the icon nearest 32 px is tried first",
              LinkMeta.iconLinks(in: #"<link rel="apple-touch-icon" href="/a.png"><link rel="icon" sizes="32x32" href="/i32.png"><link rel="icon" href="/logo.svg">"#).first == "/i32.png")
        let lkBlocks = MarkdownText.blocks("Searched you@example.com and https://humanlike.co/app for it.")
        let (lkText, lkWords) = SelectableBlocks.build(lkBlocks, size: 15)
        let lkSpoken = lkBlocks.reduce(0) { $0 + ReadAloud.wordRanges(MarkdownText.drawn($1)).count }
        var lkLinks = 0
        lkText.enumerateAttribute(.link, in: NSRange(location: 0, length: lkText.length)) { v, _, _ in if v != nil { lkLinks += 1 } }
        check("addresses and links get a mark and a link, and the words stay the same", lkWords.count == lkSpoken && lkLinks >= 2 && lkText.string.contains("\u{FFFC}"), "\(lkWords.count) vs \(lkSpoken), links \(lkLinks)")
        // A link's icon stays on the line of its words, and what is copied or quoted is the words, with the address for a quote.
        do {
            let s = lkText.string as NSString, icons = (0..<s.length).filter { s.character(at: $0) == 0xFFFC }
            // What holds it has a font, or the line would get another height.
            let held = icons.filter { i in i + 2 < s.length && s.character(at: i + 1) == 0x2060 && lkText.attribute(.font, at: i + 1, effectiveRange: nil) is NSFont }
            check("a link's icon is held to its first word", icons.count == 2 && held == icons, "\(icons) \(held)")
            let v = FittingTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 40)), board = NSPasteboard(name: NSPasteboard.Name("co.humanlike.coworker-code.test-\(UUID().uuidString.prefix(6))"))
            func shows(_ t: NSAttributedString) { v.textStorage?.setAttributedString(t); v.setSelectedRange(NSRange(location: 0, length: t.length)) }
            shows(lkText)
            let wrote = v.writeSelection(to: board, types: v.writablePasteboardTypes), copied = board.string(forType: .string) ?? "nothing"
            board.releaseGlobally()
            check("copied text is the words alone, without the place of an icon", wrote && copied == "Searched you@example.com and https://humanlike.co/app for it." && SelectionPopup.selection(of: v) == copied, copied.debugDescription)
            check("a quote leaves an address as it stands", SelectionPopup.quotable(v) == copied, "\(SelectionPopup.quotable(v) ?? "nil")")
            shows(SelectableBlocks.build(MarkdownText.blocks("See [the plan](https://example.com/plan) first."), size: 15, asks: false).0)
            let quote = SelectionPopup.quotable(v) ?? "nil"
            check("a quote says which page a link goes to", quote == "See [the plan](https://example.com/plan) first." && SelectionPopup.selection(of: v) == "See the plan first.", quote)
            let file = SelectionPopup.linked("notes.md", URL(fileURLWithPath: "/tmp/my notes.md"))
            check("a quoted file link has its path, and its card shows the words alone", file == "[notes.md](</tmp/my notes.md>)" && QuoteCard.shown(quote) == "See the plan first." && QuoteCard.shown("In \(file), line 3 [x]") == "In notes.md, line 3 [x]", file)
        }
        // Inline artifact widgets (compare, carousel, screens, shorts, choose): their tag parsing.
        for (name, ok) in ArtifactWidgets.selfChecks() { check(name, ok) }
        // Paths show as short linked names; Codex models a ChatGPT sign-in refused are recognized.
        let chipFolder = "/tmp/cc-chips-\(ProcessInfo.processInfo.processIdentifier)"
        try? FileManager.default.createDirectory(atPath: chipFolder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: chipFolder + "/CLAUDE.md", contents: nil)
        let chipped = MarkdownText.fileChips(AttributedString("Read \(chipFolder)/CLAUDE.md and /tmp now."))
        try? FileManager.default.removeItem(atPath: chipFolder)
        let chipText = String(chipped.characters)
        var chipLinks: [URL] = []
        for run in chipped.runs { if let l = run.link { chipLinks.append(l) } }
        check("a full path reads as its name, linked to the file", chipText == "Read CLAUDE.md and tmp/ now." && chipLinks.count == 2 && chipLinks.allSatisfy(\.isFileURL), chipText)
        check("a path that isn't there stays as written", String(MarkdownText.fileChips(AttributedString("See /Users/nobody/nothing.txt")).characters) == "See /Users/nobody/nothing.txt")
        check("Codex's refusal of a model is recognized", CodexEngine.isUnsupportedModel("The 'gpt-6.2-astra' model is not supported when using Codex with a ChatGPT account.") && !CodexEngine.isUnsupportedModel("rate limited"))
        // Tasks: grouping, sub-tasks under their parent, filters, search.
        let tk = [LinearIssue(id: "THE-1", title: "Launch", status: "In Progress", statusType: "started", priority: 2, labels: ["Bug"]),
                  LinearIssue(id: "THE-2", title: "Write copy", status: "Todo", statusType: "unstarted", priority: 3, parentId: "THE-1"),
                  LinearIssue(id: "THE-3", title: "Renew domain", status: "Backlog", statusType: "backlog", priority: 1, assignee: "Alex Doe")]
        var tv = TaskView()
        tv.group = .status
        let bySt = tv.groups(tk)
        check("tasks group by status, in progress first, sub-tasks under their parent",
              bySt.map(\.title) == ["In Progress", "Backlog"] && bySt[0].tasks.map(\.id) == ["THE-1"] && bySt[0].tasks[0].kids.map(\.id) == ["THE-2"], "\(bySt)")
        tv.group = .priority
        check("tasks group by priority", tv.groups(tk).map(\.title) == ["Urgent", "High"])
        tv.group = .none; tv.show = .urgent; tv.subtasks = false
        check("the urgent filter keeps urgent and high, in progress first", tv.groups(tk)[0].tasks.map(\.id) == ["THE-1", "THE-3"])
        tv.show = .all
        check("search finds by title, id or label", tv.groups(tk, query: "bug")[0].tasks.map(\.id) == ["THE-1"] && tv.groups(tk, query: "THE-3")[0].tasks.count == 1)
        WindowTests.unitChecks { check($0, $1, $2) }
        BoxTests.unitChecks { check($0, $1, $2) }
        ChatTagTests.unitChecks { check($0, $1, $2) }
        LiveWords.unitChecks { check($0, $1, $2) }
        WorkAsideTests.unitChecks { check($0, $1, $2) }
        ShiftKeyTests.unitChecks { check($0, $1, $2) }
        BranchTests.unitChecks { check($0, $1, $2) }
        DockIcon.unitChecks { check($0, $1, $2) }
        Brand.unitChecks { check($0, $1, $2) }
        LiveMarkTests.unitChecks { check($0, $1, $2) }
        CloudMarkTests.unitChecks { check($0, $1, $2) }
        GPURunTests.unitChecks { check($0, $1, $2) }
        // An email draft widget needs no file; its parts come from the tag.
        // Remote desktops: a desktop tag is a live widget, and noVNC links in a reply are found (plain links aren't).
        do {
            let dp = Artifacts.pieces(#"Ready. <artifact kind="desktop" url="https://vm.example.com:6080/vnc.html?autoconnect=1" title="Linux VM"/>"#)
            let dref: ArtifactRef? = dp.compactMap { if case .file(_, let r) = $0 { return r }; return nil }.first
            check("desktop: the tag is a live remote desktop widget", dref?.widget == .desktop && dref?.options["url"]?.hasSuffix("autoconnect=1") == true && dref?.name == "Linux VM")
            let found = RemoteDesktop.links(in: "Open https://box.example.com/vnc.html?resize=remote and http://10.0.0.5:6080/ but not https://humanlike.co/app")
            check("desktop: noVNC links in a reply are embedded, other links aren't", found.count == 2 && !found.contains { $0.contains("humanlike.co") })
        }
        let em = Artifacts.pieces(#"Drafted. <artifact kind="email" from="you@example.com" to="alex@example.com" subject="GPU time" body="Hi Alex,\nHow long?" status="draft"/>"#)
        let emRef: ArtifactRef? = em.compactMap { if case .file(_, let r) = $0 { return r }; return nil }.first
        check("an email tag becomes an email card without a file",
              emRef?.widget == .email && emRef?.name == "GPU time" && emRef.map(EmailWidget.body) == "Hi Alex,\nHow long?" && emRef?.place == "Draft · to alex@example.com",
              "\(String(describing: emRef?.widget)) \(emRef?.name ?? "") \(emRef?.place ?? "")")
        // Quotes in answers are one block, read without their marks.
        let qb = MarkdownText.blocks("Drafted:\n\n> Hi Alex,\n>\n> **1. GPUs.** Two please.\n\nDone.")
        check("a markdown quote is one block without its > marks",
              qb == [.para("Drafted:"), .quote("Hi Alex,\n\n**1. GPUs.** Two please."), .para("Done.")]
              && ReadAloud.speakable("> Hi **Alex**") == "Hi Alex", "\(qb)")
        // A tag written as code is an example: it stays text.
        let codeTag = Artifacts.pieces("Use `<artifact kind=\"email\" to=\"a@b.c\" subject=\"X\"/>` like this.\n```\n<artifact path=\"/tmp/x.png\"/>\n```")
        check("an artifact tag inside code stays as text", codeTag.count == 1 && { if case .text = codeTag[0] { return true }; return false }())
        check("a reply asking leave to go on gets a Yes", NextSteps.asksToGoOn("Found it. Want me to fix it?") && !NextSteps.asksToGoOn("Which one did you mean?"))
        check("the footer's time reads as seconds and minutes", AnswerFooter.time({ var r = TItem(kind: .result); r.meta["duration"] = "65"; return r }()) == "1m 5s")
        var one = TItem(kind: .result); one.meta["turns"] = "1"; one.meta["cost"] = "0.38"
        let fs = AgentSession(provider: .claude, title: "f", accountId: "", cwd: "/tmp")
        let a1 = TItem(kind: .assistant, text: "Looking."), a2 = TItem(kind: .assistant, text: "Fixed <suggest>Ship it</suggest>")
        fs.items = [TItem(kind: .user, text: "old"), TItem(kind: .assistant, text: "old reply"), TItem(kind: .result), TItem(kind: .user, text: "fix"), a1, TItem(kind: .tool), a2, one]
        let detail = AnswerFooter.detail(one, in: fs)
        check("the footer's tooltip says 1 turn, the tool calls and the cost", detail.hasPrefix("1 turn · 1 tool call · $0.38 · finished"), detail)
        check("the footer acts on this turn's replies only", AnswerFooter.replies(before: one, in: fs).map(\.id) == [a1.id, a2.id])
        check("copy leaves out the tags", AnswerFooter.plainReply(a2.text) == "Fixed Ship it")
        let spoken = ReadAloud.speakable("## Plan\n\nRun **this** now.\n\n```\nrm -rf x\n```\n<artifact path=\"/tmp/a.png\"/>\nThen done.\n<suggest>Ship it</suggest>")
        check("read aloud reads the text as drawn: no code, tags or markdown", spoken == "Plan\n\nRun this now.\n\nThen done.", spoken.debugDescription)
        let marked = MarkdownText.marked(MarkdownText.attributed("Hello **big** world"), word: 2)
        let hit = marked.runs.first { $0.backgroundColor != nil }.map { String(marked[$0.range].characters) }
        check("the word being read is marked", hit == "world", hit ?? "none")
        let mdPieces = MarkdownText.laidOut(MarkdownText.segments("one two\n```\ncode here\n```\nthree"))
        let pieceStarts = mdPieces.compactMap { p -> Int? in if case .blocks(_, let at) = p { return at }; return nil }
        check("words are counted past code blocks", pieceStarts == [0, 2])
        // Lists are blocks: an item's wrapped lines hang under its text, numbered items keep their number.
        let lb = MarkdownText.blocks("It's this:\n\n1. **What it is:** a work account.\n2. How it works: verified\n   continued line\n- a bullet\n  - nested\n\n## Next\nDone.")
        check("lists, nesting, continuations and headings read as blocks",
              lb == [.para("It's this:"), .number("1.", "**What it is:** a work account.", 0), .number("2.", "How it works: verified\ncontinued line", 0),
                     .bullet("a bullet", 0), .bullet("nested", 1), .heading("Next", 2), .para("Done.")], "\(lb)")
        // The lines of a .md file are often wrapped by hand: a single new line there is a space, in a reply it is a new line.
        do {
            let file = "# Plan\nA sentence that goes on\nto the next line.\nHard  \nbreak\\\nhere\n\n- an item that\n  goes on\n- two\n\n> said by\n> someone\n\n"
            let kept = "| a | b |\n|---|---|\n| 1 | 2 |\n\n```\none\ntwo\n```\n\n    code\n    more\n\nTitle\n====="
            let want = "# Plan\nA sentence that goes on to the next line. Hard  \nbreak\\\nhere\n\n- an item that goes on\n- two\n\n> said by someone\n\n"
            let got = MarkdownText.unwrapped(file + kept)
            check(".md files: wrapped lines are one paragraph; meant breaks, tables and code stay", got == want + kept, got.debugDescription)
            check(".md files: a reply's new lines stay", MarkdownText.blocks("one\ntwo") == [.para("one\ntwo")])
        }
        check("read aloud speaks a numbered item's number and its words",
              ReadAloud.speakable("1. **First** thing\n2. Second") == "1. First thing\n2. Second", ReadAloud.speakable("1. **First** thing\n2. Second").debugDescription)
        let marks = MicrosoftVoice.marks([
            ["Type": "WordBoundary", "Data": ["Offset": 1_000_000, "text": ["Text": "Hello"]]],
            ["Type": "WordBoundary", "Data": ["Offset": 6_000_000, "text": ["Text": "world"]]],
            ["Type": "WordBoundary", "Data": ["Offset": 9_000_000, "text": ["Text": "."]]],
        ], text: "•  Hello, world.")
        check("Microsoft's word marks map to the words drawn", marks == [SpeechMark(ms: 100, word: 1), SpeechMark(ms: 600, word: 2)], "\(marks)")
        let long = Array(repeating: "Word.", count: 300).joined(separator: " ")
        let chunks = MicrosoftVoice.chunks(long)
        check("long answers go in pieces that keep every word", chunks.allSatisfy { $0.count <= 420 } && chunks.joined(separator: " ") == long, "\(chunks.count) pieces")
        check("Greek is read by a Greek voice", MicrosoftVoice.voice(for: "Καλημέρα σας") == "el-GR-AthinaNeural")

        // Pull requests on session rows.
        let merged = PRInfo.parse(#"[{"isDraft":false,"number":168,"state":"MERGED","title":"Release","url":"https://github.com/o/r/pull/168"}]"#)
        check("a merged pull request is purple with the merge icon", merged?.number == 168 && merged?.look == .merged && merged?.symbol == "arrow.triangle.merge")
        check("an open one is green, a draft gray, none is nothing",
              PRInfo.parse(#"[{"isDraft":false,"number":2,"state":"OPEN","title":"t","url":"u"}]"#)?.look == .open
              && PRInfo.parse(#"[{"isDraft":true,"number":3,"state":"OPEN","title":"t","url":"u"}]"#)?.look == .draft
              && PRInfo.parse("[]") == nil)

        // Tool calls as connected chips.
        func mk(_ name: String, _ input: String = "{}", status: String = "done", error: Bool = false) -> TItem {
            var t = TItem(kind: .tool); t.toolName = name; t.toolInput = input; t.status = status; t.isError = error; return t
        }
        let crm = [mk("ToolSearch", #"{"query":"select:a,b,c"}"#), mk("mcp__humanlike__crm_list_tasks_due_soon"), mk("mcp__humanlike__crm_get_fields")]
        check("CRM calls fold into one line, ToolSearch not counted", ToolStyle.groupSummary(crm) == "Used the CRM twice", ToolStyle.groupSummary(crm))
        let mixed = [mk("Bash", #"{"command":"git status"}"#), mk("Bash"), mk("Bash"), mk("Grep"), mk("Read"), mk("Read"), mk("Edit"), mk("Edit")]
        check("a mixed run reads as one sentence", ToolStyle.groupSummary(mixed) == "Ran 3 commands, searched once, read 2 files and edited 2 files", ToolStyle.groupSummary(mixed))
        check("failures are counted on the line", ToolStyle.groupSummary(crm + [mk("mcp__humanlike__crm_search_records", status: "failed", error: true)]) == "Used the CRM 3 times · 1 didn't work")
        check("a running call leads the line", ToolStyle.groupSummary([mk("Read"), mk("Bash", #"{"command":"swift build"}"#, status: "running")]) == "Running swift build")
        let chip = ToolStyle.chipText(mk("mcp__humanlike__crm_list_tasks_due_soon"))
        check("an MCP chip drops the server and the verb", chip.lead == "CRM · " && chip.bold == "tasks due soon", "\(chip)")
        check("a file chip shows the file name only", ToolStyle.chipText(mk("Read", #"{"file_path":"/a/b/SessionView.swift"}"#)).bold == "SessionView.swift")
        check("ToolSearch's chip counts the tools it loaded", ToolStyle.chipText(crm[0]).bold == "3 tools")
        check("an MCP server's own verb tool keeps the server name", ToolStyle.mcpParts("mcp__coworker-code__start_session").map { $0.group + "|" + $0.rest } == AppInfo.name + "|start session"
              && ToolStyle.mcpParts("mcp__humanlike__crm_search_records")?.rest == "search records")
        let think = TItem(kind: .thinking, text: "hmm"), okReply = TItem(kind: .assistant, text: "ok")
        let sub = { () -> TItem in var t = mk("mcp__coworker-code__start_session"); t.toolOutput = "Started “x”. Id: \(UUID().uuidString)"; return t }()
        let rows = TranscriptRow.rows([TItem(kind: .user, text: "go"), crm[1], think, crm[2], think, okReply, sub, mk("Bash")])
        let rowShape = rows.map { r -> String in if case .tools(let l) = r { return "tools\(l.count)" }; if case .item(let i) = r { return i.kind.rawValue }; return "" }
        check("calls and the thinking between them group; a sub-session keeps its card", rowShape == ["user", "tools3", "thinking", "assistant", "tool", "tools1"], "\(rowShape)")
        // You wrote while it worked, and its answer came as a short thought: that one stands in the chat, no other does.
        do {
            let s = AgentSession(provider: .claude, title: "Midway", accountId: "", cwd: "/tmp"), e = ClaudeEngine(session: s)
            func says(_ id: String, _ kind: String, _ text: String) { e.replay("{\"type\":\"assistant\",\"message\":{\"id\":\"\(id)\",\"content\":[{\"type\":\"\(kind)\",\"\(kind)\":\"\(text)\"}]}}") }
            func reads(_ id: String) {
                var it = TItem(kind: .user, text: "And the docs?"); it.meta = ["msg": id, "queued": "1"]
                s.append(it)
                e.replay("{\"type\":\"user\",\"uuid\":\"\(id)\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"And the docs?\"}]}}")
            }
            says("a", "thinking", "Before you wrote.")
            reads("m1")
            says("b", "thinking", String(repeating: "long ", count: 130)); says("c", "thinking", "The docs come next."); says("d", "thinking", "Now the code.")
            reads("m2")
            says("e", "text", "They are done."); says("f", "thinking", "On with it.")
            let shown = s.items.filter(\.answersYou)
            check("written midway: the short thought after it is read is its answer, not one before it, a long one or one after an answer in words", shown.map(\.text) == ["The docs come next."] && s.items.count == 8, "\(shown.map(\.text)) of \(s.items.count)")
            let around = shown.first.map { TranscriptRow.rows([crm[1], $0, crm[2], think, mk("Bash")]) } ?? []
            check("written midway: that answer isn't folded with the calls around it", around.count == 3 && { if case .item(let i) = around[1] { return i.answersYou }; return false }(), "\(around.count)")
        }

        // Pictures in the chat.
        let big = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3000, pixelsHigh: 1200, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: big)
        NSGradient(starting: .systemBlue, ending: .systemOrange)?.draw(in: NSRect(x: 0, y: 0, width: 3000, height: 1200), angle: 30)
        NSGraphicsContext.restoreGraphicsState()
        let pngData = big.representation(using: .png, properties: [:])!
        let saved = Attachments.save(pngData)
        let savedRep = saved.flatMap { NSImageRep(contentsOfFile: $0) }
        check("a pasted picture is saved at most 2000 px a side, under the API's size limit",
              savedRep?.pixelsWide == 2000 && savedRep?.pixelsHigh == 800
              && (saved.flatMap { try? FileManager.default.attributesOfItem(atPath: $0)[.size] as? Int } ?? .max) <= Attachments.maxBytes,
              "\(saved ?? "nothing saved") \(savedRep?.pixelsWide ?? 0)x\(savedRep?.pixelsHigh ?? 0)")
        let pb = NSPasteboard(name: NSPasteboard.Name("co.humanlike.coworker-code.test-\(UUID().uuidString.prefix(6))"))
        pb.clearContents(); pb.setData(pngData, forType: .png)
        let onlyImage = Attachments.hasImage(pb)
        pb.clearContents(); pb.setString("Some copied paragraph of text", forType: .string); pb.setData(pngData, forType: .tiff)
        let textWithPicture = Attachments.hasImage(pb)
        pb.clearContents(); pb.setString("https://example.com/a.png", forType: .string); pb.setData(pngData, forType: .png)
        let copyImage = Attachments.hasImage(pb)
        check("a paste is a picture for image data and a browser's Copy Image, text for text that carries a picture of itself",
              onlyImage && !textWithPicture && copyImage, "\(onlyImage) \(textWithPicture) \(copyImage)")
        if let saved {
            pb.clearContents(); pb.writeObjects([URL(fileURLWithPath: saved) as NSURL])
            let took = Attachments.take(pb)
            check("a copied image file pastes as a picture", Attachments.hasImage(pb) && took.count == 1 && took[0] != saved, "\(took)")
            let blocks = ClaudeEngine.content("What is this?", images: [saved])
            let src = blocks.first?["source"] as? [String: Any]
            check("Claude gets the picture as an image block before the text",
                  blocks.count == 2 && blocks[0]["type"] as? String == "image" && src?["media_type"] as? String == Attachments.media(saved)
                  && ((src?["data"] as? String)?.count ?? 0) > 1000 && blocks[1]["text"] as? String == "What is this?")
            check("a picture alone is sent without an empty text block",
                  ClaudeEngine.content("", images: [saved]).count == 1 && ClaudeEngine.content("hi", images: []).first?["text"] as? String == "hi")
            let input = CodexEngine.input("Look", images: [saved])
            check("Codex gets the picture as a local image", input.count == 2 && input[1]["type"] as? String == "localImage"
                  && input[1]["path"] as? String == saved && CodexEngine.input("", images: [saved]).count == 1)
            check("the message keeps its pictures", Attachments.paths(SessionStore.userItem("hi", images: [saved, saved])) == [saved, saved]
                  && Attachments.paths(SessionStore.userItem("hi", images: [])).isEmpty)
        }
        check("marked text goes into a composer as a quote, under what is typed",
              ComposerBus.quote(" a line\n\nanother ") == "> a line\n>\n> another"
              && ComposerBus.join("", "> a") == "> a\n\n" && ComposerBus.join("Look:\n", "> a") == "Look:\n\n> a\n\n")
        jobFlowChecks { check($0, $1, $2) }
        pasteChecks { check($0, $1, $2) }
        CloudTests.unitChecks { check($0, $1, $2) }
        LimitSwitchTests.unitChecks { check($0, $1, $2) }; AccountOrderTests.unitChecks { check($0, $1, $2) }
        SettingsTests.unitChecks { check($0, $1, $2) }
        UsageTests.unitChecks { check($0, $1, $2) }
        DelayTests.unitChecks { check($0, $1, $2) }
        OnePictureTests.unitChecks { check($0, $1, $2) }
        ContextTests.unitChecks { check($0, $1, $2) }
        AppVersionTests.unitChecks { check($0, $1, $2) }
        GuestTests.unitChecks { check($0, $1, $2) }
        SidebarSearchTests.unitChecks { check($0, $1, $2) }
        ReportUploaderTests.unitChecks { check($0, $1, $2) }
        NeedsYouTests.unitChecks { check($0, $1, $2) }
        OutsideQuestionTests.unitChecks { check($0, $1, $2) }
        IntegrationTests.unitChecks { check($0, $1, $2) }
        JobRunTests.unitChecks { check($0, $1, $2) }
        ActivityMonitorTests.unitChecks { check($0, $1, $2) }
        ProgramTests.unitChecks { check($0, $1, $2) }
        BrowserPagesTests.unitChecks { check($0, $1, $2) }
        AgentScreensTests.unitChecks { check($0, $1, $2) }
        EngineTests.unitChecks { check($0, $1, $2) }
        PutAwayTests.unitChecks { check($0, $1, $2) }
        ChatFilesTests.unitChecks { check($0, $1, $2) }
        AgentTests.unitChecks { check($0, $1, $2) }
        GoalTests.unitChecks { check($0, $1, $2) }
        GoalTroubleTests.unitChecks { check($0, $1, $2) }
        FullArtifactEsc.unitChecks { check($0, $1, $2) }
        PictureKeys.unitChecks { check($0, $1, $2) }
        FilePageTests.unitChecks { check($0, $1, $2) }
        BrowserHandsTests.unitChecks { check($0, $1, $2) }
        PageShotsTests.unitChecks { check($0, $1, $2) }
        MoveChatTests.unitChecks { check($0, $1, $2) }
        ChecklistTests.unitChecks { check($0, $1, $2) }
        PeekTests.unitChecks { check($0, $1, $2) }
        ScreenTests.unitChecks { check($0, $1, $2) }
        // Last: what any check above wanted to start.
        check("no check starts an agent on a real account", SessionStore.refusedInUnits.isEmpty, SessionStore.refusedInUnits.joined(separator: ", "))
        log(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
        exit(fails == 0 ? 0 : 1)
    }

    /// One real Antigravity session through `agy acp`: a turn that writes an SVG (it should come back as an
    /// <artifact/> tag, not opened in a browser), then a second turn on the same session, then a resumed engine.
    static func agyTest(folder: String) async {
        let model = AppModel.shared
        await model.accounts.refresh()
        guard let a = model.accounts.accounts(for: .antigravity).first, model.accounts.isSignedIn(a.id) else {
            log("no signed-in Antigravity account"); exit(1)
        }
        log("account: \(a.name) \(model.accounts.auth[a.id]?.email ?? "")")
        let s = model.sessions.create(provider: .antigravity, cwd: folder, accountId: a.id, title: "agy test")
        s.config.effort = "low"
        await model.sessions.send(s, "Write a small SVG of a sun to \(folder)/sun.svg using the shell or a file tool. Keep it short.")
        await waitIdle(s, seconds: 240)
        dump(s, "turn 1")
        let refs = s.items.filter { $0.kind == .assistant }.flatMap { Artifacts.split($0.text).refs }
        log("artifacts: \(refs.map(\.path)) · file exists: \(FileManager.default.fileExists(atPath: folder + "/sun.svg"))")
        await model.sessions.send(s, "What file did you just write? One short sentence.")
        await waitIdle(s, seconds: 120)
        dump(s, "turn 2")
        // A fresh engine resumes the same Antigravity session.
        s.engine?.stop(); s.engine = nil
        await model.sessions.send(s, "Repeat the file name only.")
        await waitIdle(s, seconds: 120)
        dump(s, "turn 3 (resumed)")
        log("tokens \(s.tokens) · context \(s.contextTokens) · model \(s.info?.model ?? "?") · mode \(s.info?.permissionMode ?? "?")")
        let snap = await UsageMonitor.fetchAntigravity(a)
        log("limits: " + snap.windows.map { "\($0.label) \(Int($0.used))% used" }.joined(separator: ", ") + (snap.error.map { " · " + $0 } ?? ""))
        s.engine?.stop()
        model.sessions.saveNow()
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        exit(0)
    }

    /// Leaves one real session with tool calls in the sidebar, for screenshots.
    static func demo(folder: String) async {
        let model = AppModel.shared
        await model.accounts.refresh()
        let s = model.sessions.create(provider: .claude, cwd: folder, title: "What does this package build?")
        await model.sessions.send(s, "Read Package.swift and build.sh, then tell me in two short sentences what this package builds and where it installs it.")
        await waitIdle(s, seconds: 180)
        dump(s, "demo")
        s.engine?.stop()
        model.sessions.saveNow()
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        exit(0)
    }

    /// Connects the Agents VPS, starts a test machine and checks what Codex sessions there rely on: the tools, a file
    /// surviving sleep and wake (where a sign-in is kept), and codex exec's answer without a sign-in. Then deletes it.
    static func vpsTest() async {
        let vps = AppModel.shared.vps
        if !vps.hasKey { _ = vps.importFromEnvFiles() }
        log("key: \(vps.hasKey ? "saved in Keychain" : "missing") · \(vps.status)")
        await vps.refresh()
        log("machines before: \(vps.machines.map { "\($0.key)=\($0.state)" }) · \(vps.status)")
        let machine = "cc-selftest"
        func sh(_ cmd: String) async -> (out: String, code: Int) {
            var out = "", code = -1
            do {
                for try await c in vps.run(machine, cmd) {
                    if let o = c.s("stdout") { out += o }
                    if let e = c.s("stderr") { out += e }
                    if let x = c.n("exit_code") { code = Int(x) }
                }
            } catch { out += error.localizedDescription }
            return (out, code)
        }
        let marker = "persist-" + String(UUID().uuidString.prefix(8))
        do {
            var t0 = Date()
            try await vps.ensure(machine)
            log(String(format: "ensure: ready in %.1fs", Date().timeIntervalSince(t0)))
            let v = await sh("whoami; echo $HOME; claude --version; codex --version; python3 --version 2>&1; echo \(marker) > ~/.cc-persist-check && cat ~/.cc-persist-check")
            log("tools and home:\n" + v.out.trimmed.split(separator: "\n").map { "  " + $0 }.joined(separator: "\n"))
            let e = await sh("CODEX_HOME=\"$HOME/.codex-none\" codex exec --json --skip-git-repo-check 'hi' < /dev/null")
            log("codex exec with no sign-in: exit \(e.code): " + TestRunner.clean(e.out).trimmed.suffixClipped(300))
            await vps.sleep(machine)
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            log("machines while asleep: \(vps.machines.map { "\($0.key)=\($0.state)" })")
            t0 = Date()
            try await vps.ensure(machine)
            let back = await sh("cat ~/.cc-persist-check 2>/dev/null || echo MISSING")
            log(String(format: "after sleep and wake (%.1fs): %@ · disk kept: %@", Date().timeIntervalSince(t0), back.out.trimmed, back.out.contains(marker) ? "yes" : "NO"))
        } catch {
            log("error: \(error.localizedDescription)")
        }
        let deleted = await vps.delete(machine)
        log("machine deleted: \(deleted) · machines after: \(vps.machines.map { "\($0.key)=\($0.state)" })")
        exit(0)
    }

    /// Starts `codex login --device-auth` on a test machine only to see the one-time code arrive while the command
    /// waits (the code is never used or shown in full), then stops it and deletes the machine.
    static func vpsDeviceProbe() async {
        final class Box: @unchecked Sendable { var output = ""; var found: AgentsVPS.DeviceCode? }
        let vps = AppModel.shared.vps
        let machine = "cc-selftest"
        let box = Box()
        do {
            try await vps.ensure(machine)
            let t0 = Date()
            let task = Task {
                do {
                    for try await chunk in vps.run(machine, "mkdir -p ~/.codex-probe && CODEX_HOME=\"$HOME/.codex-probe\" codex login --device-auth < /dev/null") {
                        if let o = chunk.s("stdout") ?? chunk.s("stderr") {
                            box.output += o
                            if let c = AgentsVPS.deviceCode(AgentsVPS.clean(box.output)) { box.found = c; return }
                        }
                    }
                } catch {}
            }
            for _ in 0..<120 where box.found == nil { try? await Task.sleep(nanoseconds: 500_000_000) }
            task.cancel()
            if let c = box.found {
                let masked = String(c.code.prefix(2)) + String(repeating: "•", count: max(0, c.code.count - 2))
                log(String(format: "PASS  device code streamed while the login waited: after %.1fs, link %@, code %@", Date().timeIntervalSince(t0), c.url, masked))
            } else {
                log("FAIL  no device code within 60s. Output: " + AgentsVPS.clean(box.output).trimmed.suffixClipped(300))
            }
            do { for try await _ in vps.run(machine, "pkill -f 'codex login' || true; rm -rf ~/.codex-probe") {} } catch {}
        } catch {
            log("error: \(error.localizedDescription)")
        }
        let deleted = await vps.delete(machine)
        log("machine deleted: \(deleted)")
        exit(box.found != nil ? 0 : 1)
    }

    /// The Codex VPS turn logic (codex exec --json, resume, events into the transcript) run against this Mac's own
    /// Codex profile instead of a machine: two real turns, the second resuming the first.
    static func codexVPSLocal() async {
        let model = AppModel.shared
        CodexEngine.localExecForTests = true
        let home = ProcessInfo.processInfo.environment["CODEX_PROFILE"] ?? (Paths.home + "/.codex")
        var a = Account(id: "codex:vps:local-test:" + home, provider: .codex, home: home, host: "vps:local-test", name: "VPS test")
        a.routing = false
        await model.accounts.addSaved(a)
        let tmp = NSTemporaryDirectory() + "cc-codexvps-" + String(UUID().uuidString.prefix(6))
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        let s = model.sessions.create(provider: .codex, cwd: tmp, accountId: a.id, title: "Codex VPS logic")
        s.config.model = ProcessInfo.processInfo.environment["CODEX_MODEL"] ?? "gpt-6.1-terra"
        s.config.appendSystemPrompt = "Keep replies short."
        var t = Date()
        await model.sessions.send(s, "Run the shell command: echo hi > a.txt   Then reply with the word DONE.")
        await waitIdle(s, seconds: 240)
        dump(s, "turn 1")
        let shell = s.items.contains { $0.kind == .tool && $0.toolName == "Shell" && $0.status == "done" }
        let wrote = FileManager.default.fileExists(atPath: tmp + "/a.txt")
        let done = s.items.contains { $0.kind == .assistant && $0.text.contains("DONE") }
        log("PASS? turn 1: thread \(s.engineId ?? "none"), shell step \(shell), file written \(wrote), replied DONE \(done), \(String(format: "%.1fs", Date().timeIntervalSince(t)))")
        t = Date()
        await model.sessions.send(s, "What single word did you reply with before? Answer with that word only.")
        await waitIdle(s, seconds: 240)
        dump(s, "turn 2")
        let lastReply = s.items.last { $0.kind == .assistant }?.text ?? ""
        let ok = s.engineId != nil && shell && wrote && done && lastReply.contains("DONE") && !s.state.isFailed
        log("\(ok ? "PASS" : "FAIL")  Codex VPS turn logic: resumed thread remembered \(lastReply.contains("DONE")), state \(s.state), \(String(format: "%.1fs", Date().timeIntervalSince(t)))")
        model.sessions.delete(s)
        model.accounts.remove(a)
        model.sessions.saveNow()
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        exit(ok ? 0 : 1)
    }

    /// Adds a Claude profile Coworker Code owns (~/.claude-<name>, set up like the main one) and lists the Claude
    /// accounts it now finds. Signing in stays with the user (Accounts › Sign In).
    static func newClaudeProfile(name: String, email: String?) async {
        let model = AppModel.shared
        let a = await model.accounts.create(provider: .claude, name: name, email: email, host: nil)
        await model.accounts.refresh()
        log("created \(Paths.tilde(a.home))")
        for x in model.accounts.accounts(for: .claude) {
            log("  \(x.name) · \(Paths.tilde(x.home)) · signed in: \(model.accounts.isSignedIn(x.id))\(x.email.map { " · \($0)" } ?? "")")
        }
        exit(0)
    }

    /// The fan-out machinery without any agent: copies with uncommitted work, files changed, test detection and
    /// parsing, the summary block, merge and cleanup. Free and fast.
    static func fanMechanics() async {
        var fails = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if !ok { fails += 1 }
            log("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : ": " + detail)")
        }
        let fm = FileManager.default
        let repo = NSTemporaryDirectory() + "cc-fanmech-" + String(UUID().uuidString.prefix(6)) + "/repo"
        try? fm.createDirectory(atPath: repo + "/pkg", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: repo + "/node_modules/left-pad", withIntermediateDirectories: true)
        func write(_ name: String, _ text: String) { try? text.write(toFile: repo + "/" + name, atomically: true, encoding: .utf8) }
        func read(_ p: String) -> String { (try? String(contentsOfFile: p, encoding: .utf8)) ?? "" }
        write(".gitignore", "node_modules/\n")
        write("node_modules/left-pad/index.js", "module.exports = 1\n")
        write("pkg/package.json", #"{"name":"pkg","scripts":{"test":"node --test"}}"#)
        write("pkg/a.js", "module.exports = (x) => x + 1\n")
        write("pkg/a.test.js", "const t = require('node:test'), assert = require('node:assert')\nt('inc', () => assert.strictEqual(require('./a')(1), 2))\n")
        write("README.md", "hello\n")
        _ = await Git.run(["init", "-q"], in: repo)
        _ = await Git.run(["add", "-A"], in: repo)
        _ = await Git.run(["-c", "user.name=t", "-c", "user.email=t@localhost", "-c", "commit.gpgsign=false", "commit", "-q", "-m", "init"], in: repo)
        write("README.md", "hello\nwork in progress\n")
        write("pkg/new.txt", "new file\n")

        guard let (root, prefix) = await Git.root(of: repo + "/pkg") else { check("repo found", false); exit(1) }
        check("repo top and prefix", Git.realPath(root) == Git.realPath(repo) && prefix == "pkg", "\(root) · \(prefix)")
        let folder = await Git.copiesFolder(root: root)
        check("copies go outside an unignored repo", folder.hasPrefix(Paths.home + "/.coworker-code/worktrees/"), folder)
        let p1 = folder + "/fanmech-\(UUID().uuidString.prefix(4))-1", p2 = folder + "/fanmech-\(UUID().uuidString.prefix(4))-2"
        do {
            let t0 = Date()
            let (c1, n1) = try await Git.makeCopy(root: root, at: p1, prefix: prefix)
            let (c2, _) = try await Git.makeCopy(root: root, at: p2, prefix: prefix)
            check("copies made", fm.fileExists(atPath: p1 + "/pkg/a.js") && fm.fileExists(atPath: p2 + "/pkg/a.js"), String(format: "%.1fs, notes %@", Date().timeIntervalSince(t0), n1.description))
            check("uncommitted edit and new file carried", read(p1 + "/README.md").contains("work in progress") && fm.fileExists(atPath: p1 + "/pkg/new.txt"))
            check("node_modules linked", (try? fm.destinationOfSymbolicLink(atPath: p1 + "/node_modules")) == root + "/node_modules")
            let empty = await Git.stats(c1)
            check("no changes right after copying", empty?.isEmpty == true, "\(empty?.map(\.path) ?? ["nil"])")

            // Run 1 edits a file and adds one; run 2 breaks the test.
            try? "module.exports = (x) => x + 1\nmodule.exports.dec = (x) => x - 1\n".write(toFile: p1 + "/pkg/a.js", atomically: true, encoding: .utf8)
            try? "added\n".write(toFile: p1 + "/pkg/b.js", atomically: true, encoding: .utf8)
            try? "module.exports = (x) => x + 2\n".write(toFile: p2 + "/pkg/a.js", atomically: true, encoding: .utf8)
            let s1 = await Git.stats(c1) ?? []
            check("files changed (run 1)", s1.map(\.path) == ["pkg/a.js", "pkg/b.js"] && s1[0].added == 1 && s1[1].added == 1,
                  s1.map { "\($0.path) +\($0.added) −\($0.removed)" }.joined(separator: ", "))
            let idx = await Git.run(["diff", "--cached", "--name-only"], in: p1).out.trimmed
            check("the copy's own staging is untouched", idx.isEmpty, idx)

            let t1 = TestRunner.targets(copyRoot: p1, prefix: prefix, changed: s1.map(\.path), override: "")
            check("test command detected", t1 == [TestRunner.Target(dir: "pkg", command: "npm test")], "\(t1)")
            let r1 = await TestRunner.run(t1, in: p1)
            check("tests pass in run 1's copy", r1.state == .passed && r1.badge == "1/1", "\(r1.state) \(r1.badge)")
            let r2 = await TestRunner.run(TestRunner.targets(copyRoot: p2, prefix: prefix, changed: ["pkg/a.js"], override: ""), in: p2)
            check("tests fail in run 2's copy", r2.state == .failed && r2.badge == "0/1 · 1 fails", "\(r2.state) \(r2.badge)")

            guard let patch = await Git.patchFile(c1) else { check("patch written", false); exit(1) }
            let ap = await Git.run(["apply", "--whitespace=nowarn", patch], in: root)
            check("merge brings run 1's changes in", ap.ok && read(repo + "/pkg/a.js").contains("dec") && fm.fileExists(atPath: repo + "/pkg/b.js") && read(repo + "/README.md").contains("work in progress"), ap.err.trimmed)
            let staged = await Git.run(["diff", "--cached", "--name-only"], in: root).out.trimmed
            check("nothing staged or committed in the main copy", staged.isEmpty, staged)
            if let patch2 = await Git.patchFile(c2) {
                let ap2 = await Git.run(["apply", "--whitespace=nowarn", patch2], in: root)
                check("a conflicting second merge is refused", !ap2.ok, ap2.err.trimmed.clipped(120))
            }
            await Git.removeCopy(root: root, path: c1.path)
            await Git.removeCopy(root: root, path: c2.path)
            let list = await Git.run(["worktree", "list"], in: root).out
            check("copies removed", !fm.fileExists(atPath: p1) && !fm.fileExists(atPath: p2) && !list.contains(p1) && !list.contains(p2))
        } catch {
            check("copies made", false, error.localizedDescription)
        }

        // Test output parsing.
        let samples: [(String, Int?, Int?, Int?)] = [
            (" Test Files  1 failed | 2 passed (3)\n      Tests  1 failed | 15 passed (16)", 15, 1, 16),
            ("Tests:       1 failed, 15 passed, 16 total", 15, 1, 16),
            ("# tests 3\n# suites 0\n# pass 3\n# fail 0", 3, 0, 3),
            ("Executed 18 tests, with 1 failure (0 unexpected) in 0.2 seconds", 17, 1, 18),
            ("test result: ok. 4 passed; 0 failed; 0 ignored\ntest result: FAILED. 1 passed; 2 failed; 0 ignored", 5, 2, 7),
            ("===== 15 passed, 1 failed in 2.31s =====", 15, 1, 16),
        ]
        for (text, p, f, n) in samples {
            let r = TestRunner.parse(text)
            check("parse “\(text.split(separator: "\n").last!.trimmed.clipped(40))”", r.passed == p && r.failed == f && r.total == n, "\(r)")
        }
        let (sum, rest) = RunSummary.split("Done, here it is.\n\n<run-summary>\ntitle: New stripe table\ndescription: Saves each id first.\n- One\n- Two\n</run-summary>")
        check("summary block read and hidden", sum?.title == "New stripe table" && sum?.points == ["One", "Two"] && rest == "Done, here it is.", "\(String(describing: sum)) · \(rest)")
        let fenced = RunSummary.split("Done.\n```\n<run-summary>\ntitle: Fenced\n- A\n</run-summary>\n```\nAfter.")
        check("fenced summary block hidden with its fence", fenced.0?.title == "Fenced" && fenced.1 == "Done.\nAfter.", "\(fenced.1.debugDescription)")
        let mention = "I left out the `<run-summary>` block.\n\nMore text after."
        check("a mention of the tag is not a block", RunSummary.split(mention).0 == nil && RunSummary.split(mention).1 == mention)
        check("project folder name", SessionStore.projectFolder("/Users/a/.claude/worktrees/x") == "-Users-a--claude-worktrees-x")

        // Workspaces: your own order, drag up and down, Move Up/Down, the Assistant always first.
        let ws = AppModel.shared.workspaces
        let base = NSTemporaryDirectory() + "cc-ws-" + String(UUID().uuidString.prefix(4))
        let wa = ws.add(base + "/wsA"), wb = ws.add(base + "/wsB"), wc = ws.add(base + "/wsC")
        func order() -> [String] { ws.workspaces.filter { [wa.id, wb.id, wc.id].contains($0.id) }.map(\.name) }
        check("new workspaces keep the order they were added in", order() == ["wsA", "wsB", "wsC"], "\(order())")
        ws.move(wc.id, onto: wa.id)
        check("dragging up puts it before the target", order() == ["wsC", "wsA", "wsB"], "\(order())")
        ws.move(wc.id, onto: wb.id)
        check("dragging down puts it after the target", order() == ["wsA", "wsB", "wsC"], "\(order())")
        ws.step(wa.id, by: 1)
        check("Move Down swaps with the next one", order() == ["wsB", "wsA", "wsC"], "\(order())")
        if let assistant = ws.workspaces.first(where: \.isAssistant) {
            ws.move(wc.id, onto: assistant.id)
            check("the Assistant stays first", ws.workspaces.first?.isAssistant == true && !ws.move(assistant.id, onto: wb.id))
        } else {
            check("the Assistant section exists", false)
        }
        for w in [wa, wb, wc] { ws.remove(w.id) }
        log(fails == 0 ? "\nAll fan-out mechanics checks pass." : "\n\(fails) check(s) failed.")
        exit(fails == 0 ? 0 : 1)
    }

    /// Real-use scenarios through the app's own engines, on signed-in accounts. Prints a results table.
    static func scenarios() async {
        let model = AppModel.shared
        await model.accounts.refresh()
        await model.usage.refreshAll()
        let tmp = NSTemporaryDirectory() + "cc-scenarios-" + String(UUID().uuidString.prefix(6))
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        func acct(_ p: Provider, _ name: String) -> String {
            model.accounts.accounts(for: p).first { $0.name == name && model.accounts.isSignedIn($0.id) }?.id ?? ""
        }
        func secs(_ t: Date) -> String { String(format: "%.1fs", Date().timeIntervalSince(t)) }
        var rows: [String] = []
        var made: [AgentSession] = []
        var t = Date()
        let only = Set((ProcessInfo.processInfo.environment["SCENARIOS"] ?? "").split(separator: ",").map(String.init))
        func on(_ n: Int) -> Bool { only.isEmpty || only.contains(String(n)) }
        func row(_ name: String, _ ok: Bool, _ detail: String) {
            rows.append("| \(name) | \(ok ? "pass" : "FAIL") | \(detail) |")
            log("\(ok ? "PASS" : "FAIL")  \(name): \(detail)")
        }

        // 1. Approval prompts: the agent must ask before running a command that changes files, and continue after Allow.
        if on(1) {
        let s1 = model.sessions.create(provider: .claude, cwd: tmp, accountId: acct(.claude, "Main"), title: "Scenario: approvals")
        s1.config.permissionMode = "default"
        made.append(s1)
        t = Date()
        await model.sessions.send(s1, "Run exactly this Bash command: touch made-by-test.txt   Then tell me it is done.")
        await waitIdle(s1, seconds: 240, approve: true)
        let prompts = s1.items.filter { $0.kind == .permission }
        let wrote = FileManager.default.fileExists(atPath: tmp + "/made-by-test.txt")
        row("Approval prompts (Claude)", wrote && !prompts.isEmpty, "\(prompts.count) prompts (\(prompts.compactMap(\.toolName).joined(separator: ", "))) approved, file written \(wrote), \(secs(t))")
        }

        // 2. Subagents: their steps must nest under the Task/Agent call.
        if on(2) {
        let s2 = model.sessions.create(provider: .claude, cwd: tmp, accountId: acct(.claude, "Main"), title: "Scenario: subagent")
        made.append(s2)
        t = Date()
        await model.sessions.send(s2, "Use the Task tool to launch exactly one general-purpose subagent that lists the files in the current folder with the LS or Bash tool and reports how many there are. Then tell me the number.")
        await waitIdle(s2, seconds: 300, approve: true)
        let agentCalls = s2.items.filter { $0.toolName == "Task" || $0.toolName == "Agent" }
        let nested = s2.items.filter { item in agentCalls.contains { $0.id == item.parent } }
        row("Subagent nesting (Claude)", !agentCalls.isEmpty && !nested.isEmpty, "\(agentCalls.count) agent call, \(nested.count) nested rows (\(Set(nested.map(\.kind.rawValue)).sorted().joined(separator: ", "))), \(secs(t))")

        // 3. Warm turn: the second turn reuses the running process.
        t = Date()
        await model.sessions.send(s2, "Reply with exactly OK.")
        await waitIdle(s2, seconds: 120, approve: false)
        let warm = Date().timeIntervalSince(t)
        row("Warm follow-up turn (Claude)", s2.items.last(where: { $0.kind == .assistant })?.text.contains("OK") == true, String(format: "%.1fs, no process start", warm))
        }

        // 4. Fan-out: one prompt, two parallel runs.
        if on(4) {
        let s3 = model.sessions.create(provider: .codex, cwd: tmp, accountId: acct(.codex, "Main"), title: "Scenario: fan-out")
        made.append(s3)
        t = Date()
        await model.sessions.fanOut(s3, prompt: "Name one fruit. Reply with the fruit only.", count: 2)
        let kids = model.sessions.children(of: s3)
        for k in kids { await waitIdle(k, seconds: 180, approve: false) }
        let answered = kids.filter { k in k.items.contains { $0.kind == .assistant && !$0.text.trimmed.isEmpty } }
        for k in kids where !answered.contains(where: { $0.id == k.id }) {
            log("  fan-out run \(k.title) on \(model.accounts.account(k.accountId)?.name ?? "-") state=\(k.state)")
            for it in k.items { log("    [\(it.kind.rawValue)] \(it.text.clipped(200)) \(it.status ?? "")") }
        }
        row("Fan-out ×2 (Codex)", kids.count == 2 && answered.count == 2, "\(answered.count)/\(kids.count) runs answered in parallel, \(secs(t)) total")
        }

        // 5. Handoff to another account mid-conversation (Codex: fresh thread with a recap).
        if on(5) {
        let s4 = model.sessions.create(provider: .codex, cwd: tmp, accountId: acct(.codex, "Main"), title: "Scenario: handoff")
        made.append(s4)
        t = Date()
        await model.sessions.send(s4, "Remember the number 4817 for later. Reply with OK only.")
        await waitIdle(s4, seconds: 180, approve: false)
        let target = acct(.codex, "Univation")
        if !target.isEmpty {
            await model.sessions.handoff(s4, to: target, reason: "scenario test", resend: "What number did I ask you to remember? Reply with the number only.")
            await waitIdle(s4, seconds: 180, approve: false)
        }
        let recalled = s4.items.last(where: { $0.kind == .assistant })?.text.contains("4817") == true
        row("Handoff with recap (Codex Main → Univation)", recalled && !target.isEmpty, "remembered the number after moving: \(recalled), \(secs(t))")
        }

        // 6. Default bypass: the same kind of command runs without a prompt.
        if on(6) {
        let s6 = model.sessions.create(provider: .claude, cwd: tmp, accountId: acct(.claude, "Main"), title: "Scenario: bypass")
        made.append(s6)
        t = Date()
        await model.sessions.send(s6, "Run exactly this Bash command: touch made-by-bypass.txt   Then tell me it is done.")
        await waitIdle(s6, seconds: 180, approve: false)
        let asked = s6.items.filter { $0.kind == .permission }.count
        let made6 = FileManager.default.fileExists(atPath: tmp + "/made-by-bypass.txt")
        row("Bypass by default (Claude)", asked == 0 && made6, "mode \(s6.config.permissionMode), prompts \(asked), file written \(made6), \(secs(t))")
        }

        // 7. Claude handoff between two different accounts: the transcript moves and the session resumes.
        if on(7) {
        // Another signed-in Claude account on this Mac (a different email from Main's).
        let mainEmail = model.accounts.account(acct(.claude, "Main"))?.email?.lowercased()
        let other = model.accounts.accounts(for: .claude).first {
            $0.host == nil && model.accounts.isSignedIn($0.id) && $0.email != nil && $0.email?.lowercased() != mainEmail
        }
        let s7 = model.sessions.create(provider: .claude, cwd: tmp, accountId: acct(.claude, "Main"), title: "Scenario: Claude handoff")
        made.append(s7)
        t = Date()
        await model.sessions.send(s7, "Remember the word KIWI for later. Reply with OK only.")
        await waitIdle(s7, seconds: 180, approve: false)
        let before = s7.engineId
        if let other {
            await model.sessions.handoff(s7, to: other.id, reason: "scenario test", resend: "What word did I ask you to remember? Reply with the word only.")
            await waitIdle(s7, seconds: 180, approve: false)
        }
        let kiwi = s7.items.last(where: { $0.kind == .assistant })?.text.uppercased().contains("KIWI") == true
        row("Claude handoff with full history (Main → \(other?.name ?? "none"))", other != nil && kiwi && s7.engineId == before,
            "same session id \(s7.engineId == before), remembered \(kiwi), now on \(model.accounts.account(s7.accountId)?.email ?? "-"), \(secs(t))")
        }

        // 8. Fan-out compare, end to end: forks from a started conversation into their own copies of a repo (with its
        // uncommitted work), files changed, summaries, Test all, Judge, Merge into the main copy, and cleanup.
        if on(8) {
            let fm = FileManager.default
            let repo = tmp + "/fanrepo"
            try? fm.createDirectory(atPath: repo, withIntermediateDirectories: true)
            func write(_ name: String, _ text: String) { try? text.write(toFile: repo + "/" + name, atomically: true, encoding: .utf8) }
            func read(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }
            write("package.json", #"{"name":"fanrepo","version":"1.0.0","scripts":{"test":"node --test"}}"#)
            write("math.js", "function add(a, b) { return a + b }\nmodule.exports = { add }\n")
            write("math.test.js", "const test = require('node:test')\nconst assert = require('node:assert')\nconst { add } = require('./math')\ntest('add', () => assert.strictEqual(add(2, 3), 5))\n")
            write("README.md", "# fanrepo\n")
            _ = await Git.run(["init", "-q"], in: repo)
            _ = await Git.run(["add", "-A"], in: repo)
            _ = await Git.run(["-c", "user.name=test", "-c", "user.email=test@localhost", "-c", "commit.gpgsign=false", "commit", "-q", "-m", "init"], in: repo)
            write("README.md", "# fanrepo\n\nWork in progress.\n")   // uncommitted edit the runs must start from
            write("notes.txt", "draft\n")                             // new file, not committed

            // FAN_PROVIDER=codex runs it on Codex (judge GPT-6.1 Terra); Claude by default (judge the newest Sonnet).
            let fanProvider: Provider = ProcessInfo.processInfo.environment["FAN_PROVIDER"] == "codex" ? .codex : .claude
            let judgeModel = fanProvider == .codex ? "gpt-6.1-terra" : ModelCatalog.sonnet
            let s8 = model.sessions.create(provider: fanProvider, cwd: repo, title: "Scenario: fan-out compare")
            if fanProvider == .codex { s8.config.model = "gpt-6.1-terra" }
            made.append(s8)
            t = Date()
            await model.sessions.send(s8, "Remember the word MANGO for later. Reply with OK only.")
            await waitIdle(s8, seconds: 180)
            let gid = await model.sessions.fanOut(s8, prompt: "In math.js add a function subtract(a, b) that returns a - b and export it next to add, and add one test for it in math.test.js. Keep the change minimal and touch no other file. Start your reply with the word I asked you to remember.", slots: [.init(provider: fanProvider), .init(provider: fanProvider)])
            if let gid, let g1 = model.sessions.fan(gid) {
                let runs = model.sessions.runs(g1)
                for r in runs { await waitIdle(r, seconds: 600, approve: true) }
                let g = model.sessions.fan(gid)!
                let carried = runs.allSatisfy { r in
                    g.copy(r.id).map { read($0.path + "/README.md").contains("Work in progress") && fm.fileExists(atPath: $0.path + "/notes.txt") } ?? false
                }
                let remembered = runs.map { r in r.items.contains { $0.kind == .assistant && $0.meta["inherited"] != "1" && $0.text.uppercased().contains("MANGO") } }
                await model.sessions.refreshStats(g)
                let statsOK = runs.allSatisfy { (model.sessions.fanStats[$0.id] ?? []).contains { $0.path == "math.js" } }
                let statsText = runs.map { r in (model.sessions.fanStats[r.id] ?? []).map { "\($0.path) +\($0.added) −\($0.removed)" }.joined(separator: ", ") }.joined(separator: " | ")
                let titles = runs.map { RunInfo($0, preparing: false).title }
                let blocks = runs.map { r in
                    r.items.last { $0.kind == .assistant && $0.meta["inherited"] != "1" }.map { !(RunSummary.split($0.text).0?.title.isEmpty ?? true) } ?? false
                }
                row("Fan-out runs in their own copies", g.copies.count == 2 && carried && statsOK && remembered.allSatisfy { $0 } && blocks.allSatisfy { $0 },
                    "accounts \(runs.map { model.accounts.account($0.accountId)?.name ?? "-" }), uncommitted work carried \(carried), remembered MANGO \(remembered), summary blocks \(blocks), files: \(statsText), titles: \(titles), \(secs(t))")

                t = Date()
                await model.sessions.testAll(g)
                let gt = model.sessions.fan(gid)!
                row("Test all, each run's copy", runs.allSatisfy { gt.test($0.id)?.state == .passed },
                    "badges \(runs.map { gt.test($0.id)?.badge ?? "-" }) via \(gt.tests.values.first?.commands ?? []), \(secs(t))")

                t = Date()
                model.sessions.updateFan(gid) { $0.judgeModel = judgeModel }
                await model.sessions.judge(model.sessions.fan(gid)!)
                if let jid = model.sessions.fan(gid)?.judgeSessionId, let j = model.sessions.session(jid) { await waitIdle(j, seconds: 300) }
                let v = model.sessions.fan(gid)?.verdict
                row("Judge (\(ModelCatalog.name(judgeModel)))", v?.pick != nil, "picked Run \(v?.pickNumber.map(String.init) ?? "-"), \(v?.reasons.count ?? 0) reasons, risk \(v?.risk ?? "none"), \(secs(t))")

                let chosen = v?.pick.flatMap { model.sessions.session($0) } ?? runs[0]
                model.sessions.pick(model.sessions.fan(gid)!, chosen)
                if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] {
                    await Shots.snap(.fan(gid), dir: dir, name: "compare")
                }
                let msg = await model.sessions.merge(model.sessions.fan(gid)!)
                let readmeKept = read(repo + "/README.md").contains("Work in progress")
                row("Merge the picked run into the main copy", read(repo + "/math.js").contains("subtract") && readmeKept,
                    "\(msg) Uncommitted README edit kept: \(readmeKept)")
                if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] {
                    await Shots.snap(.fan(gid), dir: dir, name: "compare-merged")
                    let tab = runs.first.map { SidebarItem.session($0.id) }
                    if let tab { await Shots.snap(tab, dir: dir, name: "run") }
                }

                let paths = model.sessions.fan(gid)!.copies.values.map(\.path)
                model.sessions.deleteFan(model.sessions.fan(gid)!)
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                let listed = await Git.run(["worktree", "list"], in: repo).out
                let gone = paths.allSatisfy { !fm.fileExists(atPath: $0) && !listed.contains($0) }
                row("Deleting the fan-out removes its copies", gone, "\(paths.count) copies gone: \(gone)")
            } else {
                row("Fan-out runs in their own copies", false, "no fan-out group was made")
            }
        }

        log("\n| Scenario | Result | Detail |\n|---|---|---|\n" + rows.joined(separator: "\n"))
        for s in made { model.sessions.delete(s) }
        model.sessions.saveNow()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        exit(0)
    }

    static func waitIdle(_ s: AgentSession, seconds: Double, approve: Bool = false) async {
        let start = Date()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        while Date().timeIntervalSince(start) < seconds {
            if !s.state.busy { return }
            if s.state == .waiting, let p = s.items.last(where: { $0.kind == .permission && $0.status == "pending" }) {
                s.engine?.respond(permission: p.id, allow: approve, always: false)
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        log("timeout waiting for \(s.title)")
    }

    static func dump(_ s: AgentSession, _ label: String) {
        log("== \(label): state=\(s.state) engineId=\(s.engineId ?? "-") model=\(s.info?.model ?? "-") tools=\(s.info?.tools.count ?? 0)")
        for it in s.items where it.meta["inherited"] != "1" {
            log("  [\(it.kind.rawValue)] \(it.toolName ?? "") \(it.text.replacingOccurrences(of: "\n", with: " ").clipped(160)) \(it.status ?? "")")
        }
    }
}

@MainActor
enum Shots {
    nonisolated(unsafe) static var demos: [Bool: AgentSession] = [:]

    /// A made-up turn for screenshots: CRM calls (one failed), a search, a read, an edit, a test run, an agent with
    /// steps, then the answer with two next steps. `running`: the same turn, still on its test run.
    @MainActor static func demoChat(running: Bool) -> AgentSession {
        if let d = demos[running] { return d }
        let d = AppModel.shared.sessions.create(provider: .claude, cwd: running ? "/tmp" : Paths.home, title: running ? "Fix the CSV parser (running)" : "Fix the CSV parser")
        func tool(_ name: String, _ input: String, _ out: String = "ok", status: String = "done", error: Bool = false, parent: String? = nil) -> TItem {
            var t = TItem(kind: .tool)
            t.toolName = name; t.toolInput = input; t.toolOutput = out; t.status = status; t.isError = error; t.parent = parent
            return t
        }
        var agent = tool("Agent", #"{"description":"Find every caller of parse()","subagent_type":"Explore"}"#, "3 callers: Import.swift, Sync.swift, CLI.swift")
        agent.meta["agent"] = "Explore"
        let f = "/Users/demo/Projects/csv/Sources/Parser.swift"
        var items: [TItem] = [
            TItem(kind: .user, text: "The parser drops the last line of a CSV. Fix it, and check the CRM for related tasks."),
            tool("ToolSearch", #"{"query":"select:mcp__humanlike__crm_list_tasks_due_soon,mcp__humanlike__crm_search_records,mcp__humanlike__crm_get_schema"}"#),
            tool("mcp__humanlike__crm_list_tasks_due_soon", "{}", "2 tasks due this week"),
            tool("mcp__humanlike__crm_search_records", #"{"query":"csv parser"}"#, "401 Unauthorized: sign in to Humanlike again", status: "failed", error: true),
            TItem(kind: .assistant, text: "The CRM search needs a new sign-in. Looking at the parser now."),
            tool("Grep", #"{"pattern":"lastLine"}"#),
            tool("Read", #"{"file_path":"\#(f)"}"#),
            tool("Edit", #"{"file_path":"\#(f)"}"#),
            agent,
            tool("Grep", #"{"pattern":"parse("}"#, parent: agent.id),
            tool("Read", #"{"file_path":"/Users/demo/Projects/csv/Sources/Import.swift"}"#, parent: agent.id),
            tool("Read", #"{"file_path":"/Users/demo/Projects/csv/Sources/Sync.swift"}"#, parent: agent.id),
            tool("Bash", #"{"command":"swift test --filter ParserTests"}"#, running ? "" : "Executed 14 tests, with 0 failures", status: running ? "running" : "done"),
        ]
        if !running {
            items.append(TItem(kind: .assistant, text: "## Fixed\n\n1. **What changed:** the parser now keeps the last line when a file has no newline at the end, which is the case for most exports from spreadsheets and for files written by hand.\n2. **Why it matters:** imports were losing their final row without any error.\n   - Sync and the CLI read through the same parser.\n3. **Tests:** all 14 parser tests pass.\n\nThe parser now keeps the **last line** when a file has no newline at the end. All 14 parser tests pass, and the three callers the agent found need no change.\n\nThe CRM search failed with a sign-in error, so the related tasks aren't linked yet.\n\n| File | Change | Tests |\n|---|---|--:|\n| `Parser.swift` | keeps the last line | 14 |\n| `Import.swift` | none needed | 3 |\n\n| | A. Keep the parser as is | B. Rewrite it on the streaming reader |\n|---|---|---|\n| Benefits | No code change, and the three callers already work with it. Imports of normal files are unaffected. | One pass over the file, half the memory on large exports, and the last line can never be dropped again by design. |\n| Drawbacks | The fix is a special case at the end of the loop, so a similar bug could come back with a new file format. | A larger change to review, and the CLI's progress output has to be ported. |\n| Effort | None | Medium |\n\n<suggest>Add a test for files without a final newline</suggest>\n<suggest>Link the CRM tasks once I sign in again</suggest>"))
            var r = TItem(kind: .result)
            r.meta["duration"] = "74"; r.meta["turns"] = "9"; r.meta["cost"] = "0.41"
            items.append(r)
        }
        d.items = items
        d.state = running ? .running : .idle
        demos[running] = d
        return d
    }

    /// Three jobs with triggers for the screenshots, in memory only (never saved), each with a thread of runs.
    static func demoJobs() {
        let model = AppModel.shared
        let store = model.jobs
        guard !store.jobs.contains(where: { $0.title.hasSuffix(" (shot)") }) else { return }
        let now = Date()
        let cwd = model.workspaces.assistant?.path ?? model.defaultFolder
        func thread(_ title: String, _ runs: [(Date, String)], step: (Date, String, String)? = nil) -> UUID {
            let t = model.sessions.create(provider: .claude, cwd: cwd, title: title)
            var items = [TItem(kind: .user, text: "Check the inbox.")]
            for (d, answer) in runs {
                var n = TItem.note("Scheduled run · " + JobStore.stamp(d)); n.at = d
                var a = TItem(kind: .assistant, text: answer); a.at = d + 60
                items += [n, a, TItem(kind: .result)]
            }
            if let (d, name, answer) = step {
                var n = TItem.note("Job step · \(name) · " + JobStore.stamp(d)); n.at = d
                var a = TItem(kind: .assistant, text: answer); a.at = d + 60
                items += [n, a, TItem(kind: .result)]
            }
            t.items = items
            return t.id
        }
        let day: TimeInterval = 86400
        let nine = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: now) ?? now
        var g = Job(title: "Grant reply (shot)", prompt: "Check you@example.com for a reply from grants@example.com to the grant fast-track email.", cwd: cwd)
        g.endAt = nine + 5 * day
        g.condition = "ElevenLabs replied to the grant email"
        g.ifMet = JobStep(prompt: "Summarize their reply and draft an answer in Gmail. Do not send it.")
        g.onTimeout = JobStep(prompt: "Draft a short, polite follow-up to grants@example.com in the same thread. Do not send it.")
        g.runCount = 2; g.lastRun = nine - day; g.lastOutcome = .notMet; g.lastLabel = "no reply yet"
        g.lastSession = thread(g.title, [(nine - 2 * day, "All clear: no reply from ElevenLabs yet.\n\nOutcome: not met · no reply yet"),
                                         (nine - day, "All clear: still no reply; the email was opened once.\n\nOutcome: not met · no reply yet")])
        g.refreshNext(now)
        var p = Job(title: "Pharos GPU answer (shot)", prompt: "Check for Alex's answer about two whole GH200s.", cwd: cwd)
        p.maxRuns = 10
        p.condition = "Alex answered about the GPUs"
        p.ifMet = JobStep(prompt: "Summarize the answer and add the dates to the calendar.")
        p.then = [JobStep(prompt: "Ask whether the GPUs are ready to use.", waitMinutes: 2 * 1440)]
        p.runCount = 3; p.lastRun = nine - day; p.metAt = nine - day + 300; p.lastOutcome = .met; p.lastLabel = "two GH200s from Monday"
        p.endReason = "met"; p.ran = ["if met"]
        p.queue = [JobQueued(kind: "then 1", step: p.then![0], at: nine + day + 600)]
        p.lastSession = thread(p.title, [(nine - 3 * day, "All clear: nothing from Alex yet.\n\nOutcome: not met · nothing yet"),
                                         (nine - 2 * day, "All clear: nothing yet.\n\nOutcome: not met · nothing yet"),
                                         (nine - day, "Alex answered: two whole GH200s from Monday, 500 GB on each side.\n\nOutcome: met · two GH200s from Monday")],
                               step: (nine - day + 300, "If Alex answered about the GPUs", "Added Mon 7 Dec to the calendar. Summary: two GH200s, 500 GB storage, held for 3 months."))
        p.refreshNext(now)
        var o = Job(title: "Check the deploy (shot)", prompt: "Check that Friday's deploy is still healthy and the error rate is flat.", cwd: cwd)
        o.once = true; o.startAt = now + 2 * day
        o.refreshNext(now)
        store.jobs += [g, p, o]
    }

    static func run(dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let model = AppModel.shared
        var jobs: [() -> Void] = []
        var targets: [(String, SidebarItem, Bool)] = [("accounts", .accounts, false), ("skills", .skills, false), ("mcps", .mcps, false), ("jobs", .jobs, false), ("workspaces", .workspaces, false), ("analytics", .analytics, false), ("needs-you", .needsYou, false)]
        if let s = model.sessions.sessions.max(by: { $0.updated < $1.updated }) { targets.append(("session", .session(s.id), true)) }
        if let g = model.sessions.fans.max(by: { $0.created < $1.created }) { targets.append(("compare", .fan(g.id), false)) }
        for (mode, name) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
            for (label, item, inspector) in targets {
                jobs.append {
                    NSApp.appearance = NSAppearance(named: name)
                    model.selection = item
                    if inspector { model.openDock(.info) } else { model.showDock = false }
                }
                jobs.append {
                    if let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width > 600 }) {
                        w.setContentSize(NSSize(width: 1320, height: 860))
                        w.center()
                        capture(w, "\(dir)/\(mode)-\(label).png")
                    }
                }
            }
            // The Assistant's thread, the side panel's Files and Skills tabs, and Search.
            let latest = model.sessions.roots.first { !$0.side }
            var extras: [(String, () -> Void, () -> Void)] = [
                ("assistant", { model.showDock = false; model.openAssistant() }, {}),
                ("panel-files", { if let s = latest { model.selection = .session(s.id) }; model.dockTabs = []; model.openDock(.files) }, {}),
                ("panel-tasks", {
                    let h = model.sessions.roots.first { !$0.side && $0.cwd.hasSuffix("/HumanlikeAI") } ?? latest
                    if let h { model.selection = .session(h.id) }
                    model.dockTabs = []; model.openDock(.tasks)
                }, {}),
                ("panel-skills", { model.dockSkill = model.skills.skills.first?.name; model.openDock(.skills) }, { model.dockSkill = nil }),
                ("search", { model.showDock = false; model.selection = .accounts; model.showSearch = true }, { model.showSearch = false }),
            ]
            // A chat that started sub-sessions: their cards in it, then folded away in the sidebar; and the top bar in
            // full screen (no window buttons).
            let parent = model.sessions.sessions.filter { s in model.sessions.children(of: s).contains(where: \.startedByAgent) }.max { $0.updated < $1.updated }
            if let parent {
                extras.append(("subsession-card", { model.showDock = false; model.foldedSessions = []; model.selection = .session(parent.id) }, {}))
                extras.append(("sidebar-folded", { model.foldedSessions = [parent.id] }, { model.foldedSessions = [] }))
            }
            // An answer with its footer, next-step buttons and a word being read; then a turn still running, its
            // tool calls open as connected chips.
            extras.append(("answer-footer", {
                model.showDock = false
                let d = demoChat(running: false)
                model.selection = .session(d.id)
                if let a = d.items.last(where: { $0.kind == .assistant }), let r = d.items.last(where: { $0.kind == .result }) {
                    ReadAloud.shared.preview(ReadAloud.speakable(a.text), key: r.id, offsets: [a.id: 0], word: 6, sessionId: d.id)
                }
            }, { ReadAloud.shared.stop() }))
            extras.append(("tools-running", {
                model.showDock = false
                model.selection = .session(demoChat(running: true).id)
                // Their pull requests, as the sidebar shows them: open for the running one, merged for the other.
                PRStore.shared.show(PRInfo(number: 271, state: "OPEN", isDraft: false, url: "https://github.com", title: "Keep the last CSV line"), for: "/tmp")
                PRStore.shared.show(PRInfo(number: 268, state: "MERGED", isDraft: false, url: "https://github.com", title: "CSV parser tests"), for: Paths.home)
            }, {}))
            // A new, empty session: the provider in the middle, the account line, suggested next steps.
            if let latest {
                extras.append(("welcome", {
                    model.showDock = false
                    let w = model.sessions.sessions.first { $0.title == "Welcome (shot)" }
                        ?? model.sessions.create(provider: .claude, cwd: latest.cwd, title: "Welcome (shot)")
                    model.selection = .session(w.id)
                }, {}))
            }
            // The email draft card (design B) in an answer.
            extras.append(("email-card", {
                model.showDock = false
                let e = model.sessions.sessions.first { $0.title == "Email card (shot)" } ?? {
                    let e = model.sessions.create(provider: .claude, cwd: "/tmp", title: "Email card (shot)")
                    e.items = [TItem(kind: .user, text: "Draft the kickoff email"),
                               TItem(kind: .assistant, text: "Saved as a draft, not sent.\n\n<artifact kind=\"email\" from=\"you@example.com\" to=\"alex@example.org\" cc=\"sam@example.org\" subject=\"Project kickoff: a few questions before Monday\" body=\"Hi Alex and Sam,\\n\\nThank you for the onboarding guide. A few requests before Monday:\\n\\n1. **GPUs.** Could we have two whole GH200s on the Cloud side?\\n2. **Duration.** What is the minimum and maximum period a whole GPU can be held?\\n3. **Storage.** Could we have 500 GB on HPC and on Cloud?\\n\\nKind regards,\\nMinas\" url=\"https://mail.google.com/mail/u/?authuser=you@example.com\"/>\n\nSend it when you're ready."),
                               TItem(kind: .result)]
                    return e
                }()
                model.selection = .session(e.id)
            }, {}))
            // A wide table with an audio sample per row and a best cell, under the see-through header.
            extras.append(("rich-table", {
                model.showDock = false
                let t = model.sessions.sessions.first { $0.title == "Rich table (shot)" } ?? {
                    let t = model.sessions.create(provider: .claude, cwd: "/tmp", title: "Rich table (shot)")
                    let table = """
                    | Model | Sample | Params | Greek WER | Emotion control | Greek gen time | RTF Greek | RTF English | Peak RAM | Commercial use |
                    |---|---|---|---|---|---|---|---|---|---|
                    | Piper rapunzelina-medium | /tmp/cc-sample.wav | [someone/piper](https://huggingface.co) 16M | n/a | none | ==0.07 s== | ==0.010== | 0.011 | 378 MB | Yes |
                    | MMS-TTS | /tmp/cc-sample.wav | 36M | n/a | none | 0.45 s | 0.059 | 0.060 | 1.4 GB | No (NC) |
                    | Pocket TTS Greek | /tmp/cc-sample.wav | 110M | 11.2% (own claim) | voice clip + temperature | 0.58 s | 0.077 | 0.075 | 2.5 GB | Yes (CC BY 4.0) |
                    | Supertonic 3 | /tmp/cc-sample.wav | 99M | ==11.1%== | `<laugh>` `<breath>` | 1.55 s | 0.149 | 0.148 | 1.4 GB | Restricted |
                    """
                    t.items = [TItem(kind: .user, text: "Benchmark the Greek TTS models under 1B"),
                               TItem(kind: .assistant, text: "First numbers from the Mac CPU round.\n\n" + table + "\n\nThe full round is running on CPU and T4."),
                               TItem(kind: .result)]
                    return t
                }()
                model.selection = .session(t.id)
            }, {}))
            // A code file opened from a link: in the side panel, at its line.
            extras.append(("code-link", {
                if let q = model.sessions.sessions.first(where: { $0.title == "Queue (shot)" }) { model.selection = .session(q.id) }
                FileLinks.show(FileManager.default.currentDirectoryPath + "/Sources/CoworkerCode/Artifacts.swift", line: 40)
            }, { model.closeDockTab(.artifact); model.dockArtifact = nil; model.showDock = false }))
            // A video in a reply: our own player, title-only header.
            extras.append(("video-card", {
                model.showDock = false
                let v = model.sessions.sessions.first { $0.title == "Video card (shot)" } ?? {
                    let v = model.sessions.create(provider: .claude, cwd: "/tmp", title: "Video card (shot)")
                    v.items = [TItem(kind: .user, text: "Render the clean voice grid"),
                               TItem(kind: .assistant, text: "Here it is.\n\n<artifact path=\"/tmp/cc-test.mp4\" title=\"Clean voice: LAM and UIKA\"/>"),
                               TItem(kind: .result)]
                    return v
                }()
                model.selection = .session(v.id)
            }, {}))
            // The session drop-down (our own menu) and the side panel's home with nothing linked.
            extras.append(("drop-down", {
                if let q = model.sessions.sessions.first(where: { $0.title == "Queue (shot)" }) {
                    model.selection = .session(q.id)
                    model.showDock = true; model.dockTab = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        if let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }) {
                            FloatingMenu.shared.show(SessionMenu.entries(q, rename: {}), at: w.convertPoint(toScreen: NSPoint(x: 300, y: w.frame.height - 160)), in: w)
                        }
                    }
                }
            }, { FloatingMenu.shared.hide(); model.showDock = false }))
            // The card ⌘Q shows before quitting.
            extras.append(("quit-confirm", { model.showDock = false; model.quitConfirm = true }, { model.quitConfirm = false }))
            // Two messages queued with ⌘Return while a turn runs.
            extras.append(("queue", {
                model.showDock = false
                let q = model.sessions.sessions.first { $0.title == "Queue (shot)" } ?? {
                    let q = model.sessions.create(provider: .claude, cwd: "/tmp", title: "Queue (shot)")
                    q.items = [TItem(kind: .user, text: "do research. saved x tweet about gap in techcrunch reporting young startups"),
                               TItem(kind: .assistant, text: "Both dev servers are starting. Next I'll look for your saved tweet about TechCrunch not covering young startups.")]
                    q.upNext = [QueuedMessage(text: "also check if the backend can run on Cloudflare"),
                                QueuedMessage(text: "then write the directory page copy")]
                    q.state = .running; q.turnStart = Date().addingTimeInterval(-66)
                    return q
                }()
                model.selection = .session(q.id)
            }, {}))
            // Jobs with triggers: a reply watch partway through its week, one met and waiting on its next step, a one-shot.
            extras.append(("jobs-branches", {
                model.showDock = false
                JobRow.openRuns = true
                demoJobs()
                model.jobsFilter = nil
                model.selection = .jobs
            }, { JobRow.openRuns = false }))
            extras.append(("fullscreen-topbar", {
                model.fullScreen = true
                for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { NSApp.windows.forEach { $0.standardWindowButton(b)?.isHidden = true } }
            }, {
                model.fullScreen = false
                for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { NSApp.windows.forEach { $0.standardWindowButton(b)?.isHidden = false } }
            }))
            jobs += ActivityMonitorTests.shotJobs(dir: dir, mode: mode, appearance: name)
            for (label, setup, after) in extras {
                jobs.append { NSApp.appearance = NSAppearance(named: name); setup() }
                jobs.append {
                    if let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width > 600 }) {
                        w.setContentSize(NSSize(width: 1320, height: 860))
                        capture(w, "\(dir)/\(mode)-\(label).png")
                    }
                    after()
                }
            }
        }
        jobs.append { UserDefaults.standard.set(true, forKey: "accountStripExpanded") }
        jobs.append {
            let demo = AgentSession(provider: .claude, title: "Demo", accountId: "", cwd: Paths.home)
            demo.config.model = ModelCatalog.opus
            demo.config.effort = "high"
            demo.autoAccount = false
            for (name, view) in [("model-picker", AnyView(ModelPanel(session: demo).frame(width: 300))),
                                 ("account-popover", AnyView(AccountPanel(session: demo))),
                                 ("account-strip-open", AnyView(AccountStrip().frame(width: 248))),
                                 ("pr-badges", AnyView(HStack(spacing: 14) {
                                     ForEach(Array([("OPEN", false), ("OPEN", true), ("MERGED", false), ("CLOSED", false)].enumerated()), id: \.offset) { _, v in
                                         let (st, draft) = v
                                         HStack(spacing: 4) {
                                             PRBadge(pr: PRInfo(number: 1, state: st, isDraft: draft, url: "", title: ""))
                                             Text(draft ? "draft" : st.lowercased()).font(.caption)
                                         }
                                     }
                                 }.padding(12)))] {
                let host = NSHostingView(rootView: view
                    .environmentObject(model).environmentObject(model.accounts).environmentObject(model.usage)
                    .environmentObject(model.sessions).background(Color(nsColor: .windowBackgroundColor)))
                host.appearance = NSAppearance(named: .darkAqua)
                let fit = host.fittingSize
                let width = fit.width.isFinite && fit.width > 0 ? max(300, fit.width) : 300
                host.frame = NSRect(x: 0, y: 0, width: width, height: max(120, fit.height.isFinite && fit.height > 0 ? fit.height : 460))
                let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                w.appearance = NSAppearance(named: .darkAqua)
                w.contentView = host
                w.setFrameOrigin(NSPoint(x: -5000, y: -5000))
                w.orderFrontRegardless()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                        host.cacheDisplay(in: host.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/dark-\(name).png"))
                    }
                    w.orderOut(nil)
                }
            }
        }
        func next() {
            guard !jobs.isEmpty else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(0) }
                return
            }
            jobs.removeFirst()()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { next() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 9) { next() }
    }

    /// The Add Account sheet at each step and the sign-in line of a row, light and dark.
    static func sheets(dir: String) async {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let model = AppModel.shared
        await model.accounts.refresh()
        let list = model.accounts.accounts.filter { $0.provider == .claude && !$0.isVPS && $0.email != nil }
        let a = list.first { x in !list.contains { $0.id != x.id && $0.email?.lowercased() == x.email?.lowercased() } } ?? list.first
        var cases: [(String, () -> AnyView)] = [("pick", { AnyView(AddAccountSheet()) }), ("apps", { AnyView(AddAccountSheet(step: .apps)) })]
        if let a {
            let waiting = SignInState(text: "Opening the sign-in page in your browser…\nBrowser didn't open? Use the url below to sign in: https://claude.ai/oauth/authorize?code=true\n", running: true, ok: nil)
            cases += [
                ("waiting", { model.accounts.signIn[a.id] = waiting; return AnyView(AddAccountSheet(step: .waiting, account: a)) }),
                ("row", { model.accounts.signIn[a.id] = waiting; return AnyView(SignInLine(account: a).frame(width: 420, alignment: .leading).padding(14)) }),
                ("failed", { model.accounts.signIn[a.id] = SignInState(text: "Sign-in ended (exit 1).", running: false, ok: false); return AnyView(AddAccountSheet(step: .waiting, account: a)) }),
                ("row-failed", { AnyView(SignInLine(account: a).frame(width: 420, alignment: .leading).padding(14)) }),
                ("done", { model.accounts.signIn[a.id] = nil; return AnyView(AddAccountSheet(step: .done, account: a, name: a.name)) }),
            ]
        }
        for (mode, appearance) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
            for (name, make) in cases { await render(make(), appearance, "\(dir)/\(mode)-sheet-\(name).png") }
        }
        exit(0)
    }

    static func render(_ view: AnyView, _ appearance: NSAppearance.Name, _ path: String) async {
        let model = AppModel.shared
        let host = NSHostingView(rootView: view
            .environmentObject(model).environmentObject(model.accounts).environmentObject(model.usage)
            .environmentObject(model.sessions).background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = NSAppearance(named: appearance)
        let fit = host.fittingSize
        host.frame = NSRect(x: 0, y: 0, width: max(200, fit.width.isFinite ? fit.width : 420), height: max(60, fit.height.isFinite ? fit.height : 300))
        let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: appearance)
        w.contentView = host
        w.setFrameOrigin(NSPoint(x: -5000, y: -5000))
        w.orderFrontRegardless()
        try? await Task.sleep(nanoseconds: 700_000_000)
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        w.orderOut(nil)
    }

    /// Shows one screen in the app's window and saves it, light and dark (for checks run from a shell).
    static func snap(_ item: SidebarItem, dir: String, name: String) async {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let model = AppModel.shared
        for (mode, appearance) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            model.selection = item
            guard let w = NSApp.windows.first(where: { $0.contentView != nil && $0.frame.width > 600 }) else { return }
            w.setContentSize(NSSize(width: 1320, height: 860))
            w.orderFrontRegardless()
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            capture(w, "\(dir)/\(mode)-\(name).png")
        }
        NSApp.appearance = nil
    }

    static func windowImage(_ w: NSWindow) -> CGImage? {
        typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let f = unsafeBitCast(sym, to: Fn.self)
        return f(.null, 8, UInt32(w.windowNumber), 1 | 8)?.takeRetainedValue()
    }

    static func capture(_ w: NSWindow, _ path: String) {
        // The frame view (title bar included) drawn by AppKit itself: no Screen Recording grant, no other windows.
        if ProcessInfo.processInfo.environment["SHOT_FRAMEVIEW"] == "1", let frame = w.contentView?.superview,
           let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
            frame.cacheDisplay(in: frame.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            return
        }
        if let img = windowImage(w) {
            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            return
        }
        guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
