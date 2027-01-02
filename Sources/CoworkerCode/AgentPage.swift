import SwiftUI

// An agent, a workflow or a command a chat started, in a tab beside it: its name, how it goes and for how long, what it was
// asked, its work as it comes, drawn as in the chat, and its answer in full. What the chat hasn't got is read off the files
// the CLI writes (AgentFiles.swift) while the page is open.

struct AgentPage: View {
    @ObservedObject var session: AgentSession
    @ObservedObject private var pulse: RowFeed
    let call: String

    init(session: AgentSession, call: String) {
        (self.session, self.call) = (session, call)
        _pulse = ObservedObject(wrappedValue: session.pulse)
    }

    var body: some View {
        // Its words are the chat's: what a stranger started looks nothing up here either.
        page.environment(\.fromOutside, session.config.outside != nil)
    }

    @ViewBuilder private var page: some View {
        if let item = AgentRun.find(call, in: session) {
            if let s = AgentRun.source(item, session) { AgentWatched(item: item, session: session, watch: .of(s)).id(s) }
            else { AgentBody(item: item, session: session, look: AgentLook()) }
        } else {
            EmptyHint(symbol: "person.2", title: "Not in the chat any more", detail: "It was started too long ago to show here.")
        }
    }
}

/// The page with what is written down.
private struct AgentWatched: View {
    let item: TItem
    let session: AgentSession
    @ObservedObject var watch: AgentWatch

    var body: some View {
        AgentBody(item: item, session: session, look: watch.look)
            .onAppear { watch.hold(live: AgentRun.working(item)) }
            .onDisappear { watch.drop() }
            .onChange(of: AgentRun.working(item)) { _, on in watch.turn(live: on) }
    }
}

private struct AgentBody: View {
    let item: TItem
    let session: AgentSession
    let look: AgentLook
    /// The agent of a workflow whose work is open.
    @State private var inside: String? = AgentShots.inside

    var body: some View {
        if AgentRun.isWorkflow(item) {
            let kids = AgentRun.settled(look.kids, item)
            if let k = kids.first(where: { $0.id == inside }), case .workflow(let dir)? = AgentRun.source(item, session) {
                WorkflowAgent(kid: k, session: session, back: { inside = nil }, watch: .of(.agent(id: k.id, call: k.id, session: nil, homes: [], path: "\(dir)/agent-\(k.id).jsonl"))).id(k.id)
            } else { workflow(kids) }
        } else if AgentRun.isCommand(item) { command }
        else { agent }
    }

    // MARK: an agent

    private var agent: some View {
        let own = session.items.filter { $0.parent == item.id }
        let rows = AgentRun.running(look.rows.isEmpty ? own : look.rows, AgentRun.working(item)), n = max(AgentRun.steps(item, own), rows.reduce(0) { $0 + ($1.kind == .tool ? 1 : 0) })
        return VStack(spacing: 0) {
            AgentHead(name: AgentRun.name(item), state: AgentRun.state(item), under: [AgentRun.what(item)] + (n > 0 ? [AgentRun.stepWords(n)] : []),
                      began: item.at, took: AgentRun.took(item, rows), stop: stop)
            AgentWork(asked: AgentRun.asked(item) ?? look.asked, rows: rows, session: session, working: AgentRun.working(item),
                      answer: AgentRun.answer(item.toolOutput), missing: missing(rows.isEmpty))
        }
    }

    /// One line when what it wrote can't be found.
    private func missing(_ nothing: Bool) -> String? {
        guard nothing else { return nil }
        if look.looked || AgentRun.source(item, session) == nil { return AgentRun.working(item) ? "It has only begun." : "Its steps aren't on this Mac any more." }
        return nil
    }

    // MARK: a workflow

    private func workflow(_ kids: [AgentKid]) -> some View {
        let done = kids.filter { $0.state == .done }.count, n = kids.count
        let phases = kids.reduce(into: [String]()) { if !$0.contains($1.phase) { $0.append($1.phase) } }
        let ends = kids.compactMap(\.ended).max().map { max(0, $0.timeIntervalSince(item.at)) }
        return VStack(spacing: 0) {
            AgentHead(name: AgentRun.name(item), state: AgentRun.state(item),
                      under: ["Workflow"] + (n > 0 ? [n == 1 ? "1 agent" : "\(n) agents"] : []) + (AgentRun.working(item) && n > 0 ? ["\(done) done"] : []),
                      began: item.at, took: item.meta["took"].flatMap(Double.init) ?? ends, squares: kids.map(\.state), stop: stop)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let a = AgentRun.asked(item) { AgentAsked(text: a) }
                    ForEach(phases, id: \.self) { p in
                        VStack(alignment: .leading, spacing: 2) {
                            if !p.isEmpty { AgentWord(text: p) }
                            ForEach(kids.filter { $0.phase == p }) { k in
                                AgentLine(name: AgentRun.name(k), state: k.state, under: "", began: k.began,
                                          took: k.ended.flatMap { e in k.began.map { max(0, e.timeIntervalSince($0)) } }, small: true) { inside = k.id }
                                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous)).padding(.horizontal, -10)
                            }
                        }
                    }
                    if kids.isEmpty { AgentNote(text: look.looked || AgentRun.source(item, session) == nil ? (AgentRun.working(item) ? "Its agents haven't begun." : "Its agents aren't on this Mac any more.") : "Reading…") }
                    if let a = AgentRun.answer(item.toolOutput), !AgentRun.working(item) { AgentAnswer(text: a) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, PanelInset.edge).padding(.top, 14).padding(.bottom, 20)
            }
        }
    }

    // MARK: a command

    private var command: some View {
        let out = (look.output ?? AgentRun.answer(item.toolOutput) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(spacing: 0) {
            AgentHead(name: AgentRun.name(item), state: AgentRun.state(item), under: ["Command"], began: item.at, took: AgentRun.took(item, []), stop: stop)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let c = Activity.command(item) ?? AgentRun.asked(item) { mono(c, Theme.text1) }
                    if out.isEmpty { AgentNote(text: AgentRun.working(item) ? "It has written nothing yet." : "It wrote nothing.") }
                    else { VStack(alignment: .leading, spacing: 6) { AgentWord(text: "Latest output"); mono(String(out.suffix(12_000)), Theme.text2) } }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, PanelInset.edge).padding(.top, 14).padding(.bottom, 20)
            }
            .defaultScrollAnchor(out.count > 1500 ? .bottom : .top)
        }
    }

    private func mono(_ t: String, _ c: Color) -> some View {
        Text(t).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(c).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }

    /// Only what the CLI itself can end by its number.
    private var stop: (() -> Void)? {
        guard AgentRun.working(item), let e = session.engine as? ClaudeEngine, e.canStop(item.id) else { return AgentShots.stops && AgentRun.working(item) ? {} : nil }
        return { e.stopTask(item.id) }
    }
}

extension AgentRun {
    /// The newest calls with no answer yet are still going, as long as the agent is.
    static func running(_ rows: [TItem], _ working: Bool) -> [TItem] {
        guard working, let last = rows.last, last.kind == .tool else { return rows }
        var out = rows
        for i in out.indices.reversed() { guard out[i].kind == .tool, out[i].toolOutput == nil, !out[i].isError else { break }; out[i].status = "running" }
        return out
    }
}

/// The page of one agent of a workflow, with the way back.
private struct WorkflowAgent: View {
    let kid: AgentKid
    let session: AgentSession
    let back: () -> Void
    @ObservedObject var watch: AgentWatch

    var body: some View {
        let on = kid.state == .working, rows = AgentRun.running(watch.look.rows, on), n = rows.reduce(0) { $0 + ($1.kind == .tool ? 1 : 0) }
        VStack(spacing: 0) {
            AgentHead(name: AgentRun.name(kid), state: kid.state, under: (kid.phase.isEmpty ? [] : [kid.phase]) + (n > 0 ? [AgentRun.stepWords(n)] : []),
                      began: kid.began, took: kid.ended.flatMap { e in kid.began.map { max(0, e.timeIntervalSince($0)) } }, back: back)
            AgentWork(asked: watch.look.asked, rows: rows, session: session, working: on, answer: kid.answer.flatMap { AgentRun.answer($0) },
                      missing: rows.isEmpty && watch.look.looked ? (on ? "It has only begun." : "Its steps aren't on this Mac any more.") : nil)
        }
        .onAppear { watch.hold(live: on) }
        .onDisappear { watch.drop() }
        .onChange(of: on) { _, on in watch.turn(live: on) }
    }
}

// MARK: - The parts

/// The top of a page: the name, under it how it goes, for how long and what it is.
private struct AgentHead: View {
    let name: String
    let state: AgentKid.State
    let under: [String]
    let began: Date?
    let took: TimeInterval?
    var squares: [AgentKid.State] = []
    var back: (() -> Void)?
    var stop: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 4) {
                    if let back { QuietIcon(symbol: "chevron.left", size: 12, help: "All its agents", action: back).padding(.leading, -8).padding(.vertical, -4) }
                    Text(name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text1).lineLimit(2).textSelection(.enabled)
                    Spacer(minLength: 8)
                    if let stop { QuietWord(title: "Stop", size: 12, help: "End it. The chat goes on without it", action: stop).padding(.trailing, -7).padding(.vertical, -3) }
                }
                HStack(spacing: 6) {
                    AgentSquares(states: [state], side: 7).frame(width: 7, height: 16)
                    Text(([AgentRun.word(state)] + under).joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(Theme.text2).lineLimit(1)
                    if state == .working, let began { AgentClock(since: began, leading: true) }
                    else if let took { Text(AgentRun.clock(took)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.text3) }
                }
                if !squares.isEmpty { AgentSquares(states: squares, side: 7).padding(.top, 4) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, PanelInset.edge).padding(.top, 4).padding(.bottom, 12)
            Hairline()
        }
    }
}

private struct AgentWord: View {
    let text: String
    var body: some View { Text(text).font(.system(size: 12)).foregroundStyle(Theme.text3) }
}
private struct AgentNote: View {
    let text: String
    var body: some View { Text(text).font(.system(size: 13)).foregroundStyle(Theme.text3) }
}

/// What it was asked: four lines of it, the rest on request.
private struct AgentAsked: View {
    let text: String
    @State private var all = false

    var body: some View {
        // As long as four lines can be: a longer one has a button.
        let long = text.count > 220 || text.split(separator: "\n", omittingEmptySubsequences: false).count > 4
        VStack(alignment: .leading, spacing: 4) {
            AgentWord(text: "Asked")
            Text(all ? text : String(text.prefix(1200))).font(.system(size: 13)).foregroundStyle(Theme.text2).lineSpacing(2).lineLimit(all ? nil : 4).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if long { QuietWord(title: all ? "Show less" : "Show all", size: 12, help: all ? "Fold it" : "All it was asked") { all.toggle() }.padding(.leading, -7) }
        }
    }
}

private struct AgentAnswer: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Hairline().padding(.bottom, 6)
            AgentWord(text: "Its answer")
            MarkdownText(text: text)
        }
    }
}

/// What it was asked, its work, its answer. The newest at the foot, which stays in sight while it works.
private struct AgentWork: View {
    let asked: String?
    let rows: [TItem]
    let session: AgentSession
    let working: Bool
    let answer: String?
    let missing: String?
    @State private var most = 60
    /// It opens at its foot while it works, at its beginning once it is over.
    @State private var foot: Bool

    init(asked: String?, rows: [TItem], session: AgentSession, working: Bool, answer: String?, missing: String?) {
        (self.asked, self.rows, self.session, self.working, self.answer, self.missing) = (asked, rows, session, working, answer, missing)
        _foot = State(initialValue: working)
    }

    var body: some View {
        // Its last words are its answer.
        let top = rows.filter { $0.parent == nil || $0.parent == rows.first?.parent }
        let last = !working ? top.last.flatMap { $0.kind == .assistant ? $0 : nil } : nil
        let said = last?.text ?? (working ? nil : answer)
        let list = TranscriptRow.rows(last == nil ? top : top.dropLast()).filter { if case .item(let i) = $0 { return !TranscriptView.drawsNothing(i) }; return true }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let asked { AgentAsked(text: asked) }
                if list.count > most {
                    QuietWord(title: "Show \(list.count - most) earlier", size: 12, help: "Its work from the beginning") { most = .max }.padding(.leading, -7)
                }
                ForEach(list.suffix(most)) { r in row(r, last: r.id == list.last?.id) }
                if let missing { AgentNote(text: missing) }
                if let said { AgentAnswer(text: said) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, PanelInset.edge).padding(.top, 14).padding(.bottom, 20)
        }
        .defaultScrollAnchor(foot ? .bottom : .top)
    }

    @ViewBuilder private func row(_ r: TranscriptRow, last: Bool) -> some View {
        switch r {
        case .tools(let l): ToolGroup(items: l, session: session, children: [:], isLast: last, busy: working)
        case .item(let i):
            switch i.kind {
            case .assistant: MarkdownText(text: i.text, live: i.live)
            case .thinking: ThinkingRow(item: i)
            case .user:
                // What it was told on the way.
                Text(i.text).font(.system(size: 13)).foregroundStyle(Theme.text1).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            case .tool: ToolColumn(items: [i], session: session, children: [:])
            case .note, .error: NoteRow(text: i.transcriptText, symbol: "info.circle")
            default: EmptyView()
            }
        }
    }
}
