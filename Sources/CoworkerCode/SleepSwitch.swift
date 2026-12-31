import SwiftUI
import AppKit
import IOKit

// The small switch at the sidebar's foot with three stages: Allow Sleep, Keep Awake and Forbid Sleep (30 Dec 2026).
//
// Allow Sleep: the Mac sleeps as macOS is set; only a chat at work still holds it, while Settings › Chats says so.
// Keep Awake: the app holds the Mac awake as long as it runs (SleepGuard's assertion). Closing the lid still sleeps.
// Forbid Sleep: macOS's own switch, `pmset -a disablesleep 1`, which holds with the lid closed too. It is the system's, so it stays when the
// app quits, and one that somebody turned in a terminal shows here as well. Turning it needs the password once (LidGuard.installHelper).

enum SleepStage: String, CaseIterable, Identifiable {
    case allow, awake, forbid
    var id: String { rawValue }

    var title: String {
        switch self { case .allow: return "Allow Sleep"; case .awake: return "Keep Awake"; case .forbid: return "Forbid Sleep" }
    }
    var symbol: String {
        switch self { case .allow: return "moon.zzz"; case .awake: return "cup.and.saucer"; case .forbid: return "nosign" }
    }
    /// The tooltip. `chats`: Settings keeps the Mac awake while a chat works.
    func words(chats: Bool) -> String {
        switch self {
        case .allow: return "Allow Sleep: the Mac sleeps as macOS is set" + (chats ? ", but not while a chat works" : "")
        case .awake: return "Keep Awake: the Mac doesn't go to sleep by itself while \(AppInfo.name) is open. Closing the lid still does it"
        case .forbid: return "Forbid Sleep: nothing puts the Mac to sleep, not even closing the lid. It stays so when \(AppInfo.name) is closed"
        }
    }
}

@MainActor
final class SleepSwitch: ObservableObject {
    static let shared = SleepSwitch()
    /// The stage you picked, of the two that are the app's own. Forbid Sleep is read from macOS.
    static let key = "sleepStage"

    /// What it reads and turns outside the app.
    struct Hands {
        /// Whether macOS has sleep turned off.
        var off: () -> Bool
        /// Whether a phone may write to this Mac: until you pick a stage, that keeps it awake.
        var phone: () -> Bool
        /// Gets the leave to turn it, with the password the first time. What went wrong, or nil.
        var leave: () async -> String?
        var turn: (Bool) async -> Bool
    }
    /// Test runs and pictures have a made-up Mac: they never turn this one's sleep.
    var hands = Lifecycle.isPrimary ? SleepSwitch.real : SleepSwitch.madeUp()

    @Published private(set) var stage = SleepStage.allow
    /// Waiting for the password, or for macOS.
    @Published private(set) var busy = false
    @Published private(set) var trouble: String?
    /// macOS's switch is being turned just now: LidGuard keeps its hands off it.
    private(set) var turning = false

    private init() { look() }

    private static let real = Hands(off: { SleepSwitch.systemOff() },
                                    phone: { UserDefaults.standard.bool(forKey: CloudPrefs.reachable) && PhoneLink.signedIn() },
                                    leave: { await LidGuard.shared.refreshHelper() ? nil : await LidGuard.shared.installHelper() },
                                    turn: { await LidGuard.pmset(disable: $0) })

    static func madeUp(off: Bool = false, phone: Bool = false, leave: String? = nil) -> Hands {
        var off = off
        return Hands(off: { off }, phone: { phone }, leave: { leave }, turn: { off = $0; return true })
    }

    /// macOS's own word on it, without admin rights and without starting a program.
    nonisolated static func systemOff() -> Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "SleepDisabled" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool ?? false
    }

    /// The stage that is in force. `lid`: LidGuard has sleep turned off for a closing lid, which is not Forbid Sleep. Pure.
    nonisolated static func shown(picked: SleepStage?, off: Bool, lid: Bool, phone: Bool) -> SleepStage {
        if off && !lid { return .forbid }
        if let picked, picked != .forbid { return picked }
        return phone ? .awake : .allow
    }

    /// Reads it again: every 5 seconds with SleepGuard's tick.
    func look() {
        guard !busy else { return }
        let now = Self.shown(picked: UserDefaults.standard.string(forKey: Self.key).flatMap(SleepStage.init(rawValue:)), off: hands.off(), lid: LidGuard.shared.holds, phone: hands.phone())
        if now != stage { stage = now }
    }

    func set(_ to: SleepStage) async {
        guard !busy, to != stage else { return }
        busy = true
        trouble = nil
        defer { busy = false }
        if to == .forbid || stage == .forbid {
            if let why = await hands.leave() {
                // You closed the password's window yourself: nothing to say about that.
                if why != "Cancelled." { say(why) }
                return
            }
            for _ in 0..<100 where LidGuard.shared.changing { try? await Task.sleep(for: .milliseconds(50)) }
            turning = true
            defer { turning = false }
            let want = to == .forbid, asked = await hands.turn(want)
            // macOS takes it a moment after pmset has ended.
            for _ in 0..<60 where asked && hands.off() != want { try? await Task.sleep(for: .milliseconds(50)) }
            guard asked, hands.off() == want else { return say("macOS didn't change it") }
            if want { LidGuard.shared.handOver() }
        }
        if to != .forbid { UserDefaults.standard.set(to.rawValue, forKey: Self.key) }
        stage = to
        SleepGuard.shared.stageChanged()
    }

    private func say(_ why: String) {
        trouble = why
        Diagnostics.write("Sleep switch: \(why)")
        Task { try? await Task.sleep(for: .seconds(8)); if trouble == why { trouble = nil } }
    }

    /// For pictures and tests.
    func demo(_ s: SleepStage, _ hands: Hands? = nil) {
        guard Lifecycle.developerRun else { return }
        self.hands = hands ?? Self.madeUp(off: s == .forbid)
        if s == .forbid { UserDefaults.standard.removeObject(forKey: Self.key) } else { UserDefaults.standard.set(s.rawValue, forKey: Self.key) }
        trouble = nil
        stage = s
    }
}

/// One small pill: the three signs, and the name of the stage that is on. Beside it the phone (PhoneDevices.swift), where this Mac has a line to one.
struct SleepPill: View {
    @ObservedObject private var sleep = SleepSwitch.shared
    @ObservedObject private var phones = PhoneDevices.shared
    static let row: CGFloat = 28, part: CGFloat = 24

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) { ForEach(SleepStage.allCases) { SleepPart(stage: $0, on: $0 == sleep.stage) } }
                .padding(2)
                .background(Capsule().fill(Theme.text1.opacity(0.05)))
                .opacity(sleep.busy ? 0.5 : 1)
                .fixedSize()
                .accessibilityElement(children: .contain).accessibilityLabel("The Mac's sleep")
            if phones.here { PhoneButton().padding(.leading, 4) }
            if let t = sleep.trouble {
                Text(t).font(.system(size: 11)).foregroundStyle(Theme.failed).lineLimit(1).truncationMode(.tail).padding(.leading, 8).frame(minWidth: 0, alignment: .leading).help(t)
            }
            Spacer(minLength: 0)
        }
        .frame(height: Self.row)
        .animation(.snappy(duration: 0.2), value: sleep.stage)
        .task { while !Task.isCancelled { phones.look(); try? await Task.sleep(for: .seconds(2)) } }
    }
}

private struct SleepPart: View {
    let stage: SleepStage
    let on: Bool
    @AppStorage(CloudPrefs.keepAwake) private var chats = true
    @State private var hovering = false

    var body: some View {
        Button { Task { await SleepSwitch.shared.set(stage) } } label: {
            HStack(spacing: 4) {
                Image(systemName: stage.symbol).font(.system(size: 10.5, weight: .medium))
                if on { Text(stage.title).font(.system(size: 11, weight: .medium)).lineLimit(1).fixedSize() }
            }
            .padding(.horizontal, on ? 8 : 0)
            .frame(minWidth: SleepPill.part).frame(height: 20)
            .background(Capsule().fill(on ? Theme.rowSelected : hovering ? Theme.hover : .clear))
            .foregroundStyle(on || hovering ? Theme.text1 : Theme.text2)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(stage.words(chats: chats))
        .accessibilityLabel(stage.title).accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - Checks

@MainActor
enum SleepSwitchTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        func shown(_ p: SleepStage?, off: Bool = false, lid: Bool = false, phone: Bool = false) -> SleepStage { SleepSwitch.shown(picked: p, off: off, lid: lid, phone: phone) }
        check("sleep switch: what you picked is what it shows", shown(.allow) == .allow && shown(.awake) == .awake && shown(.allow, phone: true) == .allow, "")
        check("sleep switch: until then a signed-in phone keeps the Mac awake", shown(nil) == .allow && shown(nil, phone: true) == .awake, "")
        check("sleep switch: sleep turned off in macOS is Forbid Sleep, whoever did it", SleepStage.allCases.allSatisfy { shown($0, off: true) == .forbid } && shown(nil, off: true) == .forbid, "")
        check("sleep switch: but not while it is off for a closing lid", shown(.allow, off: true, lid: true) == .allow && shown(.awake, off: true, lid: true) == .awake, "")
        check("sleep switch: turned on again in macOS it is no more", shown(.forbid) == .allow && shown(.forbid, phone: true) == .awake, "")

        typealias G = SleepGuard
        let none = G.Needs(), works = G.Needs(working: 1)
        check("sleep switch: Keep Awake and Forbid Sleep hold the Mac with nothing at work", [SleepStage.awake, .forbid].allSatisfy { G.wantAwake(enabled: false, none, stage: $0) && !G.mayIdleSleep(enabled: false, none, stage: $0) }, "")
        check("sleep switch: Allow Sleep only for a chat at work", !G.wantAwake(enabled: true, none, stage: .allow) && G.wantAwake(enabled: true, works, stage: .allow) && G.mayIdleSleep(enabled: false, works, stage: .allow), "")
        let said = SleepStage.allCases.map { G.words(enabled: true, none, refused: false, stage: $0) }
        check("sleep switch: Settings says which stage holds the Mac", said[0].contains("may sleep") && said[1].contains("Keep Awake") && said[2].contains("Forbid Sleep"), "\(said)")
        check("sleep switch: a test run never turns this Mac's sleep", Lifecycle.developerRun && !Lifecycle.isPrimary && !SleepSwitch.shared.hands.off(), "")
    }

    /// Clicks on the pill in the window, on a made-up Mac. `x`: where it begins. `y`: its middle.
    static func clicks(_ x: CGFloat, _ y: CGFloat, click: (String, CGFloat, CGFloat, () -> Bool) async -> Void, check: (String, Bool, String) -> Void) async {
        let s = SleepSwitch.shared
        func end() -> CGFloat { x + NSHostingController(rootView: SleepPill()).sizeThatFits(in: NSSize(width: 1, height: 60)).width - 2 - SleepPill.part / 2 }
        s.demo(.allow)
        try? await Task.sleep(for: .milliseconds(500))
        await click("sleep switch: a click on the last sign forbids sleep", end(), y) { s.stage == .forbid && !s.busy }
        check("sleep switch: and turned it off in macOS", s.hands.off(), "")
        await click("sleep switch: the middle one keeps the Mac awake", x + 2 + SleepPill.part * 1.5, y) { s.stage == .awake && !s.busy }
        check("sleep switch: and gave macOS its sleep back", !s.hands.off() && UserDefaults.standard.string(forKey: SleepSwitch.key) == "awake", "")
        await click("sleep switch: the first one allows sleep", x + 2 + SleepPill.part / 2, y) { s.stage == .allow }
        s.demo(.allow, SleepSwitch.madeUp(leave: "Cancelled."))
        await s.set(.forbid)
        check("sleep switch: without the password everything stays as it was", s.stage == .allow && !s.hands.off() && s.trouble == nil && !s.busy, "\(s.stage) \(s.trouble ?? "-")")
        s.demo(.forbid, SleepSwitch.madeUp(off: true, leave: "No."))
        await s.set(.awake)
        check("sleep switch: what went wrong is said, and the stage stays", s.stage == .forbid && s.hands.off() && s.trouble == "No.", "\(s.stage) \(s.trouble ?? "-")")
        s.demo(.allow)
        UserDefaults.standard.removeObject(forKey: SleepSwitch.key)
    }
}
