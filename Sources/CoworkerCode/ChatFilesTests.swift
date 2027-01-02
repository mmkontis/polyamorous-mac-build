import Foundation

/// Checks that a chat is kept whole, read back the same, and written only when it changed (run with --units, on a
/// scratch data folder).
@MainActor
enum ChatFilesTests {
    static func unitChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { report(name, ok, detail) }
        outlines(check)
        openQuestions(check)
        longChat(check)
        trouble(check)
        recovery(check)
        small(check)
    }

    typealias Check = (String, Bool, String) -> Void

    /// Turns the way they come: a message, thinking, calls, an agent with steps of its own, a reply, the end.
    static func rows(_ turns: Int, from t0: Date = Date(timeIntervalSince1970: 1_790_000_000)) -> [TItem] {
        var out: [TItem] = []
        func add(_ k: TItem.Kind, _ text: String = "", parent: String? = nil, _ f: (inout TItem) -> Void = { _ in }) {
            var it = TItem(kind: k, text: text)
            it.at = t0.addingTimeInterval(Double(out.count))
            it.parent = parent
            f(&it)
            out.append(it)
        }
        for n in 0..<turns {
            add(.user, "Question \(n)") { it in if n < 2 { it.meta["inherited"] = "1" } }
            add(.thinking, "hm")
            for i in 0..<3 { add(.tool) { $0.toolName = "Bash"; $0.toolInput = "step \(i)"; $0.toolOutput = "done"; $0.status = "done" } }
            add(.tool) { $0.toolName = "Agent"; $0.status = "done" }
            add(.tool, parent: out.last!.id) { $0.toolName = "Read"; $0.status = "done" }
            add(.assistant, "Answer number \(n) ends here")
            if n % 7 != 3 { add(.result) } else { add(.error, "broke") }
        }
        return out
    }

    private static func outlines(_ check: Check) {
        let all = rows(40), whole = Outline(all)
        var bad: [Int] = []
        for cut in stride(from: 0, through: all.count - 30, by: 7) {
            var past = Past()
            past.add(all[..<cut])
            if Outline(Array(all[cut...]), past: past) != whole { bad.append(cut) }
        }
        check("outline: the same wherever the rows in memory begin", bad.isEmpty, "\(bad)")
        check("outline: counts and names a chat by all of it", whole.count == all.count && whole.asks == 40 && whole.ownAsks == 38 && whole.firstAsk == "Question 0"
              && whole.firstOwnAsk == "Question 2" && whole.lastAskedAt == all.last { $0.kind == .user }?.at, "\(whole.count) \(whole.asks) \(whole.ownAsks)")
        // What the lists read of "the newest rows" is in the few it keeps.
        let reply = all.last { $0.kind == .assistant }
        check("outline: keeps the last reply, message and end of turn", whole.recent.last { $0.kind == .assistant }?.id == reply?.id
              && whole.recent.last { $0.kind == .user }?.text == "Question 39" && whole.recent.last?.id == all.last?.id && whole.recent.count <= 8, "\(whole.recent.count)")
    }

    private static func whole(_ id: UUID) -> ChatFiles.Rows? { if case .rows(let r) = SessionStore.files.loadRows(id) { return r }; return nil }

    private static func openQuestions(_ check: Check) {
        let store = AppModel.shared.sessions
        let s = store.create(provider: .codex, cwd: "/tmp", title: "Pending questions")
        defer { store.delete(s) }
        var first = TItem(kind: .permission)
        first.status = "pending"
        first.meta = ["later": "1", "ask": AskForm(fields: [.init(id: "day", question: "Which day?")]).text]
        var second = first
        second.id = UUID().uuidString
        second.meta["ask"] = AskForm(fields: [.init(id: "hour", question: "Which hour?")]).text
        s.items = [first, second] + rows(180)
        s.asksLater = [first.id, second.id]
        s.state = .running
        func listed() -> [String] { NeedsYouScan.entries(s, isJob: false).compactMap(\.itemId) }
        let both = [first.id, second.id]
        check("questions: still listed beyond the recent rows, newest or specific card opens",
              listed() == both && s.pendingCard()?.id == second.id && s.pendingCard(first.id)?.id == first.id, "\(listed())")
        let model = AppModel.shared, was = model.selection
        model.pickChat(s.id, request: first.id)
        check("questions: choosing the earlier card opens that exact row",
              model.selection == .session(s.id) && ScrollMemory.top[s.id] == first.id && ScrollMemory.reading.contains(s.id), "")
        ScrollMemory.reading.remove(s.id)
        ScrollMemory.top[s.id] = nil
        model.selection = was
        check("questions: the tooltip gives the question and a fork cannot answer it",
              RowSign.asks.words(s, below: 0, unreadBelow: 0).contains("Which hour?") && first.handedDown.status == "stopped", "")
        store.saveNow(all: true); store.flushSaves()
        s.unloadRows()
        check("questions: both are visible in the list without loading the chat", listed() == both && !s.rowsLoaded, "\(listed())")
        s.loadRows()
        check("questions: older cards are still editable after a reload", s.hasOpenQuestion && listed() == both && s.asksLater == Set(both), "\(listed())")
        s.reply(second, nil)
        check("questions: skipping one leaves the other", s.pendingCard()?.id == first.id && s.pendingCard(second.id) == nil && listed() == [first.id], "\(listed())")
        s.reply(first, nil)
        check("questions: skipping both clears the badge and destination", !s.hasOpenQuestion && s.pendingCard() == nil && listed().isEmpty, "\(listed())")
        s.state = .idle
    }

    private static func longChat(_ check: Check) {
        let store = AppModel.shared.sessions, files = SessionStore.files
        let s = store.create(provider: .claude, cwd: "/tmp", title: "Long chat")
        defer { store.delete(s) }
        let all = rows(600)      // 5,400 rows
        func save() { store.saveNow(all: true); store.flushSaves() }
        // It grows, saved now and then, as in life.
        var at = 0
        while at < all.count {
            for it in all[at..<min(at + 340, all.count)] { s.append(it) }
            at += 340
            save()
        }
        let parts = files.parts(s.id), main = whole(s.id)
        check("long chat: its own file stays short, nothing is dropped", (main?.items.count ?? 0) <= 1500 && (main?.items.count ?? 0) > 1000
              && (parts.last?.to ?? 0) + (main?.items.count ?? 0) == all.count && main?.past?.count == parts.last?.to, "\(main?.items.count ?? 0) \(parts.map { "\($0.from)-\($0.to)" })")
        check("long chat: its older rows are in one run, 500 each", parts.first?.from == 0 && zip(parts, parts.dropFirst()).allSatisfy { $0.to == $1.from } && parts.allSatisfy { $0.to - $0.from == 500 }, "")
        // Written once.
        func stamps() -> [FileStamp?] { files.parts(s.id).map { FileStamp.of($0.url) } }
        let was = stamps(), writes = store.writes
        s.mutate(all.last!.id) { $0.text = "changed" }
        save()
        check("long chat: a change at its end writes only its own file", stamps() == was && store.writes.rows == writes.rows + 1, "\(store.writes.rows - writes.rows)")
        let quiet = store.writes
        save()
        check("saves: nothing changed, nothing is written", store.writes.rows == quiet.rows && store.writes.heads == quiet.heads, "")
        s.title = "Renamed"
        save()
        check("saves: a new title writes the small file only", store.writes.rows == quiet.rows && store.writes.heads == quiet.heads + 1, "")

        // Away and back, then scrolled to its beginning.
        let outline = s.outline
        s.unloadRows()
        check("long chat: out of memory, the lists still know it", !s.rowsLoaded && s.rowCount == all.count && s.outline == outline, "\(s.rowCount)")
        s.loadRows()
        check("long chat: back in memory with its newest rows", s.items.count == main?.items.count && s.rowCount == all.count && s.hasEarlier && s.outline.asks == 600, "\(s.items.count) \(s.outline.asks)")
        wait { await s.loadEarlier(until: nil) }
        check("long chat: all of it comes back, in order, once", s.items.map(\.id) == all.map(\.id) && !s.hasEarlier && s.rowCount == all.count, "\(s.items.count) of \(all.count)")
        check("long chat: its rows are found after more came in front", s.index(of: all[10].id) == 10 && s.index(of: all[5000].id) == 5000, "")
        s.append(TItem(kind: .user, text: "One more"))
        save()
        check("long chat: read back whole, a save still writes only the newest", whole(s.id)?.items.count == (main?.items.count ?? 0) + 1 && stamps() == was, "")

        // Search reads the old ones too.
        check("long chat: Search finds its first messages", files.loadWords(s.id).contains { $0.t == "Question 2" } && files.loadWords(s.id).count == Set(files.loadWords(s.id).map(\.i)).count, "")

        // A save cut off after the older rows were written and before the chat's own file was.
        let before = whole(s.id)!
        _ = files.putAway(s.id, ChatFiles.Part(past: before.past!, items: Array(before.items.prefix(500))))
        let again = whole(s.id)!
        check("long chat: a save cut off halfway shows no row twice", again.past?.count == before.past?.count && again.items.count == before.items.count, "\(again.past?.count ?? -1)")
        // An older build opened it: it keeps the newest 1,500, all of them, and doesn't say what came before them.
        if var old = try? JSONSerialization.jsonObject(with: Data(contentsOf: files.rows(s.id))) as? JSON {
            let kept = Array((old["items"] as! [Any]).suffix(1500))
            old["items"] = kept
            old["past"] = nil
            try? JSONSerialization.data(withJSONObject: old).write(to: files.rows(s.id))
            for p in files.parts(s.id) where p.to > before.past!.count { try? FileManager.default.removeItem(at: p.url) }
            let r = whole(s.id)
            check("long chat: written by an older build, it still knows its older rows", r?.items.count == before.items.count && r?.past?.count == before.past?.count && r?.cut == false, "\(r?.past?.count ?? -1)")
        }

        // A row that still runs stays in the chat's own file.
        let b = store.create(provider: .claude, cwd: "/tmp", title: "Busy")
        defer { store.delete(b) }
        for (i, it) in all.prefix(2600).enumerated() { var it = it; if i == 3 { it.status = "running"; it.kind = .tool }; b.append(it) }
        save()
        check("long chat: a call that still runs isn't put away", files.parts(b.id).isEmpty && whole(b.id)?.items.count == 2600, "\(files.parts(b.id).count)")
        b.mutate(all[3].id) { $0.status = "done" }
        save()
        check("long chat: once it is done, it is", files.parts(b.id).count == 3 && whole(b.id)?.items.count == 1100, "\(files.parts(b.id).count)")

        // A fork has all of it, its own copy of the older rows included, and nothing in it counts as written there.
        s.unloadRows()
        s.loadRows()
        let f = store.fork(s)
        defer { store.delete(f) }
        save()
        let forkCount = f.rowCount
        f.unloadRows()
        wait { await f.loadEarlier(until: nil) }
        check("fork: a long chat's fork reaches back to its beginning", f.items.first?.text == "Question 0" && f.items.count == forkCount && f.items.dropLast().allSatisfy { $0.meta["inherited"] == "1" }
              && f.outline.ownAsks == 0 && f.outline.asks == s.outline.asks, "\(f.items.count) of \(forkCount), own \(f.outline.ownAsks)")
        check("fork: the chat it came from keeps its own", !files.parts(s.id).isEmpty && files.parts(f.id).count == files.parts(s.id).count, "")
        store.delete(b)
        save()
        check("long chat: deleted, all of its files go", files.parts(b.id).isEmpty && !FileManager.default.fileExists(atPath: files.rows(b.id).path) && !FileManager.default.fileExists(atPath: files.olderWords(b.id).path), "")
    }

    /// The disk and older builds, at their worst.
    private static func trouble(_ check: Check) {
        let store = AppModel.shared.sessions, files = SessionStore.files, fm = FileManager.default
        func save() { store.saveNow(all: true); store.flushSaves() }
        func made(_ n: Int) -> AgentSession {
            let s = store.create(provider: .claude, cwd: "/tmp", title: "Trouble")
            for it in rows(200).prefix(n) { s.append(it) }
            save()
            return s
        }
        // Its file can't be opened for a moment: nothing is written over it, and what comes in meanwhile isn't lost.
        let a = made(1200)
        a.unloadRows()
        try? fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: files.rows(a.id).path)
        a.append(TItem(kind: .user, text: "Written while it was away"))
        save()
        let shown = a.items.count
        try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: files.rows(a.id).path)
        let untouched = whole(a.id)?.items.count
        save()
        check("trouble: a file that can't be opened for a moment is never written over", untouched == 1200 && shown < 20, "\(untouched ?? -1) \(shown)")
        check("trouble: when it can be again, the chat is whole, with what came in meanwhile", a.items.count == 1201 && whole(a.id)?.items.last?.text == "Written while it was away" && !a.unread, "\(a.items.count)")

        // The same with older rows in files of their own, in a chat nobody writes in.
        let d = made(1800)
        let order = d.items.map(\.id), again0 = AgentSession.readAgain
        defer { AgentSession.readAgain = again0 }
        func away() {
            d.unloadRows()
            try? fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: files.rows(d.id).path)
            d.loadRows()
            try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: files.rows(d.id).path)
        }
        AgentSession.readAgain = 0.2
        away()
        let gone0 = d.unread, at0 = d.updated
        wait { while d.unread { try? await Task.sleep(for: .milliseconds(20)) } }
        check("trouble: it comes back by itself, with nothing written in it", gone0 && !d.unread && d.items.map(\.id) == Array(order.suffix(1300)) && d.hasEarlier && d.updated == at0, "\(d.unread) \(d.items.count)")
        AgentSession.readAgain = 600
        away()
        wait { await d.loadEarlier(until: nil) }
        d.append(TItem(kind: .user, text: "Then this"))
        save()
        let there = whole(d.id)
        check("trouble: rows from before aren't put after its newest ones", there?.items.dropLast().map(\.id) == Array(order.suffix(1300)) && there?.items.last?.text == "Then this", "\(there?.items.count ?? -1)")
        wait { await d.loadEarlier(until: nil) }
        check("trouble: and they come in where they belong", d.items.dropLast().map(\.id) == order && d.rowCount == 1801, "\(d.items.count) \(d.rowCount)")
        // Its own file makes no sense any more: what is left of it can still be written in, and its older rows read.
        let left = SessionStore().session(d.id)
        try? Data("not a chat".utf8).write(to: files.rows(d.id))
        left?.loadRows()
        left?.append(TItem(kind: .user, text: "Still here"))
        let rec = left?.record
        check("trouble: a long chat whose file is damaged can be written in and saved", rec?.past?.count == 500 && rec?.items.count == left?.items.count && rec?.items.last?.text == "Still here", "\(rec?.past?.count ?? -1) \(rec?.items.count ?? -1)")
        if let left { wait { await left.loadEarlier(until: nil) } }
        check("trouble: and its older rows are still there", left?.items.prefix(500).map(\.id) == Array(order.prefix(500)), "\(left?.items.count ?? -1)")
        store.delete(d)

        // Yours is on disk at once, however recently the chat was written.
        let b = made(20)
        b.state = .running
        b.append(TItem(kind: .user, text: "Now"))
        store.saveNow(); store.flushSaves()
        check("trouble: a message of yours is written at once", whole(b.id)?.items.last?.text == "Now", whole(b.id)?.items.last?.text ?? "-")
        b.append(TItem(kind: .assistant, text: "and this can wait"))
        store.saveNow(); store.flushSaves()
        check("trouble: a working chat's rows are written now and then", whole(b.id)?.items.last?.text == "Now", "")
        b.state = .idle

        // A head from another build: its name and pins are newer than the long file's.
        let c = made(20)
        c.title = "New name"
        c.pinnedAt = Date()
        save()
        if var h = JSONText.decode((try? String(contentsOf: files.head(c.id), encoding: .utf8)) ?? "") {
            h["format"] = 0
            try? JSONSerialization.data(withJSONObject: h).write(to: files.head(c.id))
        }
        try? fm.removeItem(at: files.words(c.id))
        // And one whose words for Search are missing.
        try? fm.removeItem(at: files.words(b.id))
        let again = SessionStore()
        check("trouble: a head made again keeps the chat's name and pin", again.session(c.id)?.title == "New name" && again.session(c.id)?.pinnedAt != nil && again.session(c.id)?.rowCount == 20, again.session(c.id)?.title ?? "-")
        check("trouble: words that are missing are made again", !files.loadWords(b.id).isEmpty && !files.loadWords(c.id).isEmpty, "")

        // What an older build leaves of a chat it deleted goes after a week, and only that.
        let gone = UUID(), dir = files.olderDir.appendingPathComponent(gone.uuidString)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try? Data("[]".utf8).write(to: files.words(gone))
        for p in [dir.path, files.words(gone).path, files.words(b.id).path] { try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-8 * 86_400)], ofItemAtPath: p) }
        let young = UUID()
        try? Data("[]".utf8).write(to: files.words(young))
        _ = files.loadHeads(keepNew: true)
        check("trouble: what is left of deleted chats goes, nothing else", !fm.fileExists(atPath: dir.path) && !fm.fileExists(atPath: files.words(gone).path)
              && fm.fileExists(atPath: files.words(b.id).path) && fm.fileExists(atPath: files.words(young).path), "")
        try? fm.removeItem(at: files.words(young))

        // All of a chat's recovered rows or none, and never over rows it has.
        let id = UUID(), parts = [ChatFiles.Part(past: Past(), items: rows(10)), ChatFiles.Part(past: { var p = Past(); p.add(rows(10)); return p }(), items: rows(10))]
        check("trouble: recovered rows are put in place together", files.putAway(id, all: parts) && files.parts(id).count == 2 && !files.putAway(id, all: [parts[0]]) && files.parts(id).count == 2, "\(files.parts(id).count)")
        files.remove(id)
        for s in [a, b, c] { store.delete(s) }
        save()
    }

    private static func recovery(_ check: Check) {
        let home = NSTemporaryDirectory() + "cc-recover-" + UUID().uuidString.prefix(6)
        defer { try? FileManager.default.removeItem(atPath: home) }
        let dir = home + "/projects/-tmp"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let t0 = Date(timeIntervalSince1970: 1_790_000_000)
        var lines: [String] = [], n = 0
        func line(_ m: JSON) { var m = m; m["uuid"] = "u\(n)"; m["timestamp"] = clock.string(from: t0.addingTimeInterval(Double(n))); lines.append(JSONText.encode(m)); n += 1 }
        for turn in 0..<30 {
            line(["type": "user", "message": ["role": "user", "content": [["type": "text", "text": "Ask \(turn)"]]]])
            line(["type": "attachment", "attachment": ["type": "x"]])
            line(["type": "assistant", "message": ["id": "m\(turn)", "content": [["type": "tool_use", "id": "call\(turn)", "name": "Bash", "input": ["command": "ls"]]]]])
            line(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "call\(turn)", "content": "a file", "is_error": turn == 2]]]])
            line(["type": "user", "isMeta": true, "message": ["role": "user", "content": "for the agent only"]])
            line(["type": "user", "message": ["role": "user", "content": "<task-notification>done</task-notification>"]])
            line(["type": "assistant", "message": ["id": "r\(turn)", "content": [["type": "text", "text": "Reply \(turn)"]]]])
        }
        try? lines.joined(separator: "\n").write(toFile: dir + "/abc.jsonl", atomically: true, encoding: .utf8)
        // The app still has everything from turn 20 on; its first two rows carry no id of the transcript.
        var kept: [TItem] = []
        func row(_ k: TItem.Kind, _ t: String, _ i: Int, _ f: (inout TItem) -> Void = { _ in }) { var it = TItem(kind: k, text: t); it.at = t0.addingTimeInterval(Double(i)); f(&it); kept.append(it) }
        row(.user, "Ask 20", 140)
        row(.tool, "", 142) { $0.id = "call20" }
        row(.assistant, "Reply 20", 146) { $0.meta["uuid"] = "u146" }
        let got = ChatRecovery.rows(before: kept, transcript: "abc", homes: [home])
        let asks = got?.filter { $0.kind == .user }.map(\.text) ?? []
        check("recovery: the messages an older build dropped come back", asks == (0..<20).map { "Ask \($0)" }, "\(asks.count) \(asks.last ?? "")")
        check("recovery: with their calls, results and ends of turn, and nothing meant for the agent", got?.filter { $0.kind == .tool }.count == 20 && got?.filter { $0.kind == .result }.count == 20
              && got?.first { $0.id == "call2" }?.status == "failed" && got?.first { $0.id == "call0" }?.toolOutput == "a file" && got?.contains { $0.text.contains("agent only") || $0.text.contains("task-notification") } == false, "\(got?.count ?? 0)")
        check("recovery: another conversation's transcript gives nothing", ChatRecovery.rows(before: [TItem(kind: .user, text: "x")], transcript: "abc", homes: [home]) == nil
              && ChatRecovery.rows(before: kept, transcript: "nope", homes: [home]) == nil, "")
        var older = kept
        older[0].at = t0.addingTimeInterval(-50)
        check("recovery: a fork whose transcript begins later than its rows gets nothing twice", ChatRecovery.rows(before: older, transcript: "abc", homes: [home]) == nil, "")
        let files = ChatFiles(root: URL(fileURLWithPath: home + "/data"))
        let single = URL(fileURLWithPath: home + "/data/sessions.json"), there = files.olderDir.appendingPathComponent("sessions.json")
        try? FileManager.default.createDirectory(at: single.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("[]".utf8).write(to: single)
        files.setAside(single); files.setAside(single)
        check("chats: the old single file is put aside, whole, and only once", !FileManager.default.fileExists(atPath: single.path) && FileManager.default.contents(atPath: there.path) == Data("[]".utf8), "")
        try? FileManager.default.removeItem(at: files.olderDir)
        files.prepare()
        let id = UUID(), many = rows(200), past = ChatRecovery.putAway(many, id, files)
        // What you sent while it worked is an attachment there; what the app sent by itself isn't yours.
        func q(_ text: String, _ mode: String = "prompt") { line(["type": "attachment", "attachment": ["type": "queued_command", "commandMode": mode, "prompt": [["type": "text", "text": text]], "source_uuid": "src-\(n)"]]) }
        lines = []; n = 0
        line(["type": "user", "message": ["content": "Build it\n\n---\n(From Coworker Code, not from the user.) …"]])
        line(["type": "assistant", "message": ["id": "a", "content": [["type": "tool_use", "id": "x1", "name": "Bash", "input": [String: Any]()]]]])
        q("and test it too")
        q("a finished task", "task-notification")
        line(["type": "assistant", "message": ["id": "b", "content": [["type": "text", "text": "On it"]]]])
        for text in ["The last turn stopped because the account hit its usage limit. The conversation has moved", "Coworker Code was closed while you were working on this, so", SessionStore.leftPrompt, "(From Coworker Code.) Keep working"] { line(["type": "user", "message": ["content": text]]) }
        line(["type": "assistant", "message": ["id": "c", "content": [["type": "tool_use", "id": "x2", "name": "Bash", "input": [String: Any]()]]]])
        try? lines.joined(separator: "\n").write(toFile: dir + "/def.jsonl", atomically: true, encoding: .utf8)
        var tail = TItem(id: "x2", kind: .tool); tail.at = t0.addingTimeInterval(99)
        let mine = ChatRecovery.rows(before: [tail], transcript: "def", homes: [home])
        check("recovery: a message sent while it worked comes back too", mine?.filter { $0.kind == .user }.map(\.text) == ["Build it", "and test it too"], "\(mine?.filter { $0.kind == .user }.map(\.text) ?? [])")

        // The chat itself, from its file to its beginning. New rows don't end the search, nor does a disk that refuses.
        let store = AppModel.shared.sessions, live = SessionStore.files, fm = FileManager.default
        let acct = Account(id: "claude:" + home, provider: .claude, home: home, host: nil, name: "r", email: "r@test.example")
        let saved = AppModel.shared.accounts.setForTests([acct])
        defer { AppModel.shared.accounts.restoreForTests(saved) }
        lines = []; n = 0
        for turn in 0..<900 {
            line(["type": "user", "message": ["content": "Ask \(turn)"]])
            line(["type": "assistant", "message": ["id": "m\(turn)", "content": [["type": "tool_use", "id": "t\(turn)", "name": "Bash", "input": [String: Any]()]]]])
            line(["type": "assistant", "message": ["id": "r\(turn)", "content": [["type": "text", "text": "Reply \(turn)"]]]])
        }
        try? lines.joined(separator: "\n").write(toFile: dir + "/long.jsonl", atomically: true, encoding: .utf8)
        let s = store.create(provider: .claude, cwd: "/tmp", accountId: acct.id, title: "Cut")
        defer { store.delete(s) }
        s.engineId = "long"
        for turn in 400..<900 {
            for (k, o) in [(TItem.Kind.user, 0), (.tool, 1), (.assistant, 2)] {
                var it = TItem(id: k == .tool ? "t\(turn)" : UUID().uuidString, kind: k, text: k == .tool ? "" : k == .user ? "Ask \(turn)" : "Reply \(turn)")
                it.at = t0.addingTimeInterval(Double(turn * 3 + o)); it.meta[k == .user ? "msg" : "uuid"] = "u\(turn * 3 + o)"; it.status = k == .tool ? "done" : nil
                s.append(it)
            }
        }
        store.saveNow(all: true); store.flushSaves()
        // As an older build leaves it: 1,500 rows and not a word about what came before; then a row more.
        if var old = try? JSONSerialization.jsonObject(with: Data(contentsOf: live.rows(s.id))) as? JSON { old["past"] = nil; try? JSONSerialization.data(withJSONObject: old).write(to: live.rows(s.id)) }
        s.unloadRows()
        s.append(TItem(kind: .note, text: "Continuing"))
        store.saveNow(all: true); store.flushSaves()
        s.unloadRows()
        s.loadRows()
        check("recovery: a cut chat that went on is still known as cut", s.cut && s.mayBeCut && s.rowCount == 1501 && live.parts(s.id).isEmpty, "\(s.cut) \(s.rowCount)")
        for i in 0..<700 { s.append(TItem(kind: .note, text: "more \(i)")) }
        store.saveNow(all: true); store.flushSaves()
        check("recovery: none of its rows are put away before its beginning is known", live.parts(s.id).isEmpty && whole(s.id)?.items.count == 2201, "\(live.parts(s.id).count)")
        // The disk refuses: it stays to be done.
        try? fm.createDirectory(at: live.olderDir, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: live.olderDir.path)
        wait { await s.recover() }
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: live.olderDir.path)
        store.saveNow(all: true); store.flushSaves()
        s.unloadRows(); s.loadRows()
        check("recovery: refused by the disk, it is tried again", s.cut && s.rowCount == 2201, "\(s.cut) \(s.rowCount)")
        wait { await s.loadEarlier(until: nil) }
        store.saveNow(all: true); store.flushSaves()
        let asked = s.items.filter { $0.kind == .user }.map(\.text)
        check("recovery: the chat is whole again, in order, nothing twice", asked == (0..<900).map { "Ask \($0)" } && Set(s.items.map(\.id)).count == s.items.count && !s.cut && !s.hasEarlier, "\(asked.count)")
        s.unloadRows(); s.loadRows()
        check("recovery: and stays so", !s.cut && !s.mayBeCut && s.outline.asks == 900 && (whole(s.id)?.items.count ?? 9999) <= 1500, "\(s.outline.asks) \(whole(s.id)?.items.count ?? -1)")
        // Asked for while the launch is looking for it: it waits, and has it.
        let t = store.create(provider: .claude, cwd: "/tmp", accountId: acct.id, title: "Cut too")
        defer { store.delete(t) }
        t.engineId = "long"
        t.items = Array(s.items.suffix(1500).filter { $0.kind != .note })
        for i in t.items.count..<1500 { t.append(TItem(kind: .note, text: "more \(i)")) }
        store.saveNow(all: true); store.flushSaves()
        if var old = try? JSONSerialization.jsonObject(with: Data(contentsOf: live.rows(t.id))) as? JSON { old["past"] = nil; try? JSONSerialization.data(withJSONObject: old).write(to: live.rows(t.id)) }
        t.unloadRows(); t.loadRows()
        let wasCut = t.cut, inMemory = t.items.count
        wait {
            let looks = Task { await t.recover() }
            while !t.recovering, t.cut { await Task.yield() }
            await t.loadEarlier(until: nil)
            await looks.value
        }
        check("recovery: older rows asked for meanwhile come in too", wasCut && inMemory == 1500 && t.items.first?.text == "Ask 0" && t.items.count > 1500 && !t.hasEarlier, "\(wasCut) \(inMemory) \(t.items.count) \(t.hasEarlier)")
        check("recovery: they are put away as older rows", past?.count == many.count && files.part(id, endingAt: many.count)?.items.last?.id == many.last?.id && files.parts(id).count == 4, "\(files.parts(id).count)")
    }

    private static func small(_ check: Check) {
        var c = RecentCache<Int, Int>(100)
        for i in 0..<60 { c[i] = i }
        for _ in 0..<5 { for i in 0..<40 { _ = c[i] } }
        for i in 100..<110 { c[i] = i }
        check("cache: the 50 used last stay when it fills up", (0..<40).allSatisfy { c[$0] == $0 } && c.count <= 100, "\(c.count)")

        check("find: a search that found nothing before starts at the newest hit", FindInChat.sameHit(0, of: [], in: ["a", "b", "c"]) == 2 && FindInChat.sameHit(1, of: ["b", "c"], in: ["a", "b", "c"]) == 2
              && FindInChat.sameHit(1, of: ["b", "c"], in: []) == 1, "")

        let all = rows(60)
        var ok = true, last = all.count
        while last > 0 {
            let at = TranscriptWindow.start(all, tall: 700, before: last)
            if at >= last || !(at == 0 || (all[at].parent == nil && [.user, .assistant].contains(all[at].kind))) { ok = false; break }
            last = at
        }
        check("page: each part begins at a message or a reply, and they reach the chat's first row", ok, "\(last)")
        let large: [(tall: CGFloat, edge: Bool)] = (0..<12).map { (986, $0.isMultiple(of: 2)) }
        let far = TranscriptWindow.limit(distance: 9000, view: 1000)
        let above = TranscriptWindow.keep(large, dropping: false, spare: 7000, most: far)
        let below = TranscriptWindow.keep(large, dropping: true, spare: 7000, most: far)
        check("page: a few tall replies are evicted at message boundaries on either side, with two screens to spare",
              above == 6..<12 && below == 0..<6, "\(above) \(below)")
        check("page: a short scroll and an unmeasured page keep the normal row budget",
              TranscriptWindow.limit(distance: 3700, view: 1000) == TranscriptWindow.most
              && TranscriptWindow.limit(distance: 9000, view: 0) == TranscriptWindow.most, "")
        // Compact: turns folded to a few lines fill the page; what isn't folded counts in full.
        let at = TranscriptWindow.folded(all, tall: 1500), shown = CompactEntry.entries(TranscriptWindow.rows(Array(all[at...])), open: [])
        let turns = shown.filter { if case .turn = $0 { return true }; return false }.count
        check("compact page: as many folded turns as fill it", all[at].kind == .user && turns >= 14 && turns <= 18, "\(turns)")
        let alone = all.filter { $0.kind != .user }, from = TranscriptWindow.folded(alone, tall: 1500)
        let tall = alone[from...].reduce(CGFloat(0)) { $0 + ($1.parent == nil && $1.kind == .assistant ? TranscriptWindow.height($1) : 0) }
        check("compact page: replies with no message of yours before them count in full", from > 0 && tall <= 1700, "\(tall)")
        var steps = 0
        last = all.count
        while last > 0, steps < 200 { let n = TranscriptWindow.folded(all, tall: 1800, before: last); if n >= last { break }; last = n; steps += 1 }
        check("compact page: going up reaches the chat's first row", last == 0 && steps < 12, "\(last) \(steps)")
        check("compact page: a turn you opened counts in full", TranscriptWindow.folded(all, tall: 1500, open: Set(all.filter { $0.kind == .user }.map(\.id))) > at, "")
        check("page: a finished thought with nothing in it draws no row", TranscriptWindow.rows([TItem(kind: .thinking), TItem(kind: .assistant, text: "Hi")]).count == 1, "")
        // Each of three helpers that is done wakes the chat for a moment, and it says nothing.
        do {
            let ask = TItem(kind: .user, text: "Fill them in"), says = TItem(kind: .assistant, text: "Three helpers are at it."), done = TItem(kind: .assistant, text: "All three are filled in.")
            let ends = (0..<5).map { _ in TItem(kind: .result) }
            var list = TItem(kind: .tool), ran = TItem(kind: .tool)
            (list.toolName, list.toolInput) = ("mcp__coworker-code__update_checklist", #"{"advance":true}"#)
            (ran.toolName, ran.status) = ("Bash", "done")
            func ids(_ items: [TItem]) -> [String] { TranscriptWindow.rows(items).map { $0.id.replacingOccurrences(of: "tools-", with: "") } }
            let quiet = [ask, says, ends[0], TItem(kind: .assistant), ends[1], list, ends[2]], f = TranscriptView.facts(quiet)
            check("page: a turn that left nothing in the chat leaves no line with its time", ids(quiet + [done, ends[3]]) == [ask, says, ends[0], done, ends[3]].map(\.id), "\(ids(quiet + [done, ends[3]]).count)")
            check("page: and the answer before it keeps its buttons", f.newestResult == ends[0].id && !f.noReply.contains(ends[0].id) && f.noReply.isEmpty, "\(f.noReply.count)")
            check("page: one that ran something, or that you asked for, says how long it took", ids([ask, ends[0], ran, ends[1], ask, ends[2]]) == [ask, ends[0], ran, ends[1], ask, ends[2]].map(\.id), "")
        }
    }

    /// Runs async work to its end from a check, without holding the main thread.
    static func wait(_ work: @escaping @MainActor () async -> Void) {
        var done = false
        Task { await work(); done = true }
        let until = Date().addingTimeInterval(20)
        while !done, Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }

    /// Let scheduled UI work run until its observable change arrives, with a bound for missing callbacks.
    static func eventually(_ ready: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(4)
        while !ready() {
            guard Date() < deadline else { return false }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        return true
    }

    /// Lets what was started run: `seconds` at least, and as long as a few trips to another thread and back take. A fixed
    /// 0.05 s was too short on a busy Mac, and other checks failed on every run.
    static func settle(_ seconds: Double) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        wait { for _ in 0..<12 { await Task.detached {}.value } }
    }
}
