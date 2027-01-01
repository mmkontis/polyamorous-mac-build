import AppKit

// Questions from outside the app: a program on this Mac (Night Shift) that needs a yes or a no from you puts one file per
// question into questions/ in the app's data folder and reads your answer from a file of the same name in answers/
// (README.md, Programs outside the app). They are rows on the page Needs you and nothing more: no sound, no notification.
// The app opens and starts nothing for them, and never deletes a question: the program that asked takes both files away.

/// One question as its file says it. The words are shown as they are, never read as Markdown.
struct OutsideQuestion: Decodable, Equatable {
    var id: UUID
    var from: String
    var ask: String
    var about: String?
    var detail: String?
    var chat: UUID?
    var can: [String]
    var at: Date

    enum Key: String, CodingKey { case id, from, ask, about, detail, chat, can, at }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Key.self)
        func line(_ s: String, _ most: Int) -> String { s.components(separatedBy: .newlines).map { Self.plain($0).trimmed }.filter { !$0.isEmpty }.joined(separator: " ").clipped(most) }
        id = try c.decode(UUID.self, forKey: .id)
        from = line(try c.decode(String.self, forKey: .from), 40)
        if Self.taken.contains(from.lowercased().filter(\.isLetter)) { from = "A program" }
        ask = line(try c.decode(String.self, forKey: .ask), 120)
        about = try c.decodeIfPresent(String.self, forKey: .about).map { line($0, 160) }?.nilIfEmpty
        detail = try c.decodeIfPresent(String.self, forKey: .detail).map(Self.plain)?.trimmed.clipped(600).nilIfEmpty
        chat = try c.decodeIfPresent(UUID.self, forKey: .chat)
        // The answers the app knows, in its own order.
        let words = try c.decode([String].self, forKey: .can)
        can = ["yes", "no", "ok"].filter(words.contains)
        // With or without fractions of a second: JavaScript always writes them.
        guard let when = Dates.parse(try c.decode(String.self, forKey: .at)), !from.isEmpty, !ask.isEmpty, !can.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: d.codingPath, debugDescription: "nothing to ask"))
        }
        at = when
    }

    /// Names a program can't have: it would pass for the app itself, or for one of its agents.
    static let taken: Set = [AppInfo.name.lowercased().filter(\.isLetter), "coworkercode", "coworker", "claude", "claudecode", "codex", "chatgpt", "openai", "anthropic", "antigravity", "assistant", "macos", "apple", "system"]

    /// Without the characters nobody sees: control characters, those that turn the words after them around, and letters that
    /// are never drawn, which an agent would read all the same. Four of them stay: emoji and some languages are written with
    /// them.
    static func plain(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.compactMap { c in
            if c == "\n" || ["\u{200C}", "\u{200D}", "\u{FE0E}", "\u{FE0F}"].contains(c) { return c }
            let p = c.properties
            return p.isBidiControl || p.isDefaultIgnorableCodePoint || (0xFFF9...0xFFFB).contains(c.value) ? nil : p.generalCategory == .control ? " " : c
        }))
    }

    /// `name`: its file's, without the ending. The answer's file gets the same.
    func item(_ name: String) -> NeedsYouItem {
        NeedsYouItem(id: "outside|" + id.uuidString, session: chat ?? id, kind: .outside, itemId: name, title: about ?? from, need: ask, detail: detail,
                     steps: can, at: at, provider: .claude, cwd: "", accountId: "", source: from)
    }
}

@MainActor
final class OutsideQuestions {
    static let shared = OutsideQuestions(Paths.support, index: .shared)
    nonisolated static let most = 30, mostBytes = 64 * 1024

    let folder: URL, answers: URL
    private let index: NeedsYouIndex
    private var watch: DispatchSourceFileSystemObject?
    /// For so long after an answer no click counts: the rows move up when one goes, and the second click of a double click
    /// answered the next question, unread.
    var pause = max(0.6, NSEvent.doubleClickInterval)
    private var answered = -Double.infinity

    init(_ support: URL, index: NeedsYouIndex) {
        folder = support.appendingPathComponent("questions", isDirectory: true)
        answers = support.appendingPathComponent("answers", isDirectory: true)
        self.index = index
    }

    /// Only the app that owns the data folder shows them.
    func start(owns: Bool? = nil) {
        guard owns ?? Lifecycle.ownsData, watch == nil else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = open(folder.path, O_EVTONLY)
        if fd >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
            src.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.look() } }
            src.setCancelHandler { close(fd) }
            src.resume()
            watch = src
        }
        look()
    }

    func stop() { watch?.cancel(); watch = nil }

    /// The open questions, as rows. One that has an answer is done, whether or not its file is still there. The newest files
    /// first: old ones that nobody took away would keep a new question from ever being shown.
    func look() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let names = files.filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix(".") }
            .map { ($0.lastPathComponent, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }
            .sorted { $0.1 > $1.1 }.map(\.0)
        var found: [NeedsYouItem] = []
        for n in names where found.count < Self.most && !FileManager.default.fileExists(atPath: answers.appendingPathComponent(n).path) {
            let name = String(n.dropLast(5))
            guard let id = UUID(uuidString: name), let q = Self.read(folder.appendingPathComponent(n)), q.id == id else { continue }
            found.append(q.item(name))
        }
        index.outside = found
    }

    /// Only a file of its own, no link and nothing that would keep the app waiting, and never more of it than it may have.
    nonisolated static func read(_ u: URL) -> OutsideQuestion? {
        let fd = open(u.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size <= mostBytes, let d = try? file.read(upToCount: mostBytes) else { return nil }
        return try? JSONDecoder().decode(OutsideQuestion.self, from: d)
    }

    private struct Answer: Encodable { var id: String; var answer: String; var at: Date }

    /// Your click: the answer is written whole or not at all, once, and then the row goes. False when it couldn't be written:
    /// the row stays and says so.
    @discardableResult
    func answer(_ e: NeedsYouItem, _ word: String) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        guard e.kind == .outside, e.steps.contains(word), let name = e.itemId, now - answered >= pause else { return true }
        let u = answers.appendingPathComponent(name + ".json")
        if !FileManager.default.fileExists(atPath: u.path) {
            try? FileManager.default.createDirectory(at: answers, withIntermediateDirectories: true)
            guard let d = try? JSONEncoder.iso.encode(Answer(id: name, answer: word, at: Date())), (try? d.write(to: u, options: .atomic)) != nil else { return false }
        }
        answered = now
        look()
        return true
    }
}

// MARK: - checks (--units)

@MainActor
enum OutsideQuestionTests {
    /// Two as Night Shift asks them, for the page's pictures.
    static func show(chat: UUID) {
        // Before the launch does, which would put the folder's own questions in the place of these.
        OutsideQuestions.shared.start()
        NeedsYouIndex.shared.outside = [
            json(UUID(), chat: chat, ago: 60),
            json(UUID(), ask: "Two of last night's five jobs didn't run", about: "shop", detail: "Every account was at its limit from 03:10. They are first in line tonight.", can: #"["ok"]"#, ago: 200),
        ].compactMap { try? JSONDecoder().decode(OutsideQuestion.self, from: Data($0.utf8)) }.map { $0.item($0.id.uuidString) }
    }

    /// So many of them as files, above whatever else needs you, for the checks in the window.
    static func put(_ n: Int, in folder: URL) {
        for i in 0..<n {
            let id = UUID()
            try? Data(json(id, about: "shop, Bug \(i + 1)", ago: Double(i) - 60).utf8).write(to: folder.appendingPathComponent(id.uuidString + ".json"), options: .atomic)
        }
    }

    private static func json(_ id: UUID, from: String = "Night Shift", ask: String = "Put this fix on a branch?", about: String = "shop, Bug 12: Search breaks when nothing is typed",
                             detail: String = "The new test fails on the old code and passes on the new one.", chat: UUID? = nil, can: String = #"["yes", "no"]"#, ago: Double = 0) -> String {
        #"{"id": "\#(id.uuidString)", "from": "\#(from)", "ask": "\#(ask)", "about": "\#(about)", "detail": "\#(detail)", "can": \#(can)\#(chat.map { #", "chat": "\#($0.uuidString)""# } ?? "")"#
            + #", "at": "\#(Date().addingTimeInterval(-ago).ISO8601Format())"}"#
    }

    static func unitChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ n: String, _ ok: Bool, _ d: String = "") { report("outside questions: " + n, ok, d) }
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("cc-outside-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        // Without any account: whatever a check here gets wrong, no agent starts.
        let accounts = AppModel.shared.accounts, saved = accounts.setForTests([])
        defer { accounts.restoreForTests(saved) }
        let store = SessionStore(), key = "needsYouSeen.test." + UUID().uuidString
        store.sessions = []
        let index = NeedsYouIndex(store: store, isJob: { _ in false }, seenKey: key), q = OutsideQuestions(root, index: index)
        defer { q.stop(); UserDefaults.standard.removeObject(forKey: key) }
        func until(_ f: () -> Bool) { let end = Date().addingTimeInterval(3); while !f(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
        /// As a program does it: under a name with a dot first, then renamed.
        func put(_ text: String, _ name: String) {
            try? Data(text.utf8).write(to: q.folder.appendingPathComponent("." + name))
            try? fm.moveItem(at: q.folder.appendingPathComponent("." + name), to: q.folder.appendingPathComponent(name))
        }
        func put(_ id: UUID, _ text: String) { put(text, id.uuidString + ".json") }
        func clear() { for f in (try? fm.contentsOfDirectory(at: q.folder, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: f) } }

        q.start(owns: false)
        check("a second copy of the app doesn't look for any", !fm.fileExists(atPath: q.folder.path))
        q.pause = 0
        q.start(owns: true)
        check("the folder is made, and is empty", fm.fileExists(atPath: q.folder.path) && index.items.isEmpty)
        let id = UUID(), chat = AgentSession(provider: .claude, title: "Night", accountId: "", cwd: "/tmp")
        store.sessions = [chat]
        put(id, json(id, chat: chat.id, ago: 60))
        until { index.count == 1 }
        var row = index.items.first
        check("a file is a row as it comes, and counts", index.count == 1 && row?.kind == .outside && row?.source == "Night Shift" && row?.need == "Put this fix on a branch?" && row?.steps == ["yes", "no"]
              && row?.title.hasPrefix("shop, Bug 12") == true && row?.detail?.hasPrefix("The new test") == true, "\(index.items)")
        check("Open chat only for a chat that is there", row.flatMap(index.session) === chat)
        if let row { index.allow(row); index.deny(row); index.dismiss(row); index.reply(row, "yes") }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        check("nothing but its own buttons answers it, and nothing goes to the chat it names", index.count == 1 && !fm.fileExists(atPath: q.answers.path) && !NeedsYouItem.Kind.outside.soft && chat.items.isEmpty && chat.state == .idle, "\(chat.items.map(\.text))")

        // The answer.
        if let row { q.answer(row, "ok"); q.answer(row, "Yes") }
        check("an answer it doesn't take isn't written", !fm.fileExists(atPath: q.answers.path) && index.count == 1)
        if let row { q.answer(row, "yes") }
        let u = q.answers.appendingPathComponent(id.uuidString + ".json"), first = try? Data(contentsOf: u)
        let said = first.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: String] }
        check("a click writes the answer, whole, and the row goes", said?["id"] == id.uuidString && said?["answer"] == "yes" && said?.count == 3 && Dates.parse(said?["at"]).map { abs($0.timeIntervalSinceNow) < 5 } == true && index.items.isEmpty,
              first.map { String(decoding: $0, as: UTF8.self) } ?? "no file")
        if let row { q.answer(row, "no") }
        check("once: a second click changes nothing", first != nil && (try? Data(contentsOf: u)) == first && (try? fm.contentsOfDirectory(atPath: q.answers.path)) == [u.lastPathComponent])
        check("the question's file is left to the program", fm.fileExists(atPath: q.folder.appendingPathComponent(id.uuidString + ".json").path))
        q.look()
        check("one that has an answer isn't shown", index.items.isEmpty)
        clear()

        // The rows move up when one goes.
        let two = [UUID(), UUID()]
        for (n, id) in two.enumerated() { put(id, json(id, ago: Double(n))) }
        q.look()
        let hand = OutsideQuestions(root, index: index), both = index.items
        func written(_ id: UUID) -> Bool { fm.fileExists(atPath: q.answers.appendingPathComponent(id.uuidString + ".json").path) }
        for e in both { hand.answer(e, "yes") }
        check("a double click answers one question, not the next as well", hand.pause >= 0.6 && both.count == 2 && two.filter(written).count == 1 && index.items == Array(both.dropFirst()), "\(hand.pause) \(two.map(written))")
        clear()
        // Its row in a list, and a click on it there.
        if var named = both.first {
            named.session = chat.id
            let was = AppModel.shared.selection
            index.pick(named)
            check("a click in the list goes to its row on the page", index.picked == named.id && AppModel.shared.selection == .needsYou)
            AppModel.shared.selection = was
            index.picked = nil
            named.kind = .question
            let open = named.isOpen(.session(chat.id))
            named.kind = .outside
            check("it is never marked as the open chat, and says who asks", open && !named.isOpen(.session(chat.id)) && named.listed.hasPrefix("Night Shift: shop, Bug 12"), named.listed)
        }
        // A file where the folder for the answers should be.
        let id3 = UUID(), stuck = OutsideQuestions(root.appendingPathComponent("stuck", isDirectory: true), index: index)
        try? fm.createDirectory(at: stuck.folder, withIntermediateDirectories: true)
        try? Data(json(id3).utf8).write(to: stuck.folder.appendingPathComponent(id3.uuidString + ".json"))
        try? Data().write(to: stuck.answers)
        stuck.look()
        let kept = index.items.first
        check("an answer that can't be written says so, and the row stays", kept.map { !stuck.answer($0, "yes") } == true && index.items.first == kept)
        try? fm.removeItem(at: stuck.answers)
        check("and it can be given again right away", kept.map { stuck.answer($0, "yes") } == true && index.items.isEmpty)

        // What is no question.
        func alone(_ text: String) -> [NeedsYouItem] { let id = UUID(); put(id, text.replacingOccurrences(of: "ID", with: id.uuidString)); q.look(); defer { clear() }; return index.items }
        func with(_ can: String) -> [NeedsYouItem] { let id = UUID(); put(id, json(id, can: can)); q.look(); defer { clear() }; return index.items }
        let words = [#"["no"]"#, #"["ok"]"#, #"["always", "no", "yes", "no"]"#, #"["always"]"#, "[]"].map { with($0).first?.steps ?? [] }
        check("only the app's own answers, and none is no question", words == [["no"], ["ok"], ["yes", "no"], [], []], "\(words)")
        let bad = ["", "{", "[]", #"{"id": "ID"}"#, json(UUID()), json(UUID(), ask: " ").replacingOccurrences(of: "\"id\": \"[^\"]*\"", with: "\"id\": \"ID\"", options: .regularExpression)]
        check("broken ones are skipped", bad.allSatisfy { alone($0).isEmpty })
        check("the least there can be: no about, no detail, no chat", alone(#"{"id": "ID", "from": "Night Shift", "ask": "Go on?", "can": ["yes"], "at": "2026-12-24T03:10:00.123Z"}"#).first.map { $0.title == "Night Shift" && $0.detail == nil && index.session($0) == nil } == true)
        let left = UUID(), other = UUID(), links = UUID(), most = UUID(), over = UUID(), folder = UUID(), pipe = UUID()
        put(left, "{")
        put(json(other), "." + other.uuidString + ".json")
        let real = root.appendingPathComponent("real.json")
        try? Data(json(links).utf8).write(to: real)
        try? fm.createSymbolicLink(at: q.folder.appendingPathComponent(links.uuidString + ".json"), withDestinationURL: real)
        try? fm.createDirectory(at: q.folder.appendingPathComponent(folder.uuidString + ".json"), withIntermediateDirectories: true)
        mkfifo(q.folder.appendingPathComponent(pipe.uuidString + ".json").path, 0o600)
        func sized(_ id: UUID, _ bytes: Int) { let t = json(id); put(id, t + String(repeating: " ", count: bytes - t.utf8.count)) }
        sized(most, OutsideQuestions.mostBytes); sized(over, OutsideQuestions.mostBytes + 1)
        q.look()
        check("no links, folders or pipes, and nothing over 64 KB", index.items.map(\.itemId) == [most.uuidString], "\(index.items.map(\.itemId))")
        check("and all of them are left alone", (try? fm.contentsOfDirectory(atPath: q.folder.path))?.count == 7 && (try? String(contentsOf: q.folder.appendingPathComponent(left.uuidString + ".json"), encoding: .utf8)) == "{")
        clear()
        for _ in 0..<40 { let id = UUID(); put(id, json(id)) }
        q.look()
        check("30 at most", index.count == 30, "\(index.count)")
        let last = UUID(uuidString: "FFFFFFFF-FFFF-4FFF-BFFF-FFFFFFFFFFFF")!
        put(last, json(last))
        q.look()
        check("and a new one is among them, however many old ones are left", index.count == 30 && index.items.contains { $0.itemId == last.uuidString }, "\(index.count)")
        clear()

        // Long ones, and words that would mean something elsewhere.
        let long = String(repeating: "word ", count: 400)
        row = alone(json(UUID(), from: long, ask: "One\\ntwo " + long, about: long, detail: long).replacingOccurrences(of: "\"id\": \"[^\"]*\"", with: "\"id\": \"ID\"", options: .regularExpression)).first
        // The three dots of a clipped text come after it.
        check("long words are cut", row?.source?.count == 41 && row?.need.count == 121 && row?.title.count == 161 && row?.detail?.count == 601 && row?.need.hasPrefix("One two") == true, "\(row?.source?.count ?? 0) \(row?.need.count ?? 0) \(row?.title.count ?? 0) \(row?.detail?.count ?? 0)")
        row = alone(json(UUID(), from: "Night\u{202E} Shift\\u0000", detail: "One\\ntwo\\u0007\u{2066}").replacingOccurrences(of: "\"id\": \"[^\"]*\"", with: "\"id\": \"ID\"", options: .regularExpression)).first
        check("characters nobody sees are left out", row?.source == "Night Shift" && row?.detail == "One\ntwo", "\(row?.source?.debugDescription ?? "-") \(row?.detail?.debugDescription ?? "-")")
        let names = [AppInfo.name, "Coworker Code", "  claude  code ", "CODEX", "Night Shift", "Claudette"].map { name in
            alone(json(UUID(), from: name).replacingOccurrences(of: "\"id\": \"[^\"]*\"", with: "\"id\": \"ID\"", options: .regularExpression)).first?.source ?? "-"
        }
        check("a program can't take the app's name or an agent's", names == ["A program", "A program", "A program", "A program", "Night Shift", "Claudette"], "\(names)")
        // The program takes its question back.
        let gone = UUID()
        put(gone, json(gone))
        until { index.count == 1 }
        let had = index.count
        clear()
        until { index.items.isEmpty }
        check("a question whose file goes leaves the page", had == 1 && index.items.isEmpty)
        q.stop()
    }
}
