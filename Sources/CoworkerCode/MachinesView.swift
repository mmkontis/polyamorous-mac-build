import SwiftUI
import AppKit

// The machines (Machines.swift) as you see them: a tab of the side panel and a window (Window › Machines, ⌥⌘G), the same view in
// both. Each GPU with how busy it was in the last ten minutes, its memory, heat and power; the CPU, memory and disk; for a cluster
// what is free there and your jobs, with the GPUs of those that run.

struct MachineCommands: Commands {
    static let windowId = "machines"
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .windowArrangement) {
            Button("Machines") { openWindow(id: Self.windowId) }.keyboardShortcut("g", modifiers: [.command, .option])
        }
    }
}

// MARK: - In words

/// The same words in the view and in what the tools of chats answer.
enum MachineWords {
    /// KB in, "61 GB" or "7.4 TB" out.
    static func size(_ kb: Double) -> String {
        let gb = kb / 1_048_576
        if gb >= 1000 { return String(format: "%.1f TB", gb / 1024) }
        return gb >= 10 || gb < 0.05 ? "\(Int(gb.rounded())) GB" : String(format: "%.1f GB", gb)
    }

    /// "61 of 96 GB"; the unit once where both have the same.
    static func of(_ a: Double, _ b: Double) -> String {
        let x = size(a), y = size(b), u = String(y.suffix(3))
        return (x.hasSuffix(u) ? String(x.dropLast(3)) : x) + " of " + y
    }

    static func percent(_ v: Double?) -> String { v.map { "\(Int($0.rounded()))%" } ?? "no reading" }

    /// "64° · 310 of 450 W"
    static func body(_ g: MachineGPU) -> String? {
        let w = g.watts.map { w in "\(Int(w.rounded()))" + (g.wattsMost.map { " of \(Int($0.rounded()))" } ?? "") + " W" }
        let l = [g.heat.map { "\(Int($0.rounded()))°" }, w].compactMap { $0 }
        return l.isEmpty ? nil : l.joined(separator: " · ")
    }

    /// Nothing runs on it: no work and hardly any memory taken.
    static func idle(_ g: MachineGPU) -> Bool {
        guard let u = g.use, u < 5 else { return false }
        guard let m = g.memory, let t = g.memoryTotal, t > 0 else { return true }
        return m / t < 0.05
    }

    /// "8 × RTX 4090", or each kind there is.
    static func cards(_ l: [MachineGPU]) -> String {
        var n: [(String, Int)] = []
        for g in l { if let i = n.firstIndex(where: { $0.0 == g.short }) { n[i].1 += 1 } else { n.append((g.short, 1)) } }
        return n.map { $0.1 == 1 ? $0.0 : "\($0.1) × \($0.0)" }.joined(separator: ", ")
    }

    /// "CPU 50% of 72 cores, memory 61 of 252 GB": what is known of it.
    static func rest(_ n: MachineNode, disk: Bool = false) -> String {
        [n.cpu.map { "CPU \(percent($0)) of \(n.cores) cores" }, n.memoryTotal > 0 ? "memory " + of(n.memory, n.memoryTotal) : nil,
         disk && n.diskTotal > 0 ? "disk " + of(n.disk, n.diskTotal) : nil].compactMap { $0 }.joined(separator: ", ")
    }

    static func jobs(_ n: Int) -> String { n == 0 ? "no job of yours" : n == 1 ? "1 job of yours" : "\(n) jobs of yours" }

    /// The line under a machine's name: what is there and what is free.
    static func summary(_ r: MachineReading) -> String {
        if r.slurm {
            let u = r.clusters.first
            return [u.map { "\($0.free) of \($0.total) GPUs free" }, jobs(r.jobs.count)].compactMap { $0 }.joined(separator: " · ")
        }
        guard let n = r.own else { return "" }
        guard !n.gpus.isEmpty else { return "No NVIDIA GPU" }
        let free = n.gpus.filter(idle).count
        return cards(n.gpus) + " · " + (n.gpus.count == 1 ? (free == 1 ? "free" : "in use") : free == n.gpus.count ? "all free" : "\(free) free")
    }

    /// Slurm's "1-03:12:05" or "12:05", in seconds. Nil for UNLIMITED.
    static func seconds(_ s: String) -> Double? {
        let d = s.split(separator: "-"), t = (d.last ?? "").split(separator: ":").map { Double($0) }
        guard d.count <= 2, !t.isEmpty, t.count <= 3, !t.contains(nil) else { return nil }
        guard let days = d.count == 2 ? Double(d[0]) : 0 else { return nil }
        return days * 86_400 + t.reduce(0) { $0 * 60 + ($1 ?? 0) } * (d.count == 2 && t.count == 1 ? 3600 : 1)
    }

    /// "running for 3h 12m of 1d, on ga023"
    static func job(_ j: MachineJob) -> String {
        let s = j.state.lowercased().replacingOccurrences(of: "_", with: " ")
        if j.running { return "\(s) for \(seconds(j.time).map { Dates.duration($0) } ?? j.time)" + (seconds(j.most).map { " of " + Dates.duration($0) } ?? "") + ", on \(j.place)" }
        let why = j.place.trimmingCharacters(in: CharacterSet(charactersIn: "()"))
        return s + (why.isEmpty || why == "None" ? "" : ", waits for " + (reasons[why] ?? why)) + (j.starts.map { ", starts about " + when($0) } ?? "")
    }

    /// "23:03", "Sat 04:28", and with the date from a week on.
    static func when(_ d: Date, now: Date = Date()) -> String {
        d.timeIntervalSince(now) < 6 * 86_400 ? Dates.clock(d) : d.formatted(.dateTime.day().month(.abbreviated).locale(Locale(identifier: "en_GB")))
    }

    /// "38 busy · 0 free · 2 out of service"
    static func counts(_ c: MachineCluster) -> String {
        (["\(c.busy) busy", "\(c.free) free"] + (c.down > 0 ? ["\(c.down) out of service"] : [])).joined(separator: " · ")
    }

    /// What helps to decide where a job goes: when there is room, how many wait, how long it may take.
    /// `short`: another part of the cluster lets them run longer.
    static func room(_ c: MachineCluster, short: Bool = false) -> String {
        var l: [String] = []
        if let d = c.nextFree { l.append("next one free by " + when(d)) }
        if c.waiting > 0 { l.append(c.waiting == 1 ? "1 job waits" : "\(c.waiting.formatted(.number.locale(Locale(identifier: "en_US")))) jobs wait") }
        if let s = seconds(c.most) { l.append((short ? "for short jobs, up to " : "jobs up to ") + Dates.duration(s)) }
        let t = l.joined(separator: " · ")
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    /// "20 computers, each with 2 GPUs, 960 GB RAM and 144 cores": what is the same in all of them.
    static func computers(_ c: MachineCluster) -> String {
        func same<V: Hashable>(_ k: KeyPath<MachineHost, V>) -> V? { let s = Set(c.hosts.map { $0[keyPath: k] }); return s.count == 1 ? s.first : nil }
        var l: [String] = []
        if let g = same(\.gpus) { l.append(g == 1 ? "1 GPU" : "\(g) GPUs") }
        // As clusters write it down: 960000 for 960 GB.
        if let m = same(\.memory), m >= 1000 { l.append("\(Int((m / 1000).rounded())) GB RAM") }
        if let k = same(\.cores), k > 0 { l.append("\(k) cores") }
        let n = c.hosts.count, what = l.count > 1 ? l.dropLast().joined(separator: ", ") + " and " + l.last! : l.first ?? ""
        return (n == 1 ? "1 computer" : "\(n) computers") + (what.isEmpty ? "" : (n == 1 ? " with " : ", each with ") + what)
    }

    /// Whether another part of the cluster lets jobs run longer than this one.
    static func short(_ c: MachineCluster, in all: [MachineCluster]) -> Bool {
        guard let s = seconds(c.most) else { return false }
        return all.contains { $0.name != c.name && (seconds($0.most) ?? 0) > s }
    }

    /// Under the pointer, for one computer of a cluster.
    static func host(_ h: MachineHost, mine: Int) -> String {
        if h.down { return "\(h.name): out of service" }
        var l = ["\(h.used) of \(h.gpus) GPUs busy" + (mine > 0 ? ", \(min(mine, h.used)) of them yours" : "")]
        if h.used == h.gpus, let d = h.freeBy { l.append("one is free by \(when(d)) at the latest") }
        if h.cores > 0 { l.append("\(h.coresUsed) of \(h.cores) CPU cores taken") }
        return "\(h.name): " + l.joined(separator: ", ")
    }

    /// What is on the board that is drawn, where it is more than a GPU.
    static func board(_ c: GPUCard) -> String? {
        switch c.shape {
        case .gh200: "One GPU and a processor on one board"
        case .gb200: "Two GPUs and a processor on one board"
        default: nil
        }
    }
    private static let reasons = ["Priority": "its turn", "Resources": "free machines", "Dependency": "another job", "BeginTime": "its start time",
                                  "QOSMaxJobsPerUserLimit": "your other jobs", "JobHeldUser": "you to release it", "JobHeldAdmin": "the administrators"]
}

// MARK: - The panel's tab, and the window

struct MachinesPanel: View {
    /// The window has its own title; the tab has one already.
    var window = false
    @ObservedObject private var store = MachineStore.shared
    @State private var adding = false

    var body: some View {
        Group {
            if store.links.isEmpty { empty } else { list }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .sheet(isPresented: $adding) { MachineSheet() }
        .onAppear { store.watch() }
        .onDisappear { store.unwatch() }
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if window {
                    HStack {
                        Text("Machines").font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.text1)
                        Spacer()
                        Button("Connect…") { adding = true }.buttonStyle(InkButtonStyle(height: 26))
                    }
                }
                ForEach(store.links) { MachineCard(link: $0) }
                if !window { Button("Connect Another…") { adding = true }.buttonStyle(SoftButtonStyle()) }
            }
            .padding(window ? 24 : 14)
        }
    }

    private var empty: some View {
        VStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(["H100", "RTX 4090", "H200"], id: \.self) { GPUArt(card: GPUCard($0)).frame(width: 104, height: 74) }
            }
            .padding(.bottom, 6)
            Text("See your GPUs here").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text1)
            Text("Any machine you reach over SSH: a rented one, a box at home, or a Slurm cluster. Chats can connect and check them too.")
                .font(.system(size: 12.5)).foregroundStyle(Theme.text2).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Button("Connect a Machine…") { adding = true }.buttonStyle(InkButtonStyle(height: 28)).padding(.top, 6)
        }
        .padding(.horizontal, 32).frame(maxWidth: 420, maxHeight: .infinity)
    }
}

// MARK: - One machine

struct MachineCard: View {
    @ObservedObject var link: MachineLink
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            head
            if case .failed(let why) = link.phase { trouble(why) }
            if let own = link.now.own {
                // What it said before the connection went is no news.
                VStack(alignment: .leading, spacing: 10) { if link.now.slurm { cluster(own) } else { computer(own, MachineReading.own) } }
                    .opacity(failed ? 0.45 : 1).accessibilityHint(failed ? "Not connected: these are the last readings" : "")
            } else if link.phase == .connecting {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Connecting…").font(.system(size: 12.5)).foregroundStyle(Theme.text2) }.padding(.vertical, 6)
            }
        }
        .onHover { hovering = $0 }
    }

    private var failed: Bool { if case .failed = link.phase { return true }; return false }

    private var head: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(link.machine.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text1).lineLimit(1)
                Text(link.now.own == nil ? link.machine.at : MachineWords.summary(link.now)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.middle)
            }
            .help(link.machine.command)
            Spacer(minLength: 8)
            state
            Menu {
                Button("Copy SSH Command") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(link.machine.command, forType: .string) }
                Button("Connect Again") { link.stop(); link.retry() }
                Divider()
                Button("Remove from the List", role: .destructive) { MachineStore.shared.remove(link.id) }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text2).frame(width: 24, height: 20).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("More for \(link.machine.name)")
        }
    }

    @ViewBuilder private var state: some View {
        switch link.phase {
        case .live: dot(.green, "Live" + (minutes.map { ", last \($0) min" } ?? "")).help("The graphs go back this far, up to 10 minutes. They are kept while this is open")
        case .connecting: if link.now.own != nil { dot(Theme.text3, "Connecting") }
        case .failed: dot(Theme.failed, "Not connected")
        case .off: dot(Theme.text3, "Off")
        }
    }

    /// How far back the graphs go.
    private var minutes: Int? {
        let s = link.past.values.compactMap { $0.first?.at }.min().map { link.now.nodes.values.map(\.at).max()?.timeIntervalSince($0) ?? 0 } ?? 0
        return s < 60 ? nil : min(10, Int((s / 60).rounded()))
    }

    private func dot(_ c: Color, _ word: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(c).frame(width: 6, height: 6)
            Text(word).font(.system(size: 11.5)).foregroundStyle(Theme.text2)
        }
        .fixedSize()
    }

    private func trouble(_ why: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.circle").font(.system(size: 13)).foregroundStyle(Theme.failed)
            Text(why).font(.system(size: 12.5)).foregroundStyle(Theme.text1).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 6)
            Button("Try Again") { link.retry() }.buttonStyle(SoftButtonStyle(height: 22))
        }
        .padding(.horizontal, 12).padding(.vertical, 9).machineBox()
    }

    // MARK: a computer

    private func computer(_ n: MachineNode, _ src: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            gpus(n, src)
            HStack(alignment: .top, spacing: 8) {
                tile("CPU", n.cpu.map { MachineWords.percent($0) } ?? "…", n.cores > 0 ? "\(n.cores) cores" : "", "\(src)/cpu").help(n.chip)
                VStack(alignment: .leading, spacing: 9) {
                    amount("Memory", n.memory, n.memoryTotal)
                    amount("Disk", n.disk, n.diskTotal)
                }
                .padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).machineBox()
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func gpus(_ n: MachineNode, _ src: String) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 8, alignment: .top)], spacing: 8) {
            ForEach(n.gpus) { g in MachineGPUTile(gpu: g, dots: link.past["\(src)/gpu\(g.index)"] ?? [], many: n.gpus.count > 1) }
        }
    }

    private func tile(_ title: String, _ value: String, _ sub: String, _ key: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.text2)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value).font(.system(size: 18, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.text1)
                Text(sub).font(.system(size: 11.5)).foregroundStyle(Theme.text2).lineLimit(1)
            }
            // As high as the box beside it.
            MachineGraph(dots: link.past[key] ?? [], what: title).frame(minHeight: 30, maxHeight: .infinity)
        }
        .padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).machineBox()
    }

    private func amount(_ title: String, _ used: Double, _ total: Double) -> some View {
        let full = total > 0 ? used / total : 0
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(title).font(.system(size: 12)).foregroundStyle(Theme.text2)
                if full > 0.95 { Label("nearly full", systemImage: "exclamationmark.triangle").font(.system(size: 11.5)).foregroundStyle(Theme.needsYou) }
                Spacer(minLength: 4)
            }
            StripBar(left: full, tint: Theme.accent.opacity(0.85))
            Text(total > 0 ? MachineWords.of(used, total) : "no reading").font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.text1).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: a cluster

    @ViewBuilder private func cluster(_ own: MachineNode) -> some View {
        if !link.now.clusters.isEmpty {
            let card = link.now.clusters.first { !$0.card.isEmpty }.map { GPUCard($0.card) }
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    if let card { GPUArt(card: card).frame(width: 96, height: 66) }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(card.map { $0.shape == .plain ? "GPUs" : $0.label } ?? "GPUs").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text1)
                        if let b = card.flatMap(MachineWords.board) { Text(b).font(.system(size: 11.5)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true) }
                        if let g = link.now.clusters.lazy.compactMap(\.cardGB).first { Text("\(g) GB of memory on each GPU").font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.text1).fixedSize(horizontal: false, vertical: true) }
                    }
                }
                ForEach(link.now.clusters) { part($0) }
                MachineKey(states: Set(link.now.clusters.flatMap { c in c.hosts.flatMap { MachineHostCells.states($0, mine: link.now.mine[$0.name] ?? 0) } }))
                if !link.now.jobs.contains(where: \.running) {
                    Text("How hard a GPU works, its memory and heat show here while a job of yours runs on it.").font(.system(size: 11.5)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 10).machineBox()
        }
        ForEach(link.now.jobs) { j in
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(j.running ? Color.green : Theme.text3).frame(width: 6, height: 6)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(j.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text1).lineLimit(1).truncationMode(.middle)
                        Text(MachineWords.job(j)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.text2).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Text(j.id).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.text3).textSelection(.enabled)
                }
                if let n = link.now.nodes[j.id] { inside(n, j.id) }
            }
            .padding(.horizontal, 12).padding(.vertical, 10).machineBox()
        }
        Text("Where you log in: " + MachineWords.rest(own, disk: true))
            .font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
    }

    /// One part of the cluster: each of its GPUs, those of one computer together.
    private func part(_ c: MachineCluster) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(c.name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.text1).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text(MachineWords.counts(c)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.text1).lineLimit(1).layoutPriority(1)
            }
            Text(MachineWords.computers(c)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
            // A thousand squares say less than a bar.
            if c.total <= 256 {
                let most = c.hosts.map(\.gpus).max() ?? 1, wide = MachineHostCells.width(min(8, most))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: wide, maximum: wide), spacing: 8, alignment: .topLeading)], alignment: .leading, spacing: 7) {
                    ForEach(c.hosts) { h in MachineHostCells(host: h, mine: link.now.mine[h.name] ?? 0) }
                }
                .accessibilityElement(children: .ignore).accessibilityLabel("\(c.name): \(MachineWords.counts(c))")
            } else {
                StripBar(left: c.total > 0 ? Double(c.busy) / Double(c.total) : 0, tint: Theme.accent.opacity(0.85))
            }
            let r = MachineWords.room(c, short: MachineWords.short(c, in: link.now.clusters))
            if !r.isEmpty { Text(r).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true) }
        }
    }

    /// The computer a job of yours runs on: its GPUs in the same card, and the rest in a line.
    private func inside(_ n: MachineNode, _ id: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(n.gpus) { g in MachineGPUTile(gpu: g, dots: link.past["\(id)/gpu\(g.index)"] ?? [], many: n.gpus.count > 1, bare: true) }
            Text(MachineWords.rest(n))
                .font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.text2)
        }
    }
}

/// The GPUs of one computer of a cluster, a square each. Not by colour alone: a free one is hollow, yours has a dot, one out of
/// service is struck through.
struct MachineHostCells: View {
    enum State: Int, CaseIterable { case yours, busy, free, off }
    let host: MachineHost
    var mine = 0

    static let side: CGFloat = 12
    static func width(_ n: Int) -> CGFloat { CGFloat(n) * side + CGFloat(max(0, n - 1)) * 2 }

    static func states(_ h: MachineHost, mine: Int) -> [State] {
        if h.down { return Array(repeating: .off, count: h.gpus) }
        let m = min(mine, h.used)
        return Array(repeating: .yours, count: m) + Array(repeating: .busy, count: h.used - m) + Array(repeating: .free, count: max(0, h.gpus - h.used))
    }

    var body: some View {
        let l = Self.states(host, mine: mine)
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(stride(from: 0, to: l.count, by: 8)), id: \.self) { k in
                HStack(spacing: 2) { ForEach(k..<min(k + 8, l.count), id: \.self) { MachineCell(state: l[$0]) } }
            }
        }
        .contentShape(Rectangle())
        .help(MachineWords.host(host, mine: mine))
    }
}

struct MachineCell: View {
    let state: MachineHostCells.State
    var body: some View {
        let r = RoundedRectangle(cornerRadius: 3, style: .continuous)
        Group {
            switch state {
            case .busy: r.fill(Theme.accent.opacity(0.5))
            case .yours: r.fill(Theme.accent).overlay(Circle().fill(.white).frame(width: 4, height: 4))
            case .free: r.strokeBorder(Theme.text2, lineWidth: 1.2)
            case .off: r.fill(Theme.text1.opacity(0.1)).overlay(Path { p in p.move(to: CGPoint(x: 3.5, y: 8.5)); p.addLine(to: CGPoint(x: 8.5, y: 3.5)) }.stroke(Theme.text2, style: StrokeStyle(lineWidth: 1.2, lineCap: .round)))
            }
        }
        .frame(width: MachineHostCells.side, height: MachineHostCells.side)
    }
}

/// What the squares mean, only those that are there.
struct MachineKey: View {
    let states: Set<MachineHostCells.State>
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("1 square is 1 GPU. Those side by side are in one computer.").font(.system(size: 11.5)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
            row
        }
        .accessibilityHidden(true)
    }

    private var row: some View {
        HStack(spacing: 12) {
            ForEach(MachineHostCells.State.allCases.filter(states.contains), id: \.self) { s in
                HStack(spacing: 5) {
                    MachineCell(state: s)
                    Text(["Yours", "Busy", "Free", "Out of service"][s.rawValue]).font(.system(size: 11.5)).foregroundStyle(Theme.text2)
                }
                .fixedSize()
            }
        }
    }
}

struct MachineGPUTile: View {
    let gpu: MachineGPU
    let dots: [MachineLink.Dot]
    var many = false, bare = false

    var body: some View {
        let t = VStack(alignment: .leading, spacing: 4) {
            Text((many ? "GPU \(gpu.index) · " : "") + gpu.short).font(.system(size: 12)).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.tail)
            HStack(alignment: .bottom, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(gpu.use.map { MachineWords.percent($0) } ?? "In use").font(.system(size: 22, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.text1)
                        if MachineWords.idle(gpu) { Text("Free").font(.system(size: 11.5)).foregroundStyle(Theme.text2) }
                    }
                    if let b = MachineWords.body(gpu) { Text(b).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.text2).lineLimit(1) }
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
                GPUArt(card: GPUCard(gpu.name), use: gpu.use, memory: gpu.memory.flatMap { m in gpu.memoryTotal.map { $0 > 0 ? m / $0 : 0 } })
                    .frame(maxWidth: 100).frame(height: 66).padding(.top, -10).help(gpu.name)
            }
            .padding(.bottom, 4)
            MachineGraph(dots: dots, what: "GPU \(gpu.index)").frame(height: 44)
            if let m = gpu.memory, let all = gpu.memoryTotal, all > 0 {
                HStack(spacing: 8) {
                    Text("Memory").font(.system(size: 11.5)).foregroundStyle(Theme.text2).fixedSize()
                    StripBar(left: m / all, tint: Theme.accent.opacity(0.85))
                    Text(MachineWords.of(m * 1024, all * 1024)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.text1).fixedSize()
                }
                .padding(.top, 4)
                .accessibilityElement(children: .ignore).accessibilityLabel("Memory \(MachineWords.of(m * 1024, all * 1024))")
            }
        }
        if bare { t } else { t.padding(.horizontal, 12).padding(.vertical, 10).machineBox() }
    }
}

private extension View {
    func machineBox() -> some View {
        background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.stroke))
    }
}

// MARK: - How busy it was

/// 0 to 100 percent, always the whole height, so a quiet machine looks quiet. The last ten minutes, or as long as it has been
/// watched. Under the pointer: what it was then.
struct MachineGraph: View {
    let dots: [MachineLink.Dot]
    let what: String
    @State private var at: CGFloat?

    /// A longer gap than this is no reading, and no line goes over it.
    static let gap: TimeInterval = 40

    /// From when to when it goes: at least a minute, so the first readings don't jump about.
    static func span(_ d: [MachineLink.Dot]) -> (from: Date, to: Date)? {
        guard let a = d.first, let b = d.last else { return nil }
        return (min(a.at, b.at.addingTimeInterval(-60)), b.at)
    }

    static func nearest(_ d: [MachineLink.Dot], _ x: CGFloat, _ width: CGFloat) -> MachineLink.Dot? {
        guard let s = span(d), width > 0 else { return nil }
        let t = s.from.addingTimeInterval(s.to.timeIntervalSince(s.from) * Double(min(1, max(0, x / width))))
        return d.min { abs($0.at.timeIntervalSince(t)) < abs($1.at.timeIntervalSince(t)) }
    }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack(alignment: .topLeading) {
                Path { p in for y in [0.5, h / 2, h - 0.5] { p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: w, y: y)) } }.stroke(Theme.text1.opacity(0.07), lineWidth: 1)
                if let s = Self.span(dots) {
                    let long = s.to.timeIntervalSince(s.from), place = { (d: MachineLink.Dot) in
                        CGPoint(x: w * d.at.timeIntervalSince(s.from) / long, y: 1 + (h - 2) * (1 - min(100, max(0, d.v)) / 100))
                    }
                    let runs = Self.runs(dots)
                    Path { p in
                        for r in runs { guard let a = r.first, let b = r.last else { continue }
                            p.move(to: CGPoint(x: place(a).x, y: h)); r.forEach { p.addLine(to: place($0)) }; p.addLine(to: CGPoint(x: place(b).x, y: h)); p.closeSubpath() }
                    }
                    .fill(Theme.accent.opacity(0.12))
                    Path { p in for r in runs { for (i, d) in r.enumerated() { if i == 0 { p.move(to: place(d)); if r.count == 1 { p.addLine(to: place(d)) } } else { p.addLine(to: place(d)) } } } }
                        .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    if let at, let d = Self.nearest(dots, at, w) {
                        let q = place(d)
                        Path { p in p.move(to: CGPoint(x: q.x, y: 0)); p.addLine(to: CGPoint(x: q.x, y: h)) }.stroke(Theme.text1.opacity(0.3), lineWidth: 1)
                        Circle().fill(Theme.accent).overlay(Circle().strokeBorder(Theme.card, lineWidth: 2)).frame(width: 11, height: 11).position(q)
                        Text("\(MachineWords.percent(d.v)) at \(d.at.formatted(date: .omitted, time: .standard))").font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.text1)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.canvas)).overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.stroke))
                            .fixedSize().frame(width: w, alignment: q.x > w / 2 ? .leading : .trailing)
                    }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { p in if case .active(let q) = p { at = q.x } else { at = nil } }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(what)
        .accessibilityValue(dots.last.map { "\(MachineWords.percent($0.v)) now, at most \(MachineWords.percent(dots.map(\.v).max())) in the last \(max(1, Int((Self.span(dots).map { $0.to.timeIntervalSince($0.from) } ?? 60) / 60))) minutes" } ?? "no reading yet")
    }

    static func runs(_ d: [MachineLink.Dot]) -> [[MachineLink.Dot]] {
        var out: [[MachineLink.Dot]] = []
        for x in d { if let l = out.last?.last, x.at.timeIntervalSince(l.at) <= gap { out[out.count - 1].append(x) } else { out.append([x]) } }
        return out
    }
}

// MARK: - Connect one

struct MachineSheet: View {
    @State var line = ""
    @State private var name = ""
    @State private var status = ""
    @State private var busy = false
    @State private var known: [String] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect a Machine").font(.title3.weight(.semibold))
            Form {
                TextField("SSH command", text: $line, prompt: Text("ssh root@203.0.113.7 -p 40022"))
                TextField("Name", text: $name, prompt: Text("Optional"))
            }
            .formStyle(.columns)
            if !known.isEmpty {
                HStack(spacing: 6) {
                    Text("From your SSH settings:").font(.caption).foregroundStyle(Theme.text2)
                    ForEach(known.prefix(3), id: \.self) { n in Button(n) { line = "ssh " + n; if name.isEmpty { name = n } }.buttonStyle(SoftButtonStyle(height: 20)) }
                    if known.count > 3 { Menu("More") { ForEach(known.dropFirst(3), id: \.self) { n in Button(n) { line = "ssh " + n; if name.isEmpty { name = n } } } }.controlSize(.small).fixedSize() }
                }
            }
            Text("It connects with the SSH keys on this Mac and only reads: GPU, CPU, memory, disk and, on a Slurm cluster, the free GPUs and your jobs. Nothing is installed there.")
                .font(.caption).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
            if !status.isEmpty { Text(status).font(.caption).foregroundStyle(Theme.failed).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(busy ? "Connecting…" : "Connect", action: connect).keyboardShortcut(.defaultAction).disabled(busy || line.trimmed.isEmpty)
            }
        }
        .padding(22).frame(width: 460)
        .onAppear { known = SSHLine.known() }
    }

    private func connect() {
        status = ""
        var m: Machine
        do { m = try SSHLine.parse(line) } catch { status = error.localizedDescription; return }
        m.name = name.trimmed
        busy = true
        let asked = m
        Task {
            let r = await Task.detached { MachineProbe.once(asked, first: true) }.value
            busy = false
            switch r {
            case .success: MachineStore.shared.add(asked); dismiss()
            case .failure(let e): status = e.localizedDescription
            }
        }
    }
}
