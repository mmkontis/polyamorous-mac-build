import SwiftUI

// The agent's list of steps, as in Claude Code: a card at the chat's end while it works, and one quiet line where the
// list last changed once the turn is over. It is read from the chat's own rows (our update_checklist tool, Claude
// Code's TodoWrite and TaskCreate/TaskUpdate, Codex's plan); the calls themselves are never drawn or counted.

struct Checklist: Equatable, Codable {
    enum Mark: String, Codable { case pending, doing, done }

    struct Step: Equatable, Codable {
        var words: String
        var mark: Mark = .pending
        /// Claude Code's own number of it (TaskUpdate names it by that).
        var key = ""
    }

    var intro: String?
    var steps: [Step] = []
    /// The row its last change was made in.
    var place = ""

    var done: Int { steps.reduce(0) { $0 + ($1.mark == .done ? 1 : 0) } }
    var finished: Bool { !steps.isEmpty && done == steps.count }
    /// The step it is at now.
    var current: String? { steps.first { $0.mark == .doing }?.words }
    /// "5 of 7 done".
    var count: String { "\(done) of \(steps.count) done" }

    // MARK: which calls are about it

    static let tool = "update_checklist"
    /// Its name in Claude Code, always allowed: a list is only shown.
    static let claudeTool = "mcp__\(CoworkerMCP.name)__\(tool)"
    private static let theirs: Set<String> = ["TodoWrite", "TodoRead", "TaskCreate", "TaskUpdate", "TaskList", "TaskGet"]

    static func isCall(_ name: String?) -> Bool {
        guard let name else { return false }
        return theirs.contains(name) || name.hasSuffix(tool)
    }

    /// Rows that only move the list on: nothing of them is drawn.
    static func hides(_ it: TItem) -> Bool {
        it.kind == .tool ? isCall(it.toolName) : it.kind == .note && it.meta[planKey] != nil
    }

    // MARK: Codex's plan, kept on its row

    private static let planKey = "steps", afterKey = "after"

    /// Codex's plan row: its steps, and the row the chat was at when they last changed (the plan's own row stays where it began).
    static func keep(_ steps: [Step], after row: String?, on it: inout TItem) {
        guard let d = try? JSONEncoder.sorted.encode(steps) else { return }
        it.meta[planKey] = String(decoding: d, as: UTF8.self)
        it.meta[afterKey] = row
    }

    // MARK: what a call says

    /// However an agent writes a state: "completed", "in_progress", "inProgress".
    static func mark(_ s: String?) -> Mark {
        switch (s ?? "").lowercased().filter(\.isLetter) {
        case "done", "completed", "complete", "finished": return .done
        case "doing", "inprogress", "active", "current", "running", "started": return .doing
        default: return .pending
        }
    }

    private static func parts(_ given: Any?) -> [Any] {
        guard let text = given as? String else { return given as? [Any] ?? [] }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [Any] ?? text.split(separator: "\n").map(String.init)
    }

    /// Steps as objects or as plain words, in an array or written as text.
    static func steps(_ given: Any?) -> [Step] {
        parts(given).prefix(60).compactMap { one in
            let j = one as? JSON
            let words = clean((one as? String) ?? ["text", "content", "subject", "step", "title", "name", "task"].lazy.compactMap { j?.s($0) }.first ?? "")
            return words.isEmpty ? nil : Step(words: words, mark: j?.b("done") == true ? .done : mark(j?.s("status") ?? j?.s("state")))
        }
    }

    /// One line, without a number or a box of its own.
    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "\n", with: " ").trimmed
            .replacingOccurrences(of: #"^(?:[-*•]\s+)?(?:\[[ xX]?\]\s*)?(?:\d{1,2}[.)]\s+)?"#, with: "", options: .regularExpression).trimmed.clipped(200)
    }

    /// A whole list from our own tool. Sent with the first piece of work, so with no state said the first step has begun.
    static func whole(_ j: JSON) -> Checklist? {
        guard let given = j["steps"] ?? j["items"] ?? j["todos"], !(given is NSNull) else { return nil }
        var list = Checklist(steps: steps(given))
        let intro = clean(j.s("intro") ?? "")
        if !intro.isEmpty { list.intro = intro }
        let said = parts(given).contains { ($0 as? JSON).map { $0["status"] != nil || $0["state"] != nil || $0["done"] != nil } ?? false }
        if !said, !list.steps.isEmpty { list.steps[0].mark = .doing }
        return list
    }

    /// Steps by number (from 1) or by their words.
    private func numbers(_ given: Any?) -> [Int] {
        guard !Self.yes(given) else { return [] }
        let all = given as? [Any] ?? [given].compactMap { $0 }
        return all.compactMap { one in
            if let n = (one as? Int) ?? (one as? Double).flatMap({ Int(exactly: $0.rounded()) }) ?? (one as? String).flatMap({ Int($0.trimmed) }) { return n >= 1 && n <= steps.count ? n - 1 : nil }
            return (one as? String).flatMap { w in steps.firstIndex { $0.words.caseInsensitiveCompare(Self.clean(w)) == .orderedSame } }
        }
    }

    /// A real `true`: a number is one to Swift too.
    private static func yes(_ v: Any?) -> Bool {
        guard let v = v as? NSNumber else { return (v as? String)?.lowercased() == "true" }
        return CFGetTypeID(v) == CFBooleanGetTypeID() && v.boolValue
    }

    /// The first one waiting after `at`; one that was skipped on the way comes only when nothing else is left.
    private mutating func beginNext(after at: Int) {
        guard !steps.contains(where: { $0.mark == .doing }),
              let i = steps.indices.first(where: { $0 > at && steps[$0].mark == .pending }) ?? steps.firstIndex(where: { $0.mark == .pending }) else { return }
        steps[i].mark = .doing
    }

    /// {"advance": true}, {"done": [2], "start": 4}.
    mutating func move(_ j: JSON) {
        let ended = numbers(j["done"]), begun = numbers(j["start"])
        let at = (ended + begun + steps.indices.filter { steps[$0].mark == .doing }).max() ?? -1
        for i in ended { steps[i].mark = .done }
        if Self.yes(j["advance"]) || Self.yes(j["done"]) {
            for i in steps.indices where steps[i].mark == .doing { steps[i].mark = .done }
        }
        for i in begun { steps[i].mark = .doing }
        if begun.isEmpty { beginNext(after: at) }
    }

    /// The turn ended with an answer and only its last step was still under way: that was the answer, or what led to it.
    /// Agents move on with the call that begins the next step, and after the last one there is none.
    private mutating func close() {
        guard let l = steps.last, l.mark == .doing, steps.dropLast().allSatisfy({ $0.mark == .done }) else { return }
        steps[steps.count - 1].mark = .done
    }

    /// What the tool says back: the app reads the call itself from the chat, nothing is written.
    static func answer(_ j: JSON) -> (String, Bool) {
        if let list = whole(j) {
            return list.steps.isEmpty ? ("No steps in it. Give steps as [{\"text\": \"...\", \"status\": \"doing\"}].", true) : ("Shown (\(list.steps.count) step\(list.steps.count == 1 ? "" : "s")).", false)
        }
        return j["advance"] == nil && j["done"] == nil && j["start"] == nil ? ("Give steps, or advance: true.", true) : ("Moved on.", false)
    }

    // MARK: the lists of a chat

    struct Book: Equatable {
        /// Each list of the chat, oldest first.
        var lists: [Checklist] = []
        /// The newest one belongs to what the agent works on now.
        var live = false
        /// The rows that say something about them, by index.
        var rows: [Int] = []
    }

    /// Read from the first row to the last. A message of yours after a turn that is over begins something new: the list
    /// before it stays in its place, until the agent moves it on again. One you add while it works, or a goal that goes on
    /// by itself, keeps it.
    static func read(_ items: [TItem]) -> Book {
        var b = Book(), over = false, past = false, made = 0, answered = false
        func change(_ row: String, _ f: (inout Checklist) -> Void) {
            guard !b.lists.isEmpty else { return }
            f(&b.lists[b.lists.count - 1])
            b.lists[b.lists.count - 1].place = row
            b.live = true
            if b.lists[b.lists.count - 1].steps.isEmpty { b.lists.removeLast(); b.live = false }
        }
        /// The list goes in the place of the one it carries on, or after the others.
        func put(_ list: Checklist, _ row: String) {
            if !b.live || over && b.lists.last?.finished == true { b.lists.append(list); over = false }
            change(row) { $0 = Checklist(intro: list.intro ?? $0.intro, steps: list.steps) }
        }
        for i in items.indices {
            guard items[i].parent == nil else { continue }
            let kind = items[i].kind
            if past, items[i].meta["inherited"] != "1" { past = false; b.live = false } else if items[i].meta["inherited"] == "1" { past = true }
            defer { if kind != .thinking { answered = kind == .assistant && !items[i].text.isEmpty } }
            switch kind {
            case .result:
                if b.live, !over, answered, !items[i].isError, !b.lists.isEmpty { b.lists[b.lists.count - 1].close() }
                over = true
            case .user: if over { b.live = false }; over = false
            case .note:
                // A job's next run asks for something new, without a message of yours. A run that was skipped is said while the last one works.
                if JobStore.beginsRun(items[i]), !items[i].text.hasPrefix("Scheduled run at ") { b.live = false; over = false; continue }
                guard let text = items[i].meta[planKey], let steps = try? JSONDecoder().decode([Step].self, from: Data(text.utf8)) else { continue }
                b.rows.append(i)
                put(Checklist(steps: steps), items[i].meta[afterKey] ?? items[i].id)
            case .tool:
                guard isCall(items[i].toolName) else { continue }
                b.rows.append(i)
                let it = items[i], name = it.toolName ?? ""
                guard !it.isError, it.status != "failed", it.status != "denied", let j = it.toolInput.flatMap(JSONText.decode) else { continue }
                switch name {
                case "TodoWrite": put(Checklist(steps: steps(j["todos"])), it.id)
                case "TaskCreate":
                    let words = clean(j.s("subject") ?? j.s("title") ?? "")
                    guard !words.isEmpty else { continue }
                    // "Task #3 created successfully: …"; before it says so, the next number.
                    let said = it.toolOutput.flatMap { o in o.range(of: #"(?<=#)[\w-]+"#, options: .regularExpression).map { String(o[$0]) } }
                    let key = said ?? String(made + 1)
                    made = Int(key) ?? made + 1
                    let last = b.lists.last
                    // Its own tasks beside a list it sent us: the list goes on, or the next "advance" would move a task.
                    if b.live, !over, let last, !last.finished, last.steps.contains(where: { $0.key.isEmpty }) { continue }
                    if last == nil || last!.steps.contains(where: { $0.key.isEmpty }) || last!.finished && (!b.live || over) { b.lists.append(Checklist()); over = false }
                    change(it.id) { $0.steps.append(Step(words: words, key: key)) }
                case "TaskUpdate":
                    let key = (j.s("taskId") ?? j.s("id") ?? j.n("taskId").flatMap { Int(exactly: $0.rounded()) }.map(String.init) ?? "").replacingOccurrences(of: "#", with: "")
                    guard !key.isEmpty, let k = b.lists.last?.steps.firstIndex(where: { $0.key == key }) else { continue }
                    change(it.id) { l in
                        if let w = j.s("subject").map(clean), !w.isEmpty { l.steps[k].words = w }
                        guard let state = j.s("status") else { return }
                        if state == "deleted" { l.steps.remove(at: k) } else { l.steps[k].mark = mark(state) }
                    }
                case "TaskList", "TaskGet", "TodoRead": continue
                default:
                    if let list = whole(j) { put(list, it.id) } else { change(it.id) { $0.move(j) } }
                }
            default: continue
            }
        }
        return b
    }

    // MARK: read once per change

    private struct Kept { var count: Int, first: String?, last: String?, stamp: Int, book: Book, notes: [String: TItem] }
    @MainActor private static var kept: [UUID: Kept] = [:]

    /// Streamed words change none of this: the chat is gone through again only when a row came or one of the list's own changed.
    @MainActor private static func reading(_ s: AgentSession) -> Kept {
        let items = s.items
        func stamp(_ rows: [Int]) -> Int {
            var h = Hasher()
            for i in rows where items.indices.contains(i) {
                h.combine(items[i].toolInput?.utf8.count); h.combine(items[i].toolOutput?.utf8.count)
                h.combine(items[i].status); h.combine(items[i].isError); h.combine(items[i].meta[planKey]); h.combine(items[i].meta[afterKey])
            }
            return h.finalize()
        }
        if let k = kept[s.id], k.count == items.count, k.first == items.first?.id, k.last == items.last?.id, k.stamp == stamp(k.book.rows) { return k }
        let book = read(items)
        var notes: [String: TItem] = [:]
        for l in book.lists { notes[l.place] = l.note(at: items.last { $0.id == l.place }?.at ?? .distantPast) }
        let k = Kept(count: items.count, first: items.first?.id, last: items.last?.id, stamp: stamp(book.rows), book: book, notes: notes)
        if kept.count > 24 { kept = [:] }
        kept[s.id] = k
        return k
    }

    /// The list of what the agent works on now; nil when it is over.
    @MainActor static func live(_ s: AgentSession) -> Checklist? {
        guard s.state.busy || s.background > 0 else { return nil }
        let b = reading(s).book
        guard b.live, let l = b.lists.last, s.state.busy || !l.finished else { return nil }
        return l
    }

    /// The other lists, each as one line, by the row their last change was made in.
    @MainActor static func folded(_ s: AgentSession) -> [String: TItem] {
        var notes = reading(s).notes
        if let l = live(s) { notes[l.place] = nil }
        return notes
    }

    // MARK: its line in the chat

    static let noteKey = "checklist"

    private func note(at: Date) -> TItem {
        var n = TItem(id: "list-" + place, kind: .note, text: count)
        n.at = at
        n.meta[Self.noteKey] = (try? JSONEncoder.sorted.encode(self)).map { String(decoding: $0, as: UTF8.self) }
        return n
    }

    init?(note text: String) {
        guard let c = try? JSONDecoder().decode(Checklist.self, from: Data(text.utf8)) else { return nil }
        self = c
    }

    init(intro: String? = nil, steps: [Step] = []) { self.intro = intro; self.steps = steps }

    /// The rows without the calls that only move a list on, and each list's line after the run of calls it last changed in.
    static func placed(_ notes: [String: TItem], in top: [TItem]) -> [TItem] {
        guard !notes.isEmpty || top.contains(where: hides) else { return top }
        var out: [TItem] = [], waiting: [TItem] = []
        out.reserveCapacity(top.count + notes.count)
        for it in top {
            // An agent's steps come between its rows and end nothing.
            if it.parent != nil { if !hides(it) { out.append(it) }; continue }
            if !hides(it) {
                if !waiting.isEmpty, it.kind != .tool, it.kind != .thinking { out += waiting; waiting = [] }
                out.append(it)
            }
            if let n = notes[it.id] { waiting.append(n) }
        }
        return out + waiting
    }

    // MARK: a long one

    /// More than this many steps and the ones that are done fold into one line.
    static let most = 9

    /// What is shown of a long list, always as many lines (a step that ends moves nothing on the page): how many done ones
    /// are folded at the top, the steps, and how many more come after them.
    static func part(_ steps: [Step]) -> (folded: Int, rows: Range<Int>, more: Int) {
        let n = steps.count
        guard n > most else { return (0, 0..<n, 0) }
        var from = steps.firstIndex { $0.mark != .done } ?? n
        if from < 2 { from = 0 }                                  // a single one takes no more room than its line would
        let room = from > 0 ? most - 1 : most
        if n - from <= room { return (n - most + 1, (n - most + 1)..<n, 0) }
        let to = from + room - 1
        return (from, from..<to, n - to)
    }
}

private extension JSONEncoder {
    /// The same text each time for the same list, so its row isn't drawn again.
    static var sorted: JSONEncoder { let e = JSONEncoder(); e.outputFormatting = .sortedKeys; return e }
}

extension AgentPrompts {
    /// The list of steps, shown as a card at the chat's end (Checklist.swift).
    static let checklist = """
    For a request that takes several steps, show the user a checklist with the \(Checklist.tool) tool: send the whole list \
    together with your FIRST tool call, in the same message, and send {"advance": true} together with the call that begins \
    the next step. Use it instead of TaskCreate or TodoWrite. Never spend a message on it alone, and leave it out when the work is one or two steps. Each step is one \
    short line in plain words (about 7 words), with no numbers.
    """
}

// MARK: - How it looks

/// At the chat's end while the agent works.
struct ChecklistCard: View, Equatable {
    let list: Checklist

    var body: some View {
        ChecklistBody(list: list)
            .padding(.horizontal, 16).padding(.vertical, 15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
            .padding(.top, 2)
    }
}

/// Once the turn is over: "7 of 7 done", opened by a click.
struct ChecklistLine: View {
    let list: Checklist
    @State private var open = LookShots.offline && WindowShots.unfolded.contains("checklist")
    @State private var hovering = false

    init?(note: String) {
        guard let c = Checklist(note: note) else { return nil }
        list = c
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.snappy(duration: 0.18)) { open.toggle() } } label: {
                HStack(spacing: 5) {
                    if list.finished { Image(systemName: "checkmark").font(.system(size: 9.5, weight: .semibold)) }
                    Text(list.count).font(.callout).monospacedDigit()
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).opacity(0.6).rotationEffect(.degrees(open ? 90 : 0))
                }
                .foregroundStyle(hovering ? Theme.text1 : Theme.text2)
                .frame(minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(open ? "Fold the checklist" : "Show the checklist")
            .accessibilityLabel("Checklist, " + list.count)
            .accessibilityHint(open ? "Folds it" : "Shows its steps")
            if open {
                ChecklistBody(list: list, over: true)
                    .padding(.horizontal, 16).padding(.vertical, 15)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
            }
        }
    }
}

/// The sentence and the steps.
struct ChecklistBody: View {
    let list: Checklist
    /// Nothing works on it any more: no step turns.
    var over = false
    @State private var whole = false

    var body: some View {
        let long = list.steps.count > Checklist.most
        let part = whole ? (folded: 0, rows: 0..<list.steps.count, more: 0) : Checklist.part(list.steps)
        VStack(alignment: .leading, spacing: 15) {
            if let intro = list.intro {
                Text(intro).font(.system(size: 14)).lineSpacing(3).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            VStack(alignment: .leading, spacing: 8) {
                if part.folded > 0 { fold("\(part.folded) done", mark: .done, help: "Show the steps that are done") }
                ForEach(part.rows, id: \.self) { i in ChecklistRow(step: list.steps[i], over: over, lines: long ? 1 : 2) }
                if part.more > 0 { fold("\(part.more) more", mark: nil, help: "Show every step") }
                if long, whole { fold("Show fewer", mark: nil, help: "Show only the steps around this one") }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Checklist, " + list.count)
    }

    private func fold(_ words: String, mark: Checklist.Mark?, help: String) -> some View {
        Button { whole.toggle() } label: {
            HStack(alignment: .top, spacing: 9) {
                Group { if let mark { ChecklistMark(mark: mark) } else { Color.clear } }.frame(width: 16, height: 16).padding(.top, 0.5)
                Text(words).font(.system(size: 13.5)).monospacedDigit().foregroundStyle(Theme.text3)
                Spacer(minLength: 0)
            }
            .frame(height: 19, alignment: .top)
            .contentShape(Rectangle().inset(by: -3))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(words)
        .accessibilityHint(help)
    }
}

/// One step. Its state changes its mark and its color, never its height.
struct ChecklistRow: View, Equatable {
    let step: Checklist.Step
    var over = false
    var lines = 2

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            ChecklistMark(mark: over && step.mark == .doing ? .pending : step.mark).frame(width: 16, height: 16).padding(.top, 0.5)
            Text(step.words).font(.system(size: 13.5)).lineLimit(lines).truncationMode(.tail)
                .foregroundStyle(step.mark == .done ? Theme.text3 : step.mark == .doing && !over ? Theme.ink : Theme.text2)
        }
        .frame(minHeight: 19, alignment: .top)
        .help(step.words.count > 60 ? step.words : "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(step.words)
        .accessibilityValue(step.mark == .done ? "Done" : step.mark == .doing ? "Being done" : "To do")
    }
}

/// A dashed circle, a turning arc, or a check.
struct ChecklistMark: View {
    let mark: Checklist.Mark

    var body: some View {
        switch mark {
        // Eight dashes around it.
        case .pending: Circle().stroke(Theme.text3, style: StrokeStyle(lineWidth: 1.2, dash: [3.1, 2.0])).frame(width: 13, height: 13)
        case .doing: TurningArc().frame(width: 14, height: 14)
        case .done: Image(systemName: "checkmark").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.text3)
        }
    }
}
