import SwiftUI
import AppKit
import IOKit

// The switch for the Mac's sleep at the sidebar's foot (30 Dec 2026). It is one icon, the face of the mode that is on. A click shows the three modes,
// Allow Sleep, Awake While Working and Keep Awake, each with a small switch of its own: Work with lid closed (31 Dec 2026).
//
// Allow Sleep: the Mac sleeps as macOS is set, also in the middle of a chat's work.
//   With the lid closed too: Settings' "Keep working after the lid closes", up to 3 minutes, so that turns can end (LidGuard).
// Awake While Working: a chat at work, or one that goes on by itself later, holds the Mac. It is the same switch as the one in Settings › Chats
// (CloudPrefs.keepAwake): turned there it changes here, and the other way round. On from the start.
//   With the lid closed too: the same setting for the lid, until the work is done.
// Keep Awake: the app holds the Mac awake as long as it runs, and the screen on, so that no screen saver starts (SleepGuard's two
//   assertions). Closing the lid still sleeps.
//   With the lid closed too (`forbid`): macOS's own switch, `pmset -a disablesleep 1`. It is the system's, so it stays when the app quits, and one
//   that somebody turned in a terminal shows here as well.
// The lid needs the password once (LidGuard.installHelper).

enum SleepStage: String, CaseIterable, Identifiable {
    case allow, working, awake, forbid
    var id: String { rawValue }

    var title: String {
        switch self { case .allow: return "Allow Sleep"; case .working: return "Awake While Working"; case .awake: return "Keep Awake"; case .forbid: return "Keep Awake with the lid closed" }
    }
    /// The modes there are to pick; `forbid` is Keep Awake with the lid closed.
    static let modes: [SleepStage] = [.allow, .working, .awake]
    var mode: SleepStage { self == .forbid ? .awake : self }
    /// It holds the Mac with nothing at work too.
    var always: Bool { self == .awake || self == .forbid }
    /// What it does, under its name. `minutes`: with the lid closed, Allow Sleep gives the chats three minutes.
    func short(minutes: Bool = false) -> String {
        switch mode { case .allow: return minutes ? "Chats get 3 more minutes" : "Even while chats work"; case .working: return "Until the chats are done"; default: return "No sleep, no screen saver" }
    }
    /// The tooltip.
    var words: String {
        switch self {
        case .allow: return "Allow Sleep: the Mac sleeps as macOS is set, also while a chat works"
        case .working: return "Awake While Working: the Mac doesn't go to sleep by itself while a chat works or waits for a usage limit. Closing the lid still does it, unless Work with lid closed is on"
        case .awake: return "Keep Awake: the Mac doesn't go to sleep by itself and no screen saver starts while \(AppInfo.name) is open, so the screen stays on. Closing the lid still puts it to sleep, unless Work with lid closed is on"
        case .forbid: return "Keep Awake with the lid closed: nothing puts the Mac to sleep, also when \(AppInfo.name) is closed. While it is open, no screen saver starts either"
        }
    }
}

@MainActor
final class SleepSwitch: ObservableObject {
    static let shared = SleepSwitch()
    /// The stage you picked, of those that are the app's own. `forbid` is read from macOS.
    static let key = "sleepStage"
    /// Whether the lid may be closed in a mode that isn't on now: it is so again when that one is picked.
    nonisolated static func lidKey(_ mode: SleepStage) -> String { "sleepLid." + mode.rawValue }

    /// What it reads and turns outside the app.
    struct Hands {
        /// Whether macOS has sleep turned off.
        var off: () -> Bool
        /// Whether a phone may write to this Mac: until you pick a stage, that keeps it awake.
        var phone: () -> Bool
        /// Whether a chat at work holds the Mac, which Settings can turn too.
        var chats: () -> Bool = { true }
        /// Gets the leave to turn it, with the password the first time. What went wrong, or nil.
        var leave: () async -> String?
        var turn: (Bool) async -> Bool
        /// Whether this Mac has a lid at all.
        var hasLid: () -> Bool = { true }
    }
    /// Test runs and pictures have a made-up Mac: they never turn this one's sleep.
    var hands = Lifecycle.isPrimary ? SleepSwitch.real : SleepSwitch.madeUp()

    @Published private(set) var stage = SleepStage.allow { didSet { seeLid() } }
    /// The mode that is on holds with the lid closed too.
    @Published private(set) var lid = false
    /// Waiting for the password, or for macOS.
    @Published private(set) var busy = false
    @Published private(set) var trouble: String?
    /// macOS's switch is being turned just now: LidGuard keeps its hands off it.
    private(set) var turning = false

    private init() { look() }

    private static let real = Hands(off: { SleepSwitch.systemOff() },
                                    phone: { UserDefaults.standard.bool(forKey: CloudPrefs.reachable) && PhoneLink.signedIn() },
                                    chats: { UserDefaults.standard.bool(forKey: CloudPrefs.keepAwake) },
                                    leave: { await LidGuard.shared.refreshHelper() ? nil : await LidGuard.shared.installHelper() },
                                    turn: { await LidGuard.pmset(disable: $0) },
                                    hasLid: { LidGuard.lidClosed() != nil })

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

    /// The stage that is in force. `lid`: LidGuard has sleep turned off for a closing lid, which is not `forbid`. Pure.
    nonisolated static func shown(picked: SleepStage?, off: Bool, lid: Bool, phone: Bool, chats: Bool) -> SleepStage {
        if off && !lid { return .forbid }
        if picked == .awake || phone && (picked == nil || picked == .forbid) { return .awake }
        return chats ? .working : .allow
    }

    /// Reads it again: every 5 seconds with SleepGuard's tick.
    func look() {
        guard !busy else { return }
        let now = Self.shown(picked: UserDefaults.standard.string(forKey: Self.key).flatMap(SleepStage.init(rawValue:)), off: hands.off(), lid: LidGuard.shared.holds, phone: hands.phone(), chats: hands.chats())
        if now != stage { stage = now }
        seeLid()
    }

    /// Whether the lid may be closed in the stage that is on. `guards`: Settings has "Keep working after the lid closes" on. Pure.
    nonisolated static func lid(_ stage: SleepStage, guards: Bool) -> Bool { stage == .forbid || stage != .awake && guards }
    private func seeLid() {
        let now = Self.lid(stage, guards: LidGuard.shared.enabled)
        if now != lid { lid = now }
    }
    /// The switch at a mode: as it is in force, or as it was when that mode was left.
    func lid(at mode: SleepStage) -> Bool { mode == stage.mode ? lid : Self.kept(UserDefaults.standard.object(forKey: Self.lidKey(mode)) as? Bool, mode, guards: LidGuard.shared.enabled) }
    /// A mode that was never on has the lid as Settings has it; Keep Awake only when you turned it on there. Pure.
    nonisolated static func kept(_ was: Bool?, _ mode: SleepStage, guards: Bool) -> Bool { was ?? (mode != .awake && guards) }

    /// A click in the panel: on a mode, or on the switch at one, which picks the mode too.
    func pick(_ mode: SleepStage, lid want: Bool? = nil) async {
        guard !busy, want != nil || mode != stage.mode else { return }
        trouble = nil
        let d = UserDefaults.standard, closed = want ?? lid(at: mode), left = stage.mode, was = lid
        if mode != .awake, closed, !LidGuard.shared.enabled {
            busy = true
            let why = await hands.leave()
            busy = false
            if let why { if why != "Cancelled." { say(why) }; return }
        }
        let to: SleepStage = mode == .awake && closed ? .forbid : mode
        if to != stage { await set(to); guard stage == to else { return } }
        // `forbid` needs nothing of the guard: it does nothing then.
        if to != .forbid { d.set(mode != .awake && closed, forKey: Prefs.lidGrace) }
        if mode != .awake, closed { d.set(mode == .working, forKey: Prefs.lidUntilDone) }
        d.set(was, forKey: Self.lidKey(left))
        d.set(closed, forKey: Self.lidKey(mode))
        seeLid()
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
        if to == .allow || to == .working { UserDefaults.standard.set(to == .working, forKey: CloudPrefs.keepAwake) }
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

/// The line at the sidebar's foot: the icon for the Mac's sleep, and beside it the phone (PhoneDevices.swift), where this Mac has a line to one.
struct SleepPill: View {
    @ObservedObject private var sleep = SleepSwitch.shared
    @ObservedObject private var phones = PhoneDevices.shared
    static let row: CGFloat = 28

    var body: some View {
        HStack(spacing: 0) {
            SleepButton()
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

/// The face of the mode that is on. A click shows all of them.
private struct SleepButton: View {
    @ObservedObject private var sleep = SleepSwitch.shared
    @State private var open = false
    @State private var hovering = false

    var body: some View {
        let words = "The Mac's sleep: " + sleep.stage.mode.title + (sleep.lid ? ", with the lid closed too" : "")
        Button { open.toggle() } label: {
            SleepFace(mode: sleep.stage.mode)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Theme.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(open || hovering || sleep.stage != .allow ? Theme.text1 : Theme.text2)
        .onHover { hovering = $0 }
        .help(words).accessibilityLabel(words)
        .opacity(sleep.busy ? 0.5 : 1)
        .popover(isPresented: $open, arrowEdge: .top) { SleepPanel().modifier(AsWindow()) }
        .onReceive(NotificationCenter.default.publisher(for: SidebarShots.open)) { open = $0.object as? String == "sleep" }
    }
}

/// A small solid face for each mode, on a grid of 16: asleep, at work with a wrench, and wide awake with stars for eyes.
struct SleepFace: View {
    let mode: SleepStage
    var size: CGFloat = 17

    var body: some View {
        Canvas { c, s in
            c.scaleBy(x: s.width / 16, y: s.height / 16)
            c.drawLayer { l in
                let ink = GraphicsContext.Shading.foreground
                func line(_ w: CGFloat, _ p: Path) { l.stroke(p, with: ink, style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round)) }
                func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) { l.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: ink) }
                dot(8, 8.5, 6.825)
                // What stands before the face, with a gap around it.
                if mode == .allow {
                    l.blendMode = .destinationOut; line(3.3, Self.z)
                    l.blendMode = .normal; line(1.25, Self.z)
                } else if mode == .working {
                    l.blendMode = .destinationOut; line(3.6, Self.handle); line(3.6, Self.jaw)
                    l.blendMode = .normal; line(1.7, Self.handle); line(1.4, Self.jaw)
                }
                // Eyes and mouth are cut out of it.
                l.blendMode = .destinationOut
                switch mode {
                case .allow:
                    line(1.25, Self.curve(4.3, 8.1, 2.3, 0.5, 0.8)); line(1.25, Self.curve(9.2, 8.1, 2.3, 0.5, 0.8))
                    dot(8, 11.5, 1.1)
                case .working:
                    dot(5.7, 7.2, 1.05); dot(9.9, 7.2, 1.05)
                    line(1.25, Path { $0.move(to: CGPoint(x: 5, y: 10.7)); $0.addCurve(to: CGPoint(x: 8.2, y: 11.9), control1: CGPoint(x: 5.8, y: 11.7), control2: CGPoint(x: 7, y: 12.1)) })
                default:
                    l.fill(Self.star(5.4, 7.2), with: ink); l.fill(Self.star(10.6, 7.2), with: ink); l.fill(Self.grin, with: ink)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private static let z = Path { $0.addLines([CGPoint(x: 11.7, y: 1.3), CGPoint(x: 14.6, y: 1.3), CGPoint(x: 11.7, y: 4.6), CGPoint(x: 14.6, y: 4.6)]) }
    private static let handle = Path { $0.addLines([CGPoint(x: 10.6, y: 15.1), CGPoint(x: 12.9, y: 12.2)]) }
    private static let jaw = Path { $0.addArc(center: CGPoint(x: 13.25, y: 10.87), radius: 1.95, startAngle: .degrees(0.8), endAngle: .degrees(233.8), clockwise: false) }
    private static let grin = Path {
        $0.move(to: CGPoint(x: 5.2, y: 10.7)); $0.addLine(to: CGPoint(x: 10.8, y: 10.7))
        $0.addCurve(to: CGPoint(x: 8, y: 13.3), control1: CGPoint(x: 10.8, y: 12.14), control2: CGPoint(x: 9.55, y: 13.3))
        $0.addCurve(to: CGPoint(x: 5.2, y: 10.7), control1: CGPoint(x: 6.45, y: 13.3), control2: CGPoint(x: 5.2, y: 12.14))
        $0.closeSubpath()
    }
    private static func star(_ x: CGFloat, _ y: CGFloat) -> Path {
        Path { p in
            p.addLines((0..<10).map { i in
                let a = CGFloat(i) * .pi / 5 - .pi / 2, r: CGFloat = i % 2 == 0 ? 2.35 : 1.13
                return CGPoint(x: x + r * cos(a), y: y + r * sin(a))
            })
            p.closeSubpath()
        }
    }
    /// A small bow that hangs down, for an eye that is shut.
    private static func curve(_ x: CGFloat, _ y: CGFloat, _ wide: CGFloat, _ inset: CGFloat, _ deep: CGFloat) -> Path {
        Path { $0.move(to: CGPoint(x: x, y: y)); $0.addCurve(to: CGPoint(x: x + wide, y: y), control1: CGPoint(x: x + inset, y: y + deep), control2: CGPoint(x: x + wide - inset, y: y + deep)) }
    }
}

/// The three modes, each with what it does and a switch for the closed lid. It stays open for both: a click beside it closes it.
struct SleepPanel: View {
    @ObservedObject private var sleep = SleepSwitch.shared

    var body: some View {
        let hasLid = sleep.hands.hasLid() || sleep.lid
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text("Sleep").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text1)
                Spacer()
                if hasLid { Text("Work with lid closed").font(.system(size: 11)).foregroundStyle(Theme.text3) }
            }
            .padding(.horizontal, 8).padding(.bottom, 6)
            VStack(spacing: 0) {
                ForEach(SleepStage.modes) { SleepRow(mode: $0, on: $0 == sleep.stage.mode, lid: hasLid ? sleep.lid(at: $0) : nil) }
            }
        }
        .disabled(sleep.busy)
        .padding(.horizontal, 8).padding(.top, 12).padding(.bottom, 8)
        .frame(width: Self.width)
        .animation(.snappy(duration: 0.2), value: sleep.stage)
        .animation(.snappy(duration: 0.2), value: sleep.lid)
        .accessibilityElement(children: .contain).accessibilityLabel("The Mac's sleep")
    }
    static let width: CGFloat = 270
}

private struct SleepRow: View {
    let mode: SleepStage, on: Bool
    /// Its switch for the closed lid. nil: this Mac has none.
    let lid: Bool?
    static let height: CGFloat = 42, switchWide: CGFloat = 40
    /// What is left for the words, beside the face, the tick and the switch.
    static let words = SleepPanel.width - 2 * 8 - switchWide - (8 + 28 + 10) - 4 - (4 + 12)
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            Button { Task { await SleepSwitch.shared.pick(mode) } } label: {
                HStack(spacing: 0) {
                    SleepFace(mode: mode).foregroundStyle(on ? Theme.text1 : Theme.text2)
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.text1.opacity(0.06)))
                        .padding(.trailing, 10)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(mode.title).font(.system(size: 12.5)).foregroundStyle(Theme.text1)
                        Text(mode.short(minutes: lid == true && !(on && LidGuard.shared.untilDone))).font(.system(size: 11)).foregroundStyle(Theme.text3)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 4)
                    if on { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.accent) }
                }
                .padding(.leading, 8).padding(.trailing, 4).frame(height: Self.height).contentShape(Rectangle())
            }
            .help(mode.words).accessibilityAddTraits(on ? .isSelected : [])
            if let lid {
                Button { Task { await SleepSwitch.shared.pick(mode, lid: !lid) } } label: {
                    Capsule().fill(lid ? Theme.accent : Theme.text1.opacity(0.18)).frame(width: 24, height: 14)
                        .overlay(alignment: lid ? .trailing : .leading) { Circle().fill(.white).frame(width: 10, height: 10).padding(2) }
                        .opacity(on ? 1 : 0.5)
                        .frame(width: Self.switchWide, height: Self.height).contentShape(Rectangle())
                }
                .help(lidWords).accessibilityLabel(mode.title + " with the lid closed").accessibilityValue(lid ? "On" : "Off")
            }
        }
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hovering ? Theme.hover : .clear))
        .onHover { hovering = $0 }
    }

    private var lidWords: String {
        let what: String
        switch mode {
        case .allow: what = "With the lid closed, running chats get up to 3 minutes to finish, then the Mac sleeps"
        case .working: what = "With the lid closed, the Mac stays awake until the chats are done"
        default: what = "With the lid closed, the Mac stays awake until you turn this off"
        }
        return what + ". It asks for your password once. A closed Mac at work gets warm, so not in a bag"
    }
}

// MARK: - Checks

@MainActor
enum SleepSwitchTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        func shown(_ p: SleepStage?, off: Bool = false, lid: Bool = false, phone: Bool = false, chats: Bool = false) -> SleepStage { SleepSwitch.shown(picked: p, off: off, lid: lid, phone: phone, chats: chats) }
        check("sleep switch: what you picked is what it shows", shown(.allow) == .allow && shown(.awake) == .awake && shown(.allow, phone: true) == .allow, "")
        check("sleep switch: Awake While Working is the switch in Settings, whichever way it was turned", shown(.allow, chats: true) == .working && shown(.working) == .allow && shown(nil, chats: true) == .working && shown(.awake, chats: true) == .awake && shown(nil, off: true, chats: true) == .forbid, "")
        check("sleep switch: until then a signed-in phone keeps the Mac awake", shown(nil) == .allow && shown(nil, phone: true) == .awake, "")
        check("sleep switch: sleep turned off in macOS is Keep Awake with the lid closed, whoever did it", SleepStage.allCases.allSatisfy { shown($0, off: true) == .forbid } && shown(nil, off: true) == .forbid, "")
        check("sleep switch: but not while it is off for a closing lid", shown(.allow, off: true, lid: true) == .allow && shown(.awake, off: true, lid: true) == .awake, "")
        check("sleep switch: turned on again in macOS it is no more", shown(.forbid) == .allow && shown(.forbid, phone: true) == .awake, "")

        typealias G = SleepGuard
        let none = G.Needs(), works = G.Needs(working: 1)
        check("sleep switch: Keep Awake holds the Mac with nothing at work, with the lid closed too", [SleepStage.awake, .forbid].allSatisfy { G.wantAwake(enabled: false, none, stage: $0) && !G.mayIdleSleep(enabled: false, none, stage: $0) }, "")
        check("sleep switch: Awake While Working only for a chat at work", !G.wantAwake(enabled: true, none, stage: .working) && G.wantAwake(enabled: true, works, stage: .working) && !G.mayIdleSleep(enabled: true, works, stage: .working), "")
        check("sleep switch: Allow Sleep only for a chat at work, where Settings says so", !G.wantAwake(enabled: true, none, stage: .allow) && G.wantAwake(enabled: true, works, stage: .allow) && G.mayIdleSleep(enabled: false, works, stage: .allow), "")
        let said = SleepStage.allCases.map { G.words(enabled: true, none, refused: false, stage: $0) }
        check("sleep switch: Settings says which stage holds the Mac", said[0].contains("may sleep") && said[1].contains("may sleep") && said[2].contains("Keep Awake") && said[3].contains("with the lid closed"), "\(said)")
        check("sleep switch: the lid counts in Keep Awake as macOS has it, and in the others as Settings has it",
              SleepSwitch.lid(.forbid, guards: false) && !SleepSwitch.lid(.awake, guards: true) && [SleepStage.allow, .working].allSatisfy { SleepSwitch.lid($0, guards: true) && !SleepSwitch.lid($0, guards: false) }, "")
        check("sleep switch: a mode that was never on has the lid as Settings has it, and then as you left it",
              SleepSwitch.kept(nil, .working, guards: true) && !SleepSwitch.kept(nil, .working, guards: false) && !SleepSwitch.kept(nil, .awake, guards: true) && !SleepSwitch.kept(false, .working, guards: true) && SleepSwitch.kept(true, .awake, guards: false), "")
        check("sleep switch: three modes, and the one with the lid closed is Keep Awake", SleepStage.modes.count == 3 && SleepStage.allCases.allSatisfy { SleepStage.modes.contains($0.mode) } && SleepStage.forbid.mode == .awake, "")
        func wide(_ t: String, _ size: CGFloat) -> CGFloat { (t as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)]).width }
        let lines: [CGFloat] = SleepStage.modes.flatMap { m -> [CGFloat] in [wide(m.title, 12.5), wide(m.short(), 11), wide(m.short(minutes: true), 11)] }
        check("sleep switch: every line fits beside the tick and the switch", lines.allSatisfy { $0 <= SleepRow.words }, "\(SleepRow.words): \(lines)")
        // Each mode has a solid face of its own, with eyes and a mouth cut out.
        func dark(_ m: SleepStage) -> Int {
            let r = ImageRenderer(content: SleepFace(mode: m, size: 64).foregroundStyle(.black))
            guard let i = r.cgImage else { return 0 }
            let b = NSBitmapImageRep(cgImage: i)
            return (0..<b.pixelsHigh).reduce(0) { n, y in n + (0..<b.pixelsWide).filter { (b.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.5 }.count }
        }
        let faces = SleepStage.modes.map { dark($0) }
        check("sleep switch: each has a solid face of its own", Set(faces).count == 3 && faces.allSatisfy { $0 > 64 * 64 * 4 / 10 && $0 < 64 * 64 * 6 / 10 }, "\(faces)")
        check("sleep switch: a test run never turns this Mac's sleep", Lifecycle.developerRun && !Lifecycle.isPrimary && !SleepSwitch.shared.hands.off(), "")
    }

    /// Clicks on the icon and in what it shows, on a made-up Mac. `x`, `y`: the icon's middle.
    static func clicks(_ x: CGFloat, _ y: CGFloat, click: (String, CGFloat, CGFloat, () -> Bool) async -> Void, check: (String, Bool, String) -> Void) async {
        let s = SleepSwitch.shared
        func panel() -> NSWindow? { NSApp.windows.first { String(describing: type(of: $0)).contains("Popover") && $0.isVisible } }
        /// A click in the panel, so far under its top, on a mode or on its switch, as a mouse gives it.
        func press(_ what: String, _ down: CGFloat, lid: Bool = false, _ done: () -> Bool) async {
            for _ in 0..<3 where !done() {
                guard let w = panel(), let c = w.contentView else { break }
                for (i, t) in [NSEvent.EventType.leftMouseDown, .leftMouseUp].enumerated() {
                    if let e = NSEvent.mouseEvent(with: t, location: NSPoint(x: c.frame.minX + (lid ? SleepPanel.width - 8 - SleepRow.switchWide / 2 : 100), y: c.frame.maxY - down), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: w.windowNumber, context: nil, eventNumber: i, clickCount: 1, pressure: i == 0 ? 1 : 0) { NSApp.postEvent(e, atStart: false) }
                    try? await Task.sleep(for: .milliseconds(60))
                }
                for _ in 0..<40 where !done() { try? await Task.sleep(for: .milliseconds(50)) }
            }
            check(what, done(), "\(s.stage) \(s.lid)")
            try? await Task.sleep(for: .milliseconds(300))
        }
        let allow: CGFloat = 57, working = allow + SleepRow.height, awake = working + SleepRow.height
        func guards(_ on: Bool, done: Bool) -> Bool { LidGuard.shared.enabled == on && (!on || LidGuard.shared.untilDone == done) }
        s.demo(.allow)
        try? await Task.sleep(for: .milliseconds(500))
        await click("sleep switch: a click on the face shows the modes", x, y) { panel() != nil }
        try? await Task.sleep(for: .milliseconds(400))
        await press("sleep switch: Keep Awake keeps the Mac awake", awake) { s.stage == .awake && !s.lid && !s.busy }
        await press("sleep switch: its switch turns sleep off in macOS, for the lid", awake, lid: true) { s.stage == .forbid && s.lid && s.hands.off() && !s.busy }
        await press("sleep switch: Awake While Working has a switch of its own, and gives macOS its sleep back", working) { s.stage == .working && !s.lid && !s.hands.off() && !s.busy }
        check("sleep switch: and Settings has it on, without the lid", SleepGuard.enabled && guards(false, done: false), "")
        await press("sleep switch: with the lid closed until the work is done", working, lid: true) { s.stage == .working && s.lid && guards(true, done: true) && !s.busy }
        await press("sleep switch: the switch at Allow Sleep picks it too, for 3 minutes", allow, lid: true) { s.stage == .allow && s.lid && guards(true, done: false) && !SleepGuard.enabled && !s.busy }
        await press("sleep switch: and off again", allow, lid: true) { s.stage == .allow && !s.lid && guards(false, done: false) && !s.busy }
        await press("sleep switch: Keep Awake has the lid as it was when it was left", awake) { s.stage == .forbid && s.lid && !s.busy }
        await press("sleep switch: and Awake While Working too", working) { s.stage == .working && s.lid && guards(true, done: true) && !s.busy }
        await click("sleep switch: a second click on the face closes them", x, y) { panel() == nil }
        s.demo(.allow, SleepSwitch.madeUp(leave: "Cancelled."))
        await s.set(.forbid)
        check("sleep switch: without the password everything stays as it was", s.stage == .allow && !s.hands.off() && s.trouble == nil && !s.busy, "\(s.stage) \(s.trouble ?? "-")")
        s.demo(.forbid, SleepSwitch.madeUp(off: true, leave: "No."))
        await s.set(.awake)
        check("sleep switch: what went wrong is said, and the stage stays", s.stage == .forbid && s.hands.off() && s.trouble == "No.", "\(s.stage) \(s.trouble ?? "-")")
        s.demo(.allow)
        for k in [SleepSwitch.key, CloudPrefs.keepAwake, Prefs.lidGrace, Prefs.lidUntilDone] + SleepStage.modes.map(SleepSwitch.lidKey) { UserDefaults.standard.removeObject(forKey: k) }
    }
}
