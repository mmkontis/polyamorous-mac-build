import Foundation
import IOKit.pwr_mgt

/// Checks for the sleep stopgap and the cloud hand-off, run from a shell on a scratch data folder:
///   COWORKER_CODE_SUPPORT=/tmp/x CoworkerCode --units         the offline checks below (with the rest of --units)
///   COWORKER_CODE_SUPPORT=/tmp/x CoworkerCode --sleeptest     a real local Claude turn stopped as at sleep, then continued
///   COWORKER_CODE_SUPPORT=/tmp/x CoworkerCode --handofftest   a real turn handed to a throwaway VPS machine and back
@MainActor
enum CloudTests {
    static func log(_ s: String) { SelfTest.log(s) }

    // MARK: offline

    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let rows: [(state: SessionState, local: Bool)] = [(.running, true), (.waiting, true), (.running, false), (.idle, true),
                                                          (.starting, true), (.failed("x"), true)]
        check("sleep: only turns running on this Mac are stopped", SleepGuard.toStop(rows) == [0, 4], "\(SleepGuard.toStop(rows))")
        awakeUnits(check)
        SleepSwitchTests.unitChecks(check)
        PhoneDevicesTests.unitChecks(check)
        SafeCamTests.unitChecks(check)
        let s = AgentSession(provider: .claude, title: "sleep unit", accountId: "", cwd: "/tmp")
        SleepGuard.shared.markPaused(s, note: "stopped for sleep")
        let file = (try? String(contentsOf: SleepGuard.folder.appendingPathComponent("sleep-paused.json"), encoding: .utf8)) ?? ""
        check("sleep: a stopped session is marked to continue and kept on disk",
              s.netPaused && SleepGuard.shared.wasPaused(s.id) && file.contains(s.id.uuidString) && s.items.last?.text == "stopped for sleep", file)
        check("sleep: the mark is taken once", SleepGuard.shared.takePaused(s.id) && !SleepGuard.shared.takePaused(s.id), "")
        check("sleep: its own prompt, not the failed-API one",
              SleepGuard.resumePrompt != SessionStore.netResumePrompt && SleepGuard.resumePrompt.contains("went to sleep"), "")
        CloudNotify.unitChecks(check)
        SoundService.unitChecks(check)
        FontService.unitChecks(check)
        handoffUnits2(check)        // the hand-off's own checks (CloudHandoffTests.swift)
        relayUnits(check)           // an account that runs out over there (CloudRelayTests.swift)
        familyUnits(check)          // a chat with what works under it (CloudFamilyTests.swift)
        CloudMachineTests.unitChecks(check)
        aloneUnits(check)           // going on without this Mac (CloudAloneTests.swift)
        growUnits(check)            // more room while chats work there (CloudGrowTests.swift)
        nextUnits(check)            // a quiet chat, and a project (CloudNextTests.swift)
        keyUnits(check)             // a project's keys, and the cloud's hours (CloudKeysTests.swift)
        folderUnits(check)          // the folders a chat works in beside its project (CloudFoldersTests.swift)
        gitHubUnits(check)          // this Mac's GitHub account over there (CloudGitHubTests.swift)
    }

    /// What the Mac stays awake for (SleepGuard.needs). Chats that stop at a real limit are in AutoContinueTests.
    private static func awakeUnits(_ check: (String, Bool, String) -> Void) {
        typealias G = SleepGuard
        let none = G.Needs(), works = G.Needs(working: 2), waits = G.Needs(waiting: 1)
        check("keep awake: on from the start", UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain)[CloudPrefs.keepAwake] as? Bool == true, "")
        check("keep awake: for a chat at work and for one that goes on later, not for nothing, and never when off",
              G.wantAwake(enabled: true, works) && G.wantAwake(enabled: true, waits) && !G.wantAwake(enabled: true, none) && !G.wantAwake(enabled: false, works), "")
        check("keep awake: asked by macOS before idle sleep, the app says no just then",
              !G.mayIdleSleep(enabled: true, works) && !G.mayIdleSleep(enabled: true, waits) && G.mayIdleSleep(enabled: true, none) && G.mayIdleSleep(enabled: false, works), "")
        let said = [G.words(enabled: true, works, refused: false), G.words(enabled: true, G.Needs(working: 1, waiting: 2), refused: true), G.words(enabled: true, none, refused: false), G.words(enabled: false, works, refused: false)]
        check("keep awake: Settings says what for, and when macOS doesn't answer",
              said[0].contains("2 working.") && !said[0].contains("restart") && said[1].contains("1 working, 2 that go on later") && said[1].contains("restart") && said[2].contains("may sleep") && said[3].hasPrefix("Off"), "\(said)")

        check("keep awake: the phone setting is on from the start", UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain)[CloudPrefs.reachable] as? Bool == true, "")
        let phone = G.Needs(phone: true)
        check("keep awake: for a signed-in phone, also with the chats' switch off, and macOS is told no",
              G.wantAwake(enabled: true, phone) && G.wantAwake(enabled: false, phone) && !G.mayIdleSleep(enabled: false, phone), "")
        check("keep awake: Settings doesn't say the Mac may sleep while a phone holds it",
              !G.words(enabled: true, phone, refused: false).contains("may sleep") && G.words(enabled: false, phone, refused: false) == "Off.", "")
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cc-phonelink-" + String(UUID().uuidString.prefix(6)))
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let agent = tmp.appendingPathComponent("agent.plist"), file = tmp.appendingPathComponent("signed-in.json")
        func signed() -> Bool { PhoneLink.signedIn(agent: agent, file: file) }
        try? Data(#"{"devices":2}"#.utf8).write(to: file)
        let without = signed()
        try? Data().write(to: agent)
        let two = signed()
        try? Data(#"{"devices":0}"#.utf8).write(to: file)
        let nobody = signed()
        try? FileManager.default.removeItem(at: file)
        check("keep awake: signed in needs the link, and no word from it that nobody is", !without && two && !nobody && signed(), "\([without, two, nobody, signed()])")

        // For real: macOS takes it, or the app knows that it didn't (as on 27 Dec 2026) and says no when it is asked.
        G.shared.applyAwake(true)
        let held = G.shared.holdingAwake, refused = G.shared.refused
        G.shared.applyAwake(false)
        check("keep awake: macOS holds the Mac awake, or the app knows it was refused", held != (refused != nil) && !G.shared.holdingAwake,
              held ? "held" : "refused " + String(UInt32(bitPattern: refused ?? 0), radix: 16))
        check("keep awake: only Keep Awake forbids the screen saver, with the lid closed too", SleepStage.allCases.filter(G.wantScreen) == [.awake, .forbid], "")
        G.shared.applyScreen(true)
        let screen = G.shared.holdingScreen
        var all: Unmanaged<CFDictionary>?
        IOPMCopyAssertionsByProcess(&all)
        let own = (all?.takeRetainedValue() as? [NSNumber: [[String: Any]]])?[NSNumber(value: getpid())] ?? []
        let told = own.contains { $0[kIOPMAssertionTypeKey] as? String == kIOPMAssertionTypePreventUserIdleDisplaySleep }
        G.shared.applyScreen(false)
        check("keep awake: macOS knows that the screen saver is held off, and is let go again", (screen ? told : refused != nil) && !G.shared.holdingScreen, "held \(screen), told \(told)")

        let store = AppModel.shared.sessions, before = G.needs(store), s = store.create(provider: .claude, cwd: "/tmp", title: "awake unit")
        defer { store.delete(s) }
        check("keep awake: a chat at rest needs nothing", !store.wakesItself(s) && G.needs(store) == before, "\(G.needs(store))")
        s.state = .running
        check("keep awake: a running turn does", G.needs(store).working == before.working + 1, "\(G.needs(store))")
        s.state = .waiting
        check("keep awake: one that waits for your answer doesn't", G.needs(store) == before, "\(G.needs(store))")
        s.state = .idle; s.background = 1
        check("keep awake: work left running does", G.needs(store).working == before.working + 1, "\(G.needs(store))")
        s.background = 0
        s.held = HeldMessage(text: "go", until: Date().addingTimeInterval(3600))
        check("keep awake: a message that waits for an account does", store.wakesItself(s) && G.needs(store).waiting == before.waiting + 1, "\(G.needs(store))")
        s.held?.paused = true
        check("keep awake: one that waits for you doesn't", !store.wakesItself(s), "")
        s.held?.paused = nil; s.archivedAt = Date()
        check("keep awake: nor does one in the archive", !store.wakesItself(s), "")
        s.archivedAt = nil; s.held = nil
    }

    // MARK: --sleeptest

    static func sleepTest() async {
        var fails = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if !ok { fails += 1 }
            log("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : ": " + detail)")
        }
        let model = AppModel.shared
        check("macOS accepts the sleep-notice registration", SleepGuard.shared.registrationWorks())
        SleepGuard.shared.applyAwake(true)
        let on = await Shell.run("/usr/bin/pmset", ["-g", "assertions"], timeout: 10).out
        SleepGuard.shared.applyAwake(false)
        let off = await Shell.run("/usr/bin/pmset", ["-g", "assertions"], timeout: 10).out
        let mine = "pid \(getpid())("
        func held(_ out: String) -> Bool { out.split(separator: "\n").contains { $0.contains(mine) && $0.contains("PreventUserIdleSystemSleep") && $0.contains("keeps the Mac awake") } }
        check("keep-awake holds a PreventUserIdleSystemSleep assertion", held(on))
        check("keep-awake lets it go", !held(off))

        await model.accounts.refresh()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cc-sleeptest-" + String(UUID().uuidString.prefix(6)))
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let s = model.sessions.create(provider: .claude, cwd: dir.path, title: "Sleep test")
        s.config.model = "haiku"
        await model.sessions.send(s, "Run this shell command with your Bash tool, in the foreground (not in the background): python3 -c \"import time; time.sleep(40); print('slept')\" Then reply with exactly the word DONE.")
        log("account: \(model.accounts.account(s.accountId)?.label ?? "none")")
        // Wait until the agent is inside its command, as when a lid closes mid-turn.
        let t0 = Date()
        while Date().timeIntervalSince(t0) < 90 {
            if s.state == .waiting, let p = s.items.last(where: { $0.kind == .permission && $0.status == "pending" }) {
                s.engine?.respond(permission: p.id, allow: true, always: false)
            }
            if s.items.contains(where: { $0.kind == .tool && $0.status == "running" }) { break }
            if !s.state.busy { break }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        check("the turn reached its command", s.state.busy && s.items.contains { $0.kind == .tool && $0.status == "running" }, "\(s.state)")
        let t1 = Date()
        await SleepGuard.shared.stopForSleep()
        let took = Date().timeIntervalSince(t1)
        check("willSleep stops the turn cleanly inside the budget", !s.state.busy && took < SleepGuard.budget, String(format: "%.1fs, state %@", took, "\(s.state)"))
        check("it is marked to continue on wake (sleep reason, not failed API)", s.netPaused && SleepGuard.shared.wasPaused(s.id))
        check("the transcript says why", s.items.contains { $0.kind == .note && $0.text.contains("going to sleep") })
        // Wake: what resumeNetPaused does (it runs only in the app people use, so the step is repeated here).
        let slept = SleepGuard.shared.takePaused(s.id)
        s.netPaused = false
        s.append(.note("The Mac woke up: continuing where it stopped."))
        await model.sessions.send(s, slept ? SleepGuard.resumePrompt : SessionStore.netResumePrompt, echo: false)
        check("on wake it continues with the sleep prompt", slept && s.lastPrompt == SleepGuard.resumePrompt)
        await SelfTest.waitIdle(s, seconds: 180, approve: true)
        let last = s.items.last { $0.kind == .assistant }?.text ?? ""
        check("the continued turn finished with an answer", !s.state.busy && !last.isEmpty, last.clipped(160))
        s.engine?.stop()
        model.sessions.delete(s)
        try? FileManager.default.removeItem(at: dir)
        log(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        exit(fails == 0 ? 0 : 1)
    }
}
