import SwiftUI
import AppKit

// A project's roadmap: the work ahead, to see and for agents to carry out. One per project, in roadmaps.json. Each item is one piece of work for one
// chat, with what is true once it is done. A chat started on an item has that as its goal, so the item follows the chat's goal (Goals.swift):
// reached is done, blocked needs you. Nothing else has to report.
//
// With "Runs by itself" on, the next items start as room comes free: the ones whose earlier items are done, that need nothing from you, a few at
// once, and only one at a time of those that change what is live. Agents read and write the roadmap with read_roadmap and change_roadmap
// (RoadmapTools.swift). The page is RoadmapView.swift.
//
// Versions, for a project with more ideas than days, and several of them at once, like branches: a name, one goal and the items it takes. They stand in the order of the work; only the first unfinished one is worked on, and up to
// two that run in parallel. An item in no version is an idea: it is kept, and nothing starts it. When all of a version is closed the app adds one
// more item that checks it as a whole, and with that it is finished and the next one comes up. A roadmap without versions is as it was.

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
    var version: Int?           // the version it belongs to; none once there are versions: an idea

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
        version = v(.version, nil)
    }

    var closed: Bool { state == .done || state == .dropped }
}

/// One version of the project: what will be true once it is finished.
struct RoadVersion: Codable, Identifiable, Hashable {
    var id: Int                 // V3: never used twice, never changed
    var name = ""
    var goal = ""
    var parallel = false        // it doesn't wait for the ones before it
    var checks: [Int] = []      // the items that checked it as a whole, oldest first
    var finished: Date?

    init(id: Int, name: String, goal: String, parallel: Bool = false) { (self.id, self.name, self.goal, self.parallel) = (id, name.clipped(24), goal, parallel) }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ or: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? or }
        id = try c.decode(Int.self, forKey: .id)
        (name, goal, parallel, checks, finished) = (v(.name, ""), v(.goal, ""), v(.parallel, false), v(.checks, []), v(.finished, nil))
    }

    var short: String { "V\(id) \(name)" }
}

struct Roadmap: Codable, Identifiable, Hashable {
    var id: UUID                // the project's
    var goal = ""               // where all of it leads, in a sentence
    var rules = ""              // told to every chat it starts
    var items: [RoadItem] = []
    var runs = false            // starts the next ones by itself
    var atOnce = 3
    var next = 1                // the number of the next new item
    var versions: [RoadVersion] = []        // in the order of the work
    var nextVersion = 1
    var chats: [UUID] = []      // the ones it started, the newest 300: one whose item is gone still can't change the plan

    static let most = 6         // at once, as many as a chat may have sub-chats at work
    static let mostOpen = 12, mostParallel = 2, mostChecks = 3

    init(id: UUID) { self.id = id }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ or: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? or }
        id = try c.decode(UUID.self, forKey: .id)
        (goal, rules, items) = (v(.goal, ""), v(.rules, ""), v(.items, []))
        (runs, atOnce) = (v(.runs, false), min(max(v(.atOnce, 3), 1), Self.most))
        next = max(v(.next, 1), (items.map(\.id).max() ?? 0) + 1)
        versions = v(.versions, [])
        chats = v(.chats, [])
        nextVersion = max(v(.nextVersion, 1), (versions.map(\.id).max() ?? 0) + 1)
        for k in items.indices where version(items[k].version) == nil { items[k].version = nil }
    }

    subscript(_ n: Int) -> RoadItem? { items.first { $0.id == n } }

    /// What still has to be done before it. A number that is gone holds nothing up. The check of a version waits for all the rest of it.
    func waitsFor(_ i: RoadItem) -> [Int] {
        let named = i.after.filter { n in self[n].map { !$0.closed } ?? false }
        guard isCheck(i), let checks = version(i.version)?.checks else { return named }
        let later = Set(checks.drop { $0 != i.id })     // planned again, two of them take turns
        // Not for what waits for the check itself, over any number of steps: neither would ever start.
        return named + items.filter { $0.version == i.version && $0.id != i.id && !$0.closed && !named.contains($0.id) && !later.contains($0.id) && !leads($0.id, to: i.id) }.map(\.id)
    }

    /// Following "after" from here comes to that one.
    private func leads(_ n: Int, to goal: Int) -> Bool {
        var seen: Set<Int> = [], left = [n]
        while let k = left.popLast() { for a in self[k]?.after ?? [] { if a == goal { return true }; if seen.insert(a).inserted { left.append(a) } } }
        return false
    }

    /// It can start now, as far as the roadmap goes.
    func free(_ i: RoadItem) -> Bool { i.state == .planned && !isIdea(i) && (i.ask ?? "").isEmpty && waitsFor(i).isEmpty }

    var working: [RoadItem] { items.filter { $0.state == .working } }
    var finished: Int { items.filter { $0.state == .done }.count }
    /// What counts toward the whole: not what was dropped, and no ideas.
    var counted: Int { items.filter { $0.state != .dropped && !isIdea($0) }.count }

    // MARK: versions

    func version(_ n: Int?) -> RoadVersion? { n.flatMap { n in versions.first { $0.id == n } } }
    var left: [RoadVersion] { versions.filter { $0.finished == nil } }
    var current: RoadVersion? { left.first }
    /// The ones worked on: the first, and up to two in parallel.
    var atWork: [RoadVersion] { let l = left; return Array(l.prefix(1)) + l.dropFirst().filter(\.parallel).prefix(Self.mostParallel) }
    var waiting: [RoadVersion] { let now = Set(atWork.map(\.id)); return left.filter { !now.contains($0.id) } }
    func isIdea(_ i: RoadItem) -> Bool { !versions.isEmpty && i.version == nil && i.state == .planned }
    var ideas: [RoadItem] { items.filter(isIdea) }
    func isCheck(_ i: RoadItem) -> Bool { version(i.version)?.checks.contains(i.id) == true }
    func count(_ v: RoadVersion) -> (done: Int, all: Int) { let mine = items.filter { $0.version == v.id && $0.state != .dropped }; return (mine.filter { $0.state == .done }.count, mine.count) }
    /// Nothing in it but what was dropped.
    func bare(_ v: RoadVersion) -> Bool { !items.contains { $0.version == v.id && $0.state != .dropped } }
    /// What its last check said: the version's record.
    func sentence(_ v: RoadVersion) -> String { v.checks.last { self[$0]?.state == .done }.flatMap { self[$0] }?.word ?? "" }

    /// With nothing to do in the versions at work (all of it waits for you, say), the next one that has something free lends it.
    var lent: RoadVersion? {
        let ids = Set(atWork.map(\.id))
        guard !ids.isEmpty, !items.contains(where: { i in i.version.map(ids.contains) == true && (i.state == .working || free(i)) }) else { return nil }
        return left.first { v in !ids.contains(v.id) && items.contains { $0.version == v.id && free($0) } }
    }

    /// Its line in the sidebar: the version you are on, all day.
    var line: (title: String, count: String) {
        guard let v = current else { return ("Roadmap", "\(finished)/\(counted)") }
        let n = count(v)
        return ("Roadmap: " + v.short, "\(n.done)/\(n.all)")
    }
    /// Something in what is worked on needs you.
    var needsYou: Int { items.filter { group($0) == .you }.count }

    /// Puts in order what a change left behind. Returns what moved by itself: the item, its new version, and the one that waits for it.
    @discardableResult
    mutating func settle() -> [(item: Int, to: Int, for: Int)] {
        guard !versions.isEmpty else { return [] }
        var moved: [(item: Int, to: Int, for: Int)] = []
        if let c = current { for k in items.indices where items[k].version == nil && (items[k].state == .working || items[k].state == .needsYou) { items[k].version = c.id } }
        // What an item waits for can't be an idea or come in a later version.
        let place = Dictionary(versions.enumerated().map { ($1.id, $0) }) { a, _ in a }, beside = Set(atWork.map(\.id)), checks = Set(versions.flatMap(\.checks))
        var again = true
        while again {
            again = false
            for i in items where i.state == .planned {
                guard let v = i.version, let at = place[v] else { continue }
                for n in i.after {
                    guard let k = items.firstIndex(where: { $0.id == n }), !items[k].closed, items[k].version != v, !checks.contains(n) else { continue }
                    if let w = items[k].version, let its = place[w], beside.contains(w) || its < at && !beside.contains(v) { continue }
                    items[k].version = v
                    moved.append((n, v, i.id))
                    again = true
                }
            }
        }
        for k in versions.indices where versions[k].finished != nil && items.contains(where: { $0.version == versions[k].id && !$0.closed }) { versions[k].finished = nil }
        // One left with nothing keeps its name and goal and waits at the end of the line, where it holds nothing up. Only you, or drop in the tool,
        // take it away: a click on its last item did, without a word, and with the last version gone every idea was plain work.
        let empty = Set(versions.filter { $0.finished == nil && bare($0) }.map(\.id))
        for k in versions.indices where empty.contains(versions[k].id) { versions[k].parallel = false }
        versions = versions.filter { !empty.contains($0.id) } + versions.filter { empty.contains($0.id) }
        for k in items.indices where version(items[k].version) == nil { items[k].version = nil }
        return moved
    }

    /// Out of its version by your hand, or into another one. What waits for it goes along where it would otherwise bring it straight back.
    mutating func take(_ n: Int, to v: Int?) {
        guard let k = items.firstIndex(where: { $0.id == n }), !isCheck(items[k]) else { return }
        items[k].version = v
        let place = Dictionary(versions.enumerated().map { ($1.id, $0) }) { a, _ in a }, beside = Set(atWork.map(\.id))
        var left = [n], seen: Set<Int> = [n]
        while let m = left.popLast() {
            for i in items.indices where items[i].state == .planned && items[i].after.contains(m) && !isCheck(items[i]) {
                guard let w = items[i].version, w != v, v.map({ !beside.contains($0) && (beside.contains(w) || (place[$0] ?? 0) > (place[w] ?? 0)) }) ?? true, seen.insert(items[i].id).inserted else { continue }
                items[i].version = v
                left.append(items[i].id)
            }
        }
    }

    /// A change by a click that would leave a version with nothing, and so without its goal.
    func loses(_ f: (inout Roadmap) -> Void) -> Bool { var m = self; f(&m); m.settle(); return m.versions.filter(m.bare).count > versions.filter(bare).count }
    mutating func turnParallel(_ v: Int) { if let k = versions.firstIndex(where: { $0.id == v }) { versions[k].parallel.toggle() } }
    /// Before the one over it, among those that wait their turn: it never takes the place of one that is worked on.
    mutating func moveUp(_ v: Int) {
        let l = waiting.map(\.id)
        guard let at = l.firstIndex(of: v), at > 0, let a = versions.firstIndex(where: { $0.id == v }), let b = versions.firstIndex(where: { $0.id == l[at - 1] }) else { return }
        versions.insert(versions.remove(at: a), at: b)
    }
    /// Why a version can't become ideas now, or nil.
    func keeps(_ v: Int) -> String? {
        if versions.count == 1 { return "It is the only version" }
        if items.contains(where: { $0.version == v && ($0.state == .working || $0.state == .needsYou) }) { return "A chat works on it" }
        let mine = Set(items.filter { $0.version == v && !$0.closed }.map(\.id))
        if let i = items.first(where: { $0.version != nil && $0.version != v && $0.state == .planned && !mine.isDisjoint(with: $0.after) }) { return "V\(i.version!) waits for something in it" }
        return nil
    }

    /// A version with everything closed is checked as a whole, and finished once a check found nothing more to do. Returns those finished just now.
    mutating func turn(now: Date = Date()) -> [RoadVersion] {
        var out: [RoadVersion] = []
        for v in left {
            let mine = items.filter { $0.version == v.id && $0.state != .dropped }
            guard mine.contains(where: { $0.state == .done }), !mine.contains(where: { !$0.closed }), let k = versions.firstIndex(where: { $0.id == v.id }) else { continue }
            // One that was dropped or deleted counts as made.
            let last = v.checks.last.flatMap { self[$0] }, since = last?.started ?? last?.finished ?? .distantFuture
            let more = mine.contains { i in !v.checks.contains(i.id) && (i.finished ?? .distantPast) > since }
            guard v.checks.isEmpty || more && v.checks.count < Self.mostChecks else {
                versions[k].finished = now
                out.append(versions[k])
                continue
            }
            var c = RoadItem(id: next, title: "Check \(v.name) as a whole")
            c.doneWhen = "Tried from start to end on the newest main, this is true, or what it still lacks is on the roadmap in this version: " + v.goal
            c.version = v.id
            items.append(c)
            versions[k].checks.append(c.id)
            next += 1
        }
        return out
    }
    var parts: [String] { var out: [String] = []; for i in items where !i.part.isEmpty && !out.contains(i.part) { out.append(i.part) }; return out }

    /// The ones that start by themselves now, first things first. Never two at once that change what is live. Each version at work gets a place, and
    /// what is left goes to the first.
    func toStart() -> [RoadItem] {
        guard runs else { return [] }
        var room = atOnce - working.count, live = working.contains(where: \.live), out: [RoadItem] = []
        func take(_ from: [RoadItem], _ most: Int) {
            var most = most
            for i in from where room > 0 && most > 0 && free(i) && !out.contains(where: { $0.id == i.id }) {
                if i.live { if live { continue }; live = true }
                out.append(i)
                (room, most) = (room - 1, most - 1)
            }
        }
        guard !versions.isEmpty else { take(items, room); return out }
        let now = atWork + (lent.map { [$0] } ?? [])
        for v in now where !working.contains(where: { $0.version == v.id }) { take(items.filter { $0.version == v.id }, 1) }
        for v in now { take(items.filter { $0.version == v.id }, room) }
        return out
    }

    enum Group: String, CaseIterable { case now = "Now", you = "Needs you", next = "Next", later = "Later", done = "Done" }

    func group(_ i: RoadItem) -> Group? {
        switch i.state {
        case .working: return .now
        case .needsYou: return .you
        case .done: return .done
        case .dropped: return nil
        // What you would be asked in a version that isn't worked on yet can wait.
        case .planned: return !versions.isEmpty && !atWork.contains { $0.id == i.version } ? .later : !waitsFor(i).isEmpty ? .later : (i.ask ?? "").isEmpty ? .next : .you
        }
    }

    func groups(part: String? = nil, version: Int? = nil) -> [(Group, [RoadItem])] {
        let all = Dictionary(grouping: items.filter { (part == nil || $0.part == part) && (version == nil ? !isIdea($0) : $0.version == version) }) { group($0) }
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
        let v = version(i.version)
        if !goal.isEmpty { out.append("Where the roadmap leads: " + goal) }
        if let v {
            let n = count(v)
            out.append("It belongs to \(v.short), which is finished when: \(v.goal) \(n.done) of \(n.all) items of it are done.")
        }
        if !i.why.isEmpty { out.append("Why: " + i.why) }
        out.append("Done when: " + (i.doneWhen.isEmpty ? i.title : i.doneWhen))
        if !i.place.isEmpty { out.append("Where: " + i.place) }
        let before = i.after.compactMap { self[$0] }
        if let a = i.ask { out.append("Before it could start it needed this from the user: \(a). They have started it now. If that isn't settled by what you find, ask them for it first, in one short question.") }
        if !before.isEmpty { out.append("It builds on: " + before.map { "#\($0.id) \($0.title)" + ($0.word.isEmpty ? "" : " (\($0.word.clipped(200)))") }.joined(separator: "; ")) }
        if let v, isCheck(i) {
            if !rules.isEmpty { out.append("The project's rules for roadmap work:\n" + rules) }
            return (out + [whole(v, last: v.checks.firstIndex(of: i.id) == Self.mostChecks - 1)]).joined(separator: "\n\n")
        }
        let others = working.filter { $0.id != i.id }
        if !others.isEmpty {
            out.append("Other chats work at the same time on: " + others.map { o in "#\(o.id) \(o.title)" + (o.version.map { " (V\($0))" } ?? "") + (o.place.isEmpty ? "" : " [\(o.place)]") }.joined(separator: "; ") + ". Keep out of their files.")
        }
        let rest = v == nil ? [] : items.filter { $0.version == i.version && $0.id != i.id && $0.state == .planned && !isCheck($0) }
        if !rest.isEmpty { out.append("Not yours, each gets a chat of its own: " + rest.prefix(Self.mostOpen).map { "#\($0.id) \($0.title)" }.joined(separator: "; ") + ".") }
        if !rules.isEmpty { out.append("The project's rules for roadmap work:\n" + rules) }
        let live = i.live ? "It changes what is live: check before and after, and know the way back first." : "It is not about what is live: change nothing in production."
        guard let v else {
            out.append("""
            Do this one item, to its end. In a Git project work on a branch of your own in a worktree of its own, never in the project's main folder, and check what you \
            changed by running it. \(live) \
            Other work you come across goes onto the roadmap with change_roadmap, not into this one. When only the user can move it on, say exactly what you need from them.
            """)
            return out.joined(separator: "\n\n")
        }
        out.append("""
        Do this one item, to its end, and nothing beyond it. In a Git project work on a branch of your own from the newest main, in a worktree of its own, never in the project's \
        main folder. Begin the branch's name with v\(v.id)-i\(i.id), after the prefix the project uses, for example claude/v\(v.id)-i\(i.id)-\(Self.slug(i.title, 3)). Check what you changed by \
        running it. \(live) Several versions are built on main at the same time and main can be released at any hour: leave nothing half done in it that people would see. Hide it \
        until it works, or leave the pull request open and ready and say so. Other work you come across goes onto the roadmap with change_roadmap, without a version: it is kept as \
        an idea and the user decides. When only the user can move it on, say exactly what you need from them.
        """)
        return out.joined(separator: "\n\n")
    }

    /// The last item of a version: whether its goal is true.
    private func whole(_ v: RoadVersion, last: Bool) -> String {
        """
        All items of \(v.short) are closed. Use what it promises from start to end, as a person would, on the newest main, and find out whether its goal is true. It is not about \
        what is live: change nothing in production. Fix what is small yourself, on a branch of your own in a worktree of its own. \
        \(last ? "This is the third check, so put nothing more into V\(v.id): finish what is missing here, or say exactly what you need from the user."
            : "What the goal can't be true without and is more than that goes into V\(v.id) with change_roadmap, with done_when and version V\(v.id); a new check follows by itself.") \
        Everything else goes in without a version. When the goal is true and the project uses Git, put the tag roadmap-v\(v.id)-\(Self.slug(v.name, 4)) on the commit you checked and push the tag. \
        Releasing is not part of this. End with one short sentence on what people can do now that they couldn't before, with nothing about code: the user reads it as the version's record.
        """
    }

    static func slug(_ s: String, _ words: Int) -> String {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil).split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.prefix(words).joined(separator: "-")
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
        m.settle()
        guard m != maps[id] else { return }
        // Once, before the first versions: an app from before them would drop them at its first save.
        if !m.versions.isEmpty, !maps.values.contains(where: { !$0.versions.isEmpty }) {
            try? FileManager.default.copyItem(at: file, to: file.deletingLastPathComponent().appendingPathComponent("roadmaps-before-versions.json"))
        }
        maps[id] = m.items.isEmpty && m.goal.isEmpty && m.rules.isEmpty && m.versions.isEmpty ? nil : m
        save()
    }

    // MARK: versions, by your own hand

    /// Into a version (nil: back to the ideas).
    func move(_ n: Int, to v: Int?, in id: UUID) { change(id) { m in if v != nil || m[n]?.state == .planned { m.take(n, to: v) } } }

    /// A version of its own, last in line, with the idea's words as its name and goal.
    func newVersion(from n: Int, in id: UUID) {
        change(id) { m in
            guard let k = m.items.firstIndex(where: { $0.id == n }) else { return }
            m.versions.append(RoadVersion(id: m.nextVersion, name: m.items[k].title, goal: m.items[k].doneWhen.isEmpty ? m.items[k].title : m.items[k].doneWhen))
            m.nextVersion += 1
            m.take(n, to: m.nextVersion - 1)
        }
    }

    func turnParallel(_ v: Int, in id: UUID) { if maps[id]?.loses({ $0.turnParallel(v) }) == false { change(id) { $0.turnParallel(v) } } }

    func moveUp(_ v: Int, in id: UUID) { if maps[id]?.loses({ $0.moveUp(v) }) == false { change(id) { $0.moveUp(v) } } }

    /// The version goes, what was planned for it becomes ideas. Not while a chat works on it, and not the only one: then nothing would be an idea.
    func toIdeas(_ v: Int, in id: UUID) {
        change(id) { m in
            guard m.keeps(v) == nil else { return }
            for k in m.items.indices where m.items[k].version == v { m.items[k].version = nil }
            m.versions.removeAll { $0.id == v }
        }
    }

    /// A thought, kept: nothing starts it.
    func idea(_ text: String, in id: UUID) {
        let t = text.trimmed
        guard !t.isEmpty else { return }
        change(id) { m in var i = RoadItem(id: m.next, title: t.clipped(80)); if t.count > 80 { i.why = t }; m.items.append(i); m.next += 1 }
    }

    /// It was started on an item, in any project.
    func started(_ chat: UUID) -> Bool { maps.values.contains { m in m.chats.contains(chat) || m.items.contains { $0.chat == chat } } }

    /// The item a chat works on, itself or through the chat that started it, and until you write in one of them: it can't change the plan it works from.
    func bound(_ chat: UUID, in id: UUID) -> RoadItem? {
        var at = AppModel.shared.sessions.session(chat), seen: Set<UUID> = []
        while let s = at, seen.insert(s.id).inserted {
            if s.yours { return nil }
            if let i = maps[id]?.items.first(where: { $0.chat == s.id }) { return i }
            // Its item was deleted or planned again, or is another project's.
            if maps.values.contains(where: { $0.chats.contains(s.id) }) { return RoadItem(id: 0, title: "") }
            at = AppModel.shared.sessions.session(s.parentId ?? s.openedBy)
        }
        return nil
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
            var over: [RoadVersion] = []
            let first = m.current?.id
            change(id) { $0.items = followed; over = $0.turn(now: now) }
            for v in over { finished(v, id, next: over.contains { $0.id == first }) }
            goOn(id)
        }
    }

    /// Said once: what people can do now, and what comes next.
    private func finished(_ v: RoadVersion, _ id: UUID, next: Bool) {
        guard let m = maps[id] else { return }
        AppModel.shared.notifyVersion("\(v.short) is finished", [m.sentence(v).nilIfEmpty, next ? m.current.map { "Next: \($0.short)." } : nil].compactMap { $0 }.joined(separator: " "))
    }

    private func stand(_ i: RoadItem, _ now: Date) -> Roadmap.Stand {
        guard let c = i.chat, i.state == .working || i.state == .needsYou else { return .working }
        guard let s = AppModel.shared.sessions.session(c) else { return .gone }
        let busy = AppModel.shared.jobs.atWork(s) || !s.upNext.isEmpty && !s.upNextPaused
        if busy { idleSince[c] = nil }
        if let g = s.goal {
            if g.state == .reached { return .reached(g.word) }
            // With "keeps going by itself" off nothing moves its goal on any more, whatever it says: a chat taken over by hand held a place for hours.
            if busy || g.runs && Goals.on(s) { return .working }
            if !g.runs { return .stuck(g.word.isEmpty ? "Its chat was stopped" : g.word) }
        }
        if busy { return .working }
        // A turn just sent may not show yet.
        let since = idleSince[c] ?? now
        idleSince[c] = since
        return now.timeIntervalSince(since) < 120 ? (i.state == .needsYou ? .stuck(i.word) : .working) : .stuck("Its chat ended without saying that it is done. Look, then mark it done or let it go on")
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
        guard let m = maps[w.id], let i = m[n], !i.closed, !m.isIdea(i) else { return nil }
        if let c = i.chat, AppModel.shared.sessions.session(c) != nil {
            if open { AppModel.shared.selection = .session(c) }
            return c
        }
        let made = hands != nil ? hands?(m, i) : chat(m, i, w)
        guard let made else { return nil }
        change(w.id) { $0.chats = ($0.chats + [made]).suffix(300) }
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
            let was = i.state
            i.state = state
            i.finished = state == .done ? Date() : nil
            if i.state != .planned, was == .needsYou { i.word = "" }        // what its chat was stuck on is no result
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
    first, each small enough for one chat, each with done_when as one sentence that can be checked, and with what has to come before it. \
    Put them into 1 to 6 versions in the order they should be finished, each with a name of 1 to 3 words, a goal I can check by using it, and at most 12 items. First comes what \
    the others wait for. Set parallel only on one that works in other files than the first and waits for nothing in it, on two at most. What no goal needs goes in without a version. \
    What only I can decide goes in needs_user. Change nothing else, and don't start any.
    """
}
