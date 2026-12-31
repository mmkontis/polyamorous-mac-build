import Foundation

// read_roadmap and change_roadmap: a project's roadmap for its agents (Roadmap.swift). The server (CoworkerMCP.swift) reads roadmaps.json itself;
// what it changes goes to the app as a file in roadmap-inbox and is answered in session-replies, so the app stays the only writer.

/// `from`: the chat that asks.
struct RoadmapRequest: Codable { var req = UUID().uuidString; var project: UUID; var change: String; var from: UUID? = nil }

enum RoadmapTools {
    static let names: Set<String> = ["read_roadmap", "change_roadmap"]
    static var inbox: URL { Paths.support.appendingPathComponent("roadmap-inbox", isDirectory: true) }

    private static let fields: JSON = [
        "title": ["type": "string", "description": "Up to 8 plain words"],
        "part": ["type": "string", "description": "The part of the project it belongs to, 1 to 3 words; the same word for all of one part"],
        "why": ["type": "string", "description": "One sentence"],
        "done_when": ["type": "string", "description": "One sentence that can be checked. It becomes the goal of the chat that works on it"],
        "where": ["type": "string", "description": "The main folders or files"],
        "after": ["type": "array", "items": ["type": ["integer", "string"]] as JSON, "description": "What has to be done first: numbers, or exact titles (also of items in this same call)"],
        "size": ["type": "string", "enum": ["S", "M", "L"]],
        "live": ["type": "boolean", "description": "It changes what is live (production, a database in use, DNS). Only one of these runs at a time"],
        "needs_user": ["type": "string", "description": "What only the user can decide or do before it can start. It then waits for them. Empty takes it away"],
        "version": ["type": "string", "description": "The version it belongs to: V2, or its exact name (also of a version in this same call). Leave it out for anything new you came across: on a roadmap with versions it becomes an idea, which nothing starts. \"ideas\" makes a planned item an idea again"],
        "agent": ["type": "string", "description": "A model or CLI for it (sonnet, opus, fable, codex's models). Leave out: picked by the work"],
    ]

    static let tools: [JSON] = [
        ["name": "read_roadmap",
         "description": "A project's roadmap: its goal, its rules, and every item with its number, part, state, what it waits for and what its chat said last. Read it before you plan work in a project, and when the user asks what is next or how far things are.",
         "inputSchema": ["type": "object", "properties": ["project": ["type": "string", "description": "A project's name or folder. Default: this chat's"],
                                                           "all": ["type": "boolean", "description": "Also why, done_when and where of each item. Default false"],
                                                           "version": ["type": "string", "description": "Only this version, or ideas"]] as JSON] as JSON],
        ["name": "change_roadmap",
         "description": """
         Change a project's roadmap, which the user sees as a page in the app and which can start a chat for each item by itself. Add work you found that isn't yours to do now, plan a project, or keep it true. \
         A chat that was started on an item doesn't mark it: the item follows that chat's goal. Set run or start only when the user asked for the work to begin.
         Once a roadmap has versions, items belong to them and each version has a goal. Ideas and work you find then go in without a version: they are kept and nothing starts. When the user mentions something new in passing, add it that way, say in half a line that it is kept, and go on with what you were doing. Without versions every item is work and can start by itself: add only what is to be done, not a passing thought. Put items into versions, or change versions, only when the user asked for a plan or for that.
         """,
         "inputSchema": ["type": "object", "properties": [
            "project": ["type": "string", "description": "A project's name or folder. Default: this chat's"],
            "goal": ["type": "string", "description": "Where the roadmap leads, in one sentence"],
            "rules": ["type": "string", "description": "Told to every chat it starts: how to work in this project (branches, checks, who merges and releases)"],
            "add": ["type": "array", "description": "New items, most important first", "items": ["type": "object", "properties": fields.merging(["done": ["type": "boolean", "description": "It is done already"]]) { a, _ in a }, "required": ["title", "done_when"]] as JSON] as JSON,
            "change": ["type": "array", "description": "Items by number, each with only what changes", "items": ["type": "object", "properties": fields.merging([
                "id": ["type": "integer"], "state": ["type": "string", "enum": ["planned", "done", "dropped"]], "note": ["type": "string", "description": "How far it is, or how it was checked"],
            ]) { a, _ in a }, "required": ["id"]] as JSON] as JSON,
            "versions": ["type": "array", "description": "New versions, or changes to one with its id. A new one needs name, goal and items", "items": ["type": "object", "properties": [
                "id": ["type": "integer", "description": "A version that is there. Leave out for a new one"],
                "name": ["type": "string", "description": "1 to 3 plain words"],
                "goal": ["type": "string", "description": "One sentence a person can check by using it. True once the version is finished"],
                "parallel": ["type": "boolean", "description": "Runs beside the first version, like a branch. Only when it works in other files and waits for nothing in it. At most two"],
                "before": ["type": "string", "description": "The version it comes before. Default for a new one: last"],
                "items": ["type": "array", "items": ["type": "integer"], "description": "Items that move into it"],
                "drop": ["type": "boolean", "description": "Takes the version away. Its planned items become ideas"],
            ] as JSON] as JSON] as JSON,
            "order": ["type": "array", "items": ["type": "integer"], "description": "Numbers in their new order; the rest follow as they are"],
            "start": ["type": "array", "items": ["type": "integer"], "description": "Items to start now, each in a chat of its own"],
            "run": ["type": "boolean", "description": "Start the next items by itself as room comes free"],
            "at_once": ["type": "integer", "minimum": 1, "maximum": Roadmap.most, "description": "How many at the same time. Default 3"],
         ] as JSON] as JSON],
    ]

    // MARK: the change itself

    /// What a change makes of a roadmap, what to say about it and which to start. All of it or nothing: with a mistake in it the roadmap stays as it was.
    /// `by`: the item the asking chat works on. Such a chat can add ideas, and say how far it is.
    static func apply(_ a: JSON, to old: Roadmap, by me: RoadItem? = nil) -> (map: Roadmap, said: String, start: [Int], failed: Bool) {
        var m = old, said: [String] = []
        func no(_ why: String) -> (Roadmap, String, [Int], Bool) { (old, why + " Nothing was changed.", [], true) }
        // What is sent as null isn't there.
        func list(_ k: String) -> [JSON] { (a.a(k) ?? []).compactMap { ($0 as? JSON)?.filter { !($0.value is NSNull) } } }
        func number(_ x: Any?) -> Int? { (x as? NSNumber)?.intValue ?? (x as? String).flatMap { s in Int(s.trimmed.drop { "#vV".contains($0) }) } }
        var named: [Int: Int] = [:]
        func numbers(_ k: String) -> [Int] { (a.a(k) ?? []).compactMap { ($0 as? NSNumber)?.intValue ?? ($0 as? String).flatMap { Int($0.replacingOccurrences(of: "#", with: "")) } } }
        /// What was said for a version: its number, nil for the ideas, or nothing that is there.
        enum Which { case one(Int), ideas, none }
        func which(_ x: Any?) -> Which {
            let w = "\(x ?? "")".trimmed, l = w.lowercased()
            if l.isEmpty || l == "ideas" { return .ideas }
            if let n = Int(l.hasPrefix("v") ? String(l.dropFirst()) : l) { return m.version(n) == nil ? .none : .one(n) }
            // A name longer than one may be is kept cut off.
            if let v = m.versions.first(where: { [l, w.clipped(24).lowercased()].contains($0.name.lowercased()) || $0.short.lowercased() == l }) { return .one(v.id) }
            return .none
        }
        func missing(_ x: Any?) -> String { "There is no version “\(x ?? "")”." + (m.versions.isEmpty ? " There are none yet." : " There are: " + m.versions.map(\.short).joined(separator: ", ") + ".") }
        // A chat whose own item is gone, or in another project: ideas only.
        let whose = me.map { $0.id == 0 ? "The item this chat worked on isn't here." : "This chat works on #\($0.id)." } ?? ""
        if let me, old.versions.isEmpty {
            // The first versions would turn everything else into ideas.
            guard a["versions"] == nil else { return no(whose + " Whether there are versions is the user's.") }
            _ = me
        } else if let me {
            // The first and the second check of a version may say what it still lacks.
            let checks = m.version(me.version)?.checks ?? [], opens = checks.firstIndex(of: me.id).map { $0 < Roadmap.mostChecks - 1 } ?? false
            let mine = { (x: Any?) -> Bool in if case .one(let v) = which(x) { return opens && v == me.version }; if case .ideas = which(x) { return true }; return false }
            guard Set(a.keys).isSubset(of: ["add", "change", "project"]), list("add").allSatisfy({ $0.b("done") != true && mine($0["version"]) }),
                  list("change").allSatisfy({ me.id != 0 && Set($0.keys).isSubset(of: ["id", "note", "where"]) }) else {
                return no(whose + (me.id == 0 ? " It can add ideas. The rest is the user's." : " It can add ideas and change note or where. The rest is the user's."))
            }
        }
        if let g = a.s("goal") { m.goal = g.trimmed; said.append("The goal is set.") }
        if let r = a.s("rules") { m.rules = r.trimmed; said.append("The rules are set.") }

        // The versions first, so that items of the same call can name them.
        var fresh: [Int] = []
        for (at, o) in list("versions").enumerated() {
            let name = o.s("name")?.trimmed.clipped(24), goal = o.s("goal")?.trimmed, id = number(o["id"])
            if let name, name.lowercased() == "ideas" { return no("Ideas need no version: leave version out.") }
            if let name, name.range(of: #"^[vV]?\d+$"#, options: .regularExpression) != nil { return no("“\(name)” is no name: say in 1 to 3 words what the version is about.") }
            if let name, let twin = m.versions.first(where: { $0.name.lowercased() == name.lowercased() && $0.id != id }) { return no("“\(name)” is there already: V\(twin.id).") }
            if let given = o["id"] {
                guard let n = id, let k = m.versions.firstIndex(where: { $0.id == n }) else { return no(missing(given)) }
                if let name, !name.isEmpty { m.versions[k].name = name }
                if let goal, !goal.isEmpty { m.versions[k].goal = goal }
                if let p = o.b("parallel") { m.versions[k].parallel = p }
                if o.b("drop") != true { said.append("V\(n) is changed.") }
            } else {
                guard let name, let goal, !name.isEmpty, !goal.isEmpty else { return no("A new version needs a name and a goal.") }
                let v = RoadVersion(id: m.nextVersion, name: name, goal: goal, parallel: o.b("parallel") == true)
                m.versions.append(v)
                m.nextVersion += 1
                fresh.append(v.id)
                said.append("\(v.short) is new.")
            }
            named[at] = id ?? fresh.last
        }

        var waits: [(Int, [Any])] = []
        /// Into a version or out of it, as far as that goes.
        func put(_ i: inout RoadItem, _ to: Which, _ x: Any?) -> String? {
            if m.isCheck(i), let v = i.version {
                if case .one(v) = to { return nil }
                return "#\(i.id) checks V\(v) as a whole and stays in it."
            }
            switch to {
            case .none: return missing(x)
            case .ideas:
                guard i.version != nil else { return nil }
                guard i.state == .planned else { return "#\(i.id) is \(i.closed ? "closed" : "being worked on")." }
                i.version = nil
            case .one(let v):
                guard i.version != v else { return nil }
                if !i.closed, m.version(v)?.finished != nil { return "V\(v) is finished. Use a later version, or leave version out." }
                i.version = v
            }
            return nil
        }
        func fill(_ i: inout RoadItem, _ o: JSON) -> String? {
            if let t = o.s("title")?.trimmed { guard !t.isEmpty else { return "An item needs a title." }; i.title = t.clipped(120) }
            if let v = o.s("part") { i.part = v.trimmed.clipped(30) }
            if let v = o.s("why") { i.why = v.trimmed }
            if let v = o.s("done_when") { i.doneWhen = v.trimmed }
            if let v = o.s("where") { i.place = v.trimmed }
            if let v = o.s("size")?.uppercased() { guard ["S", "M", "L"].contains(v) else { return "size is S, M or L." }; i.size = v }
            if let v = o.b("live") { i.live = v }
            if let v = o.s("needs_user") { i.ask = v.trimmed.nilIfEmpty }
            if let v = o.s("agent") { i.agent = v.trimmed.nilIfEmpty }
            if let v = o.s("note") { i.word = v.trimmed }
            if let v = o.a("after") { waits.append((i.id, v)) }
            if let v = o["version"], "\(v)".trimmed != "" { return put(&i, which(v), v) }
            return nil
        }

        var added: [Int] = []
        for o in list("add") {
            var i = RoadItem(id: m.next, title: "")
            if let e = fill(&i, o) { return no(e) }
            guard !i.title.isEmpty else { return no("An item needs a title.") }
            if let twin = m.items.first(where: { !$0.closed && $0.title.lowercased() == i.title.lowercased() }) { return no("“\(i.title)” is there already: #\(twin.id).") }
            if o.b("done") == true { (i.state, i.finished) = (.done, Date()) }
            if let me, me.id != 0, !old.versions.isEmpty { i.why = [i.why, "Found in #\(me.id)."].filter { !$0.isEmpty }.joined(separator: " ") }
            m.items.append(i)
            m.next += 1
            added.append(i.id)
        }
        var changed: [Int] = []
        for o in list("change") {
            guard let n = (o["id"] as? NSNumber)?.intValue, let k = m.items.firstIndex(where: { $0.id == n }) else { return no("There is no item \(o["id"].map { "#\($0)" } ?? "without its id").") }
            var i = m.items[k]      // on its own: filling it reads the versions
            if let e = fill(&i, o) { return no(e) }
            m.items[k] = i
            if let s = o.s("state") {
                switch s {
                case "done": (m.items[k].state, m.items[k].finished) = (.done, Date())
                case "dropped": m.items[k].state = .dropped
                case "planned":
                    guard m.items[k].state != .working else { return no("#\(n) is being worked on.") }
                    (m.items[k].state, m.items[k].chat, m.items[k].started, m.items[k].finished) = (.planned, nil, nil, nil)
                default: return no("state is planned, done or dropped: the others follow the item's chat.")
                }
            }
            changed.append(n)
        }
        for (at, o) in list("versions").enumerated() {
            guard let v = named[at] else { continue }
            for x in o.a("items") ?? [] {
                guard let n = number(x), let k = m.items.firstIndex(where: { $0.id == n }) else { return no("There is no item \(x).") }
                var i = m.items[k]
                if let e = put(&i, .one(v), nil) { return no(e) }
                m.items[k] = i
            }
            if let b = o["before"], "\(b)".trimmed != "" {
                guard case .one(let w) = which(b) else { return no(missing(b)) }
                if w != v, let from = m.versions.firstIndex(where: { $0.id == v }) {
                    let moving = m.versions.remove(at: from)
                    m.versions.insert(moving, at: m.versions.firstIndex { $0.id == w } ?? m.versions.count)
                }
            }
            if o.b("drop") == true {
                guard !m.items.contains(where: { $0.version == v && ($0.state == .working || $0.state == .needsYou) }) else { return no("Something in V\(v) is being worked on.") }
                for k in m.items.indices where m.items[k].version == v { m.items[k].version = nil }
                m.versions.removeAll { $0.id == v }
                if m.versions.isEmpty { m.runs = false }
                said.append("V\(v) is gone, and what was planned for it is among the ideas.")
            }
        }
        // Once all are there, so items of one call can name each other.
        for (n, l) in waits {
            var out: [Int] = []
            for x in l {
                let word = "\(x)".trimmed, number = (x as? NSNumber)?.intValue ?? Int(word.replacingOccurrences(of: "#", with: ""))
                guard let hit = number.flatMap({ m[$0] }) ?? m.items.last(where: { $0.title.lowercased() == word.lowercased() }) else { return no("“\(word)”, which “\(m[n]?.title ?? "")” comes after, isn't on the roadmap.") }
                if hit.id != n, !out.contains(hit.id) { out.append(hit.id) }
            }
            if let k = m.items.firstIndex(where: { $0.id == n }) { m.items[k].after = out }
        }
        if let n = waits.map(\.0).first(where: { m.circle(from: $0) }) { return no("#\(n) “\(m[n]?.title ?? "")” would wait for itself.") }
        for v in fresh where !m.items.contains(where: { $0.version == v && $0.state != .dropped }) { return no("\(m.version(v)?.short ?? "V\(v)") has no items.") }
        let there = m.versions
        let moved = m.settle()
        if let me, !old.versions.isEmpty, let x = moved.first(where: { !added.contains($0.item) }) { return no(whose + " It can't bring #\(x.item) into V\(x.to): that is the user's.") }
        for x in moved { said.append("#\(x.item) came along into V\(x.to), because #\(x.for) waits for it.") }
        for v in there where v.finished == nil && m.version(v.id).map(m.bare) == true && old.version(v.id).map(old.bare) != true { said.append("\(v.short) has nothing in it any more: it waits at the end.") }
        for v in m.left {
            let open = m.items.filter { $0.version == v.id && !$0.closed && !v.checks.contains($0.id) }.count, was = old.items.filter { $0.version == v.id && !$0.closed && !v.checks.contains($0.id) }.count
            if open > Roadmap.mostOpen, open > was { return no("\(v.short) would have \(open) open items. The most is \(Roadmap.mostOpen): use a later version, or leave version out.") }
        }
        let beside = { (r: Roadmap) in r.left.dropFirst().filter(\.parallel).count }
        if beside(m) > Roadmap.mostParallel, beside(m) > beside(old) { return no("Two run in parallel already.") }
        if old.versions.isEmpty, !m.versions.isEmpty, !m.ideas.isEmpty { said.append("In no version, so ideas now: " + m.ideas.map { "#\($0.id)" }.joined(separator: ", ") + ".") }
        let order = numbers("order")
        if !order.isEmpty {
            let place = Dictionary(order.enumerated().map { ($1, $0) }) { a, _ in a }
            m.items = m.items.enumerated().sorted { (place[$0.element.id] ?? 10_000 + $0.offset) < (place[$1.element.id] ?? 10_000 + $1.offset) }.map(\.element)
            said.append("Put in order.")
        }
        if let n = (a["at_once"] as? NSNumber)?.intValue { m.atOnce = min(max(n, 1), Roadmap.most) }
        if let r = a.b("run") { m.runs = r; said.append(r ? "It starts the next items by itself, \(m.atOnce) at once." : "It starts nothing by itself.") }
        let start = numbers("start")
        for n in start {
            guard let i = m[n] else { return no("There is no item #\(n).") }
            guard !i.closed else { return no("#\(n) is closed.") }
            guard !m.isIdea(i) else { return no("#\(n) is an idea. Give it a version first.") }
            let w = m.waitsFor(i)
            guard w.isEmpty else { return no("#\(n) waits for " + w.map { "#\($0)" }.joined(separator: ", ") + ".") }
        }
        let (thoughts, work) = (added.compactMap { m[$0] }.filter(m.isIdea), added.compactMap { m[$0] }.filter { !m.isIdea($0) })
        if !thoughts.isEmpty { said.insert("Added " + thoughts.map { "#\($0.id) \($0.title)" }.joined(separator: "; ") + " to Ideas.", at: 0) }
        if m.versions.isEmpty, m.runs, work.contains(where: { !$0.closed }) { said.append("There are no versions, so what is new starts by itself as room comes free.") }
        if !work.isEmpty { said.insert("Added " + work.map { "#\($0.id) \($0.title)" + ($0.version.map { v in " to V\(v)" } ?? "") }.joined(separator: "; ") + ".", at: 0) }
        if !changed.isEmpty { said.append("Changed " + changed.map { "#\($0)" }.joined(separator: ", ") + ".") }
        if !start.isEmpty { said.append("Started " + start.map { "#\($0)" }.joined(separator: ", ") + ", each in a chat of its own.") }
        if said.isEmpty, m == old { return no("There was nothing to change in it.") }
        return (m, said.isEmpty ? "Changed." : said.joined(separator: " "), start, false)
    }

    static func describe(_ m: Roadmap, name: String, all: Bool, only: String? = nil) -> String {
        var out = ["Roadmap of \(name): \(m.finished) of \(m.counted) done, \(m.working.count) at work. " + (m.runs ? "The next items start by themselves, \(m.atOnce) at once." : "Nothing starts by itself.")]
        if !m.goal.isEmpty { out.append("Goal: " + m.goal) }
        if !m.rules.isEmpty { out.append("Rules: " + m.rules) }
        func item(_ i: RoadItem, short: Bool = false) {
            let w = m.waitsFor(i)
            var l = "- #\(i.id) \(i.title)"
            if !short { l += (i.part.isEmpty ? "" : " [\(i.part)]") + " \(i.size)" + (i.live ? ", live" : "") }
            if !w.isEmpty { l += ", after " + w.map { "#\($0)" }.joined(separator: ", ") }
            if !short {
                if let a = i.ask { l += ", needs the user: " + a }
                if !i.word.isEmpty { l += ": " + i.word.replacingOccurrences(of: "\n", with: " ").clipped(all ? 600 : 160) }
                if let c = i.chat { l += " (chat \(c.uuidString))" }
            }
            out.append(l)
            if all { for (k, v) in [("why", i.why), ("done when", i.doneWhen), ("where", i.place)] where !v.isEmpty { out.append("  \(k): \(v)") } }
        }
        func groups(_ v: Int?) { for (g, list) in m.groups(version: v) { out.append((v == nil ? "\n" : "") + g.rawValue); for i in list { item(i) } } }
        guard !m.versions.isEmpty else {
            groups(nil)
            if m.items.filter({ !$0.closed }).count > Roadmap.mostOpen { out.append("\nIt has no versions yet. When the user asks for a plan here, sort the items into versions, each with a goal.") }
            return out.joined(separator: "\n")
        }
        let wish = only?.trimmed.lowercased() ?? "", now = Set(m.atWork.map(\.id))
        func asked(_ v: RoadVersion) -> Bool { wish.isEmpty || [v.name, v.short, "V\(v.id)", "\(v.id)"].contains { $0.lowercased() == wish } }
        for v in m.left where asked(v) {
            let n = m.count(v), full = all || !wish.isEmpty || now.contains(v.id)
            out.append("\n\(v.short), " + (v.id == m.current?.id ? "at work" : now.contains(v.id) ? "at work in parallel" : "waits its turn") + ", \(n.done) of \(n.all) done. Finished when: \(v.goal)")
            if full { groups(v.id) } else { for i in m.items where i.version == v.id && !i.closed { item(i, short: i.state == .planned) } }
        }
        let over = m.versions.filter { $0.finished != nil && asked($0) }
        if !over.isEmpty { out.append("\nFinished: " + over.map { $0.short + (m.sentence($0).isEmpty ? "" : ": " + m.sentence($0)) }.joined(separator: "; ")); if !wish.isEmpty { over.forEach { groups($0.id) } } }
        if !m.ideas.isEmpty, wish.isEmpty || wish == "ideas" {
            if all || wish == "ideas" { out.append("\nIdeas, nothing starts them"); for i in m.ideas { item(i) } }
            else { out.append("\nIdeas, nothing starts them: " + m.ideas.map { "#\($0.id) \($0.title)" }.joined(separator: "; ")) }
        }
        return out.joined(separator: "\n")
    }

    // MARK: in the server

    static func call(_ tool: String, _ a: JSON, _ w: Workspace) -> (String, Bool) {
        let d = try? Data(contentsOf: Paths.support.appendingPathComponent("roadmaps.json"))
        let m = d.flatMap { try? JSONDecoder.iso.decode([Roadmap].self, from: $0) }?.first { $0.id == w.id }
        if tool == "read_roadmap" { return m.map { (describe($0, name: w.name, all: a.b("all") == true, only: a.s("version")), false) } ?? ("\(w.name) has no roadmap yet. change_roadmap makes one.", false) }
        // Mistakes are said at once, by the same rules the app goes by.
        let try1 = apply(a, to: m ?? Roadmap(id: w.id))
        if try1.failed { return (try1.said, true) }
        var c = a
        c["project"] = nil
        let r = RoadmapRequest(project: w.id, change: JSONText.encode(c), from: ProcessInfo.processInfo.environment["COWORKER_SESSION"].flatMap(UUID.init(uuidString:)))
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder.iso.encode(r),
              (try? data.write(to: inbox.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000))-\(r.req.prefix(8)).json"), options: .atomic)) != nil else { return ("Could not save the change.", true) }
        let back = replies.appendingPathComponent(r.req + ".json"), end = Date().addingTimeInterval(8)
        while Date() < end {
            if let d = try? Data(contentsOf: back), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: String] {
                try? FileManager.default.removeItem(at: back)
                return ("\(w.name): " + (o["said"] ?? ""), o["failed"] != nil)
            }
            usleep(100_000)
        }
        return ("Handed to the app, which hasn't answered yet (is it busy, or closed?). Look with read_roadmap.", false)
    }

    private static var replies: URL { Paths.support.appendingPathComponent("session-replies", isDirectory: true) }

    // MARK: in the app

    @MainActor private static var source: DispatchSourceFileSystemObject?

    @MainActor static func watch(_ store: RoadmapStore) {
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        take(store)
        let fd = open(inbox.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        src.setEventHandler { MainActor.assumeIsolated { take(store) } }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    @MainActor static func take(_ store: RoadmapStore) {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: inbox.path)) ?? []).filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.sorted()
        for n in names {
            let u = inbox.appendingPathComponent(n)
            defer { try? FileManager.default.removeItem(at: u) }
            guard let d = try? Data(contentsOf: u), let r = try? JSONDecoder.iso.decode(RoadmapRequest.self, from: d), let a = JSONText.decode(r.change) else { continue }
            let made = apply(a, to: store.maps[r.project] ?? Roadmap(id: r.project), by: r.from.flatMap { store.bound($0, in: r.project) })
            if !made.failed {
                store.change(r.project) { $0 = made.map }
                if let w = AppModel.shared.workspaces.workspaces.first(where: { $0.id == r.project }) { for n in made.start { store.start(n, in: w) } }
            }
            try? FileManager.default.createDirectory(at: replies, withIntermediateDirectories: true)
            var o = ["said": made.said]
            if made.failed { o["failed"] = "1" }
            if let d = try? JSONSerialization.data(withJSONObject: o) { try? d.write(to: replies.appendingPathComponent(r.req + ".json"), options: .atomic) }
        }
    }
}
