import Foundation
import AppKit
import IOKit
import IOKit.pwr_mgt

/// Settings for what happens when the Mac sleeps while agents work (docs/cloud/index.html). Off by default, but for keepAwake.
enum CloudPrefs {
    /// No idle sleep while a chat works or goes on by itself later (a usage limit with Auto-continue on). On from the start since
    /// 27 Dec 2026: it was off, and nobody knew it was there. Lid close still sleeps (Apple QA1340); that is LidGuard's.
    static let keepAwake = "keepAwakeWhileWorking"
    /// Until a stage is picked in the sidebar (SleepSwitch.swift): no idle sleep while a phone or browser is signed in (PhoneLink), so that a
    /// message from there is answered. On from the start.
    static let reachable = "keepReachableForPhone"
    /// Hands turns that are mid-way to the Agents VPS when the Mac sleeps (CloudHandoff.swift).
    static let handoff = "cloudHandoffOnSleep"
    /// The Agents VPS machine hand-offs run on (one per user).
    static let machine = "cloudHandoffMachine"
    /// A push to the phone when a hand-off starts and when the cloud turn ends (CloudNotify.swift).
    static let phonePush = "cloudHandoffPhonePush"
    static let sounds = "cloudHandoffSounds"
    /// This Mac's GitHub account goes along with a cloud run (CloudGitHub.swift). On from the start.
    static let github = "cloudGitHub"
}

/// The line to the phone is a program of its own (server/phone/mac/link.mjs), started at login. What the app knows of it are files.
enum PhoneLink {
    static let agent = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/co.humanlike.polyamorous-link.plist")
    /// `{"devices": n}`: how many phones and browsers are signed in, as the link last heard it.
    static let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Polyamorous Link/signed-in.json")

    static var installed: Bool { FileManager.default.fileExists(atPath: agent.path) }

    /// Whether somebody can write to this Mac from elsewhere: the link is in place and doesn't say that nobody is signed in. A link
    /// that never said (an older one) counts as signed in. Pure but for the two files, so `--units` can check it.
    static func signedIn(agent: URL = agent, file: URL = file) -> Bool {
        guard FileManager.default.fileExists(atPath: agent.path) else { return false }
        guard let d = try? Data(contentsOf: file), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let n = j["devices"] as? Int else { return true }
        return n > 0
    }
}

/// The Mac is going to sleep while agents work. macOS gives an app up to 30 seconds after the sleep notice when it
/// holds back its answer (IORegisterForSystemPower, kIOMessageSystemWillSleep; NSWorkspace's willSleep notice comes
/// from the same event and is watched too). In that window every turn running on this Mac is stopped cleanly, marked
/// as stopped by sleep, and continues when the Mac wakes (SessionStore.resumeNetPaused, with its own prompt), instead
/// of burning 10 failed API tries on wake first. With Settings › Sessions › Continue in the cloud on, the Claude turns
/// go to the Agents VPS instead (CloudHandoff). Also holds the optional keep-awake power assertion.
@MainActor
final class SleepGuard {
    static let shared = SleepGuard()

    /// How long sleep is held back at most. macOS allows 30 s; the rest is margin.
    nonisolated static let budget: TimeInterval = 25

    // IOKit power messages (iokit_common_msg(x) = 0xE0000000 | x; the macros don't import into Swift).
    nonisolated static let msgCanSleep: UInt32 = 0xE000_0270
    nonisolated static let msgWillSleep: UInt32 = 0xE000_0280
    nonisolated static let msgWillNotSleep: UInt32 = 0xE000_0290
    nonisolated static let msgPoweredOn: UInt32 = 0xE000_0300

    static let resumePrompt = "The Mac went to sleep while you were working on this, so your last turn was stopped (any background agents, commands or monitors you started have stopped too). \(CloudHandoff.notDeclined) Check where things stand, then continue the task from there. \(SessionStore.unfinished)"

    private var started = false
    private var rootPort: io_connect_t = 0
    private var notifier: io_object_t = 0
    private var notifyPort: IONotificationPortRef?
    private var pending: Task<Void, Never>?
    private var acked = true
    private var assertion: IOPMAssertionID = 0
    /// The one for the screen: with it neither the screen saver starts by itself nor the screen turns off.
    private var screen: IOPMAssertionID = 0
    private var awakeTimer: Timer?
    /// What macOS answered when it took no assertion; nil when it took the last one.
    private(set) var refused: IOReturn?
    /// When the last sleep began, for the wake side.
    private(set) var sleptAt: Date?

    // MARK: sessions stopped by sleep (kept across launches: <support>/cloud/sleep-paused.json)

    private var paused: [String: Date] = [:]
    nonisolated static var folder: URL {
        let u = Paths.support.appendingPathComponent("cloud", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    private var pausedFile: URL { Self.folder.appendingPathComponent("sleep-paused.json") }

    private init() { loadPaused() }

    private func loadPaused() {
        guard let d = try? Data(contentsOf: pausedFile), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Double] else { return }
        paused = j.mapValues { Date(timeIntervalSince1970: $0) }
    }

    private func savePaused() {
        let j = paused.mapValues { $0.timeIntervalSince1970 }
        if let d = try? JSONSerialization.data(withJSONObject: j) { try? d.write(to: pausedFile, options: .atomic) }
    }

    /// Marks a session as stopped by sleep: it continues on wake through resumeNetPaused, with the sleep prompt.
    func markPaused(_ s: AgentSession, note: String? = nil) {
        paused[s.id.uuidString] = Date()
        savePaused()
        s.netPaused = true
        if let note { s.append(.note(note)) }
    }

    /// True (and forgotten) when the session was stopped by sleep: resumeNetPaused then uses the sleep prompt.
    func takePaused(_ id: UUID) -> Bool {
        guard paused.removeValue(forKey: id.uuidString) != nil else { return false }
        savePaused()
        return true
    }

    func wasPaused(_ id: UUID) -> Bool { paused[id.uuidString] != nil }

    /// What to stop when the Mac sleeps: turns running on this Mac. A session waiting for an approval makes no API
    /// call while it waits, and VPS sessions run on their machine. Pure, so `--units` can check it.
    nonisolated static func toStop(_ rows: [(state: SessionState, local: Bool)]) -> [Int] {
        rows.indices.filter { rows[$0].local && (rows[$0].state == .running || rows[$0].state == .starting) }
    }

    /// What the Mac stays awake for: chats at work, chats that stand still now and go on by themselves, and a signed-in phone.
    struct Needs: Equatable {
        var working = 0
        var waiting = 0
        /// A phone is signed in, and the sidebar's switch is on Keep Awake.
        var phone = false
        /// Safe Cam is on: a phone may look at any time (SafeCam.swift).
        var cam = false
        var any: Bool { working + waiting > 0 }
    }

    /// Whether the Mac has to stay awake. Pure.
    nonisolated static func wantAwake(enabled: Bool, _ n: Needs, stage: SleepStage = .allow) -> Bool { stage.always || (enabled && n.any) || n.phone || n.cam }

    static var enabled: Bool { UserDefaults.standard.bool(forKey: CloudPrefs.keepAwake) }

    static func needs(_ store: SessionStore = AppModel.shared.sessions) -> Needs {
        Needs(working: store.workingSessions.filter { ($0.state.busy && $0.state != .waiting) || $0.background > 0 }.count,
              waiting: store.sessions.filter { store.wakesItself($0) }.count,
              phone: SleepSwitch.shared.stage.always && PhoneLink.signedIn(), cam: SafeCam.shared.on)
    }

    /// The answer to "may the Mac go to sleep?", which macOS asks every app before idle sleep.
    nonisolated static func mayIdleSleep(enabled: Bool, _ n: Needs, stage: SleepStage = .allow) -> Bool { !wantAwake(enabled: enabled, n, stage: stage) }

    // MARK: start

    func start() {
        guard Lifecycle.isPrimary, !started else { return }
        started = true
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        rootPort = IORegisterForSystemPower(ctx, &notifyPort, { refcon, _, type, arg in
            guard let refcon else { return }
            let me = Unmanaged<SleepGuard>.fromOpaque(refcon).takeUnretainedValue()
            let id = Int(bitPattern: arg)
            MainActor.assumeIsolated { me.power(type, id) }
        }, &notifier)
        if rootPort != 0, let p = notifyPort {
            CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(p).takeUnretainedValue(), .commonModes)
        }
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { _ = SleepGuard.shared.prepare() }
        }
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SleepGuard.shared.woke() }
        }
        awakeTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            MainActor.assumeIsolated { SleepGuard.shared.tickAwake() }
        }
    }

    private func power(_ type: UInt32, _ id: Int) {
        switch type {
        case Self.msgCanSleep:
            // Idle sleep asks first. The assertion mostly keeps it from asking at all; where macOS took none (tickAwake) this no is
            // what keeps the Mac awake.
            if Self.mayIdleSleep(enabled: Self.enabled, Self.needs(), stage: SleepSwitch.shared.stage) { IOAllowPowerChange(rootPort, id) } else { IOCancelPowerChange(rootPort, id) }
        case Self.msgWillSleep:
            acked = false
            let work = prepare()
            let port = rootPort
            Task { @MainActor in
                // Answer when the work is done or the budget is spent, whichever comes first, exactly once.
                let deadline = Task { try? await Task.sleep(nanoseconds: UInt64(Self.budget * 1_000_000_000)) }
                await withTaskGroup(of: Void.self) { g in
                    g.addTask { await work.value }
                    g.addTask { await deadline.value }
                    await g.next()
                    g.cancelAll()
                }
                deadline.cancel()
                if !self.acked { self.acked = true; IOAllowPowerChange(port, id) }
            }
        case Self.msgPoweredOn:
            woke()
        default:
            break
        }
    }

    /// Starts (or joins) the work done before sleep. Both sleep notices call it; the second joins the first.
    @discardableResult
    func prepare() -> Task<Void, Never> {
        if let p = pending { return p }
        sleptAt = Date()
        let t = Task { @MainActor in await self.stopForSleep() }
        pending = t
        Task { @MainActor in
            await t.value
            // Let a second notice of the same sleep join for a moment, then forget this run.
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if self.pending == t { self.pending = nil }
        }
        return t
    }

    /// Stops every turn running on this Mac. With hand-off on, the Claude ones go to the cloud (CloudHandoff); the
    /// rest, and any hand-off that can't leave, continue on wake.
    func stopForSleep() async {
        let store = AppModel.shared.sessions
        let all = store.sessions
        let rows = all.map { (state: $0.state, local: AppModel.shared.accounts.account($0.accountId)?.host == nil) }
        let running = Self.toStop(rows).map { all[$0] }
        let handoff = UserDefaults.standard.bool(forKey: CloudPrefs.handoff)
        // LidGuard already stopped these for sleep (3 minutes after the lid closed, then pmset sleepnow): with the
        // hand-off on they may still go to the cloud. They are idle; CloudHandoff clears their mark when they leave.
        let lidPaused = handoff ? all.indices.filter { i in
            rows[i].local && !all[i].state.busy && all[i].netPaused && (paused[all[i].id.uuidString].map { Date().timeIntervalSince($0) < 300 } ?? false)
        }.map { all[$0] } : []
        // Chats whose turns go to the cloud go there whatever the setting says, also one that only waits for its next turn (CloudAlone.swift).
        let cloud = CloudHandoff.shared, rest = all.filter(cloud.restsNow)
        let told = Task { await cloud.goingAway() }
        let leave = handoff ? running + lidPaused : running.filter { $0.provider == .claude && cloud.goesNext($0) && !cloud.inCloud($0) }
        guard !running.isEmpty || !lidPaused.isEmpty || !rest.isEmpty else { await told.value; return }
        let started = Date()
        var stay = running
        if !leave.isEmpty || !rest.isEmpty {
            let kept = await cloud.handOff(leave + rest, deadline: started.addingTimeInterval(Self.budget - 3)), left = Set(kept.map(\.id)), sent = Set(leave.map(\.id))
            stay = running.filter { !sent.contains($0.id) || left.contains($0.id) }
            // One at rest goes on by its own clock once the Mac is awake: nothing of it was cut off.
            for s in rest where left.contains(s.id) { _ = takePaused(s.id); s.netPaused = false }
        }
        await told.value
        for s in stay where s.state.busy {
            markPaused(s, note: "The Mac is going to sleep: stopped here. It continues when the Mac wakes.")
            s.engine?.interrupt()
        }
        // The CLIs answer the interrupt with a result in well under a second; give them up to 3 s, then save.
        for _ in 0..<30 where stay.contains(where: { $0.state.busy }) { try? await Task.sleep(nanoseconds: 100_000_000) }
        store.saveNow()
        store.flushSaves()
    }

    private func woke() {
        guard sleptAt != nil else { return }
        sleptAt = nil
        // Turns stopped by sleep continue through NetWatch (20 s after wake, resumeNetPaused); turns in the cloud
        // are followed from here until they end, then come back.
        CloudHandoff.shared.macWoke()
    }

    // MARK: keep awake

    private func tickAwake() {
        SleepSwitch.shared.look()
        applyAwake(Self.wantAwake(enabled: Self.enabled, Self.needs(), stage: SleepSwitch.shared.stage))
        applyScreen(Self.wantScreen(SleepSwitch.shared.stage))
    }

    /// Another stage was picked in the sidebar: at once, not at the next tick.
    func stageChanged() { if started { tickAwake() } }

    func applyAwake(_ want: Bool) {
        if want, assertion == 0 {
            var id: IOPMAssertionID = 0
            let r = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                "\(AppInfo.name) keeps the Mac awake for its chats and your phone" as CFString, &id)
            if r == kIOReturnSuccess {
                assertion = id
                if refused != nil { Diagnostics.write("Keep awake: macOS takes power assertions again") }
                refused = nil
            } else {
                // 27 Dec 2026: macOS's power service took none from any program (caffeinate too, e00002bd) until a restart, and nothing
                // here said so. Asked again at every tick; meanwhile the answer to canSleep holds.
                if refused == nil { Diagnostics.write("Keep awake: macOS took no power assertion (\(String(UInt32(bitPattern: r), radix: 16))); idle sleep is turned down when it asks") }
                refused = r
            }
        } else if !want, assertion != 0 {
            IOPMAssertionRelease(assertion)
            assertion = 0
        }
    }

    var holdingAwake: Bool { assertion != 0 }

    /// Keep Awake forbids the screen saver too; a chat at work or a phone only holds off sleep. Pure.
    nonisolated static func wantScreen(_ stage: SleepStage) -> Bool { stage.always }

    /// macOS starts no screen saver while an app holds the display awake. Refused, it is asked again at the next tick.
    func applyScreen(_ want: Bool) {
        if want, screen == 0 {
            var id: IOPMAssertionID = 0
            if IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                           "\(AppInfo.name) keeps the screen on and the screen saver off" as CFString, &id) == kIOReturnSuccess { screen = id }
        } else if !want, screen != 0 {
            IOPMAssertionRelease(screen)
            screen = 0
        }
    }

    var holdingScreen: Bool { screen != 0 }

    /// What Settings says under the switch.
    nonisolated static func words(enabled: Bool, _ n: Needs, refused: Bool, stage: SleepStage = .allow) -> String {
        if stage.always { return "\(stage.title) is on in the sidebar, so the Mac stays awake anyway." }
        guard enabled else { return n.phone ? "Off." : "Off: the Mac can go to sleep in the middle of the work. Running turns stop cleanly and continue when it wakes." }
        guard n.any else { return n.phone ? "On. Nothing runs now." : "On. Nothing runs now, so the Mac may sleep." }
        var parts: [String] = []
        if n.working > 0 { parts.append("\(n.working) working") }
        if n.waiting > 0 { parts.append("\(n.waiting) that \(n.waiting == 1 ? "goes" : "go") on later") }
        let chats = n.working + n.waiting == 1 ? "chat" : "chats"
        return "On. The Mac stays awake now for \(chats): " + parts.joined(separator: ", ") + "."
            + (refused ? " macOS's own power service doesn't answer, so \(AppInfo.name) turns sleep down itself. A restart of the Mac clears that." : "")
    }

    /// `--sleeptest`: whether macOS accepts the sleep-notice registration (then removed again).
    func registrationWorks() -> Bool {
        var port: IONotificationPortRef?
        var obj: io_object_t = 0
        let root = IORegisterForSystemPower(nil, &port, { _, _, _, _ in }, &obj)
        guard root != 0 else { return false }
        IODeregisterForSystemPower(&obj)
        if let port { IONotificationPortDestroy(port) }
        IOServiceClose(root)
        return true
    }
}
