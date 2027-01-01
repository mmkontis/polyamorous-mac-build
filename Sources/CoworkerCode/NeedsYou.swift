import SwiftUI
import AppKit
import Combine

// Needs you: one list of everything waiting on the user across all chats (permission prompts, questions and next
// steps at the end of a turn, paused queues, failed turns, chats paused by the network or a limit, job runs that
// didn't come back "All clear"), answered in place where that is safe or opened with one click.
//
// The list is an index kept up to date as sessions change: each session's entries are worked out again only when that
// session changes (coalesced to a few times a second, looking at its newest rows only), never on a redraw.

struct NeedsYouItem: Identifiable, Equatable {
    enum Kind: String {
        case permission, question, suggestions, queuePaused, failed, netPaused, limit, job, goal
        case outside            // a program outside the app asks (OutsideQuestions.swift)

        /// Gone once the chat has been opened after it: a question, next steps, a failure, a job's finding.
        /// The rest stay until they are answered (a permission, a paused queue or chat).
        var soft: Bool { self == .question || self == .suggestions || self == .failed || self == .job }

        var label: String {
            switch self {
            case .permission: return "Approval"
            case .question: return "Question"
            case .suggestions: return "Next steps"
            case .queuePaused: return "Queue paused"
            case .failed: return "Failed"
            case .netPaused: return "Network"
            case .limit: return "Limit"
            case .job: return "Job"
            case .goal: return "Goal"
            case .outside: return "Question"
            }
        }

        var symbol: String {
            switch self {
            case .permission: return "hand.raised"
            case .question: return "questionmark.bubble"
            case .suggestions: return "arrow.turn.down.right"
            case .queuePaused: return "pause.circle"
            case .failed: return "exclamationmark.triangle"
            case .netPaused: return "wifi.slash"
            case .limit: return "gauge.with.dots.needle.100percent"
            case .job: return "clock"
            case .goal: return "scope"
            case .outside: return "questionmark.bubble"
            }
        }
    }

    var id: String
    var session: UUID
    var kind: Kind
    var itemId: String?         // the permission row it answers
    var title: String           // the chat's short name
    var need: String            // what it needs, in a few words
    var detail: String?         // the command, the question, the error or the queued message
    var mono = false            // detail is a command or a path
    var steps: [String] = []    // buttons that send a reply (next steps, Yes); outside: the answers it takes
    var ways: [Way] = []        // what you choose between, each a pill on a line of its own (Ways.swift)
    var canAlways = false
    var goesOn = true           // a stopped goal: a click sets it going, without an answer of yours
    var at: Date
    var provider: Provider
    var cwd: String
    var accountId: String
    var source: String? = nil   // outside: the program that asks

    /// Its name in full, for a tooltip: a question from outside says whose it is.
    var listed: String { source.map { $0 == title ? $0 : $0 + ": " + title } ?? title }
    /// Its chat is the open one. A question's row stands for the question, whichever chat that names.
    func isOpen(_ selection: SidebarItem?) -> Bool { kind != .outside && selection == .session(session) }
}

// MARK: - working out one session's entries

enum NeedsYouScan {
    /// Only the newest rows are read: what waits on the user is always in the last turn.
    static let window = 400
    /// A question, next steps, a failure or a job's finding older than this has been left on purpose: it stops counting.
    static let softAge: TimeInterval = 2 * 86_400

    /// What `s` waits on. `seen`: when the user last had the chat open (soft entries older than that are done).
    @MainActor static func entries(_ s: AgentSession, isJob: Bool, hidden: Bool = false, seen: Date? = nil, now: Date = Date()) -> [NeedsYouItem] {
        guard !s.isDraft, !s.quiet else { return [] }
        // A chat at work needs the user only while it waits for an answer: its rows aren't read on every change.
        if s.state.busy, s.state != .waiting, s.asksLater.isEmpty { return [] }
        let tail = s.latest(window)
        func make(_ kind: NeedsYouItem.Kind, _ need: String, itemId: String? = nil, detail: String? = nil, mono: Bool = false,
                  steps: [String] = [], canAlways: Bool = false, at: Date) -> NeedsYouItem {
            NeedsYouItem(id: "\(s.id.uuidString)|\(kind.rawValue)|\(itemId ?? "")", session: s.id, kind: kind, itemId: itemId,
                         title: shortName(s.title), need: need, detail: detail.map { $0.clipped(400) }, mono: mono, steps: steps,
                         canAlways: canAlways, at: at, provider: s.provider, cwd: s.cwd, accountId: s.accountId)
        }
        var out: [NeedsYouItem] = []

        // Permission prompts: answered here or in the chat; they block the agent until then.
        for i in tail.indices where tail[i].kind == .permission && tail[i].status == "pending" {
            let it = tail[i]
            // A question with its own answers: answered in the chat, where its choices are.
            if let form = AskForm.read(it) {
                out.append(make(.permission, form.line.isEmpty ? "Asks you something" : form.line, itemId: it.id,
                                detail: form.fields.first.map { $0.options.map(\.label).joined(separator: " · ") }.flatMap { $0.isEmpty ? nil : $0 }, at: it.at))
                continue
            }
            let tool = it.meta["plan"] != nil ? "the plan" : ToolStyle.title(it)
            let input = it.meta["plan"] ?? command(it)
            out.append(make(.permission, "Allow \(tool)?", itemId: it.id, detail: input ?? (it.text.isEmpty ? nil : it.text),
                            mono: input != nil, canAlways: it.meta["canAlways"] == "1", at: it.at))
        }
        // A password window stands open on the screen, and the chat works on beside it.
        for i in tail.indices where tail[i].wantsPassword { out.append(make(.permission, ToolStyle.passwordAsk(tail[i]), itemId: tail[i].id, at: tail[i].at)) }
        // A chat that is working needs nothing else from the user.
        if s.state.busy { return out }

        if s.netPaused {
            out.append(make(.netPaused, "Paused after the network went away", at: s.updated))
        }
        if s.upNextPaused, let first = s.upNext.first {
            let n = s.upNext.count
            out.append(make(.queuePaused, n == 1 ? "1 queued message is paused" : "\(n) queued messages are paused",
                            detail: first.line, at: first.at))
        }
        if s.held?.paused == true {
            out.append(make(.limit, "Stopped at a usage limit, waits for you", detail: s.held?.say, at: s.updated))
        } else if let b = s.banner, b.contains("hit its usage limit"), s.queued == nil, s.atLimit == nil {
            out.append(make(.limit, "Stopped at a usage limit, no account to move to", detail: b, at: s.updated))
        }

        // It goes on by itself; or it can't, and what it said it needs is the whole of it.
        if let g = s.goal, Goals.on(s), s.archivedAt == nil {
            if g.runs { return out }
            if g.state == .blocked {
                // What it asks, and the answers to it: the same as over its message box.
                let ask = GoalAsk.of(s) ?? GoalAsk(words: g.word, answers: [])
                var e = make(.goal, ask.words, detail: ask.more ?? g.text, at: s.updated)
                e.goesOn = ask.answers == [GoalAsk.goOn]
                if !e.goesOn, let said = s.lastRow(where: { $0.parent == nil && [TItem.Kind.user, .assistant].contains($0.kind) }), said.kind == .assistant {
                    e.ways = Ways.split(NextSteps.split(said.text).text)?.ways ?? []
                }
                if e.ways.isEmpty { e.steps = ask.answers.filter { $0.does == .send }.map(\.name) }
                out.append(e)
                return out
            }
            if g.state == .paused, !g.word.isEmpty, !Goals.byYou.contains(g.word) {
                out.append(make(.goal, "Stopped on the way to its goal", detail: g.word, steps: [], at: s.updated))
                return out
            }
        }

        // Soft entries: what the last turn ended with. Not for chats whose answers go to an agent (sub-sessions an
        // agent started, side chats, fan-out runs, the judge) or the one open now.
        if hidden { return out }
        var lastReal: TItem?, ended = false
        for i in tail.indices.reversed() where tail[i].parent == nil {
            let k = tail[i].kind
            if k == .user { break }
            if k == .result { ended = true }
            if lastReal == nil, k != .note, k != .result, k != .thinking { lastReal = tail[i]; if !isJob { break } }
        }
        var soft: NeedsYouItem?
        if s.state.isFailed || lastReal?.kind == .error {
            var msg = lastReal?.kind == .error ? lastReal!.text : ""
            if case .failed(let m) = s.state, msg.isEmpty { msg = m }
            soft = make(.failed, "The turn failed", detail: msg.trimmed.isEmpty ? nil : msg.trimmed, at: lastReal?.at ?? s.updated)
        } else if let answer = lastReal, answer.kind == .assistant {
            if isJob {
                if ended, !answer.text.trimmed.lowercased().hasPrefix("all clear") {
                    let first = answer.text.trimmed.components(separatedBy: "\n").first { !$0.trimmed.isEmpty } ?? ""
                    soft = make(.job, "A job run found something", detail: first.replacingOccurrences(of: "**", with: "").trimmed, at: answer.at)
                }
            } else {
                let split = NextSteps.split(answer.text)
                let question = asks(split.text)
                if !split.steps.isEmpty {
                    soft = make(.suggestions, question == nil ? "Next steps are waiting" : "Asks, with next steps",
                                detail: question, steps: split.steps, at: answer.at)
                } else if let q = question {
                    soft = make(.question, "Asks a question", detail: q, steps: NextSteps.asksToGoOn(split.text) ? ["Yes"] : [], at: answer.at)
                }
                soft?.ways = Ways.split(split.text)?.ways ?? []
            }
        }
        // A paused queue's Resume covers the turn that failed before it.
        if soft?.kind == .failed, s.upNextPaused, !s.upNext.isEmpty { soft = nil }
        // It reached its goal: what it offers after that is in the chat, and nothing waits for you.
        if let e = soft, e.kind == .question || e.kind == .suggestions, Goals.reached(s) { soft = nil }
        if let e = soft, seen.map({ e.at > $0 }) ?? true, now.timeIntervalSince(e.at) < softAge { out.append(e) }
        return out
    }

    /// The last line, when it asks something (its last sentence).
    static func lastQuestion(_ text: String) -> String? {
        var t = text.trimmed
        // Artifact tags don't count as the end of the reply.
        while let r = t.range(of: Artifacts.tagPattern + #"\s*$"#, options: .regularExpression) { t = String(t[..<r.lowerBound]).trimmed }
        guard let last = t.components(separatedBy: "\n").last?.trimmed else { return nil }
        let clean = last.replacingOccurrences(of: "**", with: "").trimmed
        // Looked at without its marks: a question in bold or italics ends in asterisks or a line (26 Dec 2026).
        guard clean.trimmingCharacters(in: CharacterSet(charactersIn: "*_ ")).hasSuffix("?") else { return nil }
        // The sentence that asks: after the last full stop that ends a sentence.
        if let r = clean.range(of: #"(?<=[.!])\s+(?=[^.!]*\?$)"#, options: .regularExpression) {
            return String(clean[r.upperBound...]).trimmed
        }
        return clean
    }

    /// What an answer asks of you: its last line when that is a question, else the words after "Needs you:" near its end. Agents end
    /// with that line when something waits for you, and it hardly ever ends in "?": such a chat was blue and "Done" (26 Dec 2026).
    static func asks(_ text: String) -> String? {
        let text = ChatTags.plain(text)
        if let q = lastQuestion(text) { return q }
        guard text.range(of: "needs you", options: [.caseInsensitive, .backwards]) != nil else { return nil }
        // Files and next steps stand on lines of their own after it.
        let lines = text.components(separatedBy: "\n").map(\.trimmed).filter { !$0.isEmpty && !$0.hasPrefix("<") }.suffix(14).map { l in
            l.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
                .replacingOccurrences(of: #"^((#+|[-*•>]|\d+[.)])\s+)+"#, with: "", options: .regularExpression)
        }
        guard let i = lines.lastIndex(where: { $0.range(of: #"^needs you\s*(:|$)"#, options: [.regularExpression, .caseInsensitive]) != nil }) else { return nil }
        var said = lines[i].drop { $0 != ":" }.dropFirst().trimmingCharacters(in: .whitespaces)
        // Its name alone, over a list: the first of it.
        if said.isEmpty, i + 1 < lines.count { said = lines[i + 1] }
        guard said.contains(where: \.isLetter),
              said.range(of: #"^((nothing|none|n/a)\b|no([.,;:!]|$| (action|input|decision|answer|change)))"#, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        return said
    }

    /// One to three words of the title.
    static func shortName(_ title: String) -> String {
        let words = title.split(separator: " ")
        return words.count <= 4 ? title : words.prefix(3).joined(separator: " ") + "…"
    }

    /// The command, path or query a permission is about, on one line.
    static func command(_ it: TItem) -> String? {
        guard let input = it.toolInput, !input.isEmpty else { return nil }
        if let j = JSONText.decode(input) {
            for k in ["command", "file_path", "path", "notebook_path", "url", "pattern", "query", "description", "prompt"] {
                if let v = j.s(k), !v.isEmpty {
                    let line = k.contains("path") ? Paths.tilde(v) : v.replacingOccurrences(of: "\n", with: " ")
                    return (k == "command" ? "$ " : "") + line.clipped(300)
                }
            }
        }
        return input.replacingOccurrences(of: "\n", with: " ").clipped(300)
    }
}

// MARK: - the index

@MainActor
final class NeedsYouIndex: ObservableObject {
    static let shared: NeedsYouIndex = {
        let m = AppModel.shared
        let i = NeedsYouIndex(store: m.sessions, isJob: { m.jobs.job(thread: $0) != nil })
        i.follow(selection: m.$selection.eraseToAnyPublisher(), jobs: m.jobs.$jobs.map { _ in () }.eraseToAnyPublisher())
        return i
    }()

    @Published private(set) var items: [NeedsYouItem] = []
    var count: Int { items.count }
    /// What programs outside the app ask (OutsideQuestions).
    var outside: [NeedsYouItem] = [] { didSet { publish() } }
    /// The row the page goes to next: the one clicked in the list beside it.
    @Published var picked: String?

    private let store: SessionStore
    private let isJob: (AgentSession) -> Bool
    private let seenKey: String
    private var bySession: [UUID: [NeedsYouItem]] = [:]
    private var watchers: [UUID: AnyCancellable] = [:]
    private var bag: Set<AnyCancellable> = []
    private var dirty: Set<UUID> = []
    private var flushPending = false
    private var open: UUID?
    private var seen: [String: Double]
    /// How long changes gather before the list is worked out again.
    var delay: TimeInterval = 0.25

    init(store: SessionStore, isJob: @escaping (AgentSession) -> Bool, seenKey: String = "needsYouSeen") {
        self.store = store
        self.isJob = isJob
        self.seenKey = seenKey
        self.seen = UserDefaults.standard.dictionary(forKey: seenKey) as? [String: Double] ?? [:]
        store.$sessions.sink { [weak self] list in
            // willSet: the new list arrives here before the store holds it.
            MainActor.assumeIsolated { self?.sessionsChanged(list) }
        }.store(in: &bag)
    }

    /// The open page (its chat's soft entries hide, and it counts as seen when left) and the jobs (a thread's runs).
    func follow(selection: AnyPublisher<SidebarItem?, Never>, jobs: AnyPublisher<Void, Never>) {
        selection.removeDuplicates().sink { [weak self] sel in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let old = self.open { self.markSeen(old) }
                if case .session(let id) = sel { self.open = id; self.markSeen(id) } else { self.open = nil }
            }
        }.store(in: &bag)
        jobs.dropFirst().sink { [weak self] in
            MainActor.assumeIsolated { guard let self else { return }; self.dirty.formUnion(self.watchers.keys); self.schedule() }
        }.store(in: &bag)
    }

    private func sessionsChanged(_ list: [AgentSession]) {
        let ids = Set(list.map(\.id))
        for id in watchers.keys where !ids.contains(id) {
            watchers[id] = nil
            bySession[id] = nil
            dirty.remove(id)
        }
        for s in list where watchers[s.id] == nil {
            // Every change of the session (rows, state, queue, banner) only marks it: the work happens once per flush.
            // One that only works has nothing for you, so its rows (which speak through `pulse`) mark it at rest or waiting.
            let rows = s.pulse.objectWillChange.filter { [weak s] _ in MainActor.assumeIsolated { s.map { !$0.state.busy || $0.state == .waiting || !$0.asksLater.isEmpty } ?? false } }
            watchers[s.id] = s.objectWillChange.merge(with: rows).sink { [weak self, id = s.id] _ in
                MainActor.assumeIsolated { self?.dirty.insert(id); self?.schedule() }
            }
            dirty.insert(s.id)
        }
        publish()
        schedule()
    }

    private func schedule() {
        guard !flushPending, !dirty.isEmpty else { return }
        flushPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated { self?.flushNow() }
        }
    }

    /// Works out the changed sessions' entries again (tests call it to skip the wait).
    /// How often the marked chats were gone through.
    private(set) var flushes = 0
    func flushNow() {
        flushPending = false
        guard !dirty.isEmpty else { return }
        flushes += 1
        let ids = dirty
        dirty = []
        let judges = Set(store.fans.compactMap(\.judgeSessionId))
        for id in ids {
            guard let s = store.session(id) else { bySession[id] = nil; continue }
            let hidden = s.side || s.startedByAgent && !s.yours || s.kind == .fan || judges.contains(s.id) || s.id == open || s.archivedAt != nil
            let e = NeedsYouScan.entries(s, isJob: isJob(s), hidden: hidden, seen: seenDate(s.id))
            if e.isEmpty { bySession[id] = nil } else { bySession[id] = e }
        }
        publish()
    }

    private func publish() {
        let live = Set(store.sessions.map(\.id))
        let list = (bySession.filter { live.contains($0.key) || watchers[$0.key] != nil }.values.flatMap { $0 } + outside).sorted { $0.at > $1.at }
        if list != items { items = list }
    }

    func seenDate(_ id: UUID) -> Date? { seen[id.uuidString].map(Date.init(timeIntervalSince1970:)) }

    /// The user had the chat open: what it ended with until now is done.
    /// Bumped on every markSeen: the sidebar's unread counts are worked out again after one (SidebarOrder).
    private(set) var seenSerial = 0

    func markSeen(_ id: UUID, at: Date = Date()) {
        seenSerial &+= 1
        seen[id.uuidString] = at.timeIntervalSince1970
        if seen.count > 600 {
            let live = Set(store.sessions.map(\.id.uuidString))
            seen = seen.filter { live.contains($0.key) }
        }
        saveSeenSoon()
        dirty.insert(id)
        schedule()
        RowMarks.shared.touch(id, in: store)
    }

    private var seenQueued = false
    private func saveSeenSoon() {
        guard !seenQueued else { return }
        seenQueued = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.seenQueued = false
                UserDefaults.standard.set(self.seen, forKey: self.seenKey)
            }
        }
    }

    /// A soft entry put away without opening the chat.
    func dismiss(_ e: NeedsYouItem) {
        guard e.kind.soft else { return }
        markSeen(e.session, at: max(Date(), e.at.addingTimeInterval(1)))
    }

    // MARK: answering in place

    func session(_ e: NeedsYouItem) -> AgentSession? { store.session(e.session) }

    /// The permission is still waiting and its CLI can take the answer.
    func canAnswer(_ e: NeedsYouItem) -> Bool {
        guard e.kind == .permission, let s = session(e), let id = e.itemId, s.engine?.isAlive == true else { return false }
        guard let row = s.recent().last(where: { $0.id == id }) else { return false }
        return row.status == "pending" && row.meta["ask"] == nil
    }

    func allow(_ e: NeedsYouItem, always: Bool = false) {
        guard canAnswer(e), let s = session(e), let id = e.itemId else { return }
        s.engine?.respond(permission: id, allow: true, always: always && e.canAlways)
        refresh(e.session)
    }

    func deny(_ e: NeedsYouItem) {
        guard canAnswer(e), let s = session(e), let id = e.itemId else { return }
        s.engine?.respond(permission: id, allow: false, always: false)
        refresh(e.session)
    }

    /// Sends a next step (or Yes, or a typed reply) as the user's message.
    func reply(_ e: NeedsYouItem, _ text: String) {
        let t = text.trimmed
        // A program's question (.outside) has its own answer, never a message in the chat it names.
        guard e.kind != .outside, !t.isEmpty, let s = session(e), !s.state.busy else { return }
        markSeen(e.session, at: max(Date(), e.at.addingTimeInterval(1)))
        Task { await store.send(s, t) }
    }

    /// Runs the failed turn's message again.
    func retry(_ e: NeedsYouItem) {
        guard e.kind == .failed, let s = session(e), !s.state.busy,
              let last = s.items.last(where: { $0.kind == .user && $0.parent == nil }) else { return }
        markSeen(e.session, at: max(Date(), e.at.addingTimeInterval(1)))
        s.append(.note("Trying the last message again"))
        Task { await store.send(s, last.text, images: Attachments.paths(last), echo: false, row: last.id) }
    }

    /// Continues a paused queue, a chat the network stopped, or one stopped at a limit.
    func resume(_ e: NeedsYouItem) {
        guard let s = session(e), !s.state.busy else { return }
        switch e.kind {
        case .queuePaused:
            store.resumeQueue(s)
        case .netPaused:
            Task { await store.goOn(s, "Resumed from Needs you: continuing where it stopped.", byHand: true) }
        case .limit where s.atLimit != nil:
            store.continueAfterLimit(s)
            store.startWaiting()
        case .limit:
            s.banner = nil
            Task { await store.send(s, s.turnPrompt ?? SessionStore.limitResumePrompt, echo: false) }
        case .goal:
            Goals.resume(s)
        default:
            return
        }
        refresh(e.session)
    }

    private func refresh(_ id: UUID) { dirty.insert(id); schedule() }

    /// Its row on the page: a question from outside may have no chat, and is answered there.
    func pick(_ e: NeedsYouItem, model: AppModel? = nil) {
        picked = e.id
        (model ?? AppModel.shared).selection = .needsYou
    }

    /// The chat itself; a side chat opens in its session's side panel.
    func open(_ e: NeedsYouItem, model: AppModel? = nil) {
        guard let s = session(e) else { return }
        let model = model ?? AppModel.shared
        if s.side, let p = s.parentId, store.session(p) != nil {
            model.selection = .session(p)
            model.openDock(.chat(s.id))
        } else {
            model.selection = .session(s.id)
        }
    }
}

// MARK: - the badge (for the sidebar)

/// The number of things waiting on the user, as a small orange count; nothing when there are none.
struct NeedsYouBadge: View {
    @ObservedObject var index = NeedsYouIndex.shared

    var body: some View {
        if index.count > 0 {
            Text("\(index.count)")
                .font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 5).frame(minWidth: 16, minHeight: 16)
                .background(Capsule().fill(Color.orange))
                .help(index.count == 1 ? "1 thing needs you (⌘⇧Y)" : "\(index.count) things need you (⌘⇧Y)")
                .accessibilityLabel("\(index.count) need you")
        }
    }
}

// MARK: - the page

struct NeedsYouView: View {
    @ObservedObject var index = NeedsYouIndex.shared
    @EnvironmentObject var model: AppModel
    @State private var cursor: String?
    @FocusState private var focused: Bool

    var body: some View {
        let list = index.items
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // ↑ ↓ and ⏎ work here, as do ⌘⏎ and ⌫.
                    PageHead(title: "Needs you", note: list.isEmpty ? "" : "\(list.count)", help: "Approvals, questions and stopped chats from every project") {}
                        .padding(.bottom, 14)
                    if list.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Nothing needs you").font(.system(size: 13)).foregroundStyle(Theme.text2)
                            Text("Approvals, questions and stopped chats from every project show up here.").font(.system(size: 12)).foregroundStyle(Theme.text3)
                        }
                        .padding(.top, 6)
                    } else {
                        ForEach(Array(list.enumerated()), id: \.element.id) { n, e in
                            if n > 0 { Hairline() }
                            NeedsYouRow(item: e, current: e.id == current(list)?.id, index: index)
                                .id(e.id)
                                .simultaneousGesture(TapGesture().onEnded { cursor = e.id })
                        }
                    }
                }
                .pageBody()
            }
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onAppear { focused = true; showPicked(proxy) }
            .onChange(of: index.picked) { showPicked(proxy) }
            .onKeyPress(.downArrow) { move(1, list, proxy); return .handled }
            .onKeyPress(.upArrow) { move(-1, list, proxy); return .handled }
            .onKeyPress(.return, phases: .down) { press in
                guard let e = current(list) else { return .ignored }
                if press.modifiers.contains(.command) {
                    guard e.kind == .permission else { return .ignored }
                    index.allow(e)
                } else {
                    index.open(e, model: model)
                }
                return .handled
            }
            .onKeyPress(.delete) {
                guard let e = current(list) else { return .ignored }
                if e.kind == .permission { index.deny(e) } else { index.dismiss(e) }
                return .handled
            }
        }
    }

    /// The row the keys act on: the one picked, else the first.
    private func current(_ list: [NeedsYouItem]) -> NeedsYouItem? {
        list.first { $0.id == cursor } ?? list.first
    }

    private func showPicked(_ proxy: ScrollViewProxy) {
        guard let id = index.picked else { return }
        cursor = id
        // A page that only now comes up has its rows a moment later. In the middle: at the top the window's bar covers half of it.
        DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center); index.picked = nil }
    }

    private func move(_ by: Int, _ list: [NeedsYouItem], _ proxy: ScrollViewProxy) {
        guard !list.isEmpty else { return }
        let i = list.firstIndex { $0.id == current(list)?.id } ?? 0
        let next = list[min(max(i + by, 0), list.count - 1)]
        cursor = next.id
        withAnimation(.snappy(duration: 0.15)) { proxy.scrollTo(next.id) }
    }
}

/// What a chat needs, in its own words, then whose it is, then the answers.
struct NeedsYouRow: View {
    let item: NeedsYouItem
    var current: Bool
    @ObservedObject var index: NeedsYouIndex
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var workspaces: WorkspaceStore
    @EnvironmentObject var accounts: AccountStore
    @State private var replyText = ""
    @State private var hovering = false
    /// Your answer to a question from outside couldn't be written.
    @State private var unsaved = false

    /// A question is said itself, not that there is one.
    private var asks: String { item.kind == .question || item.kind == .suggestions ? item.detail ?? item.need : item.need }
    private var more: String? { item.detail.flatMap { $0.isEmpty || $0 == asks ? nil : $0 } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if let more {
                if item.mono {
                    Text(more).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.text1).lineLimit(2).truncationMode(.tail)
                        .textSelection(.enabled)
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.soft))
                } else {
                    // One from outside has no chat where the rest of it could be read.
                    Text(more).font(.system(size: 13)).lineLimit(item.kind == .outside ? 10 : 3).foregroundStyle(Theme.text2).textSelection(.enabled)
                }
            }
            if !item.ways.isEmpty { WayRows(ways: item.ways) { index.reply(item, $0) } }
            actions
        }
        .padding(.vertical, 14)
        // The one the keys act on, and the one under the pointer: a soft fill a little wider than the text.
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(current ? Theme.soft : hovering ? Theme.hover.opacity(0.6) : .clear).padding(.horizontal, -12))
        .onHover { hovering = $0 }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(asks).font(.system(size: 13, weight: .semibold)).foregroundStyle(item.kind == .failed ? Theme.failed : Theme.text1).lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Text(age(item.at)).font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.text3)
                    .help(item.at.formatted(date: .abbreviated, time: .shortened))
            }
            HStack(spacing: 5) {
                if let from = item.source {
                    Text(from).truncationMode(.tail).layoutPriority(1)
                    if item.title != from { Text("·") }
                } else if let w = workspaces.workspace(asked: item.session, in: item.cwd) {
                    ProjectGlyph(workspace: w, size: 14, tile: 16)
                    Text(w.isAssistant ? "Assistant" : w.name).fixedSize()
                    Text("·")
                }
                if item.title != item.source { Text(item.title).truncationMode(.tail) }
            }
            .font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1)
            .help(item.kind == .outside ? item.listed + "\nA program on this Mac asks this. Your answer goes only to it." : [item.provider.name, accounts.account(item.accountId)?.label].compactMap { $0 }.joined(separator: ", "))
        }
    }

    @ViewBuilder private var actions: some View {
        FlowLayout(spacing: 6, lineSpacing: 6) {
            switch item.kind {
            case .permission:
                if index.canAnswer(item) {
                    Button("Allow") { index.allow(item) }.buttonStyle(InkButtonStyle(height: 24)).help("⌘⏎")
                    if item.canAlways { Button("Allow this every time") { index.allow(item, always: true) }.buttonStyle(SoftButtonStyle()).help("This one, whenever it comes up in that chat") }
                    Button("Don't allow") { index.deny(item) }.buttonStyle(SoftButtonStyle()).help("⌫")
                } else if index.session(item)?.engine?.isAlive != true {
                    Text("Its agent has stopped.").font(.system(size: 12)).foregroundStyle(Theme.text3).frame(height: 24)
                }
            case .question, .suggestions:
                ForEach(item.steps, id: \.self) { step in
                    Button(step) { index.reply(item, step) }.buttonStyle(SoftButtonStyle()).frame(maxWidth: 420).help(step)
                }
                field("Reply")
            case .failed:
                Button("Try again") { index.retry(item) }.buttonStyle(SoftButtonStyle())
            case .queuePaused, .netPaused:
                Button("Go on") { index.resume(item) }.buttonStyle(SoftButtonStyle())
            case .limit:
                Button("Try again") { index.resume(item) }.buttonStyle(SoftButtonStyle())
            case .goal:
                if item.goesOn { Button("Go on") { index.resume(item) }.buttonStyle(SoftButtonStyle()) }
                ForEach(item.steps, id: \.self) { step in Button(step) { index.reply(item, step) }.buttonStyle(SoftButtonStyle()).help("Answer “\(step)”") }
                field("Answer, and it goes on")
            case .outside:
                // The app's words, whatever the file says, and no key for them.
                if item.steps.contains("yes") { Button("Yes") { answer("yes") }.buttonStyle(InkButtonStyle(height: 24)) }
                if item.steps.contains("no") { Button("No") { answer("no") }.buttonStyle(SoftButtonStyle()) }
                if item.steps.contains("ok") { Button("Got it") { answer("ok") }.buttonStyle(SoftButtonStyle()) }
            case .job:
                EmptyView()
            }
            if item.kind != .outside || index.session(item) != nil { WordButton(title: "Open chat", help: "⏎") { index.open(item, model: model) } }
            if unsaved { Text("Couldn't save your answer.").font(.system(size: 12)).foregroundStyle(Theme.text3).frame(height: 24) }
            if item.kind.soft, hovering || current { WordButton(title: "Done", help: "Put it away (⌫)") { index.dismiss(item) } }
        }
    }

    private func answer(_ word: String) { unsaved = !OutsideQuestions.shared.answer(item, word) }

    private func field(_ hint: String) -> some View {
        TextField(hint, text: $replyText, prompt: Text(""))
            .textFieldStyle(.plain).font(.system(size: 12.5)).hint(hint, replyText.isEmpty, .system(size: 12.5))
            .padding(.horizontal, 9).frame(width: 220, height: 24)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.soft))
            .onSubmit { index.reply(item, replyText); replyText = "" }
    }

    private func age(_ d: Date) -> String {
        let s = Date().timeIntervalSince(d)
        if s < 60 { return "now" }
        let m = Int(s / 60)
        if m < 60 { return "\(m)m" }
        if m < 1440 { return "\(m / 60)h" }
        return "\(m / 1440)d"
    }
}

// MARK: - checks (--units) and screens (--needs-you-shot)

/// An engine that only remembers its answers and settles the permission row the way the real ones do.
@MainActor
final class NeedsYouFakeEngine: Engine {
    weak var session: AgentSession?
    var answers: [(String, Bool, Bool)] = []
    init(_ s: AgentSession) { session = s }
    var isAlive: Bool { true }
    func start(resume: String?, fork: Bool) async throws {}
    func send(_ text: String, images: [String]) {}
    func interrupt() {}
    func respond(permission itemId: String, allow: Bool, always: Bool) {
        answers.append((itemId, allow, always))
        session?.mutate(itemId) { $0.status = allow ? (always ? "always" : "allowed") : "denied" }
        if let s = session, !s.items.contains(where: { $0.kind == .permission && $0.status == "pending" }) { s.state = .running }
    }
    func setMode(_ mode: String) {}
    func stop() {}
}

@MainActor
enum NeedsYouTests {
    static func demoSessions(into store: SessionStore? = nil, cwd: String = "/tmp/needs-you-demo") -> [AgentSession] {
        let now = Date()
        func session(_ title: String, _ items: [TItem], state: SessionState = .idle, p: Provider = .claude) -> AgentSession {
            let s = AgentSession(provider: p, title: title, accountId: "", cwd: cwd)
            s.items = items
            s.engineId = "demo-" + UUID().uuidString
            s.state = state
            return s
        }
        func at(_ it: TItem, _ ago: TimeInterval) -> TItem { var i = it; i.at = now - ago; return i }
        var perm = TItem(id: "perm-demo", kind: .permission)
        perm.toolName = "Bash"; perm.toolInput = #"{"command":"wrangler deploy --env production"}"#; perm.status = "pending"
        perm.meta["canAlways"] = "1"; perm.at = now - 120
        let deploy = session("Deploy fix", [at(TItem(kind: .user, text: "Deploy the fix"), 300), perm], state: .waiting)
        deploy.engine = NeedsYouFakeEngine(deploy)
        let sun = session("Sun SVG", [at(TItem(kind: .user, text: "Make the sun icon"), 600),
                                      at(TItem(kind: .assistant, text: "The new icon is in place.\n\nKeep the old icon as a fallback?"), 300),
                                      at(TItem(kind: .result), 299)], p: .codex)
        let tests = session("Parser tests", [at(TItem(kind: .user, text: "Fix the parser"), 900),
                                             at(TItem(kind: .assistant, text: "Fixed, all 14 tests pass.\n\n<suggest>Add a test for empty files</suggest>\n<suggest>Open a pull request</suggest>"), 420),
                                             at(TItem(kind: .result), 419)])
        let disk = session("Disk cleanup", [at(TItem(kind: .user, text: "Free some disk space"), 1500),
                                            at(TItem.error("API Error: 529 Overloaded. Try again in a moment."), 1400)],
                           state: .failed("API Error: 529 Overloaded"))
        let queue = session("Release notes", [at(TItem(kind: .user, text: "Write the release notes"), 2000),
                                              at(TItem.error("Stopped"), 1900)])
        queue.upNext = [QueuedMessage(text: "Then post them in the changelog", at: now - 1800)]
        queue.upNextPaused = true
        let net = session("Workers move", [at(TItem(kind: .user, text: "Move the routes to Workers"), 3000)])
        net.netPaused = true
        net.updated = now - 2400
        let done = session("Lint", [at(TItem(kind: .user, text: "Run the linter"), 500),
                                    at(TItem(kind: .assistant, text: "No issues."), 480), at(TItem(kind: .result), 479)])
        let list = [deploy, sun, tests, disk, queue, net, done]
        if let store { store.sessions += list }
        return list
    }

    static func unitChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ n: String, _ ok: Bool, _ d: String = "") { report(n, ok, d) }
        let demo = demoSessions()
        let byTitle = Dictionary(uniqueKeysWithValues: demo.map { ($0.title, $0) })
        func kinds(_ t: String, job: Bool = false, hidden: Bool = false, seen: Date? = nil) -> [NeedsYouItem.Kind] {
            NeedsYouScan.entries(byTitle[t]!, isJob: job, hidden: hidden, seen: seen).map(\.kind)
        }
        check("needs you: a pending permission lands, with its command", kinds("Deploy fix") == [.permission]
              && NeedsYouScan.entries(byTitle["Deploy fix"]!, isJob: false).first?.detail == "$ wrangler deploy --env production", "\(kinds("Deploy fix"))")
        check("needs you: a reply ending in a question lands", kinds("Sun SVG") == [.question]
              && NeedsYouScan.entries(byTitle["Sun SVG"]!, isJob: false).first?.detail == "Keep the old icon as a fallback?")
        let sug = NeedsYouScan.entries(byTitle["Parser tests"]!, isJob: false)
        check("needs you: next steps land with their buttons", sug.map(\.kind) == [.suggestions] && sug.first?.steps == ["Add a test for empty files", "Open a pull request"], "\(sug.map(\.steps))")
        check("needs you: a failed turn lands", kinds("Disk cleanup") == [.failed])
        check("needs you: a paused queue lands once (its Resume covers the failed turn)", kinds("Release notes") == [.queuePaused], "\(kinds("Release notes"))")
        check("needs you: a question left for two days stops counting, a permission doesn't",
              NeedsYouScan.entries(byTitle["Sun SVG"]!, isJob: false, now: Date() + 3 * 86_400).isEmpty
              && NeedsYouScan.entries(byTitle["Deploy fix"]!, isJob: false, now: Date() + 3 * 86_400).map(\.kind) == [.permission])
        check("needs you: a chat paused by the network lands", kinds("Workers move") == [.netPaused])
        check("needs you: a plain finished answer does not", kinds("Lint").isEmpty)
        check("needs you: a job run that isn't All clear lands, an All clear one doesn't",
              kinds("Lint", job: true) == [.job] && {
                  let s = AgentSession(provider: .claude, title: "Daily review", accountId: "", cwd: "/tmp")
                  s.engineId = "x"
                  s.items = [TItem(kind: .user, text: "run"), TItem(kind: .assistant, text: "All clear: nothing new."), TItem(kind: .result)]
                  return NeedsYouScan.entries(s, isJob: true).isEmpty
              }())
        check("needs you: opened after the question, it is done; the permission stays",
              kinds("Sun SVG", seen: Date()).isEmpty && kinds("Deploy fix", seen: Date()) == [.permission])
        check("needs you: sub-sessions and side chats keep only what blocks them",
              kinds("Sun SVG", hidden: true).isEmpty && kinds("Deploy fix", hidden: true) == [.permission] && kinds("Workers move", hidden: true) == [.netPaused])
        let working = AgentSession(provider: .claude, title: "Busy", accountId: "", cwd: "/tmp")
        working.engineId = "x"; working.state = .running
        working.items = [TItem(kind: .user, text: "go"), TItem(kind: .assistant, text: "Should I also update the docs?")]
        check("needs you: a chat that is working asks nothing yet", NeedsYouScan.entries(working, isJob: false).isEmpty)
        check("needs you: the question is the last sentence", NeedsYouScan.lastQuestion("Done. Tests pass. Want me to push it?") == "Want me to push it?"
              && NeedsYouScan.lastQuestion("All done.") == nil && NeedsYouScan.lastQuestion("Two ways.\n\n**Ship it?**") == "Ship it?" && NeedsYouScan.lastQuestion("Is it _this one?_") == "Is it _this one?_" && NeedsYouScan.lastQuestion("Ship it?\n<artifact path=\"/tmp/a.png\" title=\"A\"/>") == "Ship it?")
        func asks(_ t: String) -> String? { NeedsYouScan.asks(t) }
        check("needs you: a line that says what it needs is a question too, whatever it ends in", asks("**Done.**\n\n**Needs you:** Pay the invoice and write \"paid\".\n<artifact path=\"/a.png\"/>") == "Pay the invoice and write \"paid\"."
              && asks("Done.\n\n### Needs you\n1. **Plug in** the charger\n2. Restart it") == "Plug in the charger" && asks("Done.\n5. Needs you: a key\nTests: 14 of 14") == "a key", "\(asks("Done.\n\n### Needs you\n1. **Plug in** the charger\n2. Restart it") ?? "-")")
        check("needs you: one that says nothing is none, nor is a sentence that has the words", ["**Needs you:** Nothing. My tests used up today's share.", "Needs you: none", "**Needs you:** no", "Needs you: n/a", "Needs you: No action.", "Needs you:", "Needs you to look at it.", "All done."].allSatisfy { asks("Done.\n\n" + $0) == nil }
              && asks("Needs you: Nothingness as a theme for the page") != nil && asks("Two ways.\nShip it?") == "Ship it?", "")
        check("needs you: such an answer lands in the list", NeedsYouScan.entries({
            let s = AgentSession(provider: .claude, title: "Pay", accountId: "", cwd: "/tmp"); s.engineId = "x"
            s.items = [TItem(kind: .user, text: "fix"), TItem(kind: .assistant, text: "Fixed.\n\n**Needs you:** Plug in the charger."), TItem(kind: .result)]
            return s
        }(), isJob: false).first?.detail == "Plug in the charger.")
        check("needs you: Want me to…? gets a Yes button", NeedsYouScan.entries({
            let s = AgentSession(provider: .claude, title: "Push", accountId: "", cwd: "/tmp"); s.engineId = "x"
            s.items = [TItem(kind: .user, text: "fix"), TItem(kind: .assistant, text: "Fixed. Want me to push it?"), TItem(kind: .result)]
            return s
        }(), isJob: false).first?.steps == ["Yes"])
        // What you choose between (Ways.swift).
        let asked = "**Ready.**\n\n1. The rights need a check.\n\n**Needs you:** Train him with the new picture?\n\n- **Short way:** 45 minutes, but softer\n- **Full way**: 4.5 hours,\n  the closest\n\n1. **Not now**\n\nThe films stay.", split = Ways.split(asked)
        check("ways: a question with named ways becomes pills, each with what decides", split?.ways == [Way(name: "Short way", about: "45 minutes, but softer"), Way(name: "Full way", about: "4.5 hours, the closest"), Way(name: "Not now", about: "")]
              && split?.before == "**Ready.**\n\n1. The rights need a check.\n\n**Needs you:** Train him with the new picture?" && split?.after == "The films stay.", "\(String(describing: split))")
        let two = "\n- **Yes:** now\n- **No:** later"
        check("ways: also with the question under its name, in Greek, or straight under it", ["### Needs you\nWhich one?" + two, "Needs you: Which one?" + two, "**Needs you**: Ποιο από τα δύο;" + two, "- **Needs you:** **Which one?**" + two].allSatisfy { Ways.split($0)?.ways.map(\.name) == ["Yes", "No"] }, "")
        check("ways: anything else stays the list it is", ["**Needs you:** Do these two:" + two, "Which one?" + two, "**Needs you:** Which one?\n- **Yes:** now", "**Needs you:** Which one?\n- **Yes:** now\n- or not", "**Needs you:** Which one?\n- **Yes:** a\n- **Yes:** b",
              "**Needs you:** Which one?\n- now\n- later", "**Needs you:** Which one?", "```\nNeeds you: Which one?" + two + "\n```", "It needs you: Which one?" + two, "**Needs you:** Which one?\n" + (1...6).map { "- **\($0):** x" }.joined(separator: "\n")].allSatisfy { Ways.split($0) == nil },
              "")
        func choosing(_ goal: Goal?) -> NeedsYouItem? {
            let s = AgentSession(provider: .claude, title: "Host", accountId: "", cwd: "/tmp"); s.engineId = "x"; s.persistent = goal != nil; s.goal = goal
            s.items = [TItem(kind: .user, text: "train"), TItem(kind: .assistant, text: asked), TItem(kind: .result)]
            return NeedsYouScan.entries(s, isJob: false).first
        }
        let plain = choosing(nil), stuck = choosing(Goal(text: "He is trained", state: .blocked, word: "which way"))
        check("ways: the list of what needs you has them too, also of a goal that waits for your choice", plain?.kind == .question && plain?.detail == "Train him with the new picture?" && plain?.ways == split?.ways
              && stuck?.kind == .goal && stuck?.need == "Train him with the new picture?" && stuck?.ways == split?.ways, "\(String(describing: plain)) \(String(describing: stuck))")
        check("ways: every agent is told to ask so, and what it is told is one", AgentPrompts.rules.contains(AgentPrompts.ways) && Ways.split(AgentPrompts.ways.replacingOccurrences(of: "after **Needs you:**, then", with: ""))?.ways.map(\.name) == ["Shop nearby", "Online", "Not yet"]
              && !AgentPrompts.ways.contains("\u{2014}") && !AgentPrompts.ways.contains("\u{2013}"), "\(String(describing: Ways.split(AgentPrompts.ways)))")
        check("needs you: names are one to three words", NeedsYouScan.shortName("Move the connect flow to Workers") == "Move the connect…"
              && NeedsYouScan.shortName("Deploy fix") == "Deploy fix")
        check("needs you: the page survives a relaunch", SidebarItem(key: SidebarItem.needsYou.key) == .needsYou)
        // A chat whose goal is reached offers more, or ends with next steps: it is done (28 Dec 2026).
        func ended(_ text: String, _ goal: Goal?) -> [NeedsYouItem.Kind] {
            let s = AgentSession(provider: .claude, title: "Page", accountId: "", cwd: "/tmp"); s.engineId = "x"; s.persistent = true; s.goal = goal
            s.items = [TItem(kind: .user, text: "build"), TItem(kind: .assistant, text: text), TItem(kind: .result)]
            return NeedsYouScan.entries(s, isJob: false).map(\.kind)
        }
        let met = Goal(text: "The page is live", state: .reached, ended: Date().addingTimeInterval(60)), over = Goal(text: "The page is live", state: .reached, ended: Date().addingTimeInterval(-60))
        let offers = ["Live. Want me to add a dark one?", "Live.\n\n**Needs you:** Which one?", "Live.\n<suggest>Add tests</suggest>"]
        check("needs you: not a chat whose goal is reached, whatever its report ends with", offers.allSatisfy { ended($0, met).isEmpty && !ended($0, nil).isEmpty }, "\(offers.map { ended($0, met) }) \(offers.map { ended($0, nil) })")
        check("needs you: nor by what it says after that, woken by work of its own", offers.allSatisfy { ended($0, over).isEmpty }, "\(offers.map { ended($0, over) })")

        // The index over a store, and answering a permission from it.
        let store = SessionStore()
        store.sessions = []
        let key = "needsYouSeen.test." + UUID().uuidString
        let index = NeedsYouIndex(store: store, isJob: { _ in false }, seenKey: key)
        let mine = demoSessions(into: store)
        index.flushNow()
        check("needs you index: seven chats, six entries, newest first", index.count == 6 && zip(index.items, index.items.dropFirst()).allSatisfy { $0.at >= $1.at },
              "\(index.items.map { "\($0.title):\($0.kind.rawValue)" })")
        let p = index.items.first { $0.kind == .permission }!
        check("needs you index: the permission can be answered here", index.canAnswer(p))
        index.allow(p)
        let fake = mine[0].engine as! NeedsYouFakeEngine
        check("needs you index: Allow answers the CLI once, not always", fake.answers.count == 1 && fake.answers[0].0 == "perm-demo" && fake.answers[0].1 && !fake.answers[0].2)
        index.flushNow()
        check("needs you index: an answered permission leaves the list", !index.items.contains { $0.kind == .permission } && index.count == 5, "\(index.count)")
        var again = TItem(id: "perm-2", kind: .permission); again.toolName = "Edit"; again.status = "pending"
        again.toolInput = #"{"file_path":"/tmp/a.swift"}"#
        mine[0].append(again); mine[0].state = .waiting
        index.flushNow()
        let p2 = index.items.first { $0.kind == .permission }
        check("needs you index: a new prompt in the same chat lands as it arrives", p2?.itemId == "perm-2")
        if let p2 { index.deny(p2) }
        index.flushNow()
        check("needs you index: Deny answers no", fake.answers.last.map { $0.0 == "perm-2" && !$0.1 } == true && !index.items.contains { $0.kind == .permission })
        // Two at once, the first allowed in the chat: only the other is left.
        for id in ["perm-3", "perm-4"] { var c = again; c.id = id; mine[0].append(c) }
        mine[0].state = .waiting
        index.flushNow()
        let both = index.items.filter { $0.kind == .permission }.count
        RunLoop.main.run(until: Date().addingTimeInterval(0.9)); index.flushNow()
        fake.respond(permission: "perm-3", allow: true, always: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.9)); index.flushNow()
        check("needs you index: one of two answered in the chat leaves the list by itself", both == 2 && index.items.filter { $0.kind == .permission }.map(\.itemId) == ["perm-4"], "\(both) \(index.items.compactMap(\.itemId))")
        fake.respond(permission: "perm-4", allow: true, always: false)
        index.flushNow()
        let q = index.items.first { $0.kind == .question }!
        index.dismiss(q)
        index.flushNow()
        check("needs you index: a question put away leaves the list", !index.items.contains { $0.id == q.id } && index.count == 4, "\(index.count)")
        let stale = AgentSession(provider: .claude, title: "Gone", accountId: "", cwd: "/tmp")
        stale.engineId = "x"; stale.items = [TItem(kind: .user, text: "a"), TItem.error("boom")]
        store.sessions.append(stale)
        index.flushNow()
        let had = index.items.contains { $0.session == stale.id }
        store.sessions.removeAll { $0.id == stale.id }
        index.flushNow()
        check("needs you index: a deleted chat leaves the list", had && !index.items.contains { $0.session == stale.id })
        // A sub-chat an agent started asks that agent, until you write in it.
        let sub = AgentSession(provider: .claude, title: "Sub", accountId: "", cwd: "/tmp")
        sub.engineId = "x"; sub.startedByAgent = true; sub.items = [TItem(kind: .user, text: "a"), TItem(kind: .assistant, text: "Which one?"), TItem(kind: .result)]
        store.sessions.append(sub)
        index.flushNow()
        let agents = !index.items.contains { $0.session == sub.id }
        sub.madeYours(); sub.title = "Sub, yours"
        index.flushNow()
        check("needs you index: a sub-chat an agent started is in it once you wrote there", agents && index.items.contains { $0.session == sub.id }, "\(agents)")
        store.sessions.removeAll { $0.id == sub.id }
        index.flushNow()
        // A row's change marks only its own session: a burst of 2,000 changes is worked out once.
        // A chat says it a moment after the change (RowFeed.pace): what the checks above left comes in first, then this one's.
        RunLoop.main.run(until: Date().addingTimeInterval(0.5)); index.flushNow()
        let t0 = CACurrentMediaTime(), before = index.flushes
        for _ in 0..<2000 { mine[1].touch() }
        // On a busy Mac that moment can last longer than any fixed wait: until the first scan, then as long as a second one could take.
        let end = Date().addingTimeInterval(10)
        while index.flushes == before, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)); index.flushNow() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5)); index.flushNow()
        let ms = (CACurrentMediaTime() - t0) * 1000, scans = index.flushes - before
        check("needs you index: 2,000 changes to one chat cost one scan, two when the Mac is slow", (1...2).contains(scans), "\(scans) scans, " + String(format: "%.1f ms", ms))
        let words = index.items.map { $0.need + ($0.detail ?? "") + $0.kind.label }.joined()
        check("needs you: no long dashes in what it says", !words.contains("\u{2014}") && !words.contains("\u{2013}"))
        UserDefaults.standard.removeObject(forKey: key)
    }

    /// The page with made-up chats (in memory), light and dark, then empty.
    static func shots(dir: String) async {
        let model = AppModel.shared
        let cwd = model.workspaces.workspaces.first { !$0.isAssistant }?.path ?? "/tmp/needs-you-demo"
        let list = demoSessions(cwd: cwd)
        list[1].items[1].text = "The new icon is in place.\n\n**Needs you:** Keep the old icon as a fallback?\n\n- **Keep it:** older phones show it, 4 KB more\n- **Remove it:** they show no icon"
        model.sessions.sessions += list
        OutsideQuestionTests.show(chat: list[2].id)
        NeedsYouIndex.shared.flushNow()
        await Shots.snap(.needsYou, dir: dir, name: "needs-you")
        model.sessions.sessions.removeAll { s in list.contains { $0 === s } }
        NeedsYouIndex.shared.outside = []
        NeedsYouIndex.shared.flushNow()
        await Shots.snap(.needsYou, dir: dir, name: "needs-you-empty")
        exit(0)
    }
}
