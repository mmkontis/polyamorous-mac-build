import AppKit
import SwiftUI

// A command of a chat on this Mac that runs on a cloud computer (the tool `heavy`: it takes over what would keep this Mac busy). The chat
// itself stays here, unlike with Send to Cloud. In the chat both looked the same, a line like any other (31 Dec 2026): now it is called by
// its name, has a cloud, and while it runs its screen stands over the working line with how far it is (RunProgress.swift): what is uploaded, then
// how many tests are through. A click makes that large. Jobs on graphics cards and uploads stand there too (GPURuns.swift).

enum CloudComputer {
    static let name = "Cloud computer"
    /// Where the tool keeps its runs: a folder for each, with the command, its process and what it printed.
    nonisolated(unsafe) static var folder = Paths.home + "/.cache/cf-machines/tool"

    static func tool(_ t: TItem) -> String? {
        guard let c = ToolStyle.serverTool(t.toolName), c.server == "heavy" else { return nil }
        return c.tool
    }

    /// Nothing went to a cloud computer: this Mac had room for it, or it needs this Mac.
    static func stayed(_ t: TItem) -> Bool {
        guard let tool = tool(t) else { return false }
        return tool == "mac_busy" || tool == "heavy_run" && (hadRoom(t) || needsMac(t))
    }
    private static func hadRoom(_ t: TItem) -> Bool { t.toolOutput?.prefix(600).contains("nothing was sent") == true }
    private static func needsMac(_ t: TItem) -> Bool { t.toolOutput?.prefix(600).contains("Run it on this Mac") == true }

    static func deed(_ tool: String) -> Deed {
        switch tool {
        case "heavy_run": return Deed("run a command")
        case "heavy_result": return Deed("wait for the result")
        case "heavy_stop": return Deed("stop the command")
        case "mac_busy": return Deed("look how busy this Mac is")
        default: return Deed("use it")
        }
    }

    /// Its line in the chat: "Cloud computer · ran the tests".
    static func chip(_ t: TItem) -> (lead: String, bold: String, tail: String)? {
        guard let tool = tool(t) else { return nil }
        let running = t.status == "running", d = deed(tool).said(running)
        if tool == "mac_busy" { return ("", d.prefix(1).uppercased() + d.dropFirst(), "") }
        guard tool == "heavy_run" else { return (name + " · ", d, "") }
        if hadRoom(t) { return ("", "Not sent to a cloud computer", ": this Mac had room") }
        if needsMac(t) { return ("", "Not sent to a cloud computer", ": it needs this Mac") }
        let what = t.toolInput.flatMap(JSONText.decode)?.s("command").map(Activity.readPurpose) ?? "Running a command"
        return (name + " · ", running ? small(what) : past(what), "")
    }
    static func small(_ s: String) -> String { s.prefix(1).lowercased() + s.dropFirst() }
    /// "Running the tests" as "ran the tests".
    static func past(_ s: String) -> String {
        let w = s.split(separator: " ", maxSplits: 1).map(String.init), first = small(w.first ?? "")
        let odd = ["running": "ran", "reading": "read", "building": "built", "measuring": "measured"]
        return ([odd[first] ?? (first.hasSuffix("ing") ? first.dropLast(3) + "ed" : first)] + w.dropFirst()).joined(separator: " ")
    }

    // MARK: the run

    /// A run that goes on now: of this tool, or a job on a graphics card or an upload (GPURuns.swift).
    struct Run: Equatable, Identifiable {
        enum Kind { case computer, gpu, upload }
        var id = "", what = "", began = Date(), machines = 1
        /// The end of what it printed; before the command runs, how far the machine is.
        var lines: [String] = []
        var kind = Kind.computer
        /// Where it runs or goes to, when that isn't a cloud computer: "Pharos", "Cloudflare R2".
        var name = ""
        var cards: [MachineGPU] = []
        var progress: RunProgress?

        var place: String {
            if kind != .computer { return RunProgress.join([name, GPURuns.models(cards)]) }
            return machines == 1 ? "a cloud computer" : "\(machines) cloud computers"
        }
        /// "Running the tests on 3 cloud computers"; `waits`: the working line under it says the first half.
        func title(_ waits: Bool) -> String {
            switch kind {
            case .computer: return waits ? "On " + place : what + " on " + place
            case .gpu: return waits ? "On " + place : what + " on " + place
            case .upload: return "Uploading to " + place
            }
        }
        /// How far it is, else the last line it printed.
        var news: String? {
            let said = RunProgress.join([progress?.words, kind == .gpu ? GPURuns.busy(cards) : nil])
            return said.isEmpty ? lines.last?.trimmed : said
        }
        var mark: PageWork { kind == .computer ? .cloudComputer : kind == .gpu ? .cloudGPU : .toCloud }
    }

    /// Chats whose project is on its way to a cloud computer right now: their working line says so (Working.swift).
    @MainActor static var sending: Set<UUID> = []

    /// The calls of a chat whose run may still go on, the newest first. Not those of the chat it was copied from.
    @MainActor static func calls(_ s: AgentSession) -> [TItem] {
        s.latest(120).reversed().filter { tool($0) == "heavy_run" && !stayed($0) && $0.status != "denied" && $0.meta["inherited"] != "1" }.prefix(3).map { $0 }
    }

    /// The newest of them that runs, read from the tool's own files.
    static func now(_ calls: [TItem]) -> Run? {
        for t in calls {
            guard let j = t.toolInput.flatMap(JSONText.decode), let id = id(t, j), goes(id) else { continue }
            let n = max(1, Int(j.n("machines") ?? 1))
            return Run(id: id, what: Activity.readPurpose(j.s("command") ?? ""), began: t.at, machines: n, lines: printed(id), progress: logs(id).flatMap { RunProgress.read($0 + "/progress.json") })
        }
        return nil
    }

    /// Its number: the answer says it, and before there is one the run that began with this command at that moment.
    static func id(_ t: TItem, _ j: JSON) -> String? {
        if let out = t.toolOutput, let r = out.range(of: #"Run \d{6}-[0-9a-f]{4}\b"#, options: .regularExpression) { return String(out[r].dropFirst(4)) }
        guard t.status == "running", let command = j.s("command")?.trimmed, let all = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return nil }
        // It measures this Mac for three seconds first, and longer on a busy one.
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.dateFormat = "HHmmss"
        let starts = Set((0..<60).map { clock.string(from: t.at.addingTimeInterval(Double($0))) })
        return all.filter { starts.contains(String($0.prefix(6))) }.sorted().first { id in
            (try? String(contentsOfFile: folder + "/" + id + "/meta.json", encoding: .utf8)).flatMap(JSONText.decode)?.s("cmd") == command
        }
    }

    static func goes(_ id: String) -> Bool {
        let d = folder + "/" + id
        guard !FileManager.default.fileExists(atPath: d + "/exit"), let p = (try? String(contentsOfFile: d + "/pid", encoding: .utf8)).flatMap({ Int32($0.trimmed) }), p > 1 else { return false }
        return kill(p, 0) == 0 || errno == EPERM
    }

    static func printed(_ id: String) -> [String] {
        let said = tail(folder + "/" + id + "/out.txt")
        guard let r = logs(id) else { return said }
        // What its programs print comes beside what the command does, which may keep it for itself (| tail): the longer one is the one to watch.
        func size(_ f: String) -> Int { ((try? FileManager.default.attributesOfItem(atPath: r + f))?[.size] as? NSNumber)?.intValue ?? 0 }
        for f in (size("/1.live") > size("/1.log") ? ["/1.live", "/1.log"] : ["/1.log"]) + ["/1.setup.log"] { let l = tail(r + f); if !l.isEmpty { return l } }
        return said.filter { !$0.contains("logs while it runs: ") }.map { $0.replacingOccurrences(of: #"^\s*[\d.]+ s\s+"#, with: "", options: .regularExpression) }
    }

    /// The folder with what it prints and how far it is: the first thing it says.
    static func logs(_ id: String) -> String? {
        guard let h = FileHandle(forReadingAtPath: folder + "/" + id + "/out.txt") else { return nil }
        defer { try? h.close() }
        let head = String(decoding: (try? h.read(upToCount: 4000)) ?? Data(), as: UTF8.self)
        guard let r = head.components(separatedBy: "logs while it runs: ").dropFirst().first?.split(whereSeparator: \.isNewline).first.map({ String($0).trimmed }), r.hasPrefix("/") else { return nil }
        return r
    }

    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression).replacingOccurrences(of: "\t", with: "  ")
    }

    /// The last lines of a file, without colours and empty ones.
    static func tail(_ path: String, _ most: Int = 16_000) -> [String] {
        guard let h = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? h.close() }
        let size = Int((try? h.seekToEnd()) ?? 0)
        try? h.seek(toOffset: UInt64(max(0, size - most)))
        let text = String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self).replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
        // A line that is written over again and again counts as it stands last.
        return text.split(separator: "\n").map { String($0.split(separator: "\r").last ?? "").replacingOccurrences(of: "\t", with: "  ") }.filter { !$0.trimmed.isEmpty }.suffix(40).map { String($0.prefix(400)) }
    }
}

/// Over the working line while something of the chat runs elsewhere: its screen, where it is, and how far.
struct CloudRunLine: View {
    let session: AgentSession
    @State private var runs: [CloudComputer.Run] = []
    @State private var open: Set<String> = []
    @State private var watch = GPUWatch()
    /// The call the agent waits for, and whether it is one of `heavy`: the working line under it says what that does.
    @State private var called: String?
    @State private var waits = false
    /// Pictures of made-up runs.
    static var shown: [UUID: [CloudComputer.Run]] = [:]
    /// More than these nobody reads.
    private static let most = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(runs) { run in
                CloudRunRow(run: run, waits: run.kind == .computer ? waits : run.id == called, open: open.contains(run.id)) {
                    withAnimation(LayerAnimView.still ? nil : .snappy(duration: 0.28)) { if open.remove(run.id) == nil { open.insert(run.id) } }
                }
            }
        }
        .task(id: session.id) {
            let id = session.id
            while !Task.isCancelled {
                let call = session.latest(40).last { $0.kind == .tool && $0.status == "running" && !Activity.leftBehind($0, session) }, far = call.map { CloudComputer.tool($0) != nil } ?? false
                if call?.id != called { called = call?.id }
                if far != waits { waits = far }
                if let made = Self.shown[id] {
                    // One page of pictures after the other, in the same chat.
                    if made != runs { take(made) }
                    try? await Task.sleep(for: .milliseconds(300))
                    continue
                }
                let calls = CloudComputer.calls(session), others = GPURuns.commands(session)
                var now: [CloudComputer.Run] = []
                if !calls.isEmpty || !others.isEmpty { now = await Task.detached(priority: .utility) { (CloudComputer.now(calls).map { [$0] } ?? []) + others.compactMap(GPURuns.read) }.value }
                // The chat may have been left meanwhile: nothing is connected for it any more.
                if Task.isCancelled { break }
                now = Array((now + watch.runs(session)).prefix(Self.most))
                if now != runs { take(now) }
                try? await Task.sleep(for: .milliseconds(now.isEmpty ? 2000 : now.contains { $0.progress?.sends == true || $0.kind == .upload } ? 500 : 1000))
            }
            CloudComputer.sending.remove(id)
            watch.stop()
        }
        .onDisappear { CloudComputer.sending.remove(session.id); watch.stop() }
    }

    private func take(_ now: [CloudComputer.Run]) {
        runs = now
        if !open.isEmpty { open.formIntersection(now.map(\.id)) }
        if now.contains(where: { $0.progress?.sends == true }) { CloudComputer.sending.insert(session.id) } else { CloudComputer.sending.remove(session.id) }
    }
}

/// One of them.
private struct CloudRunRow: View {
    let run: CloudComputer.Run
    let waits: Bool
    let open: Bool
    let turn: () -> Void
    @Environment(\.readingWidth) private var width

    var body: some View {
        let layout = open ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        layout {
            CloudScreen(run: run, open: open, size: open ? CGSize(width: max(220, min(width, 824)), height: 260) : CGSize(width: 136, height: 85), turn: turn)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    // Waited for, the working line under it has the mark and the time.
                    if !waits { LiveMark(page: run.mark, size: LiveMark.small).frame(height: 14) }
                    Text(run.title(waits)).font(.system(size: 13.5)).foregroundStyle(Theme.text1).lineLimit(1)
                    if !waits {
                        TimelineView(.periodic(from: .now, by: 1)) { t in
                            Text(Activity.clock(max(0, t.date.timeIntervalSince(run.began)))).font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.text3).fixedSize()
                        }
                    }
                }
                if let news = run.news, !open || run.progress != nil { Text(news).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.tail) }
                if let part = run.progress?.part {
                    RunBar(part: part).frame(height: 3).frame(maxWidth: 260).padding(.top, 4)
                        .accessibilityElement().accessibilityLabel("How far it is").accessibilityValue("\(Int(part * 100))%")
                }
            }
        }
        .padding(.bottom, 10)
        .help(run.kind == .computer ? "This command runs on \(run.place). The chat itself works on this Mac" : run.kind == .gpu ? "This runs on \(run.place), also while the chat rests" : "")
    }
}

/// A thin line that fills. Core Animation moves it, so what changes twice a second never lays the chat out anew.
struct RunBar: NSViewRepresentable {
    let part: Double
    func makeNSView(context: Context) -> RunBarView { RunBarView() }
    func updateNSView(_ v: RunBarView, context: Context) { v.show(part) }
}

final class RunBarView: NSView {
    private let filled = CALayer()
    private(set) var part: Double?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        filled.anchorPoint = .zero
        layer?.addSublayer(filled)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func layout() { super.layout(); draw(moves: false) }
    override func viewDidChangeEffectiveAppearance() { draw(moves: false) }

    func show(_ p: Double) {
        guard p != part else { return }
        let first = part == nil
        part = p
        draw(moves: !first)
    }
    var wide: CGFloat { filled.bounds.width }

    private func draw(moves: Bool) {
        guard let root = layer, bounds.width > 0 else { return }
        CATransaction.begin()
        if moves, !LayerAnimView.still { CATransaction.setAnimationDuration(0.5) } else { CATransaction.setDisableActions(true) }
        effectiveAppearance.performAsCurrentDrawingAppearance { (root.backgroundColor, filled.backgroundColor) = (NSColor(Theme.guide).cgColor, NSColor(Theme.live).cgColor) }
        (root.cornerRadius, filled.cornerRadius) = (bounds.height / 2, bounds.height / 2)
        // Just begun it is a dot, not nothing.
        filled.bounds = CGRect(x: 0, y: 0, width: max(bounds.height, bounds.width * CGFloat(part ?? 0)), height: bounds.height)
        CATransaction.commit()
    }
}

/// The screen of a cloud computer: the end of what its command printed.
struct CloudScreen: View {
    let run: CloudComputer.Run
    var open = false
    let size: CGSize
    let turn: () -> Void
    @State private var hovering = false

    var body: some View {
        let bar: CGFloat = open ? 32 : 11, letter: CGFloat = open ? 11.5 : 4.6, step: CGFloat = open ? 16 : 6.6, room = size.height - bar - 0.5 - (open ? 16 : 8)
        Button(action: turn) {
            VStack(spacing: 0) {
                HStack(spacing: open ? 6 : 2.5) {
                    if open {
                        Image(systemName: run.kind == .gpu ? "memorychip" : "cloud").font(.system(size: 12))
                        Text(run.kind != .computer ? run.place : run.machines == 1 ? CloudComputer.name : "The first of \(run.machines) cloud computers").font(.system(size: 12)).lineLimit(1)
                        Spacer(minLength: 8)
                        Image(systemName: "arrow.down.right.and.arrow.up.left").font(.system(size: 11))
                    } else {
                        ForEach(0..<3, id: \.self) { _ in Circle().fill(Theme.text3.opacity(0.45)).frame(width: 3.5, height: 3.5) }
                        Spacer(minLength: 0)
                        Image(systemName: run.kind == .gpu ? "memorychip.fill" : "cloud.fill").font(.system(size: 6.5)).foregroundStyle(Theme.text3)
                    }
                }
                .foregroundStyle(Theme.text2)
                .padding(.horizontal, open ? 12 : 6).frame(height: bar)
                Theme.line.frame(height: 0.5)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(run.lines.suffix(max(1, Int(room / step))).enumerated()), id: \.offset) { _, l in
                        Text(l).font(.system(size: letter, design: .monospaced)).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.tail).frame(height: step)
                    }
                    if run.lines.isEmpty, let g = run.cards.first {
                        // It prints nothing: the card itself, which glows as it works.
                        GPUArt(card: GPUCard(g.name), use: g.use, memory: g.memory.flatMap { a in g.memoryTotal.map { $0 > 0 ? a / $0 : 0 } }).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if run.lines.isEmpty { Text(run.kind == .gpu ? "Waiting…" : "Starting…").font(.system(size: open ? 11.5 : 6, design: .monospaced)).foregroundStyle(Theme.text3) }
                }
                .padding(.horizontal, open ? 12 : 6).padding(.vertical, open ? 8 : 4)
                .frame(width: size.width, height: size.height - bar - 0.5, alignment: .topLeading).clipped()
            }
            .frame(width: size.width, height: size.height)
            .background(Theme.solid)
            .clipShape(RoundedRectangle(cornerRadius: open ? 12 : 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: open ? 12 : 8, style: .continuous).strokeBorder(hovering && !open ? Theme.guide : Theme.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(open ? "Click to make it small" : "What the command prints there. Click to make it large")
        .accessibilityLabel("The screen of " + run.place).accessibilityValue(run.news ?? "Starting")
    }
}
