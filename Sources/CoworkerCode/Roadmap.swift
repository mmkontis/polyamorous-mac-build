import SwiftUI
import AppKit

// A project's roadmap (Minas, 28 Dec 2026: "projects are getting big and confused, so I would like a specific roadmap to be able to both
// see but also orchestrate agents so they can execute on those"). One per project, in roadmaps.json. Each item is one piece of work for one
// chat, with what is true once it is done. A chat started on an item has that as its goal, so the item follows the chat's goal (Goals.swift):
// reached is done, blocked needs you. Nothing else has to report.
//
// With "Runs by itself" on, the next items start as room comes free: the ones whose earlier items are done, that need nothing from you, a few at
// once, and only one at a time of those that change what is live. Agents read and write the roadmap with read_roadmap and change_roadmap
// (RoadmapTools.swift). The page is RoadmapView.swift.

struct RoadItem: Codable, Identifiable, Hashable {
    enum State: String, Codable, CaseIterable { case planned, working, needsYou, done, dropped }

    var id: Int                 // its number in this roadmap (#12), never used twice
    var title: String
    var part = ""               // the part of the project it belongs to: Recruiting
    var why = ""
    var doneWhen = ""           // what is true once it is done: its chat's goal
    var place = ""              // the folders or files it is about
    var after: [Int] = []       // what has to be done before it
    var size = "M"              // S, M or L
    var live = false            // it changes what is live: one of these at a time
    var ask: String?            // what only you can decide or do, before it can start
    var agent: String?          // a model or a CLI for it; nil picks by the work
    var state: State = .planned
    var chat: UUID?
    var word = ""               // what its chat said last about how far it is
    var started: Date?
    var finished: Date?

    init(id: Int, title: String) { (self.id, self.title) = (id, title) }

    /// One written by another version still loads: what is missing or unknown is the usual.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ or: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? or }
        id = try c.decode(Int.self, forKey: .id)
        title = v(.title, "")
        (part, why, doneWhen, place) = (v(.part, ""), v(.why, ""), v(.doneWhen, ""), v(.place, ""))
        (after, size, live) = (v(.after, []), v(.size, "M"), v(.live, false))
        (ask, agent, chat) = (v(.ask, nil), v(.agent, nil), v(.chat, nil))
        (state, word, started, finished) = (v(.state, .planned), v(.word, ""), v(.started, nil), v(.finished, nil))
    }

    var closed: Bool { state == .done || state == .dropped }
}

struct Roadmap: Codable, Identifiable, Hashable {
    var id: UUID                // the project's
    var goal = ""               // where all of it leads, in a sentence
    var rules = ""              // told to every chat it starts
    var items: [RoadItem] = []
    var runs = false            // starts the next ones by itself
    var atOnce = 3
    var next = 1                // the number of the next new item

    static let most = 6         // at once, as many as a chat may have sub-chats at work

    init(id: UUID) { self.id = id }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ or: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? or }
        id = try c.decode(UUID.self, forKey: .id)
        (goal, rules, items) = (v(.goal, ""), v(.rules, ""), v(.items, []))
        (runs, atOnce) = (v(.runs, false), min(max(v(.atOnce, 3), 1), Self.most))
        next = max(v(.next, 1), (items.map(\.id).max() ?? 0) + 1)
    }

    subscript(_ n: Int) -> RoadItem? { items.first { $0.id == n } }

    /// What still has to be done before it. A number that is gone holds nothing up.
    func waitsFor(_ i: RoadItem) -> [Int] { i.after.filter { n in self[n].map { !$0.closed } ?? false } }

    /// It can start now, as far as the roadmap goes.
    func free(_ i: RoadItem) -> Bool { i.state == .planned && (i.ask ?? "").isEmpty && waitsFor(i).isEmpty }

    var working: [RoadItem] { items.filter { $0.state == .working } }
    var finished: Int { items.filter { $0.state == .done }.count }
    /// What counts toward the whole: not what was dropped.
    var counted: Int { items.filter { $0.state != .dropped }.count }
    var parts: [String] { var out: [String] = []; for i in items where !i.part.isEmpty && !out.contains(i.part) { out.append(i.part) }; return out }

    /// The ones that start by themselves now, first things first. Never two at once that change what is live.
    func toStart() -> [RoadItem] {
        guard runs else { return [] }
        var room = atOnce - working.count, live = working.contains(where: \.live), out: [RoadItem] = []
        for i in items where room > 0 && free(i) {
            if i.live { if live { continue }; live = true }
            out.append(i)
            room -= 1
        }
        return out
    }

    enum Group: String, CaseIterable { case now = "Now", you = "Needs you", next = "Next", later = "Later", done = "Done" }

    func group(_ i: RoadItem) -> Group? {
        switch i.state {
        case .working: return .now
        case .needsYou: return .you
        case .done: return .done
        case .dropped: return nil
        case .planned: return !waitsFor(i).isEmpty ? .later : (i.ask ?? "").isEmpty ? .next : .you
        }
    }

    func groups(part: String? = nil) -> [(Group, [RoadItem])] {
        let all = Dictionary(grouping: items.filter { part == nil || $0.part == part }) { group($0) }
        return Group.allCases.compactMap { g in
            guard var list = all[g], !list.isEmpty else { return nil }
            if g == .done { list.sort { ($0.finished ?? .distantPast) > ($1.finished ?? .distantPast) } }
            return (g, list)
        }
    }

    /// Following "after" from here comes back here.
    func circle(from n: Int) -> Bool {
        var seen: Set<Int> = [], left = self[n]?.after ?? []
        while let k = left.popLast() {
            if k == n { return true }
            if seen.insert(k).inserted { left += self[k]?.after ?? [] }
        }
        return false
    }

    /// How an item's chat stands.
    enum Stand: Equatable { case gone, working, reached(String), stuck(String) }

    /// The item as its chat stands. Done and dropped stay what they are, whatever is said in the chat afterwards.
    static func follow(_ i: RoadItem, _ s: Stand, now: Date = Date()) -> RoadItem {
        guard i.chat != nil, i.state == .working || i.state == .needsYou else { return i }
        var i = i
        switch s {
        case .working: i.state = .working
        case .reached(let w): (i.state, i.word, i.finished) = (.done, w, now)
        case .stuck(let w): (i.state, i.word) = (.needsYou, w)
        case .gone: (i.state, i.word, i.chat) = (.needsYou, "Its chat was deleted before it was done", nil)
        }
        return i
    }

    /// What a chat started on it is told.
    func brief(_ i: RoadItem, project: String) -> String {
        var out = ["Roadmap item #\(i.id) of \(project): \(i.title)"]
        if !goal.isEmpty { out.append("Where the roadmap leads: " + goal) }
        if !i.why.isEmpty { out.append("Why: " + i.why) }
        out.append("Done when: " + (i.doneWhen.isEmpty ? i.title : i.doneWhen))
        if !i.place.isEmpty { out.append("Where: " + i.place) }
        if let a = i.ask { out.append("Before it could start it needed this from the user: \(a). They have started it now. If that isn't settled by what you find, ask them for it first, in one short question.") }
        let before = i.after.compactMap { self[$0] }
        if !before.isEmpty { out.append("It builds on: " + before.map { "#\($0.id) \($0.title)" + ($0.word.isEmpty ? "" : " (\($0.word.clipped(200)))") }.joined(separator: "; ")) }
        let others = working.filter { $0.id != i.id }
        if !others.isEmpty { out.append("Other chats work at the same time on: " + others.map { "#\($0.id) \($0.title)" + ($0.place.isEmpty ? "" : " [\($0.place)]") }.joined(separator: "; ") + ". Keep out of their files.") }
        if !rules.isEmpty { out.append("The project's rules for roadmap work:\n" + rules) }
        out.append("""
        Do this one item, to its end. In a Git project work on a branch of your own in a worktree of its own, never in the project's main folder, and check what you \
        changed by running it. \(i.live ? "It changes what is live: check before and after, and know the way back first. " : "It is not about what is live: change nothing in production. ")\
        Other work you come across goes onto the roadmap with change_roadmap, not into this one. When only the user can move it on, say exactly what you need from them.
        """)
        return out.joined(separator: "\n\n")
    }
}

@MainActor
final class RoadmapStore: ObservableObject {
    static let shared = RoadmapStore()
    @Published private(set) var maps: [UUID: Roadmap] = [:]
    /// Why nothing more starts by itself although there is something to start.
    @Published private(set) var held: [UUID: String] = [:]
    /// Below this much free disk nothing starts by itself: each chat makes a copy of the project to work in.
    static let disk = 5.0
    private let file: URL
    private var timer: Timer?
    private var idleSince: [UUID: Date] = [:]
    /// Checks: takes the chats' place.
    var hands: ((Roadmap, RoadItem) -> UUID?)?
    /// The list couldn't be read: it is set aside, never written over.
    private(set) var broken: URL?

    init(_ support: URL = Paths.support) {
        file = support.appendingPathComponent("roadmaps.json")
        guard let d = try? Data(contentsOf: file) else { return }
        if let l = try? JSONDecoder.iso.decode([Roadmap].self, from: d) { maps = Dictionary(l.map { ($0.id, $0) }) { a, _ in a }; return }
        let aside = support.appendingPathComponent("roadmaps-broken-\(Int(Date().timeIntervalSince1970)).json")
        if (try? FileManager.default.moveItem(at: file, to: aside)) != nil { broken = aside }
    }

    func start() {
        RoadmapTools.watch(self)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
    }

    private func save() {
        let l = maps.values.sorted { $0.id.uuidString < $1.id.uuidString }
        if let d = try? JSONEncoder.iso.encode(l) { try? d.write(to: file, options: .atomic) }
    }

    /// The only way a roadmap changes. One with nothing in it any more is gone.
    func change(_ id: UUID, _ f: (inout Roadmap) -> Void) {
        var m = maps[id] ?? Roadmap(id: id)
        f(&m)
        guard m != maps[id] else { return }
        maps[id] = m.items.isEmpty && m.goal.isEmpty && m.rules.isEmpty ? nil : m
        save()
    }

    func change(_ id: UUID, _ n: Int, _ f: (inout RoadItem) -> Void) {
        change(id) { m in if let k = m.items.firstIndex(where: { $0.id == n }) { f(&m.items[k]) } }
    }

    /// For pictures: in memory only.
    func demo(_ m: Roadmap?, for id: UUID, held h: String? = nil) { maps[id] = m; held[id] = h }

    // MARK: following and starting

    func tick(now: Date = Date()) {
        guard !AppUpdater.shared.again else { return }
        for (id, m) in maps {
            let followed = m.items.map { Roadmap.follow($0, stand($0, now), now: now) }
            if followed != m.items { change(id) { $0.items = followed } }
            goOn(id)
        }
    }

    private func stand(_ i: RoadItem, _ now: Date) -> Roadmap.Stand {
        guard let c = i.chat, i.state == .working || i.state == .needsYou else { return .working }
        guard let s = AppModel.shared.sessions.session(c) else { return .gone }
        let busy = AppModel.shared.jobs.atWork(s) || !s.upNext.isEmpty && !s.upNextPaused
        if busy { idleSince[c] = nil }
        if let g = s.goal {
            if g.state == .reached { return .reached(g.word) }
            if busy || g.runs { return .working }
            return .stuck(g.word.isEmpty ? "Its chat was stopped" : g.word)
        }
        if busy { return .working }
        // A turn just sent may not show yet.
        let since = idleSince[c] ?? now
        idleSince[c] = since
        return now.timeIntervalSince(since) < 120 ? (i.state == .needsYou ? .stuck(i.word) : .working) : .stuck("Its chat ended without saying that it is done")
    }

    /// The next ones by themselves, as long as there is room for them.
    private func goOn(_ id: UUID) {
        guard let m = maps[id], let w = AppModel.shared.workspaces.workspaces.first(where: { $0.id == id }) else { return }
        let list = m.toStart()
        let why = list.isEmpty ? nil : hands != nil ? nil : Self.hold(w)
        if held[id] != why { held[id] = why }
        guard why == nil else { return }
        for i in list { start(i.id, in: w) }
    }

    /// No room on this Mac or in any account.
    static func hold(_ w: Workspace) -> String? {
        let v = try? URL(fileURLWithPath: w.path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let b = v?.volumeAvailableCapacityForImportantUsage, Double(b) < disk * 1e9 { return "Waits for disk space: \(String(format: "%.1f", Double(b) / 1e9)) GB free" }
        if Router.pick(.claude)?.ok != true, Router.pick(.codex)?.ok != true { return "Waits for a limit to reset" }
        return nil
    }

    /// A chat that works on it, in the background unless you `open` it.
    @discardableResult
    func start(_ n: Int, in w: Workspace, open: Bool = false) -> UUID? {
        guard let m = maps[w.id], let i = m[n], !i.closed else { return nil }
        if let c = i.chat, AppModel.shared.sessions.session(c) != nil {
            if open { AppModel.shared.selection = .session(c) }
            return c
        }
        let made = hands != nil ? hands?(m, i) : chat(m, i, w)
        guard let made else { return nil }
        change(w.id, n) { ($0.chat, $0.state, $0.started, $0.word, $0.ask) = (made, .working, Date(), "", nil) }
        if open { AppModel.shared.selection = .session(made) }
        return made
    }

    private func chat(_ m: Roadmap, _ i: RoadItem, _ w: Workspace) -> UUID? {
        let sessions = AppModel.shared.sessions, brief = m.brief(i, project: w.name)
        // By the work itself: the rules and the brief's own words are the same for all.
        let words = [i.title, i.why, i.doneWhen].joined(separator: "\n")
        guard var pick = (try? ModelChooser.choose(prompt: words, model: i.agent, parent: .claude)) ?? (try? ModelChooser.choose(prompt: words, parent: .claude)) else { return nil }
        if Router.pick(pick.provider)?.ok != true, let alt = [Provider.claude, .codex].first(where: { $0 != pick.provider && Router.pick($0)?.ok == true }) {
            let t = ModelChooser.forTier(pick.tier, provider: alt)
            pick = ModelChooser.Choice(provider: alt, model: t.model, effort: t.effort, tier: pick.tier, reason: pick.reason)
        }
        let s = sessions.create(provider: pick.provider, cwd: w.path, title: i.title.clipped(60))
        s.config.model = pick.model
        s.config.take(effort: pick.effort, pick.provider)
        if !w.instructions.trimmed.isEmpty { s.config.appendSystemPrompt = [s.config.appendSystemPrompt, w.instructions].filter { !$0.trimmed.isEmpty }.joined(separator: "\n\n") }
        s.routeNote = "Roadmap #\(i.id), on \(pick.modelName): \(pick.reason)"
        var g = Goal(text: i.doneWhen.isEmpty ? i.title : i.doneWhen)
        g.yours = true
        (s.goal, s.persistent) = (g, true)
        sessions.save()
        Task { await sessions.send(s, brief, program: true) }
        return s.id
    }

    /// Your own hand on it.
    func set(_ n: Int, _ state: RoadItem.State, in id: UUID) {
        change(id, n) { i in
            i.state = state
            i.finished = state == .done ? Date() : nil
            if state == .planned { (i.chat, i.started, i.word) = (nil, nil, "") }
        }
    }

    /// The item a chat works on.
    func item(of chat: UUID) -> (project: UUID, item: RoadItem)? {
        for (id, m) in maps { if let i = m.items.first(where: { $0.chat == chat }) { return (id, i) } }
        return nil
    }

    /// A chat that reads the project and writes its roadmap.
    static let plan = """
    Write this project's roadmap. Read what is there first: the code, its plans and task lists, open pull requests and branches, and what earlier chats left open. \
    Check every open point against the code as it is now before you take it over. Then put it on the roadmap with change_roadmap: 10 to 40 items, most important \
    first, each small enough for one chat, each with done_when as one sentence that can be checked, and with what has to come before it. Group them in 2 to 6 parts. \
    What only I can decide goes in needs_user. Change nothing else, and don't start any.
    """
}
