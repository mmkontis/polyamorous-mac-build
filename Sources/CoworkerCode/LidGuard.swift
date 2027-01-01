import Foundation
import AppKit
import IOKit
import IOKit.ps

/// Closing the lid while agents work: the Mac stays awake up to 3 minutes so running turns can finish, then the
/// turns still going are stopped cleanly (they continue on wake, SessionStore.resumeNetPaused) and the Mac sleeps.
/// With Settings › Until the work is done it stays awake as long as a chat works, or waits for a usage limit it goes on after,
/// or a phone is to reach it. With Keep Awake and the lid closed too in the sidebar (SleepSwitch.swift) sleep is off anyway, and this does nothing.
/// Later the cloud handoff goes in `finish` (docs/cloud/index.html).
///
/// macOS can't be kept from sleeping on lid close by an app (Apple QA1340: forced sleep can only be delayed), so the
/// sleep is turned off ahead of time with `pmset -a disablesleep 1` while a session works ("armed"), through a
/// sudoers rule installed once with the admin password (only those two pmset commands, no password after). Safety:
/// armed only while something works and the battery is above 3%; a watchdog process turns sleep back on if the app
/// dies or stops beating for a minute; a marker file turns it back on at the next launch; in clamshell mode (an
/// external display on) a closed lid is normal desk use and nothing happens.
@MainActor
final class LidGuard {
    static let shared = LidGuard()

    nonisolated static let grace: TimeInterval = 180
    /// On battery at or below this, sleep is never held off (macOS itself forces sleep at 1%).
    nonisolated static let lowBattery = 3
    nonisolated static let sudoersFile = "/etc/sudoers.d/coworker-code-pmset"

    enum Action: Equatable { case none, arm, disarm, wait, finish }

    struct Input {
        var enabled = true
        var helper = true
        var busy = false
        var armed = false
        var lidClosed = false
        var externalDisplay = false
        var onBattery = false
        var battery: Int? = nil
        var closedFor: TimeInterval = 0
        var untilDone = false
    }

    /// What to do on one tick. Pure, so `--units` can check it.
    nonisolated static func decide(_ i: Input) -> Action {
        guard i.enabled, i.helper else { return i.armed ? .disarm : .none }
        let low = i.onBattery && (i.battery ?? 100) <= lowBattery
        // A closed lid with an external display is clamshell mode: the Mac is in use at a desk.
        if i.lidClosed && !i.externalDisplay {
            guard i.armed else { return .none }
            return (!i.busy || low || (!i.untilDone && i.closedFor >= grace)) ? .finish : .wait
        }
        if i.busy && !low && !i.armed { return .arm }
        if (!i.busy || low) && i.armed { return .disarm }
        return .none
    }

    private(set) var armed = false
    private var helperKnown: Bool?
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    private var watchdog: Process?
    private var closedAt: Date?
    private var finishing = false
    private var checking = false

    private var marker: URL { Paths.support.appendingPathComponent("lidguard-armed") }
    private var beat: URL { Paths.support.appendingPathComponent("lidguard.beat") }

    /// Sleep is, or was until the app died, turned off by this guard and not by the switch in the sidebar.
    var holds: Bool { armed || changing || FileManager.default.fileExists(atPath: marker.path) }
    var changing: Bool { checking || finishing }

    /// Keep Awake with the lid closed takes over: sleep stays off, and nothing here turns it on again.
    func handOver() {
        watchdog?.terminate()
        watchdog = nil
        armed = false
        try? FileManager.default.removeItem(at: marker)
    }

    var enabled: Bool { UserDefaults.standard.bool(forKey: Prefs.lidGrace) }
    var untilDone: Bool { UserDefaults.standard.bool(forKey: Prefs.lidUntilDone) }

    func start() {
        guard Lifecycle.isPrimary, timer == nil else { return }
        // A run that died armed (the watchdog normally catches it): sleep back on.
        if FileManager.default.fileExists(atPath: marker.path) {
            Task { await Self.pmset(disable: false); try? FileManager.default.removeItem(at: marker) }
        }
        Task { _ = await refreshHelper() }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            Task { @MainActor in LidGuard.shared.tick() }
        }
    }

    /// Whether the sudoers rule lets this user run the pmset commands without a password.
    @discardableResult
    func refreshHelper() async -> Bool {
        let r = await Shell.run("/usr/bin/sudo", ["-n", "-l", "/usr/bin/pmset", "-a", "disablesleep", "1"], timeout: 10)
        helperKnown = r.status == 0
        return r.status == 0
    }

    var helperInstalled: Bool? { helperKnown }

    private var busySessions: [AgentSession] {
        AppModel.shared.sessions.workingSessions.filter { $0.state.busy && $0.state != .waiting }
    }

    private func tick() {
        // Three minutes are for turns that end; a chat that goes on after a reset, or a phone that may write, counts only when the lid may stay closed until then.
        let needs = SleepGuard.needs(), busy = needs.working > 0 || (enabled && untilDone && (needs.waiting > 0 || needs.phone))
        // Nothing working and nothing armed: there is nothing to guard, so the battery and the lid aren't asked.
        if !busy, !armed, activity == nil, closedAt == nil { return }
        // Agents working: no idle sleep and no App Nap (timers stay on time), with or without the helper.
        if busy, activity == nil {
            // No App Nap; idle sleep follows Settings › Keep the Mac awake while agents work (SleepGuard's assertion).
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep], reason: "\(AppInfo.name) agents are working")
        } else if !busy, let a = activity {
            ProcessInfo.processInfo.endActivity(a)
            activity = nil
        }
        guard !changing, !SleepSwitch.shared.turning else { return }
        if armed { try? Data().write(to: beat) }
        let power = Self.power()
        let lid = Self.lidClosed() ?? false
        if lid, closedAt == nil { closedAt = Date(); if armed { noteClosed() } }
        if !lid { closedAt = nil }
        let input = Input(enabled: enabled && SleepSwitch.shared.stage != .forbid, helper: helperKnown ?? false, busy: busy, armed: armed, lidClosed: lid,
                          externalDisplay: lid && !NSScreen.screens.isEmpty, onBattery: power.onBattery,
                          battery: power.percent, closedFor: closedAt.map { Date().timeIntervalSince($0) } ?? 0, untilDone: untilDone)
        switch Self.decide(input) {
        case .none, .wait: break
        case .arm:
            checking = true
            Task {
                if await arm() == false { helperKnown = false }
                checking = false
            }
        case .disarm:
            checking = true
            Task { await disarm(); checking = false }
        case .finish:
            finishing = true
            Task { await finish(lowBattery: power.onBattery && (power.percent ?? 100) <= Self.lowBattery) }
        }
    }

    private func noteClosed() {
        for s in busySessions { s.append(.note(untilDone ? "Lid closed: the Mac stays awake until the work is done." : "Lid closed: the Mac stays awake up to 3 minutes so this turn can finish.")) }
    }

    private func arm() async -> Bool {
        guard await Self.pmset(disable: true) else { return false }
        armed = true
        try? Data().write(to: marker)
        try? Data().write(to: beat)
        startWatchdog()
        return true
    }

    private func disarm() async {
        watchdog?.terminate()
        watchdog = nil
        _ = await Self.pmset(disable: false)
        armed = false
        try? FileManager.default.removeItem(at: marker)
    }

    /// Time is up, the battery is low or every turn ended: stop what still runs (it continues on wake), turn sleep
    /// back on and sleep now.
    private func finish(lowBattery: Bool) async {
        let left = busySessions
        let why = lowBattery ? "The battery is low" : "The lid stayed closed for 3 minutes"
        for s in left {
            SleepGuard.shared.markPaused(s, note: "\(why): stopped here so the Mac can sleep. It continues when the Mac wakes.")
            s.engine?.interrupt()
        }
        AppModel.shared.sessions.save()
        if !left.isEmpty { try? await Task.sleep(nanoseconds: 2_000_000_000) }
        await disarm()
        if Self.lidClosed() == true, NSScreen.screens.isEmpty {
            _ = await Shell.run("/usr/bin/pmset", ["sleepnow"], timeout: 10)
        }
        closedAt = nil
        finishing = false
    }

    /// Turns sleep back on when the app dies or stops beating for a minute (a hang), whatever happens to the app.
    private func startWatchdog() {
        watchdog?.terminate()
        let script = """
        while /bin/kill -0 "$1" 2>/dev/null; do
          now=$(/bin/date +%s); beat=$(/usr/bin/stat -f %m "$2" 2>/dev/null || echo 0)
          [ $((now - beat)) -gt 60 ] && break
          /bin/sleep 5
        done
        /usr/bin/sudo -n /usr/bin/pmset -a disablesleep 0
        /bin/rm -f "$3"
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "lidguard", String(getpid()), beat.path, marker.path]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        watchdog = p
    }

    // MARK: system

    @discardableResult
    nonisolated static func pmset(disable: Bool) async -> Bool {
        let r = await Shell.run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", disable ? "1" : "0"], timeout: 10)
        return r.status == 0
    }

    /// The lid as the power manager sees it (no admin rights needed). Nil on a Mac without a lid.
    nonisolated static func lidClosed() -> Bool? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool
    }

    nonisolated static func power() -> (onBattery: Bool, percent: Int?) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return (false, nil) }
        for src in list {
            guard let d = IOPSGetPowerSourceDescription(info, src)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            let cur = d[kIOPSCurrentCapacityKey] as? Int, max = d[kIOPSMaxCapacityKey] as? Int
            let pct = (cur != nil && max != nil && max! > 0) ? cur! * 100 / max! : nil
            return (d[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue, pct)
        }
        return (false, nil)
    }

    // MARK: the one-time setup

    /// Installs the sudoers rule (asks for the admin password once). Only `pmset -a disablesleep 1` and `0`.
    func installHelper() async -> String? {
        let user = NSUserName()
        guard user.range(of: #"^[A-Za-z_][A-Za-z0-9_.-]*$"#, options: .regularExpression) != nil else { return "Unexpected user name." }
        let rule = "\(user) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0"
        let sh = "f=$(/usr/bin/mktemp) && /bin/echo '\(rule)' > $f && /usr/sbin/visudo -cf $f >/dev/null && /usr/bin/install -m 0440 -o root -g wheel $f \(Self.sudoersFile); r=$?; /bin/rm -f $f; exit $r"
        let prompt = "\(AppInfo.name) needs your password once so it can turn this Mac's sleep off and on."
        let script = "do shell script \"\(sh)\" with administrator privileges with prompt \"\(prompt)\""
        let r = await Shell.run("/usr/bin/osascript", ["-e", script], timeout: 300)
        _ = await refreshHelper()
        if helperKnown == true { return nil }
        return r.err.contains("-128") ? "Cancelled." : (r.err.trimmed.isEmpty ? "Couldn't install it." : r.err.trimmed.clipped(200))
    }

    func removeHelper() async {
        if armed { await disarm() }
        let script = "do shell script \"/bin/rm -f \(Self.sudoersFile)\" with administrator privileges"
        _ = await Shell.run("/usr/bin/osascript", ["-e", script], timeout: 300)
        _ = await refreshHelper()
    }

    /// `CoworkerCode --lidguard`: what the guard sees and would do now. Changes nothing.
    static func report() async -> String {
        let p = power()
        let helper = await shared.refreshHelper()
        let lid = lidClosed()
        let i = Input(enabled: UserDefaults.standard.bool(forKey: Prefs.lidGrace), helper: helper, busy: true, armed: false,
                      lidClosed: lid ?? false, externalDisplay: (lid ?? false) && !NSScreen.screens.isEmpty,
                      onBattery: p.onBattery, battery: p.percent)
        return """
        lid closed: \(lid.map { $0 ? "yes" : "no" } ?? "no lid")
        power: \(p.onBattery ? "battery" : "AC"), \(p.percent.map { "\($0)%" } ?? "no battery")
        displays: \(NSScreen.screens.count)
        setting on: \(i.enabled)\(shared.untilDone ? ", until the work is done" : "")
        helper (sudoers rule): \(helper ? "installed" : "not installed")
        sleep in macOS: \(SleepSwitch.systemOff() ? "turned off (Keep Awake with the lid closed)" : "on")
        with an agent working now it would: \(decide(i))
        """
    }
}
