import AppKit
import CryptoKit

// Several screens at once. The helpers a chat's agent started and the chats it started under it each work on a page of their own, and an
// agent can go to and fro between tabs itself. Each of these is a lane here, and the chat shows them beside each other, live
// (ScreenCards.swift). With only one there is the one screen of ScreenCard.swift.

/// One of the screens a chat has at once.
struct ScreenLane: Equatable, Identifiable {
    /// "own" is the chat's own agent, "w334:4" one of several tabs it works in; a helper's is its call, a chat's its id.
    var id: String
    var seen: ScreenSeen
    /// What whoever started it called it: "Sign up at Google". Empty for the chat's own.
    var name = ""
    /// The same without the words all of them share: "Google".
    var short = ""
    /// What is done there now, or was done last: "Clicking “Next”", "Read the page".
    var words = ""
    /// A password window or a question stands open for you.
    var asks = false
    /// When a helper or a chat began. The chat's own says its time in the line under them.
    var since: Date?
    /// How it ended, and how long it took. It keeps its place while one of the others still works. A tab of the chat's own agent is over
    /// once it has closed it.
    var ended: AgentKid.State?, took: TimeInterval?
    /// Its id while its page was only being opened.
    var from = ""
    /// Whose tab it is in the app's own browser.
    var tab: UUID
    /// A chat under this one.
    var chat: UUID?

    var site: String { seen.url.isEmpty || seen.url.hasPrefix("about:") ? "" : ToolStyle.site(seen.url) }
    /// What the bar over it says: the site or the app, else only what it is in.
    var at: String { site.nilIfEmpty ?? seen.app.nilIfEmpty ?? seen.name }
    /// The first line under it: its name, else the page's.
    var title: String { short.nilIfEmpty ?? name.nilIfEmpty ?? seen.caption.nilIfEmpty ?? seen.title.nilIfEmpty ?? site.nilIfEmpty ?? seen.name }

    /// What tells them apart: "Sign up at Google", "Sign up at LinkedIn" are "Google", "LinkedIn". All stay whole when nothing would be left of one.
    static func short(_ names: [String]) -> [String] {
        let all = names.map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
        guard names.count > 1, Set(names).count == names.count, let first = all.first else { return names }
        func shared(_ l: [[String]]) -> Int { var n = 0; while n < l[0].count, l.allSatisfy({ n < $0.count && $0[n].lowercased() == l[0][n].lowercased() }) { n += 1 }; return n }
        let head = shared(all), tail = shared(all.map { Array($0.reversed()) })
        guard first.count > 0, head + tail > 0 else { return names }
        let small: Set<String> = ["at", "on", "in", "with", "for", "to", "the", "a", "an", "of", "and", "from", "by", "via", "using"]
        let cut = all.map { w -> String in
            var rest = w.dropFirst(head).dropLast(min(tail, max(0, w.count - head)))
            while rest.count > 1, small.contains(rest.first!.lowercased()) { rest = rest.dropFirst() }
            while rest.count > 1, small.contains(rest.last!.lowercased()) { rest = rest.dropLast() }
            let t = rest.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " :,.-"))
            return t.prefix(1).uppercased() + t.dropFirst()
        }
        return cut.contains(where: \.isEmpty) || Set(cut).count < cut.count ? names : cut
    }
}

extension ScreenAtWork {
    /// So many stand beside each other. Of more it is only said how many.
    static let shown = 8
    /// A tab its agent goes back to within this time is one it still works in; one it began along with others waits longer for its turn.
    static let fro: TimeInterval = 180, turns: TimeInterval = 900
    /// Calls begun this close to each other were begun at once, and so were helpers.
    static let atOnce: TimeInterval = 1.2, together: TimeInterval = 90
    /// In which message of Claude each call was. Those of one message were begun at once too, however long it took to write them.
    static var message = RecentCache<String, String>(400)
    /// Whose password it is says the card itself. In the app's own browser the question stands over the page, in the side panel.
    static let needs = "Needs your password", signs = "Needs your OK to sign in"
    private static func signing(_ c: ScreenSeen) -> Bool { c.place == .panel && AppModel.shared.browsers.asks(c.spot) }

    /// Every screen of this chat now: its own, those of the helpers it started, those of the chats under it.
    static func all(_ s: AgentSession, now: Date = Date()) -> [ScreenLane] { own(s, now: now) + helpers(s, now: now) + chats(s, now: now) }

    /// Its own agent or a helper of it is in a Chrome now.
    static func inChrome(_ s: AgentSession) -> Bool { (own(s, now: Date()) + helpers(s, now: Date())).contains { $0.seen.place == .chrome && $0.ended == nil } }

    // MARK: its own

    private static func own(_ s: AgentSession, now: Date) -> [ScreenLane] {
        guard s.state.busy || s.background > 0, let seen = look(s, s.latest(80), by: nil, now: now) else { return [] }
        let rows = s.latest(160)
        var one = ScreenLane(id: "own", seen: seen, words: seen.doing.nilIfEmpty ?? last(rows, by: nil), tab: s.id)
        if signing(seen) { (one.asks, one.words) = (true, signs) } else { one.asks = asked(s, by: nil) }
        let here = rows.last { $0.id == seen.call }.map { spot($0, seen) } ?? spot(seen)
        let others = inTurn(rows, than: here, now: now).filter { $0.seen.place != .panel || !AppModel.shared.browsers.closed($0.spot) }
        // A page that stands right beside the chat isn't shown in it again. Of several the side panel has only one.
        guard !others.isEmpty else { return seen.place == .panel && beside(s.id) ? [] : [one] }
        // Each keeps its place and its picture, whichever of them it is at now.
        if !here.isEmpty { one.id = here }
        // It works on in one while another waits for your password, and says of each what was done there last: its newest step may have closed another.
        let locked = asking(s, rows)
        if !signing(seen) {
            one.asks = one.asks && !others.contains { locked.contains($0.spot) }
            if one.asks { one.words = needs } else if seen.doing.isEmpty, let row = rows.last(where: { $0.id == seen.call }) { one.words = deed(row) }
        }
        var lanes = [one]
        for o in others {
            let signs = signing(o.seen), asks = locked.contains(o.spot)
            lanes.append(ScreenLane(id: o.spot, seen: o.seen, words: signs ? Self.signs : asks ? needs : deed(o.row), asks: signs || asks, tab: s.id))
        }
        var began: [String: Int] = [:], used: [String: Int] = [:], shut: [String: Int] = [:], from: [String: String] = [:], opened = -1
        for (i, t) in rows.enumerated() where t.parent == nil && t.kind == .tool {
            if let id = closes(t) { shut[id] = i }
            guard let c = read(t) else { continue }
            let p = spot(t, c)
            used[p] = i
            if opens(t) { opened = i }
            if began[p] == nil { began[p] = i; if opens(t) { from[p] = fresh(t) } }
        }
        // One it has closed keeps its last picture beside the others, until it opens the next page.
        lanes = lanes.compactMap { lane -> ScreenLane? in
            var l = lane
            l.from = from[l.id] ?? ""
            guard let i = shut[l.id], i > (used[l.id] ?? -1) else { return l }
            l.ended = .done
            (l.words, l.asks) = ("Closed the tab", false)
            return i > opened ? l : nil
        }
        if lanes.count == 1 { lanes[0].id = "own" }
        return lanes.sorted { (began[$0.id] ?? .max) < (began[$1.id] ?? .max) }
    }

    /// Which tab of its browser a call was in, or which app of the Mac, when its tool says so.
    static func spot(_ c: ScreenSeen) -> String { c.window > 0 && c.tab > 0 ? "w\(c.window):\(c.tab)" : c.spot }
    /// The same for a row: a page that is only being opened has no tab yet, and goes by its call.
    private static func spot(_ t: TItem, _ c: ScreenSeen) -> String { spot(c).nilIfEmpty ?? (c.runs && c.place != .other && opens(t) ? fresh(t) : "") }
    private static func fresh(_ t: TItem) -> String { "new " + t.id }

    /// The other tabs and apps it works in at the same time: it left them and came back, or began there and here at once. One it only looked at isn't.
    /// In the app's own browser it puts the next page in the place of the last, unless it means to keep that one: there all still open are.
    private static func inTurn(_ rows: ArraySlice<TItem>, than here: String, now: Date) -> [(spot: String, seen: ScreenSeen, row: TItem)] {
        // The newest first.
        var calls: [(spot: String, seen: ScreenSeen, row: TItem)] = []
        for t in rows.reversed() where t.parent == nil {
            if t.kind == .user || t.kind == .result { break }
            guard t.kind == .tool, let c = read(t) else { continue }
            if t.status != "running", now.timeIntervalSince(t.at) > turns { break }
            let p = spot(t, c)
            if !p.isEmpty { calls.append((p, c, t)) }
        }
        let lately = calls.prefix { $0.row.status == "running" || now.timeIntervalSince($0.row.at) <= fro }.count
        var out: [(spot: String, seen: ScreenSeen, row: TItem)] = []
        for p in Set(calls.map { $0.spot }) where p != here {
            let at = calls.indices.filter { calls[$0].spot == p }, near = at.filter { $0 < lately }
            let back = near.count > 1 && near.last! - near.first! + 1 > near.count
            /// Begun along with the call before or after it, which was in another tab.
            func beside(_ i: Int, _ k: Int) -> Bool {
                guard calls.indices.contains(k), calls[k].spot != p else { return false }
                if let m = message[calls[i].row.id], m == message[calls[k].row.id] { return true }
                return abs(calls[k].row.at.timeIntervalSince(calls[i].row.at)) < atOnce
            }
            guard calls[at[0]].seen.place == .panel || back || at.contains(where: { beside($0, $0 - 1) || beside($0, $0 + 1) }) else { continue }
            var seen = calls[at[0]].seen
            for i in at.dropFirst() { seen.fill(from: calls[i].seen) }
            if p == fresh(calls[at[0]].row) { seen.opening = true }
            out.append((p, seen, calls[at[0]].row))
        }
        return out
    }

    // MARK: its helpers

    private static func helpers(_ s: AgentSession, now: Date) -> [ScreenLane] {
        guard s.rowsLoaded, s.state.busy || s.background > 0 else { return [] }
        let rows = s.items
        func started(_ t: TItem) -> Bool { t.kind == .tool && AgentRun.starts(t) && !AgentRun.isWorkflow(t) }
        var found = rows.indices.filter { rows[$0].status == "running" && started(rows[$0]) }
        guard let oldest = found.map({ rows[$0].at }).min() else { return [] }
        // Those started along with them that are over already stay beside them.
        let from = oldest.addingTimeInterval(-together)
        for i in rows.indices.reversed() {
            if rows[i].at < from { break }
            if rows[i].status != "running", started(rows[i]) { found.append(i) }
        }
        found.sort()
        // Of all of them, so that no name changes when the next one gets to its page.
        let names = ScreenLane.short(found.map { AgentRun.name(rows[$0]) })
        let lanes = zip(found, names).compactMap { i, short -> ScreenLane? in
            let t = rows[i], its = rows[(i + 1)...]
            guard let seen = look(s, its, by: t.id, now: now) else { return nil }
            var l = ScreenLane(id: t.id, seen: seen, name: AgentRun.name(t), short: short, since: t.at, tab: Helper.id(s.id, t.id))
            let state = AgentRun.state(t)
            if state != .working {
                (l.ended, l.words) = (state, AgentRun.word(state))
                l.took = AgentRun.took(t, its.last { $0.parent == t.id }.map { [$0] } ?? [])
            } else if asked(s, by: t.id) { (l.asks, l.words) = (true, needs) }
            else if signing(seen) { (l.asks, l.words) = (true, signs) }
            else { l.words = seen.doing.nilIfEmpty ?? last(its, by: t.id) }
            return l
        }
        // The helper that still works has no screen: the others' are over.
        return lanes.contains { $0.ended == nil } ? lanes : []
    }

    /// It has a password window open for you.
    private static func asked(_ s: AgentSession, by helper: String?) -> Bool {
        s.asksLater.contains { id in s.index(of: id).map { s.items[$0].wantsPassword && s.items[$0].parent == helper } ?? false }
    }

    /// The tabs of its own agent whose password is asked for: the step names its tab, else it was the one it was in before.
    private static func asking(_ s: AgentSession, _ rows: ArraySlice<TItem>) -> Set<String> {
        guard !s.asksLater.isEmpty else { return [] }
        var at = "", found: Set<String> = []
        for t in rows where t.parent == nil && t.kind == .tool {
            if let c = read(t), let p = spot(c).nilIfEmpty { at = p }
            if t.wantsPassword, s.asksLater.contains(t.id), !at.isEmpty { found.insert(at) }
        }
        return found
    }

    /// What it did last, or does now.
    private static func last(_ rows: ArraySlice<TItem>, by helper: String?) -> String {
        rows.last { $0.parent == helper && $0.kind == .tool && !ToolStyle.isPlumbing($0.toolName) }.map { deed($0) } ?? ""
    }

    private static var deeds = RecentCache<String, String>(120)
    /// "Clicking “Next”", and once it is over "Clicked “Next”".
    static func deed(_ t: TItem) -> String {
        let key = "\(t.id)|\(t.status ?? "")"
        if let d = deeds[key] { return d }
        let w = ToolStyle.words(t.toolName, t.toolInput.flatMap(JSONText.decode))?.deed.said(t.status == "running") ?? ToolStyle.sentence(t)
        let d = w.prefix(1).uppercased() + w.dropFirst()
        deeds[key] = d
        return d
    }

    // MARK: the chats under it

    /// The chats its agent started that are at work.
    static func under(_ s: AgentSession) -> [AgentSession] { kids(s).filter { $0.state.busy || $0.background > 0 }.sorted { $0.created < $1.created } }
    /// It started some, at work or not: one that rests can be written to and goes on.
    static func started(_ s: AgentSession) -> Bool { !kids(s).isEmpty }
    private static func kids(_ s: AgentSession) -> [AgentSession] { AppModel.shared.sessions.children(of: s).filter { $0.startedByAgent && !$0.side && $0.archivedAt == nil } }

    private static func chats(_ s: AgentSession, now: Date) -> [ScreenLane] {
        let all = under(s)
        return zip(all, ScreenLane.short(all.map(\.title))).compactMap { k, short -> ScreenLane? in
            guard let seen = of(k, now: now) else { return nil }
            let n = Activity.describe(k, elapsed: 0, now: now).at(seen), locked = asked(k, by: nil), signs = signing(seen)
            return ScreenLane(id: k.id.uuidString, seen: seen, name: k.title, short: short, words: locked ? needs : signs ? Self.signs : n.words, asks: locked || signs || k.state == .waiting || n.glyph == .still,
                              since: k.turnStart, tab: k.id, chat: k.id)
        }
    }
}

// MARK: - A helper's own tab

/// A helper the chat's agent started has a tab of its own in the app's browser, as a chat has. It goes by an id made of its chat and the
/// call that started it, so nothing has to be kept for it.
@MainActor
enum Helper {
    private static var all: [UUID: (chat: UUID, call: String)] = [:]

    static func id(_ chat: UUID, _ call: String) -> UUID {
        let d = Array(SHA256.hash(data: Data((chat.uuidString + "|" + call).utf8)))
        let id = UUID(uuid: (d[0], d[1], d[2], d[3], d[4], d[5], d[6], d[7], d[8], d[9], d[10], d[11], d[12], d[13], d[14], d[15]))
        all[id] = (chat, call)
        return id
    }

    static func known(_ id: UUID) -> Bool { all[id] != nil }
    /// The chat a helper belongs to; any other id is the chat itself.
    static func chat(_ id: UUID) -> UUID { all[id]?.chat ?? id }

    /// Whose step it is: the chat's own, or that of the helper in whose work the chat has this call. Claude Code names the call with every
    /// step, and the row can come a moment after it.
    static func who(_ chat: UUID, call: String?) async -> UUID {
        guard let call, let s = AppModel.shared.sessions.session(chat) else { return chat }
        for n in 0..<30 {
            if let i = s.index(of: call) { return s.items[i].parent.map { id(chat, $0) } ?? chat }
            if n < 29 { try? await Task.sleep(for: .milliseconds(50)) }
        }
        return chat
    }
}
