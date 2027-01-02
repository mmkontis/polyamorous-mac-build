import SwiftUI
import AppKit

// Agents in the chat: one calm card for those started in one go, a row for each: its name, under it what it is and how many
// steps it took, its time at the end. A workflow has a small square for every agent of it. A click opens its page beside the
// chat (AgentPage.swift). Whatever moves, moves on Core Animation.

/// What is known of an agent, a workflow or a command left running from its row in the chat.
enum AgentRun {
    /// A call that starts agents: a card, not a line among the calls. (Codex also has calls that wait for one or write to one.)
    static func starts(_ i: TItem) -> Bool { i.kind == .tool && ToolStyle.kind(i) == .agent && ToolStyle.toAgents(i) == nil }
    static func isWorkflow(_ i: TItem) -> Bool { i.toolName == "Workflow" }
    static func isCommand(_ i: TItem) -> Bool { ToolStyle.kind(i) != .agent }
    static func working(_ i: TItem) -> Bool { i.status == "running" }

    static func state(_ i: TItem) -> AgentKid.State {
        switch i.status {
        case "running": return .working
        case "failed": return .failed
        case "stopped", "denied": return .stopped
        default: return i.isError ? .failed : .done
        }
    }

    @MainActor static func find(_ call: String, in s: AgentSession) -> TItem? { s.index(of: call).map { s.items[$0] } }

    /// Its name: what the agent that started it called it.
    static func name(_ i: TItem) -> String {
        if isWorkflow(i) { return workflowName(i.toolInput ?? "") }
        let j = i.toolInput.flatMap(JSONText.decode)
        if isCommand(i) { return j?.s("description")?.trimmed ?? j?.s("command")?.trimmed ?? ToolStyle.sentence(i) }
        let t = (i.text.isEmpty ? j?.s("description") ?? j?.s("prompt") ?? i.toolInput ?? "" : i.text).replacingOccurrences(of: "\n", with: " ").trimmed
        return t.isEmpty ? "Agent" : t
    }

    /// "polyamorous-directions" in a workflow's script, as "Polyamorous directions".
    static func workflowName(_ input: String) -> String {
        let j = JSONText.decode(input)
        var n = j?.s("name")?.trimmed ?? ""
        if n.isEmpty, let script = j?.s("script")?.prefix(3000), let r = script.range(of: #"name:\s*(['"`])[^'"`]+\1"#, options: .regularExpression) {
            n = String(script[r].drop { !"'\"`".contains($0) }.dropFirst().dropLast())
        }
        if n.isEmpty, let p = j?.s("scriptPath") { n = ((p as NSString).lastPathComponent as NSString).deletingPathExtension.replacingOccurrences(of: #"-wf_[0-9a-f-]+$"#, with: "", options: .regularExpression) }
        if n.isEmpty { return j?.s("description")?.trimmed ?? "Workflow" }
        return plain(n)
    }
    /// "draw:three-os" as "Draw: three os".
    static func plain(_ n: String) -> String {
        let t = n.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: #":(?=\S)"#, with: ": ", options: .regularExpression).trimmed
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    /// An agent of a workflow by its name, without the phase it stands under: "draw:three-os" in Draw is "Three os".
    static func name(_ k: AgentKid) -> String {
        let cut = k.phase.lowercased() + ":"
        return plain(cut.count > 1 && k.name.lowercased().hasPrefix(cut) && k.name.count > cut.count ? String(k.name.dropFirst(cut.count)) : k.name)
    }

    /// What it is: "Workflow", "Agent", "Agent · Explore".
    static func what(_ i: TItem) -> String {
        if isWorkflow(i) { return "Workflow" }
        if isCommand(i) { return "Command" }
        let kind = i.meta["agent"] ?? i.toolInput.flatMap(JSONText.decode)?.s("subagent_type") ?? ""
        return ["", "general-purpose", "agent", "fork", "claude"].contains(kind) ? "Agent" : "Agent · " + plain(kind)
    }

    static func stepWords(_ n: Int) -> String { n == 1 ? "1 step" : "\(n) steps" }

    /// How many steps it took: those the chat has, or what the CLI said.
    static func steps(_ i: TItem, _ kids: [TItem]) -> Int { max(kids.reduce(0) { $0 + ($1.kind == .tool ? 1 : 0) }, i.meta["steps"].flatMap(Int.init) ?? 0) }

    /// How long it took, once it is over.
    static func took(_ i: TItem, _ kids: [TItem]) -> TimeInterval? {
        if let t = i.meta["took"].flatMap(Double.init) { return t }
        guard !working(i), let last = kids.last?.at else { return nil }
        return max(0, last.timeIntervalSince(i.at))
    }

    static func clock(_ t: TimeInterval) -> String { Activity.clock(t) }

    /// What it does now, in words.
    static func now(_ i: TItem, _ kids: [TItem]) -> String? {
        guard working(i) else { return nil }
        // While a tool runs that the CLI has no words for, it says the agent's name again.
        if let p = i.meta["progress"]?.trimmed, !p.isEmpty, p != name(i) { return p.replacingOccurrences(of: "\n", with: " ") }
        return kids.last { $0.kind == .tool }.map(ToolStyle.sentence)
    }

    // MARK: what the CLI says of it on the way

    /// The tool's answer names the place its work is written to; the answer itself is replaced when it ends.
    static func note(_ i: inout TItem, _ out: String, over: Bool) {
        func after(_ words: String, _ upTo: String = "\n") -> String? {
            guard let r = out.range(of: words) else { return nil }
            return out[r.upperBound...].components(separatedBy: upTo).first?.trimmed
        }
        if isWorkflow(i) {
            if let d = after("Transcript dir: ") { i.meta["dir"] = d }
        } else if ToolStyle.kind(i) == .agent {
            if let id = after("agentId: ", " ").map({ String($0.prefix { $0.isLetter || $0.isNumber || $0 == "-" }) }), !id.isEmpty { i.meta["agentId"] = id }
            if let f = after("output_file: ") { i.meta["file"] = f }
            if let n = after("tool_uses: ")?.prefix(while: \.isNumber), !n.isEmpty { i.meta["steps"] = String(n) }
        } else if let f = after("Output is being written to: ", ". You will") { i.meta["file"] = f } else { return }
        if over { self.over(&i) }
    }
    static func steps(_ i: inout TItem, _ m: JSON) {
        if let n = m.d("usage")?.n("tool_uses") { i.meta["steps"] = String(Int(n)) }
    }
    static func over(_ i: inout TItem) { i.meta["took"] = String(format: "%.0f", max(0, Date().timeIntervalSince(i.at))) }

    /// Where its work is written, if anywhere.
    @MainActor static func source(_ i: TItem, _ s: AgentSession) -> AgentSource? {
        if isWorkflow(i) { return (i.meta["dir"] ?? said(i, "Transcript dir: ")).map { .workflow($0) } }
        if isCommand(i) { return (i.meta["file"] ?? said(i, "Output is being written to: ")).map { .output($0) } }
        guard s.provider == .claude else { return nil }
        let all = AppModel.shared.accounts, own = all.account(s.accountId)
        guard own?.host == nil else { return nil }
        let homes = [own?.home].compactMap { $0 } + all.accounts.filter { $0.provider == .claude && $0.host == nil && $0.id != own?.id }.map(\.home)
        return .agent(id: i.meta["agentId"] ?? said(i, "agentId: "), call: i.id, session: s.engineId, homes: homes, path: i.meta["file"])
    }
    private static func said(_ i: TItem, _ words: String) -> String? {
        var c = i
        guard let out = i.toolOutput, out.contains(words) else { return nil }
        note(&c, out, over: false)
        return c.meta[isWorkflow(i) ? "dir" : isCommand(i) ? "file" : "agentId"]
    }

    /// Its answer without what the CLI adds for the agent that started it.
    static func answer(_ out: String?) -> String? {
        guard var t = out?.trimmed, !t.isEmpty else { return nil }
        if ["Async agent launched", "Workflow launched", "Command running in background"].contains(where: t.hasPrefix) { return nil }
        for cut in ["\nagentId: ", "\n<usage>", "<usage>"] { if let r = t.range(of: cut) { t = String(t[..<r.lowerBound]).trimmed } }
        if let j = t.hasPrefix("{") ? JSONText.decode(t) : nil { return readable(j) }
        return t.isEmpty ? nil : t
    }

    /// An answer given as data, as a page of words.
    static func readable(_ v: Any) -> String {
        func flat(_ v: Any) -> String {
            if let d = v as? JSON { return d.keys.sorted().map { plain($0) + ": " + flat(d[$0]!) }.joined(separator: ", ") }
            if let a = v as? [Any] { return a.map(flat).joined(separator: ", ") }
            if let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "yes" : "no" }
            return "\(v)"
        }
        guard let d = v as? JSON else { return (v as? [Any]).map { $0.map { "- " + flat($0) }.joined(separator: "\n") } ?? flat(v) }
        return d.keys.sorted().compactMap { k -> String? in
            let v = d[k]!
            if v is NSNull { return nil }
            if let a = v as? [Any] { return a.isEmpty ? nil : "**\(plain(k))**\n\n" + a.map { "- " + flat($0) }.joined(separator: "\n") }
            return "**\(plain(k))**\n\n" + flat(v)
        }.joined(separator: "\n\n")
    }

    /// What it was asked: an agent's task, a command as typed, what a workflow is for.
    static func asked(_ i: TItem) -> String? {
        guard let input = i.toolInput else { return nil }
        guard let j = JSONText.decode(input) else { return input.trimmed }
        if isWorkflow(i) {
            if let d = j.s("description") { return d }
            guard let script = j.s("script")?.prefix(4000), let r = script.range(of: #"description:\s*(['"`])[^'"`]+\1"#, options: .regularExpression) else { return nil }
            return String(script[r].drop { !"'\"`".contains($0) }.dropFirst().dropLast())
        }
        return ["prompt", "command", "description", "query"].lazy.compactMap { j.s($0)?.trimmed }.first { !$0.isEmpty }
    }

    /// Its work in the side panel, one tab for each.
    @MainActor static func open(_ i: TItem, _ s: AgentSession) {
        withAnimation(.snappy(duration: 0.2)) { AppModel.shared.openDock(.agent(s.id, i.id)) }
    }
}

// MARK: - The card

/// The agents started in one go.
struct AgentCard: View {
    let items: [TItem]
    let session: AgentSession
    var children: [String: [TItem]]
    /// Fits a column 420 wide, and stays a card in a wide one.
    static let most: CGFloat = 460

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, it in
                if i > 0 { Hairline().padding(.leading, 34) }
                if AgentRun.isWorkflow(it) { WorkflowRow(item: it, session: session) }
                else {
                    let kids = children[it.id] ?? []
                    AgentLine(name: AgentRun.name(it), state: AgentRun.state(it), under: Self.under(it, kids), began: it.at, took: AgentRun.took(it, kids),
                              // One an agent started for itself isn't in the chat: it has no page.
                              open: session.index(of: it.id) == nil ? nil : { AgentRun.open(it, session) })
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
        .frame(maxWidth: Self.most, alignment: .leading)
        .padding(.vertical, 2)
        .opacity(items.allSatisfy { $0.meta["inherited"] == "1" } ? 0.55 : 1)
    }

    /// "Agent · Explore · 12 steps · Reading Calendar.swift"
    static func under(_ it: TItem, _ kids: [TItem]) -> String {
        let n = AgentRun.steps(it, kids)
        return ([AgentRun.what(it)] + (n > 0 ? [AgentRun.stepWords(n)] : []) + [end(AgentRun.state(it)), AgentRun.now(it, kids)].compactMap { $0 }).joined(separator: " · ")
    }
    static func end(_ s: AgentKid.State) -> String? { s == .failed ? "Didn't finish" : s == .stopped ? "Stopped" : nil }
}

/// A workflow's row: its agents are counted from its journal, while the row is on the screen.
struct WorkflowRow: View {
    let item: TItem
    let session: AgentSession

    var body: some View {
        if case .workflow(let dir)? = AgentRun.source(item, session) { Watched(item: item, session: session, watch: .of(.workflow(dir))) }
        else { WorkflowRow.line(item, session, []) }
    }

    @MainActor static func line(_ item: TItem, _ session: AgentSession, _ kids: [AgentKid]) -> some View {
        let done = kids.filter { $0.state == .done }.count, n = kids.count
        var under = ["Workflow"]
        if n > 0 { under.append(n == 1 ? "1 agent" : "\(n) agents") }
        if AgentRun.working(item), n > 0 { under.append("\(done) done") }
        if let e = AgentCard.end(AgentRun.state(item)) { under.append(e) }
        let ends = kids.compactMap(\.ended).max().map { max(0, $0.timeIntervalSince(item.at)) }
        return AgentLine(name: AgentRun.name(item), state: AgentRun.state(item), under: under.joined(separator: " · "), began: item.at,
                         took: AgentRun.working(item) ? nil : item.meta["took"].flatMap(Double.init) ?? ends, squares: kids.map(\.state), open: { AgentRun.open(item, session) })
    }

    struct Watched: View {
        let item: TItem
        let session: AgentSession
        @ObservedObject var watch: AgentWatch
        var body: some View {
            WorkflowRow.line(item, session, AgentRun.settled(watch.look.kids, item))
                .onAppear { watch.hold(live: AgentRun.working(item)) }
                .onDisappear { watch.drop() }
                .onChange(of: AgentRun.working(item)) { _, on in watch.turn(live: on) }
        }
    }
}

extension AgentRun {
    /// A workflow that is over has nobody at work, whatever its journal still says.
    static func settled(_ kids: [AgentKid], _ i: TItem) -> [AgentKid] {
        working(i) ? kids : kids.map { var k = $0; if k.state == .working || k.state == .waiting { k.state = .stopped }; return k }
    }
}

/// One agent as a line: its mark, its name, what it is, its time, and the way in.
struct AgentLine: View {
    let name: String
    let state: AgentKid.State
    let under: String
    let began: Date?
    let took: TimeInterval?
    var squares: [AgentKid.State] = []
    /// In a list on its page: a little lower, with no room for a card's edge.
    var small = false
    /// Nil: there is no page for it.
    var open: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        Button { open?() } label: {
            HStack(alignment: .top, spacing: 10) {
                AgentSquares(states: [state], side: 7).frame(width: 10, height: 18)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(name).font(.system(size: 13, weight: small ? .regular : .medium)).foregroundStyle(Theme.text1).lineLimit(1)
                        Spacer(minLength: 0)
                        if state == .working, let began { AgentClock(since: began) }
                        else if let took { Text(AgentRun.clock(took)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.text3) }
                        if open != nil { Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(hovering ? Theme.text1 : Theme.text3) }
                    }
                    .frame(height: 18)
                    // Under the time too: a narrow chat has no room beside it.
                    if !under.isEmpty { Text(under).font(.system(size: 12)).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.tail) }
                    if !squares.isEmpty { AgentSquares(states: squares, side: 7).padding(.top, 6).padding(.bottom, 1) }
                }
            }
            .padding(.horizontal, small ? 10 : 14).padding(.vertical, small ? 6 : 10)
            .background { if hovering, open != nil { Rectangle().fill(Theme.hover) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(open != nil)
        .onHover { hovering = $0 }
        .help(open == nil ? name : "See its work beside the chat")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue([word, under].joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open?() }
    }

    private var word: String { AgentRun.word(state) }
}

extension AgentRun {
    static func word(_ s: AgentKid.State) -> String {
        switch s {
        case .waiting: return "Waiting"
        case .working: return "Working"
        case .done: return "Done"
        case .failed: return "Didn't finish"
        case .stopped: return "Stopped"
        }
    }
}

// MARK: - The marks

/// One small square for each agent: filled blue when it is done, an edge in ink with a breathing middle while it works, a faint edge
/// while it waits or when it was stopped, red when it failed.
struct AgentSquares: NSViewRepresentable {
    var states: [AgentKid.State]
    var side: CGFloat = 7
    static let gap: CGFloat = 3

    func makeNSView(context: Context) -> SquaresView { SquaresView(states, side) }
    func updateNSView(_ v: SquaresView, context: Context) { v.states = states }
    func sizeThatFits(_ p: ProposedViewSize, nsView: SquaresView, context: Context) -> CGSize? {
        // A width can be asked for that is no number.
        let wide = min(p.width.flatMap { $0.isFinite ? $0 : nil } ?? 320, 4000)
        let step = side + Self.gap, each = max(1, min(states.count, Int((wide + Self.gap) / step)))
        let lines = (states.count + each - 1) / each
        return CGSize(width: CGFloat(each) * step - Self.gap, height: max(states.count == 1 ? p.height.flatMap { $0.isFinite ? $0 : nil } ?? side : 0, CGFloat(lines) * step - Self.gap))
    }
}

final class SquaresView: NSView {
    var states: [AgentKid.State] { didSet { if states != oldValue { draw() } } }
    private let side: CGFloat
    private var builtFor = CGSize.zero

    init(_ s: [AgentKid.State], _ side: CGFloat) {
        (states, self.side) = (s, side)
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func layout() { super.layout(); if bounds.size != builtFor { draw() } }
    override func viewDidChangeEffectiveAppearance() { draw() }

    private func draw() {
        guard let root = layer, bounds.width > 0 else { return }
        builtFor = bounds.size
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        let step = side + AgentSquares.gap, each = max(1, Int((bounds.width + AgentSquares.gap) / step))
        let top = states.count == 1 ? (bounds.height - side) / 2 : 0
        let calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let ink = NSColor(Theme.text1), faint = NSColor(Theme.text3), blue = NSColor(Theme.accent)
            for (i, s) in states.enumerated() {
                let l = CALayer()
                l.frame = CGRect(x: CGFloat(i % each) * step, y: top + CGFloat(i / each) * step, width: side, height: side)
                l.cornerRadius = 2
                l.cornerCurve = .continuous
                switch s {
                case .done: l.backgroundColor = blue.cgColor
                case .working: l.borderWidth = 1; l.borderColor = ink.cgColor
                case .failed: l.backgroundColor = NSColor.systemRed.withAlphaComponent(0.85).cgColor
                case .waiting, .stopped: l.borderWidth = 1; l.borderColor = faint.withAlphaComponent(0.6).cgColor
                }
                let mid = CALayer()
                if s == .working {
                    mid.frame = l.bounds.insetBy(dx: 2, dy: 2)
                    mid.cornerRadius = 0.75
                    mid.backgroundColor = ink.cgColor
                    l.addSublayer(mid)
                }
                if s == .working, !calm {
                    let a = CABasicAnimation(keyPath: "opacity")
                    a.fromValue = 1; a.toValue = 0.1
                    a.duration = 0.9; a.autoreverses = true; a.repeatCount = .infinity
                    a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    a.beginTime = CACurrentMediaTime() + Double(i % 7) * 0.13
                    mid.add(a, forKey: "breath")
                }
                root.addSublayer(l)
            }
        }
    }
}

/// How long something has been going, once a second, in a field of its own: the chat isn't laid out again for it.
struct AgentClock: NSViewRepresentable {
    let since: Date
    /// After other words it begins where they end; at the end of a line it ends there.
    var leading = false
    /// Only as wide as what it says now, where a name beside it needs the room.
    var tight = false

    final class V: NSTextField {
        var since = Date() { didSet { tick() } }
        private var timer: Timer?
        func tick() {
            let t = AgentRun.clock(max(0, Date().timeIntervalSince(since)))
            guard stringValue != t else { return }
            let longer = stringValue.count != t.count
            stringValue = t
            if longer { invalidateIntrinsicContentSize() }
        }
        /// As wide with any other digits: they all have the same width.
        var wide: CGFloat {
            let zeros = String(stringValue.map { $0.isNumber ? Character("0") : $0 }), its = font ?? NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            return ceil((zeros as NSString).size(withAttributes: [.font: its]).width) + 5
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            timer?.invalidate(); timer = nil
            guard window != nil else { return }
            tick()
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
            t.tolerance = 0.2
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        override func hitTest(_ p: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> V {
        let v = V(labelWithString: "")
        v.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        v.textColor = NSColor(Theme.text3)
        v.alignment = leading ? .left : .right
        v.since = since
        v.setAccessibilityElement(false)
        return v
    }
    func updateNSView(_ v: V, context: Context) { if v.since != since { v.since = since } }
    /// Always as wide as an hour and more takes: the digits never push the line.
    func sizeThatFits(_ p: ProposedViewSize, nsView: V, context: Context) -> CGSize? { CGSize(width: tight ? nsView.wide : 58, height: 16) }
}

/// One agent or command still running in the background, as a line under the chat's working line; a click opens its page.
struct BackgroundTaskRow: View {
    let item: TItem
    let session: AgentSession
    let now: Date
    @State private var hovering = false

    var body: some View {
        Button { AgentRun.open(item, session) } label: {
            HStack(spacing: 7) {
                Image(systemName: ToolStyle.symbol(item.toolName)).font(.system(size: 10.5)).frame(width: 14).foregroundStyle(Theme.text3)
                Text(AgentRun.name(item)).font(.system(size: 12)).foregroundStyle(hovering ? Theme.text1 : Theme.text2).lineLimit(1).truncationMode(.tail)
                Text(AgentRun.clock(max(0, now.timeIntervalSince(item.at)))).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.text3)
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.text3)
            }
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("See its work beside the chat")
        .accessibilityLabel(AgentRun.name(item))
    }
}
