import SwiftUI
import AppKit

// MARK: - Find in chat (⌘F)

/// The menu's Find commands, for the open chat's transcript (side chats don't take them).
@MainActor
final class FindBus: ObservableObject {
    static let shared = FindBus()
    @Published private(set) var openTick = 0
    @Published private(set) var stepTick = 0
    private(set) var step = 1
    /// A query to put in the bar when it opens (the render tests).
    var pendingQuery: String?
    func open(_ query: String? = nil) { pendingQuery = query; openTick &+= 1 }
    func next() { step = 1; stepTick &+= 1 }
    func previous() { step = -1; stepTick &+= 1 }
}

private struct FindQueryKey: EnvironmentKey { static let defaultValue = "" }
private struct FindCurrentKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// What ⌘F looks for in the open chat ("" when the find bar is closed): every hit gets a mark.
    var findQuery: String {
        get { self[FindQueryKey.self] }
        set { self[FindQueryKey.self] = newValue }
    }
    /// This row holds the hit the find bar is on: its marks are stronger.
    var findCurrent: Bool {
        get { self[FindCurrentKey.self] }
        set { self[FindCurrentKey.self] = newValue }
    }
}

enum FindInChat {
    static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    /// The rows, in order, whose words hold the query: messages, replies, thoughts, notes, errors and tool lines.
    static func hits(_ rows: [TranscriptRow], query: String) -> [String] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { return [] }
        return rows.compactMap { row in
            switch row {
            case .item(let i): return matches(i, q) ? row.id : nil
            case .tools(let list): return list.contains { matches($0, q) } ? row.id : nil
            }
        }
    }

    /// The number in `found` of the hit that was number `index` in `was`. A run of tool calls has another name once the
    /// calls before it are there too: then by its place from the end, where nothing came in. With none before, a search
    /// starts at the newest.
    static func sameHit(_ index: Int, of was: [String], in found: [String]) -> Int {
        guard !found.isEmpty else { return index }
        guard !was.isEmpty else { return found.count - 1 }
        let at = min(max(0, index), was.count - 1)
        return found.firstIndex(of: was[at]) ?? max(0, found.count - (was.count - at))
    }

    static func matches(_ i: TItem, _ q: String) -> Bool {
        switch i.kind {
        case .user, .assistant, .note, .error, .thinking: return i.transcriptText.range(of: q, options: options) != nil
        case .tool:
            let t = ToolStyle.chipText(i)
            return (t.lead + t.bold + t.tail).range(of: q, options: options) != nil
        default: return false
        }
    }

    /// A text with every hit marked (table cells are SwiftUI text).
    static func marked(_ s: AttributedString, _ q: String, current: Bool) -> AttributedString {
        guard q.count >= 2 else { return s }
        var out = s
        let plain = String(out.characters)
        var from = plain.startIndex
        while let r = plain.range(of: q, options: options, range: from..<plain.endIndex) {
            let lo = plain.distance(from: plain.startIndex, to: r.lowerBound), n = plain.distance(from: r.lowerBound, to: r.upperBound)
            let a = out.characters.index(out.startIndex, offsetBy: lo), b = out.characters.index(a, offsetBy: n)
            out[a..<b].backgroundColor = current ? Color.orange.opacity(0.55) : Color.yellow.opacity(0.35)
            from = r.upperBound
        }
        return out
    }
}

/// The find bar over the chat's top right: what to find, which hit of how many, up, down, close.
struct FindBar: View {
    @Binding var query: String
    let index: Int
    let count: Int
    var step: (Int) -> Void
    var close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
            TextField("Find in chat", text: $query, prompt: Text(""))
                .textFieldStyle(.plain).font(.system(size: 12.5)).hint("Find in chat", query.isEmpty, .system(size: 12.5)).frame(width: 160)
                .focused($focused)
                .onSubmit { step(NSEvent.modifierFlags.contains(.shift) ? -1 : 1) }
            Text(count > 0 ? "\(index + 1) / \(count)" : (query.trimmingCharacters(in: .whitespaces).count >= 2 ? "0" : ""))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(minWidth: 38, alignment: .trailing)
            Button { step(-1) } label: { Image(systemName: "chevron.up").frame(width: 16, height: 16).contentShape(Rectangle()) }
                .buttonStyle(.plain).disabled(count == 0).help("Previous (⇧⌘G)")
            Button { step(1) } label: { Image(systemName: "chevron.down").frame(width: 16, height: 16).contentShape(Rectangle()) }
                .buttonStyle(.plain).disabled(count == 0).help("Next (⌘G, Return)")
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 16, height: 16).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Close (Esc)")
        }
        .font(.system(size: 11, weight: .semibold))
        .padding(.horizontal, 11).padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.stroke))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
        .onAppear { focused = true }
        .onExitCommand(perform: close)
    }
}

/// Each hit as a mark on the chat's right edge, at its place among the rows (a click jumps there).
struct FindTicks: View {
    let ticks: [(id: String, at: CGFloat)]
    let current: String?
    var jump: (String) -> Void

    var body: some View {
        GeometryReader { g in
            ForEach(ticks, id: \.id) { t in
                RoundedRectangle(cornerRadius: 1)
                    .fill(t.id == current ? Color.orange : Color.yellow.opacity(0.8))
                    .frame(width: t.id == current ? 10 : 7, height: 3)
                    .frame(width: 18, height: 9)
                    .contentShape(Rectangle())
                    .onTapGesture { jump(t.id) }
                    .position(x: g.size.width - 9, y: max(5, min(g.size.height - 5, t.at * g.size.height)))
            }
        }
        .frame(width: 18)
    }
}

// MARK: - Compact chat: each finished turn as your question and a short, simple answer

/// One finished turn folded: your question, then its answer as a few points or a thin paragraph.
struct TurnFold: Identifiable, Equatable {
    let id: String
    let question: String
    let lead: String?
    let points: [String]
    let numbered: Bool
    let thin: String?
    let needs: String?
    let detail: String

    /// Finished turns don't change: each is worked out once, not with every word of the one being written.
    @MainActor private static var made = RecentCache<String, TurnFold>(800)
    @MainActor static func of(_ question: TItem, _ rows: [TranscriptRow]) -> TurnFold {
        let id = "fold-" + question.id, key = "\(question.id)|\(rows.count)|\(rows.last?.id ?? "")"
        if let f = made[key] { return f }
        let f = make(id: id, question: question, rows: rows)
        made[key] = f
        return f
    }

    static func make(id: String, question: TItem, rows: [TranscriptRow]) -> TurnFold {
        var said: [TItem] = [], result: TItem?, steps = 0
        for r in rows {
            switch r {
            case .item(let i):
                if i.kind == .assistant || i.kind == .note { said.append(i) }
                if i.kind == .result { result = i }
            case .tools(let list): steps += list.filter { $0.kind == .tool }.count
            }
        }
        // The report, where a goal's check after it only says that it holds.
        let e = explain(Goals.answer(in: said[...])?.text ?? "")
        var bits: [String] = []
        if steps > 0 { bits.append(steps == 1 ? "1 step" : "\(steps) steps") }
        if let r = result, let t = AnswerFooter.time(r) { bits.append(t) }
        let q = question.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return TurnFold(id: id, question: String(q.prefix(220)), lead: e.lead, points: e.points, numbered: e.numbered,
                        thin: e.thin, needs: e.needs, detail: bits.joined(separator: " · "))
    }

    /// An answer reduced to its gist: the bold result line, then its numbered or bulleted points (first line each),
    /// or, with no list, its first two sentences; "Needs you" kept.
    static func explain(_ md: String) -> (lead: String?, points: [String], numbered: Bool, thin: String?, needs: String?) {
        var lead: String?, points: [String] = [], numbered = false, thin: String?, needs: String?
        for b in MarkdownText.blocks(AnswerFooter.plainReply(md)) {
            switch b {
            case .heading(let t, _):
                if lead == nil { lead = plain(t) }
            case .para(let t):
                let p = plain(t)
                let low = p.lowercased()
                if low.hasPrefix("needs you") { needs = String(p.drop { $0 != ":" }.dropFirst()).trimmingCharacters(in: .whitespaces); continue }
                if low.hasPrefix("tests:") { continue }
                let s = t.trimmingCharacters(in: .whitespaces)
                if lead == nil, s.hasPrefix("**"), s.hasSuffix("**") { lead = p; continue }
                if thin == nil { thin = sentences(p, 2) }
            case .number(_, let t, _):
                if points.count < 6 { points.append(firstLine(plain(t))); numbered = true }
            case .bullet(let t, _):
                if points.count < 6 { points.append(firstLine(plain(t))) }
            case .quote:
                break
            }
        }
        if lead == nil, points.isEmpty, let t = thin { return (nil, [], false, t, needs) }
        return (lead, points, numbered, points.isEmpty ? thin : nil, needs)
    }

    /// Markdown to words: no stars, backticks or link targets, and no " — [file:line](path)" tails.
    static func plain(_ s: String) -> String {
        var t = s
        if let r = t.range(of: " — [") ?? t.range(of: " - [") { t = String(t[..<r.lowerBound]) }
        t = t.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        t = t.replacingOccurrences(of: #"(?<!\w)\*(?!\s)|(?<!\s)\*(?!\w)"#, with: "", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func firstLine(_ s: String) -> String {
        let line = s.split(separator: "\n").first.map(String.init) ?? s
        return line.count > 150 ? String(line.prefix(147)) + "…" : line
    }

    static func sentences(_ s: String, _ n: Int) -> String {
        var out = "", count = 0
        for part in s.components(separatedBy: ". ") {
            out += (out.isEmpty ? "" : ". ") + part
            count += 1
            if count >= n || out.count > 200 { break }
        }
        if out.count < s.count, !out.hasSuffix(".") { out += "." }
        return out.count > 240 ? String(out.prefix(237)) + "…" : out
    }
}

/// What the compact chat draws: finished turns folded, the rest (and turns you opened) as they are.
enum CompactEntry: Identifiable {
    case turn(TurnFold)
    case row(TranscriptRow)

    var id: String {
        switch self {
        case .turn(let f): return f.id
        case .row(let r): return r.id
        }
    }

    /// Turns start at your messages. Every finished turn folds unless you opened it; the newest turn stays whole.
    /// `more`: the chat goes on after these rows, so the newest turn isn't among them.
    @MainActor static func entries(_ rows: [TranscriptRow], open: Set<String>, more: Bool = false) -> [CompactEntry] {
        var turns: [[TranscriptRow]] = [], cur: [TranscriptRow] = []
        for r in rows {
            if case .item(let i) = r, i.kind == .user, !cur.isEmpty { turns.append(cur); cur = [] }
            cur.append(r)
        }
        if !cur.isEmpty { turns.append(cur) }
        var out: [CompactEntry] = []
        for (k, t) in turns.enumerated() {
            guard k < turns.count - 1 || more, let first = t.first, case .item(let u) = first, u.kind == .user, t.count > 1,
                  !open.contains(first.id) else { out += t.map { .row($0) }; continue }
            out.append(.turn(TurnFold.of(u, t)))
        }
        return out
    }

    /// The folded turn a row is in (to open it when find lands there).
    static func turn(containing rowId: String, in rows: [TranscriptRow]) -> String? {
        var start: String?
        for r in rows {
            if case .item(let i) = r, i.kind == .user { start = r.id }
            if r.id == rowId { return start }
        }
        return nil
    }
}

/// A folded turn, as small as it goes (Minas, 11 Dec 2026: "even smaller, no background color, a button to view
/// more"): your message in one line, the answer in one line (its headline, else its first point or sentences), what
/// it needs from you, and Show more with its steps and time. No card: a faint line between turns.
struct CompactTurnView: View {
    let fold: TurnFold
    var open: () -> Void
    @AppStorage(Prefs.textSize) private var textSize = 15.0
    @State private var hovering = false

    /// The answer in one line.
    var summary: String? { fold.lead ?? fold.points.first ?? fold.thin }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "person.fill").font(.system(size: 8.5)).foregroundStyle(.tertiary)
                Text(fold.question).font(.system(size: textSize - 2.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            if let line = summary {
                Text(line).font(.system(size: textSize - 1, weight: fold.lead != nil ? .semibold : .regular)).lineLimit(1)
            }
            if let needs = fold.needs, !needs.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "hand.raised").font(.system(size: 9.5))
                    Text(needs).font(.system(size: textSize - 2.5)).lineLimit(1)
                }
                .foregroundStyle(.orange)
            }
            HStack(spacing: 8) {
                CompactFoldButton(title: "Show more", symbol: "chevron.down", action: open)
                if !fold.detail.isEmpty { Text(fold.detail).font(.caption).foregroundStyle(Theme.text3) }
                Spacer(minLength: 0)
            }
            .padding(.top, 1)
        }
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
        .background(CopyMarker(text: ([fold.question] + [fold.lead].compactMap { $0 } + fold.points.enumerated().map { "\($0.offset + 1). \($0.element)" }
                                      + [fold.thin].compactMap { $0 }).joined(separator: "\n")))
    }
}

/// Show more on a folded turn, Show less on top of an opened one: small text with a chevron.
struct CompactFoldButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @AppStorage(Prefs.textSize) private var textSize = 15.0
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(title)
                Image(systemName: symbol).font(.system(size: 7.5, weight: .bold))
            }
            .font(.system(size: textSize - 3, weight: .medium))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(hovering ? Theme.accent : Theme.text2)
        .onHover { hovering = $0 }
    }
}
