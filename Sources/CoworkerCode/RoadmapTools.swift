import Foundation

// read_roadmap and change_roadmap: a project's roadmap for its agents (Roadmap.swift). The server (CoworkerMCP.swift) reads roadmaps.json itself;
// what it changes goes to the app as a file in roadmap-inbox and is answered in session-replies, so the app stays the only writer.

struct RoadmapRequest: Codable { var req = UUID().uuidString; var project: UUID; var change: String }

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
        "agent": ["type": "string", "description": "A model or CLI for it (sonnet, opus, fable, codex's models). Leave out: picked by the work"],
    ]

    static let tools: [JSON] = [
        ["name": "read_roadmap",
         "description": "A project's roadmap: its goal, its rules, and every item with its number, part, state, what it waits for and what its chat said last. Read it before you plan work in a project, and when the user asks what is next or how far things are.",
         "inputSchema": ["type": "object", "properties": ["project": ["type": "string", "description": "A project's name or folder. Default: this chat's"],
                                                           "all": ["type": "boolean", "description": "Also why, done_when and where of each item. Default false"]] as JSON] as JSON],
        ["name": "change_roadmap",
         "description": """
         Change a project's roadmap, which the user sees as a page in the app and which can start a chat for each item by itself. Add work you found that isn't yours to do now, plan a project, or keep it true. \
         A chat that was started on an item doesn't mark it: the item follows that chat's goal. Set run or start only when the user asked for the work to begin.
         """,
         "inputSchema": ["type": "object", "properties": [
            "project": ["type": "string", "description": "A project's name or folder. Default: this chat's"],
            "goal": ["type": "string", "description": "Where the roadmap leads, in one sentence"],
            "rules": ["type": "string", "description": "Told to every chat it starts: how to work in this project (branches, checks, who merges and releases)"],
            "add": ["type": "array", "description": "New items, most important first", "items": ["type": "object", "properties": fields.merging(["done": ["type": "boolean", "description": "It is done already"]]) { a, _ in a }, "required": ["title", "done_when"]] as JSON] as JSON,
            "change": ["type": "array", "description": "Items by number, each with only what changes", "items": ["type": "object", "properties": fields.merging([
                "id": ["type": "integer"], "state": ["type": "string", "enum": ["planned", "done", "dropped"]], "note": ["type": "string", "description": "How far it is, or how it was checked"],
            ]) { a, _ in a }, "required": ["id"]] as JSON] as JSON,
            "order": ["type": "array", "items": ["type": "integer"], "description": "Numbers in their new order; the rest follow as they are"],
            "start": ["type": "array", "items": ["type": "integer"], "description": "Items to start now, each in a chat of its own"],
            "run": ["type": "boolean", "description": "Start the next items by itself as room comes free"],
            "at_once": ["type": "integer", "minimum": 1, "maximum": Roadmap.most, "description": "How many at the same time. Default 3"],
         ] as JSON] as JSON],
    ]

    // MARK: the change itself

    /// What a change makes of a roadmap, what to say about it and which to start. All of it or nothing: with a mistake in it the roadmap stays as it was.
    static func apply(_ a: JSON, to old: Roadmap) -> (map: Roadmap, said: String, start: [Int], failed: Bool) {
        var m = old, said: [String] = []
        func no(_ why: String) -> (Roadmap, String, [Int], Bool) { (old, why + " Nothing was changed.", [], true) }
        func list(_ k: String) -> [JSON] { (a.a(k) ?? []).compactMap { $0 as? JSON } }
        func numbers(_ k: String) -> [Int] { (a.a(k) ?? []).compactMap { ($0 as? NSNumber)?.intValue ?? ($0 as? String).flatMap { Int($0.replacingOccurrences(of: "#", with: "")) } } }
        if let g = a.s("goal") { m.goal = g.trimmed; said.append("The goal is set.") }
        if let r = a.s("rules") { m.rules = r.trimmed; said.append("The rules are set.") }

        var waits: [(Int, [Any])] = []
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
            return nil
        }

        var added: [Int] = []
        for o in list("add") {
            var i = RoadItem(id: m.next, title: "")
            if let e = fill(&i, o) { return no(e) }
            guard !i.title.isEmpty else { return no("An item needs a title.") }
            if let twin = m.items.first(where: { !$0.closed && $0.title.lowercased() == i.title.lowercased() }) { return no("“\(i.title)” is there already: #\(twin.id).") }
            if o.b("done") == true { (i.state, i.finished) = (.done, Date()) }
            m.items.append(i)
            m.next += 1
            added.append(i.id)
        }
        var changed: [Int] = []
        for o in list("change") {
            guard let n = (o["id"] as? NSNumber)?.intValue, let k = m.items.firstIndex(where: { $0.id == n }) else { return no("There is no item \(o["id"].map { "#\($0)" } ?? "without its id").") }
            if let e = fill(&m.items[k], o) { return no(e) }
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
            let w = m.waitsFor(i)
            guard w.isEmpty else { return no("#\(n) waits for " + w.map { "#\($0)" }.joined(separator: ", ") + ".") }
        }
        if !added.isEmpty { said.insert("Added " + added.compactMap { n in m[n].map { "#\(n) \($0.title)" } }.joined(separator: "; ") + ".", at: 0) }
        if !changed.isEmpty { said.append("Changed " + changed.map { "#\($0)" }.joined(separator: ", ") + ".") }
        if !start.isEmpty { said.append("Started " + start.map { "#\($0)" }.joined(separator: ", ") + ", each in a chat of its own.") }
        if said.isEmpty, m == old { return no("There was nothing to change in it.") }
        return (m, said.isEmpty ? "Changed." : said.joined(separator: " "), start, false)
    }

    static func describe(_ m: Roadmap, name: String, all: Bool) -> String {
        var out = ["Roadmap of \(name): \(m.finished) of \(m.counted) done, \(m.working.count) at work. " + (m.runs ? "The next items start by themselves, \(m.atOnce) at once." : "Nothing starts by itself.")]
        if !m.goal.isEmpty { out.append("Goal: " + m.goal) }
        if !m.rules.isEmpty { out.append("Rules: " + m.rules) }
        for (g, list) in m.groups() {
            out.append("\n" + g.rawValue)
            for i in list {
                let w = m.waitsFor(i)
                var l = "- #\(i.id) \(i.title)" + (i.part.isEmpty ? "" : " [\(i.part)]") + " \(i.size)" + (i.live ? ", live" : "")
                if !w.isEmpty { l += ", after " + w.map { "#\($0)" }.joined(separator: ", ") }
                if let a = i.ask { l += ", needs the user: " + a }
                if !i.word.isEmpty { l += ": " + i.word.replacingOccurrences(of: "\n", with: " ").clipped(all ? 600 : 160) }
                if let c = i.chat { l += " (chat \(c.uuidString))" }
                out.append(l)
                if all { for (k, v) in [("why", i.why), ("done when", i.doneWhen), ("where", i.place)] where !v.isEmpty { out.append("  \(k): \(v)") } }
            }
        }
        return out.joined(separator: "\n")
    }

    // MARK: in the server

    static func call(_ tool: String, _ a: JSON, _ w: Workspace) -> (String, Bool) {
        let d = try? Data(contentsOf: Paths.support.appendingPathComponent("roadmaps.json"))
        let m = d.flatMap { try? JSONDecoder.iso.decode([Roadmap].self, from: $0) }?.first { $0.id == w.id }
        if tool == "read_roadmap" { return m.map { (describe($0, name: w.name, all: a.b("all") == true), false) } ?? ("\(w.name) has no roadmap yet. change_roadmap makes one.", false) }
        // Mistakes are said at once, by the same rules the app goes by.
        let try1 = apply(a, to: m ?? Roadmap(id: w.id))
        if try1.failed { return (try1.said, true) }
        var c = a
        c["project"] = nil
        let r = RoadmapRequest(project: w.id, change: JSONText.encode(c))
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
            let made = apply(a, to: store.maps[r.project] ?? Roadmap(id: r.project))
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
