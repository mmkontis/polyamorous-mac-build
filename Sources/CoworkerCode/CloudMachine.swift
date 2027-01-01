import AppKit
import SwiftUI

// The machine the cloud's chats work on (31 Dec 2026): how big it is, how busy, how much memory and disk it has left, and how it gets more.
//
// - In the ⋮ of a chat and of a project, Cloud Machine. Read while the menu is open, and never by waking it.
// - Automatic: 4 processors with 12 GB. Once it was short of processors or memory it is started with 8 and 24 GB, for a day. A machine keeps its
//   size while it runs, so it restarts for that; its files stay. Short of disk or memory it does so while chats work there (CloudGrow.swift), for
//   processors alone once none does. It gets smaller only when it slept anyway.
// - One machine is the most there is of processors: two can't work as one. The service says how big one may be; refused, it stays as it was.

/// How big a machine is.
struct CloudSize: Codable, Equatable, Sendable {
    var vcpu: Double, memoryMib: Int, diskMb: Int

    /// The disk is as big as it comes in both: it costs half a cent an hour, and a full one stopped every chat there.
    static let regular = CloudSize(vcpu: 4, memoryMib: 12_288, diskMb: 40_000)
    static let large = CloudSize(vcpu: 8, memoryMib: 24_576, diskMb: 40_000)
    /// The most every service allows.
    static let before = CloudSize(vcpu: 4, memoryMib: 12_288, diskMb: 20_000)

    var json: JSON { ["vcpu": vcpu, "memoryMib": memoryMib, "diskMb": diskMb] }

    init(vcpu: Double, memoryMib: Int, diskMb: Int) { (self.vcpu, self.memoryMib, self.diskMb) = (vcpu, memoryMib, diskMb) }
    /// As the service says it.
    init?(_ j: Any?) {
        guard let j = j as? JSON, let v = j.n("vcpu"), let m = j.n("memoryMib"), let d = j.n("diskMb") else { return nil }
        self.init(vcpu: v, memoryMib: Int(m), diskMb: Int(d))
    }

    func isLess(than b: CloudSize) -> Bool { vcpu < b.vcpu || memoryMib < b.memoryMib || diskMb < b.diskMb }

    var words: String { "\(vcpu.formatted()) processors · \(memoryMib / 1024) GB · \(diskMb / 1000) GB disk" }

    /// Dollars an hour, as Cloudflare lists it: memory and disk while it is awake, processors only while they work.
    var waiting: Double { (Double(memoryMib) / 1024 * 0.0000025 + Double(diskMb) / 1000 * 0.00000007) * 3600 }
    var working: Double { waiting + vcpu * 0.00002 * 3600 }

    /// The service's answer to a size it doesn't start.
    static func refused(_ e: Error) -> Bool { e.localizedDescription.contains("must be between") }
}

/// What it said of itself last.
struct CloudReading: Equatable, Sendable {
    var size: CloudSize
    var awake = false
    /// 0 to 1: how much of its processors is at work.
    var busy = 0.0
    var memory = 0, memoryFree = 0, disk = 0, diskFree = 0

    enum Short: String { case processors, memory, disk }
    var short: Set<Short> {
        guard awake, memory > 0, disk > 0 else { return [] }
        var out: Set<Short> = []
        if busy > 0.9 { out.insert(.processors) }
        if Double(memoryFree) < 0.15 * Double(memory) { out.insert(.memory) }
        if Double(diskFree) < 0.1 * Double(disk) { out.insert(.disk) }
        return out
    }

    /// So little that it doesn't wait for the chats: the service counts the same (roomShort).
    var tight: Bool { awake && (Double(diskFree) < 0.25 * Double(disk) || Double(memoryFree) < 0.12 * Double(memory)) }

    /// Half a second of its processors, its memory and its disk.
    static let script = "head -1 /proc/stat; sleep 0.5; head -1 /proc/stat; awk '/^MemTotal|^MemAvailable/{print $2}' /proc/meminfo; df -B1 --output=size,avail / | tail -1"

    init(size: CloudSize, awake: Bool = false, busy: Double = 0, memory: Int = 0, memoryFree: Int = 0, disk: Int = 0, diskFree: Int = 0) {
        (self.size, self.awake, self.busy, self.memory, self.memoryFree, self.disk, self.diskFree) = (size, awake, busy, memory, memoryFree, disk, diskFree)
    }

    init?(_ out: String, size: CloudSize) {
        let lines = out.split(separator: "\n").map { $0.split(separator: " ").compactMap { Double($0) } }
        guard lines.count == 5, lines[0].count >= 5, lines[1].count == lines[0].count, let all = lines[2].first, let free = lines[3].first, lines[4].count == 2 else { return nil }
        let d = zip(lines[1], lines[0]).map { max(0, $0 - $1) }, sum = d.prefix(8).reduce(0, +)
        // The fourth and fifth are the time they had nothing to do.
        self.init(size: size, awake: true, busy: sum > 0 ? min(1, max(0, 1 - (d[3] + d[4]) / sum)) : 0,
                  memory: Int(all) * 1024, memoryFree: Int(free) * 1024, disk: Int(lines[4][0]), diskFree: Int(lines[4][1]))
    }
}

@MainActor
final class CloudMachine: ObservableObject {
    static let shared = CloudMachine()

    enum Choice: String, CaseIterable {
        case auto, regular, large
        var title: String {
            switch self {
            case .auto: return "Automatic"
            case .regular: return "4 Processors, 12 GB"
            case .large: return "8 Processors, 24 GB"
            }
        }
        var symbol: String { self == .auto ? "arrow.up.right.circle" : self == .regular ? "square" : "square.grid.2x2" }
    }
    static let choiceKey = "cloudMachineSize", shortKey = "cloudMachineShort"

    @Published private(set) var now: CloudReading?
    @Published private(set) var trouble: String?
    /// It restarts with another size.
    @Published private(set) var growing = false
    /// The service gives it more by itself while chats work there.
    @Published private(set) var grows = false
    @Published private(set) var choice: Choice
    /// The service didn't start one that big. Asked again after an hour, or when you pick a size.
    @Published private(set) var refused: Date?
    /// When it was short of something last: for a day after that Automatic takes the big one.
    private var short: Date?
    private var busyInARow = 0
    private var task: Task<Void, Never>?, watching: Task<Void, Never>?
    /// Pictures and tests: what it shows is made up, and nothing is asked or started.
    private var still = false

    private init() {
        let d = UserDefaults.standard
        choice = Choice(rawValue: d.string(forKey: Self.choiceKey) ?? "") ?? .auto
        short = d.object(forKey: Self.shortKey) as? Date
    }

    // MARK: which size

    nonisolated static func wanted(_ c: Choice, short: Date?, now: Date = Date()) -> CloudSize {
        switch c {
        case .regular: return .regular
        case .large: return .large
        case .auto: return short.map { now.timeIntervalSince($0) < 86_400 } == true ? .large : .regular
        }
    }
    var wanted: CloudSize { Self.wanted(choice, short: short) }

    func pick(_ c: Choice) {
        choice = c
        UserDefaults.standard.set(c.rawValue, forKey: Self.choiceKey)
        refused = nil
        Task { await look(); growIfQuiet() }
    }

    func wasRefused() { refused = Date() }
    private var askedLately: Bool { refused.map { Date().timeIntervalSince($0) < 3600 } ?? false }

    // MARK: reading it

    /// Never wakes it.
    func look() async {
        guard !still else { return }
        guard let remote = CloudHandoff.shared.remote() else { trouble = "Not connected. See Accounts, Agents VPS"; return }
        do {
            let j = try await remote.info(), size = CloudSize(j["size"]) ?? now?.size ?? wanted
            grows = j.b("grows") == true
            let phase = j.s("phase")
            if task == nil { growing = Self.restarts(phase, runs: j.a("runs")?.count ?? 0) }
            guard j.b("running") == true, phase == "awake" else { (now, trouble) = (CloudReading(size: size), nil); return }
            let out = try await remote.exec(CloudReading.script, timeout: 20)
            guard let r = CloudReading(out.stdout, size: size) else { throw EngineError("unexpected answer") }
            (now, trouble) = (r, nil)
            note(r)
        } catch { trouble = "Can't reach it right now" }
    }

    /// Processors at work are what it is for: only minutes of it are too few of them.
    func note(_ r: CloudReading, at: Date = Date()) {
        busyInARow = r.short.contains(.processors) ? busyInARow + 1 : 0
        // A full disk alone doesn't need the big one: both sizes have the biggest disk there is.
        guard r.short.contains(.memory) || busyInARow >= 3 else { return }
        short = at
        if !still { UserDefaults.standard.set(at, forKey: Self.shortKey) }
    }

    /// Once a minute while a chat works there.
    func watch() {
        guard watching == nil, Lifecycle.isPrimary else { return }
        watching = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if CloudHandoff.shared.isUsed { await look() }
            }
        }
    }

    // MARK: more of it

    /// Between two sizes with runs that go on: nobody stops a machine at work for anything else.
    nonisolated static func restarts(_ phase: String?, runs: Int) -> Bool { runs > 0 && ["sleeping", "starting"].contains(phase ?? "") }

    /// It would be bigger, and is only waiting for the chats there.
    var waits: Bool { now.map { $0.awake && $0.size.isLess(than: wanted) } == true && !growing && !askedLately }

    /// None of the chats is there or on its way: it restarts with what it should have. They would wait for it a minute or two.
    func growIfQuiet() {
        guard !still, Lifecycle.isPrimary, waits, task == nil, !CloudHandoff.shared.isUsed, let remote = CloudHandoff.shared.remote() else { return }
        growing = true
        task = Task {
            do { try await remote.ensure(waitSeconds: 240, restart: true) } catch { trouble = "It couldn't be restarted: " + error.localizedDescription.clipped(120) }
            growing = false
            task = nil
            await look()
        }
    }
    /// A chat that goes there waits until it is up again.
    func settled() async { await task?.value }

    // MARK: in the menus

    func menu() -> MenuEntry {
        .submenu("Cloud Machine", "cpu", [MenuEntry.view(AnyView(MachineGauge())), MenuEntry.divider] + Choice.allCases.map { c in
            MenuEntry.item(c.title, c == choice ? "checkmark" : c.symbol) { self.pick(c) }
        })
    }

    /// Two lines under the bars.
    static func foot(_ r: CloudReading?, chats: Int, wanted: CloudSize, waits: Bool, growing: Bool, refused: Bool, trouble: String?, grows: Bool = false) -> [String] {
        func usd(_ d: Double) -> String { String(format: "$%.2f", d) }
        if growing { return ["Restarting with more room", "Chats there wait a minute or two"] }
        if let trouble { return [trouble] }
        guard let r else { return ["Looking…"] }
        guard r.awake else { return ["Asleep, which costs nothing", "It wakes with the next chat"] }
        let first = (chats == 0 ? "No chat there" : chats == 1 ? "1 chat there" : "\(chats) chats there") + " · \(usd(r.size.waiting)) to \(usd(r.size.working)) an hour"
        if refused, r.size.isLess(than: wanted) { return [first, "The service doesn't give it more yet"] }
        if waits, chats == 0 { return [first, "Gets more room in a moment"] }
        if waits, grows, r.tight { return [first, "Gets more room by itself in a few minutes"] }
        if waits { return [first, grows && r.size.diskMb < wanted.diskMb ? "Gets more room before it runs full" : "Gets more room once no chat works there"] }
        return [first]
    }

    func demo(_ r: CloudReading?, choice c: Choice = .auto) { (still, now, trouble, growing, choice, refused) = (r != nil, r, nil, false, c, nil) }
    func demoShort(_ d: Date?) { (short, busyInARow) = (d, 0) }
    var isShort: Bool { short != nil }
}

extension CloudHandoff {
    /// A chat is on this app's machine, or on its way there.
    var isUsed: Bool { !leaving.isEmpty || !asking.isEmpty || records.values.contains { $0.machine == Self.machineName } }
}

/// Its size, three bars and what it costs. Always as tall, for the menu around it is measured once.
struct MachineGauge: View {
    @ObservedObject private var machine = CloudMachine.shared

    var body: some View {
        let r = machine.now, awake = r?.awake == true && !machine.growing
        let chats = CloudHandoff.shared.records.values.count(where: { $0.machine == CloudHandoff.machineName })
        let foot = CloudMachine.foot(r, chats: chats, wanted: machine.wanted, waits: machine.waits, growing: machine.growing, refused: machine.refused != nil, trouble: machine.trouble, grows: machine.grows)
        VStack(alignment: .leading, spacing: 7) {
            Text((r?.size ?? machine.wanted).words).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text1).lineLimit(1).minimumScaleFactor(0.85)
            bar("Processors", awake ? r?.busy : nil, "\(Int(((r?.busy ?? 0) * 100).rounded())) % busy", r?.short.contains(.processors) == true)
            bar("Memory", awake ? used(r?.memory, r?.memoryFree) : nil, Self.gb(r?.memoryFree, memory: true) + " GB free", r?.short.contains(.memory) == true)
            bar("Disk", awake ? used(r?.disk, r?.diskFree) : nil, Self.gb(r?.diskFree) + " GB free", r?.short.contains(.disk) == true)
            VStack(alignment: .leading, spacing: 1) { ForEach(foot, id: \.self) { Text($0).lineLimit(1).minimumScaleFactor(0.85) } }
                .font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.text2)
                .frame(height: 29, alignment: .topLeading)
        }
        .frame(width: 204, alignment: .leading)
        .task {
            // Not for longer than somebody looks at it: asking keeps the machine awake.
            for _ in 0..<40 {
                await machine.look()
                try? await Task.sleep(for: .seconds(3))
                if Task.isCancelled || !FloatingMenu.shared.visible { return }
            }
        }
    }

    private func used(_ all: Int?, _ free: Int?) -> Double? { all.flatMap { a in a > 0 ? 1 - Double(free ?? 0) / Double(a) : nil } }
    /// Memory in the GB its size is said in, of 1024 MB: an idle machine of 24 GB had 25 GB free. Rounded down, so never more free than there is.
    static func gb(_ b: Int?, memory: Bool = false) -> String {
        let v = Double(b ?? 0) / (memory ? 1_073_741_824 : 1_000_000_000)
        return v < 10 ? String(format: "%.1f", v) : "\(Int(v.rounded(.down)))"
    }

    private func bar(_ name: String, _ part: Double?, _ words: String, _ low: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(name).foregroundStyle(Theme.text2)
                Spacer(minLength: 4)
                Text(part == nil ? " " : words).foregroundStyle(low ? Theme.needsYou : Theme.text1)
            }
            .font(.system(size: 11).monospacedDigit())
            GeometryReader { g in
                Capsule().fill(Theme.hover)
                Capsule().fill(low ? Theme.needsYou : Theme.text2).frame(width: g.size.width * min(1, max(0, part ?? 0)))
            }
            .frame(height: 4)
        }
        .accessibilityElement(children: .combine)
    }
}

@MainActor
enum CloudMachineTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let m = CloudMachine.shared, was = m.choice, gb = 1_000_000_000
        defer { m.demo(nil, choice: was); m.demoShort(nil) }
        // As a machine answers it.
        let out = "cpu  340549 173897 103080 10685688 902 0 24131 477 0 0\ncpu  340708 173897 103088 10685724 902 0 24132 479 0 0\n12954096\n7621828\n20000002048 560082944\n"
        let r = CloudReading(out, size: .before)
        check("cloud machine: it reads processors, memory and disk", r.map { $0.awake && abs($0.busy - 170.0 / 206) < 0.001 && $0.memory == 12_954_096 * 1024 && $0.diskFree == 560_082_944 } == true, "\(String(describing: r))")
        check("cloud machine: a disk with 3 % left is short, memory with half of it left isn't", r?.short == [.disk] && CloudReading("nonsense", size: .before) == nil, "\(r?.short.map(\.rawValue) ?? [])")

        let now = Date(), W = CloudMachine.wanted
        check("cloud machine: automatic is the small one, and the big one for a day after it was short", W(.auto, nil, now) == .regular && W(.auto, now.addingTimeInterval(-3600), now) == .large
              && W(.auto, now.addingTimeInterval(-90_000), now) == .regular && W(.large, nil, now) == .large && W(.regular, now, now) == .regular, "")
        check("cloud machine: a full disk alone gets a bigger disk", CloudSize.before.isLess(than: .regular) && !CloudSize.large.isLess(than: .regular) && !CloudSize.regular.isLess(than: .regular), "")

        let calm = CloudReading(size: .regular, awake: true, busy: 0.4, memory: 12 * gb, memoryFree: 8 * gb, disk: 40 * gb, diskFree: 20 * gb)
        var hot = calm, tight = calm, full = calm
        (hot.busy, tight.memoryFree, full.diskFree) = (0.99, gb, gb)
        m.demo(calm)
        m.demoShort(nil)
        m.note(calm); m.note(full); m.note(hot); m.note(hot)
        check("cloud machine: two busy minutes are what it is for", !m.isShort && m.wanted == .regular, "")
        m.note(hot)
        check("cloud machine: three in a row are too few processors", m.isShort && m.wanted == .large && m.waits, "")
        m.demoShort(nil)
        m.note(tight)
        check("cloud machine: little memory left is enough at once", m.wanted == .large, "")

        let said = NSError(domain: "x", code: 1, userInfo: [NSLocalizedDescriptionKey: "Agents VPS: vcpu must be between 0.0625 and 4."])
        check("cloud machine: a size the service doesn't start is known by its answer", CloudSize.refused(said) && !CloudSize.refused(EngineError("Agents VPS: HTTP 502")) && JSONSerialization.isValidJSONObject(CloudSize.large.json)
              && CloudSize(CloudSize.large.json) == .large && CloudSize("standard-4") == nil, "")
        func foot(_ r: CloudReading?, _ n: Int = 2, waits: Bool = false, growing: Bool = false, refused: Bool = false) -> [String] { CloudMachine.foot(r, chats: n, wanted: .large, waits: waits, growing: growing, refused: refused, trouble: nil) }
        check("cloud machine: what it costs, and what comes next", foot(calm) == ["2 chats there · $0.12 to $0.41 an hour"] && foot(calm, waits: true).last == "Gets more room once no chat works there"
              && foot(calm, refused: true).last == "The service doesn't give it more yet" && foot(CloudReading(size: .large)).first == "Asleep, which costs nothing" && foot(calm, growing: true).count == 2, "\(foot(calm))")
        if case .submenu(let t, _, let l) = m.menu() {
            let names = l.compactMap { e -> String? in if case .item(let n, let s, _, _, _) = e { return s == "checkmark" ? "*" + n : n } else { return nil } }
            check("cloud machine: its menu has the sizes, the one picked ticked", t == "Cloud Machine" && names == ["*Automatic", "4 Processors, 12 GB", "8 Processors, 24 GB"], "\(names)")
        }
        // 24 GB that do nothing, as such a machine says it, and a disk.
        check("cloud machine: never more memory free than it has", MachineGauge.gb(24_877_068 * 1024, memory: true) == "23" && MachineGauge.gb(7_573_440 * 1024, memory: true) == "7.2" && MachineGauge.gb(11_151_888_384) == "11"
              && MachineGauge.gb(560_082_944) == "0.6", MachineGauge.gb(24_877_068 * 1024, memory: true))
        // The menu around it is measured once.
        func tall() -> CGFloat { let h = NSHostingView(rootView: MachineGauge()); return h.fittingSize.height }
        let one = tall()
        m.demo(CloudReading(size: .large))
        check("cloud machine: as tall asleep as at work", one > 60 && tall() == one, "\(one) \(tall())")
    }
}
