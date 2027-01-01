import AppKit

/// Checks of the roadmap's versions, parallel versions and ideas (Roadmap.swift, RoadmapTools.swift), with --units. No agent is started.
@MainActor
enum RoadmapVersionTests {
    typealias Check = (String, Bool, String) -> Void

    static func unitChecks(_ check: Check) {
        startChecks(check)
        orderChecks(check)
        turnChecks(check)
        toolChecks(check)
        briefChecks(check)
        if Lifecycle.ownsData { storeChecks(check) }
    }

    private static func item(_ n: Int, _ v: Int?, after: [Int] = [], _ f: (inout RoadItem) -> Void = { _ in }) -> RoadItem { var i = RoadItem(id: n, title: "Item \(n)"); (i.version, i.after) = (v, after); f(&i); return i }
    /// Versions as "1", "2p" (in parallel).
    private static func map(_ versions: [String], _ items: [RoadItem], atOnce: Int = 3, runs: Bool = true) -> Roadmap {
        var m = Roadmap(id: UUID())
        m.versions = versions.map { s in RoadVersion(id: Int(s.filter(\.isNumber))!, name: "N" + s.filter(\.isNumber), goal: "G" + s.filter(\.isNumber), parallel: s.hasSuffix("p")) }
        (m.items, m.runs, m.atOnce, m.next, m.nextVersion) = (items, runs, atOnce, (items.map(\.id).max() ?? 0) + 1, versions.count + 1)
        return m
    }
    private static func ids(_ l: [RoadItem]) -> [Int] { l.map(\.id) }

    private static func startChecks(_ check: Check) {
        let old = #"{"id":"\#(UUID().uuidString)","runs":true,"items":[{"id":1,"title":"A"},{"id":2,"title":"B","after":[1]},{"id":3,"title":"C"}]}"#
        let o = try? JSONDecoder.iso.decode(Roadmap.self, from: Data(old.utf8))
        check("versions: a roadmap from before them has none and starts what it did", o?.versions.isEmpty == true && ids(o?.toStart() ?? []) == [1, 3] && o?.counted == 3 && o?.ideas.isEmpty == true && o?.line.title == "Roadmap", "\(String(describing: o))")
        let strange = try? JSONDecoder.iso.decode(Roadmap.self, from: Data(#"{"id":"\#(UUID().uuidString)","versions":[{"id":4,"name":"X","new":1}],"nextVersion":2,"items":[{"id":1,"title":"A","version":9},{"id":2,"title":"B","version":4}]}"#.utf8))
        check("versions: an item of one that isn't there is an idea, and no number comes twice", strange?.items.map(\.version) == [nil, 4] && strange?.nextVersion == 5, "\(String(describing: strange))")

        let line = map(["1", "2"], [item(9, 2), item(1, 1), item(2, 1), item(3, 1), item(4, 1)])
        check("versions: only the first one is worked on, whatever stands first in the list", ids(line.toStart()) == [1, 2, 3], "\(ids(line.toStart()))")
        let beside = map(["1", "2p"], [item(1, 1), item(2, 1), item(3, 1), item(8, 2), item(9, 2)])
        check("versions: one in parallel gets a place beside it", Set(ids(beside.toStart())) == [1, 2, 8] && ids(map(["1", "2p"], beside.items, atOnce: 1).toStart()) == [1], "\(ids(beside.toStart()))")
        let many = map(["1", "2p", "3p", "4p"], [item(1, 1), item(2, 2), item(3, 3), item(4, 4)], atOnce: 6)
        check("versions: two in parallel at most", many.atWork.map(\.id) == [1, 2, 3] && Set(ids(many.toStart())) == [1, 2, 3], "\(ids(many.toStart()))")
        let live = map(["1", "2p"], [item(1, 1) { $0.live = true }, item(2, 2) { $0.live = true }, item(3, 2)])
        check("versions: one change of what is live at a time, over all of them", Set(ids(live.toStart())) == [1, 3], "\(ids(live.toStart()))")

        var stuck = map(["1", "2"], [item(1, 1) { $0.ask = "Which plan?" }, item(2, 2), item(3, 2) { $0.ask = "Which day?" }, item(4, 2)], atOnce: 1)
        check("versions: when all of the first waits for you, the next lends an item, and asks you nothing yet", ids(stuck.toStart()) == [2] && stuck.group(stuck[3]!) == .later && stuck.group(stuck[1]!) == .you && stuck.needsYou == 1, "\(ids(stuck.toStart()))")
        stuck.items[0].ask = nil
        check("versions: answered, the first goes on", ids(stuck.toStart()) == [1], "\(ids(stuck.toStart()))")

        let ideas = map(["1"], [item(1, 1), item(2, nil), item(3, nil) { $0.state = .done }])
        check("ideas: nothing starts one, and it doesn't count", ids(ideas.toStart()) == [1] && ideas.counted == 2 && ids(ideas.ideas) == [2] && !ideas.free(ideas[2]!) && ideas.group(ideas[2]!) == .later && !ideas.groups().flatMap(\.1).contains { $0.id == 2 }, "\(ideas.counted)")
        check("versions: read back as written", (try? JSONEncoder.iso.encode(beside)).flatMap { try? JSONDecoder.iso.decode(Roadmap.self, from: $0) } == beside, "")
        check("versions: the sidebar says which one you are on", beside.line == ("Roadmap: V1 N1", "0/3"), "\(beside.line)")
    }

    private static func orderChecks(_ check: Check) {
        var m = map(["1", "2", "3p", "4"], [item(1, 1, after: [5, 6]), item(2, 2, after: [7]), item(5, 4), item(6, 3), item(7, nil), item(8, 4, after: [2])])
        let moved = m.settle()
        check("versions: what an item waits for comes along from the ideas or a later one, not from one in parallel", m[5]?.version == 1 && m[6]?.version == 3 && m[7]?.version == 2 && m[8]?.version == 4 && Set(moved.map(\.item)) == [5, 7], "\(moved)")
        var chain = map(["1", "2", "3"], [item(1, 1, after: [2]), item(2, 3, after: [3]), item(3, nil, after: [4]), item(4, 2), item(9, 2), item(10, 3)])
        chain.settle()
        check("versions: and what that one waits for", [2, 3, 4].allSatisfy { chain[$0]?.version == 1 } && chain[9]?.version == 2, "\(chain.items.map(\.version))")
        // By hand: parked is parked.
        var parked = map(["1", "2p"], [item(1, 1, after: [5]), item(2, 1, after: [1]), item(5, 2), item(6, 2), item(7, 1)])
        parked.take(5, to: nil); parked.settle()
        check("versions: what you park stays parked, and what waits for it goes along", [1, 2, 5].allSatisfy { parked[$0]?.version == nil } && parked[7]?.version == 1 && parked[6]?.version == 2, "\(parked.items.map(\.version))")
        let need = map(["1", "2p", "3"], [item(1, 1, after: [5]), item(5, 2), item(6, 3)])
        var asks = map(["1", "2", "3p"], [item(1, 1, after: [2]), item(2, 3, after: [3]), item(3, 2) { $0.ask = "Which?" }])
        asks.settle()
        check("versions: a question the work hangs on is asked, whatever version it stood in", asks[3]?.version == 3 && asks.needsYou == 1 && asks.version(2)?.goal == "G2", "\(asks.items.map(\.version)) \(asks.needsYou)")
        var one = map(["1", "2", "3"], [item(1, 1), item(2, 1), item(3, 2, after: [2]), item(4, 3)])
        one.take(2, to: nil); one.settle()
        check("versions: one that a click leaves with nothing keeps its goal, at the end", one[3]?.version == nil && one.versions.map(\.id) == [1, 3, 2] && one.version(2)?.goal == "G2", "\(one.versions.map(\.id))")
        check("versions: no click takes a version's goal away", need.loses { $0.turnParallel(2) } && !need.loses { $0.turnParallel(3) } && need.keeps(2) == "V1 waits for something in it" && need.keeps(3) == nil && map(["1"], [item(1, 1)]).keeps(1) != nil, "\(need.keeps(2) ?? "-")")
        var checked = map(["1", "2"], [item(1, 1) { $0.state = .done }, item(4, 2), item(9, 1, after: [4])])
        checked.versions[1].checks = [4]; checked.settle()
        check("versions: a check is never pulled into another one", checked[4]?.version == 2, "")
        var gone = map(["1", "2"], [item(1, 1) { $0.state = .dropped }, item(2, 2)])
        gone.settle()
        check("versions: one with only dropped items keeps its goal, and holds nothing up", gone.versions.map(\.id) == [2, 1] && gone.current?.id == 2 && gone.version(1)?.goal == "G1" && ids(gone.toStart()) == [2], "\(gone.versions)")
        var last = map(["1"], [item(1, 1) { $0.state = .dropped }, item(2, nil), item(3, nil)])
        last.settle()
        var none = map(["1"], [item(1, 1) { $0.state = .dropped }])
        none.settle(); none.items.append(item(2, nil)); none.settle()
        check("versions: nor does a thought that comes after it", none.versions.count == 1 && ids(none.ideas) == [2] && none.toStart().isEmpty && none.turn().isEmpty, "\(none.versions)")
        check("versions: with nothing left in the last one, the ideas don't all start", last.versions.count == 1 && last.ideas.count == 2 && last.toStart().isEmpty, "\(last.versions)")
        var work = map(["1", "2"], [item(1, 1), item(2, 2), item(3, nil) { $0.state = .working }])
        work.settle()
        check("versions: work under way without one belongs to the first", work[3]?.version == 1, "")
    }

    private static func turnChecks(_ check: Check) {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        func done(_ i: inout RoadItem, _ at: Double, from: Double? = nil) { (i.state, i.finished) = (.done, t0.addingTimeInterval(at)); if let from { i.started = t0.addingTimeInterval(from) } }
        var m = map(["1", "2"], [item(1, 1) { done(&$0, 10) }, item(2, 1), item(3, 2)])
        check("turn: with something open nothing is over", m.turn(now: t0).isEmpty && m.items.count == 3, "")
        done(&m.items[1], 20)
        check("turn: the last one closed, the version is checked as a whole first", m.turn(now: t0).isEmpty && m[4]?.title == "Check N1 as a whole" && m[4]?.version == 1 && m[4]?.doneWhen.hasSuffix("G1") == true && m.isCheck(m[4]!) && ids(m.toStart()) == [4], "\(m.items)")
        check("turn: once", m.turn(now: t0).isEmpty && m.items.count == 4, "")
        m.items.append(item(5, 1)); m.next = 6
        check("turn: the check waits for what is still open beside it", m.waitsFor(m[4]!) == [5], "")
        m.items[4].after = [4]
        check("turn: but not for what waits for it", m.waitsFor(m[4]!).isEmpty, "")
        m.items += [item(7, 1, after: [5])]
        check("turn: over any number of steps", m.waitsFor(m[4]!).isEmpty && m.waitsFor(m[7]!) == [5], "\(m.waitsFor(m[4]!))")
        m.items.removeLast()
        m.items[4].after = []
        done(&m.items[4], 60, from: 40); done(&m.items[3], 70, from: 50)
        check("turn: something finished while it checked: it is checked again", m.turn(now: t0).isEmpty && m.versions[0].checks == [4, 6], "\(m.versions[0])")
        done(&m.items[5], 90, from: 80); m.items[5].word = "People can sign up."
        let over = m.turn(now: t0)
        check("turn: nothing more found, it is finished, says what it brought, and the next one starts", over.map(\.id) == [1] && m.versions[0].finished != nil && m.sentence(m.versions[0]) == "People can sign up." && m.current?.id == 2 && ids(m.toStart()) == [3], "\(m.versions)")
        check("turn: said once", m.turn(now: t0).isEmpty, "")
        m.items[0].state = .planned
        m.settle()
        check("turn: an item planned again opens it again at its old place", m.current?.id == 1, "")

        var twice = map(["1"], [item(1, 1) { done(&$0, 1) }, item(4, 1), item(6, 1)])
        twice.versions[0].checks = [4, 6]
        check("turn: two checks planned again take turns", twice.waitsFor(twice[4]!).isEmpty && twice.waitsFor(twice[6]!) == [4] && ids(twice.toStart()) == [4], "\(ids(twice.toStart()))")
        var third = map(["1"], [item(1, 1) { done(&$0, 100) }, item(2, 1) { done(&$0, 5, from: 1) }, item(3, 1) { done(&$0, 7, from: 6) }, item(4, 1) { done(&$0, 9, from: 8) }])
        third.versions[0].checks = [2, 3, 4]
        check("turn: three checks at most", third.turn(now: t0).map(\.id) == [1] && third.items.count == 4, "")
        var off = map(["1"], [item(1, 1) { done(&$0, 1) }], runs: false)
        _ = off.turn(now: t0)
        check("turn: with Runs by itself off it is added and doesn't start", off.items.count == 2 && off.toStart().isEmpty, "")
    }

    private static func toolChecks(_ check: Check) {
        var m = Roadmap(id: UUID())
        (m.items, m.next) = ([item(1, nil), item(2, nil, after: [3]), item(3, nil), item(4, nil)], 5)
        func on(_ a: JSON, _ to: Roadmap, by: RoadItem? = nil) -> (map: Roadmap, said: String, start: [Int], failed: Bool) { RoadmapTools.apply(a, to: to, by: by) }
        let s = on(["versions": [["name": "Back online", "goal": "People sign in", "items": [1, 2]], ["name": "Avatars", "goal": "They sell", "parallel": true]], "add": [["title": "New one", "done_when": "x", "version": "avatars"], ["title": "A thought", "done_when": "y"]]], m)
        check("version tool: a plan in one call, its items by number or by name", !s.failed && s.map.versions.map(\.short) == ["V1 Back online", "V2 Avatars"] && s.map[5]?.version == 2 && s.map[1]?.version == 1 && s.map.versions[1].parallel, s.said)
        check("version tool: it says what came along and what is an idea now", s.map[3]?.version == 1 && s.said.contains("#3 came along into V1, because #2 waits for it") && s.said.contains("In no version, so ideas now: #4, #6") && s.said.contains("A thought to Ideas"), s.said)
        let p = s.map
        func no(_ a: JSON, _ word: String) -> Bool { let r = on(a, p); return r.failed && r.map == p && r.said.contains(word) && r.said.hasSuffix("Nothing was changed.") }
        check("version tool: V2, v2, 2 and the name mean the same", ["V2", "v2", "2", "Avatars", "V2 Avatars"].allSatisfy { on(["change": [["id": 1, "version": $0]]], p).map[1]?.version == 2 } && on(["change": [["id": 1, "version": 2]]], p).map[1]?.version == 2 && on(["change": [["id": 1, "version": "ideas"]]], p).map[1]?.version == nil, "")
        check("version tool: a mistake changes nothing and is said", no(["add": [["title": "Q", "version": "Moon"]]], "There are: V1 Back online, V2 Avatars.") && no(["versions": [["name": "X"]]], "needs a name and a goal") && no(["versions": [["name": "avatars", "goal": "x", "items": [4]]]], "there already: V2") && no(["versions": [["name": "Empty", "goal": "x"]]], "has no items") && no(["start": [4]], "#4 is an idea"), on(["versions": [["name": "Empty", "goal": "x"]]], p).said)
        let full = on(["add": (1...10).map { ["title": "N\($0)", "version": "V1"] as JSON }], p)
        check("version tool: twelve open items at most", full.failed && full.said.contains("The most is 12") && !on(["add": (1...9).map { ["title": "N\($0)", "version": "V1"] as JSON }], p).failed, full.said)
        let three = on(["versions": [["name": "C", "goal": "c", "parallel": true, "items": [4]], ["name": "D", "goal": "d", "parallel": true, "items": [6]]]], p)
        check("version tool: two in parallel at most", three.failed && three.said.contains("Two run in parallel already"), three.said)
        let before = on(["versions": [["name": "First", "goal": "f", "items": [4], "before": "V1"]]], p)
        check("version tool: one can come before another", before.map.versions.map(\.id) == [3, 1, 2] && before.map.current?.id == 3, before.said)
        var busy = p; busy.items[0].state = .working
        check("version tool: one that is worked on can't go, any other's items are kept as ideas", on(["versions": [["id": 1, "drop": true]]], busy).failed && on(["versions": [["id": 2, "drop": true]]], busy).map.ideas.contains { $0.id == 5 } && on(["change": [["id": 1, "version": "ideas"]]], busy).failed, "")
        let all = on(["versions": [["id": 1, "drop": true], ["id": 2, "drop": true]]], { var r = p; r.runs = true; return r }())
        check("version tool: with all of them gone nothing starts by itself", !all.failed && all.map.versions.isEmpty && !all.map.runs, all.said)

        // A chat that works on an item.
        let me = busy[1]!
        let found = on(["add": [["title": "Also broken", "done_when": "fixed", "why": "Seen on the way."]]], busy, by: me)
        check("version tool: a chat at work can add an idea, which says where it was found", !found.failed && found.map.ideas.last?.why == "Seen on the way. Found in #1." && !on(["change": [["id": 1, "note": "Half way"]]], busy, by: me).failed, found.said)
        let tries: [JSON] = [["goal": "x"], ["run": true], ["start": [2]], ["order": [2, 1]], ["versions": [["id": 1, "goal": "easier"]]], ["add": [["title": "More", "version": "V1"]]], ["change": [["id": 1, "done_when": "less"]]], ["change": [["id": 2, "state": "done"]]], ["add": [["title": "x", "done": true]]]]
        check("version tool: and nothing else of the plan", tries.allSatisfy { let r = on($0, busy, by: me); return r.failed && r.map == busy && r.said.contains("works on #1") }, "")
        var c = busy
        c.items += [item(20, 1) { $0.state = .working }]
        c.versions[0].checks = [20]
        check("version tool: the check of a version may add what it still lacks, to that one", !on(["add": [["title": "Lacks", "version": "V1"]]], c, by: c[20]).failed && on(["add": [["title": "Lacks", "version": "V2"]]], c, by: c[20]).failed, "")
        c.versions[0].checks = [18, 19, 20]
        check("version tool: the third may not", on(["add": [["title": "Lacks", "version": "V1"]]], c, by: c[20]).failed, "")

        // What the reviewers of 28 Dec 2026 got through.
        let pull = on(["add": [["title": "Lacks", "version": "V1", "after": [5]]]], { var r = c; r.versions[0].checks = [20]; r.versions[1].parallel = false; return r }(), by: c[20])
        check("version tool: a check can't bring in what stands in another version", pull.failed && pull.said.contains("can't bring #5"), pull.said)
        check("version tool: a name that is a number, or Ideas, is none", no(["versions": [["name": "V3", "goal": "x", "items": [4]]]], "is no name") && no(["versions": [["name": "ideas", "goal": "x", "items": [4]]]], "need no version"), "")
        let long = on(["versions": [["name": "Recruiting settings cleanup", "goal": "g"]], "add": [["title": "T", "version": "Recruiting settings cleanup"]]], p)
        check("version tool: a name that is too long still finds its version", !long.failed && long.map.items.last?.version == 3 && on(["versions": [["name": "Recruiting settings cleanup", "goal": "g", "items": [4]]]], long.map).said.contains("there already"), long.said)
        let text = on(["versions": [["id": "V2", "items": ["4", "#6"]]]], p)
        check("version tool: numbers written as text count", !text.failed && text.map[4]?.version == 2 && text.map[6]?.version == 2 && text.map.versions.count == 2 && no(["versions": [["id": 2, "items": ["four"]]]], "There is no item four"), text.said)
        let lost = on(["versions": [["id": 1, "items": [5]]]], p)
        check("version tool: a version that is left with nothing stays, at the end, and it says so", lost.map.versions.map(\.id) == [1, 2] && lost.said.contains("V2 Avatars has nothing in it any more"), lost.said)
        check("version tool: an empty version changes nothing", on(["change": [["id": 1, "note": "x", "version": ""]]], p).map[1]?.version == 1, "")
        var runs = m; runs.runs = true
        check("version tool: without versions it says that what is new starts", on(["add": [["title": "Passing", "done_when": "x"]]], runs).said.contains("starts by itself") && !on(["add": [["title": "Passing", "done_when": "x"]]], m).said.contains("starts by itself"), "")
        var due = p; due.items += [item(30, 1)]; due.versions[0].checks = [30]
        check("version tool: a check stays in its version", on(["change": [["id": 30, "version": "ideas"]]], due).failed && on(["versions": [["id": 2, "items": [30]]]], due).failed, "")
        check("version tool: what is sent as null isn't there", !on(["add": [["title": "Q", "version": NSNull(), "done": false]]], busy, by: me).failed && !on(["versions": [["id": 2, "before": ""]]], p).failed, "")
        check("version tool: a chat at work doesn't bring in the first versions", on(["versions": [["name": "Now", "goal": "g", "items": [1]]]], m, by: m[1]).failed && !on(["order": [2, 1]], m, by: m[1]).failed, "")

        let d = RoadmapTools.describe(p, name: "Harbor", all: false)
        check("version tool: read out by version, the ideas in a line", d.contains("V1 Back online, at work, 0 of 3 done. Finished when: People sign in") && d.contains("V2 Avatars, at work in parallel") && d.contains("Ideas, nothing starts them: #4 Item 4; #6 A thought"), d)
        let one = RoadmapTools.describe(p, name: "Harbor", all: false, only: "v2")
        check("version tool: or one of them", one.contains("V2 Avatars") && !one.contains("V1 Back online") && !one.contains("Ideas,"), one)
        let words = RoadmapTools.tools.map { JSONText.encode($0) }.joined() + d + s.said + full.said
        check("versions: no long dashes", !words.contains("\u{2014}") && !words.contains("\u{2013}"), "")
    }

    private static func briefChecks(_ check: Check) {
        var m = map(["1", "3p"], [item(1, 1) { $0.state = .working; $0.place = "app/jobs" }, item(37, 3) { $0.title = "Put live updates on Cloudflare" }, item(38, 3), item(39, 3) { $0.state = .done }, item(40, nil)])
        m.rules = "Ask Codex."
        let t = m.brief(m[37]!, project: "Harbor")
        check("version brief: its version, goal and branch, its neighbours, and what isn't its own", ["It belongs to V3 N3, which is finished when: G3 1 of 3 items of it are done.", "claude/v3-i37-put-live-updates", "#1 Item 1 (V1) [app/jobs]", "Not yours, each gets a chat of its own: #38 Item 38.", "without a version", "Ask Codex."].allSatisfy(t.contains), t)
        var c = m
        c.items += [item(50, 3), item(51, 3), item(52, 3)]
        c.versions[1].checks = [50, 51, 52]
        let (first, third) = (c.brief(c[50]!, project: "Harbor"), c.brief(c[52]!, project: "Harbor"))
        check("version brief: a check uses the whole of it, tags it and releases nothing", first.contains("roadmap-v3-n3") && first.contains("Releasing is not part of this") && first.contains("a new check follows") && !first.contains("Do this one item"), first)
        check("version brief: the third adds nothing more", third.contains("third check") && !third.contains("a new check follows"), "")
        var plain = m; plain.versions = []; for k in plain.items.indices { plain.items[k].version = nil }
        let old = plain.brief(plain[37]!, project: "Harbor")
        check("version brief: without versions it is what it was", old.contains("goes onto the roadmap with change_roadmap, not into this one") && !old.contains("version"), old)
        check("versions: no long dashes in a brief", !(t + first + third).contains("\u{2014}") && !(t + first + third).contains("\u{2013}"), "")
        check("versions: a name for Git", Roadmap.slug("Hiring, start to end!", 4) == "hiring-start-to-end" && Roadmap.slug("Αρχή", 2).isEmpty, Roadmap.slug("Hiring, start to end!", 4))
    }

    /// Two versions from the first item to the last, with chats that no agent runs in.
    private static func storeChecks(_ check: Check) {
        let m = AppModel.shared, fm = FileManager.default, hook = m.postHook
        let root = fm.temporaryDirectory.appendingPathComponent("cc-roadv-" + UUID().uuidString.prefix(8), isDirectory: true), place = root.appendingPathComponent("Harbor").path
        try? fm.createDirectory(atPath: place, withIntermediateDirectories: true)
        let w = m.workspaces.add(place, name: "Harbor versions"), was = Set(m.sessions.sessions.map(\.id))
        var said: [String] = []
        m.postHook = { said.append($0) }
        defer { m.postHook = hook; for s in m.sessions.sessions where !was.contains(s.id) { m.sessions.delete(s) }; m.workspaces.remove(w.id); try? fm.removeItem(at: root) }
        let store = RoadmapStore(root)
        store.hands = { _, i in let s = m.sessions.create(provider: .claude, cwd: place, title: i.title); s.goal = Goal(text: i.doneWhen); return s.id }
        store.change(w.id) { r in r.items = [item(1, nil), item(2, nil)]; r.next = 3; r.goal = "Out" }
        let copy = root.appendingPathComponent("roadmaps-before-versions.json")
        check("version store: no copy before there are any", !fm.fileExists(atPath: copy.path), "")
        store.change(w.id) { r in
            r.versions = [RoadVersion(id: 1, name: "Online", goal: "It answers"), RoadVersion(id: 2, name: "Next", goal: "More")]
            (r.nextVersion, r.items[0].version, r.items[1].version, r.runs) = (3, 1, 2, true)
        }
        check("version store: the roadmap as it was is kept beside, once", (try? Data(contentsOf: copy)).flatMap { try? JSONDecoder.iso.decode([Roadmap].self, from: $0) }?.first?.versions.isEmpty == true, "")
        func now() -> Roadmap { store.maps[w.id]! }
        func reach(_ n: Int, _ word: String) { let g = m.sessions.session(now()[n]!.chat)!; g.goal?.state = .reached; g.goal?.word = word }
        store.tick()
        check("version store: the first version starts, the next waits", now()[1]?.state == .working && now()[2]?.state == .planned, "")
        let chat = now()[1]!.chat!, sub = m.sessions.create(provider: .claude, cwd: place, parent: m.sessions.session(chat), kind: .sub, title: "Sub")
        check("version store: a chat at work and the ones under it are bound to its item", store.bound(chat, in: w.id)?.id == 1 && store.bound(sub.id, in: w.id)?.id == 1, "")
        check("version store: a chat it started is known as one", store.started(chat) && !store.started(sub.id), "")
        m.sessions.session(chat)?.yours = true
        check("version store: until you write in it", store.bound(sub.id, in: w.id) == nil && store.bound(chat, in: w.id) == nil, "")
        m.sessions.session(chat)?.yours = false
        store.change(w.id) { r in r.items.removeAll { $0.id == 1 }; r.items.append(item(1, 1) { $0.state = .planned }) }
        check("version store: with its item planned again or gone, a chat still can't change the plan", store.bound(chat, in: w.id)?.id == 0 && store.bound(chat, in: UUID())?.id == 0, "")
        let ideaOnly = RoadmapTools.apply(["add": [["title": "Seen", "done_when": "x"]]], to: now(), by: store.bound(chat, in: w.id)), more = RoadmapTools.apply(["change": [["id": 2, "note": "x"]]], to: now(), by: store.bound(chat, in: w.id))
        check("version store: only add an idea", !ideaOnly.failed && more.failed && more.said.contains("isn't here"), more.said)
        store.change(w.id, 1) { ($0.state, $0.chat) = (.working, chat) }
        reach(1, "Done")
        store.tick()
        check("version store: then it is checked as a whole, and nobody is told yet", now()[3]?.state == .working && now().current?.id == 1 && said.isEmpty, "\(now().items)")
        reach(3, "It answers everywhere.")
        store.tick()
        check("version store: finished, you are told once and the next one starts in the same breath", said == ["V1 Online is finished"] && now().current?.id == 2 && now()[2]?.state == .working, "\(said) \(now().items.map(\.state))")
        store.tick()
        check("version store: once", said.count == 1, "\(said)")
        store.idea(String(repeating: "long ", count: 40), in: w.id)
        let i = now().ideas.last!
        check("ideas: a long one keeps all its words, and nothing starts it", i.why.count > 190 && i.title.count <= 81 && store.start(i.id, in: w) == nil && i.version == nil, i.title)
        store.move(i.id, to: 2, in: w.id)
        check("ideas: in a version it is work like any other, with its number", now()[i.id]?.version == 2 && now().ideas.isEmpty, "")
        store.idea("Avatars that sing", in: w.id)
        store.newVersion(from: now().ideas.last!.id, in: w.id)
        check("ideas: or it gets a version of its own, last in line", now().versions.last?.name == "Avatars that sing" && now().versions.last?.id == 3 && now().left.map(\.id) == [2, 3], "\(now().versions)")
        store.idea("Third", in: w.id); store.newVersion(from: now().ideas.last!.id, in: w.id)
        store.moveUp(3, in: w.id)
        check("version store: moved up it never takes the place of the one worked on", now().versions.filter { $0.finished == nil }.map(\.id) == [2, 3, 4], "\(now().versions)")
        store.moveUp(4, in: w.id)
        check("version store: only of one that waits", now().left.map(\.id) == [2, 4, 3], "\(now().versions)")
        store.toIdeas(4, in: w.id)
        store.toIdeas(2, in: w.id)
        check("version store: one that is worked on can't go to the ideas", now().version(2) != nil, "")
        store.toIdeas(3, in: w.id)
        check("version store: any other can, and nothing is lost", now().version(3) == nil && Set(now().ideas.map(\.title)) == ["Avatars that sing", "Third"], "")
    }

    // MARK: pictures

    static func demo(finished: Bool = false) -> Roadmap {
        var r = Roadmap(id: LookDemo.harbor.id)
        r.goal = "Every harbor in Greece books online by summer, without a phone call."
        (r.runs, r.atOnce) = (true, 3)
        r.versions = [RoadVersion(id: 1, name: "Calendar", goal: "A guest abroad books a berth on the phone and gets the right hour."), RoadVersion(id: 2, name: "Maps offline", goal: "The harbor map opens at sea without a connection.", parallel: true),
                      RoadVersion(id: 3, name: "New database", goal: "Everything runs on our own database and nothing asks the old one.", parallel: true), RoadVersion(id: 4, name: "Bills that pay", goal: "A guest pays in the app and the harbor sees it the same day."), RoadVersion(id: 5, name: "Greek and English", goal: "Every page and email is right in both languages.")]
        r.nextVersion = 6
        let chat = AppModel.shared.sessions.sessions.first { $0.title == "Fix time zones" }?.id
        func add(_ t: String, _ v: Int?, _ part: String, _ size: String = "M", after: [Int] = [], _ f: (inout RoadItem) -> Void = { _ in }) { var i = RoadItem(id: r.next, title: t); (i.part, i.size, i.after, i.version) = (part, size, after, v); f(&i); r.items.append(i); r.next += 1 }
        func did(_ w: String) -> (inout RoadItem) -> Void { { ($0.state, $0.finished, $0.word) = (.done, Date(), w) } }
        add("Fix time zones for bookings from abroad", 1, "Calendar") { $0.state = .working; $0.chat = chat }
        add("Pick the day the old calendar closes", 1, "Calendar", "S") { $0.ask = "Which day?"; $0.live = true }
        add("Week view on the phone", 1, "Phone", "L")
        add("Reminders by email the day before", 1, "Calendar", "S", after: [1])
        add("Keep the old links working", 1, "Calendar", "S", did("Old links open the right week"))
        add("Load two weeks ahead", 1, "Phone", "S", did("Moving on is instant"))
        for (n, t) in ["Save the last map on the phone", "Draw it without a connection", "Say how old it is"].enumerated() { add(t, 2, "Phone", "M", after: n == 0 ? [] : [r.next - 1]) { if n == 0 { $0.state = .working; $0.chat = chat } } }
        add("Choose where the new database lives", 3, "Server") { $0.ask = "Which company?" }
        add("Copy and compare every booking", 3, "Server", "L", after: [10])
        add("Make the switch", 3, "Server", "M", after: [11]) { $0.live = true }
        add("Pay by card in the app", 4, "Billing", "L") { $0.ask = "Sign in to Stripe" }
        add("Send the bill as PDF", 4, "Billing", "S")
        add("Monthly list for the harbor", 4, "Billing")
        add("Greek emails", 5, "Texts", "S")
        add("Voice messages to the harbor master", nil, "", "M")
        add("Weather on the booking page, with a warning when a storm comes", nil, "", "M")
        if finished {
            for k in r.items.indices where r.items[k].version == 1 { r.items[k].state = .done; r.items[k].chat = nil; r.items[k].ask = nil }
            add("Check Calendar as a whole", 1, "", "M", did("Guests abroad book on the phone and see the right hour."))
            r.versions[0].checks = [r.next - 1]; r.versions[0].finished = Date()
        }
        return r
    }

    static func pages(_ panel: @escaping (String, NSSize, @escaping () -> Void) -> LookShots.Page, _ page: @escaping (String, NSSize, @escaping () -> Void) -> LookShots.Page) -> [LookShots.Page] {
        let wide = NSSize(width: 1240, height: 860), store = RoadmapStore.shared, id = LookDemo.harbor.id
        func show(_ finished: Bool = false, _ v: Int? = nil, _ folds: Set<String> = []) { store.demo(demo(finished: finished), for: id); (RoadmapView.showVersion, RoadmapView.showFolds) = (v, folds) }
        return [
            panel("versions-panel", wide) { show() },
            panel("versions-panel-ideas", wide) { show(false, 4, ["Ideas"]) },
            panel("versions-panel-narrow", NSSize(width: 960, height: 800)) { show() },
            page("versions-page", wide) { show() },
            page("versions-page-finished", wide) { show(true, 1, ["Finished"]) },
            page("versions-page-narrow", NSSize(width: 900, height: 800)) { show() },
        ]
    }
}
