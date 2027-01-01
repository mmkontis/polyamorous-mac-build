import Foundation

// A chat's rows, apart from the chat. 437 chats held 370 MB of rows (tool inputs and outputs, mostly): the app kept
// all of them in memory (730 MB), read all of them at launch (4.5 s), and wrote all of them again on every save,
// because a chat's "has it changed" mark was a JSON text whose keys come out in another order each time (23 Dec 2026:
// 1.2 GB written during one six-second reply, and the freezes that came with it).
//
// Now a chat is two files. `sessions/<id>.json` is the chat, as before (an older build still reads it).
// `heads/<id>.json` is the same without its rows, plus an Outline: the few rows and counts the lists need. The app
// starts from the heads; a chat's rows are read when something asks for them and let go of again when it has been
// out of use for a while.
//
// Nothing of a chat is dropped any more: that file held the newest 1,500 rows and the ones before them were lost with
// the next save, your first messages included (30 of 437 chats had lost their beginning, one of them 85% of it). A
// long chat's older rows go to `older/<id>/<from>-<to>.json`, 500 at a time, each written once and never again; they
// come back into the chat as you scroll up to them.

/// Says when a chat's rows changed, apart from the chat itself (its title, state, account). Only what draws rows
/// listens, so a streamed word redraws the open transcript and nothing else: the sidebar, the header, the text box
/// and every list used to redraw for each one.
@MainActor
final class RowFeed: ObservableObject {
    private var queued = false
    /// Streamed words show at most this often, however fast they come.
    let pace: Double

    init(pace: Double = 0.06) { self.pace = pace }

    func changed() { objectWillChange.send() }

    func streamed() {
        guard !queued else { return }
        queued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + pace) { [weak self] in
            MainActor.assumeIsolated {
                self?.queued = false
                self?.objectWillChange.send()
            }
        }
    }
}

/// What came before a chat's rows in memory (or in its file): how many, and what its lists need to know of them.
struct Past: Codable, Equatable, Sendable {
    var count = 0
    var asks = 0, ownAsks = 0
    var ended = false
    var firstAsk = "", firstOwnAsk = ""
    var lastAskedAt: Date?

    /// These rows came next.
    /// The same rows in a fork: nothing in them was written there.
    var inherited: Past {
        var p = self
        (p.ownAsks, p.firstOwnAsk, p.lastAskedAt) = (0, "", nil)
        return p
    }

    mutating func add<S: Sequence>(_ items: S) where S.Element == TItem {
        for it in items {
            count += 1
            if it.kind == .result { ended = true }
            guard it.kind == .user else { continue }
            asks += 1
            if firstAsk.isEmpty { firstAsk = it.text.clipped(2000) }
            guard it.meta["inherited"] != "1" else { continue }
            ownAsks += 1
            if firstOwnAsk.isEmpty { firstOwnAsk = it.text.trimmed.clipped(2000) }
            lastAskedAt = it.at
        }
    }
}

/// What the rest of the app needs to know about a chat whose rows are not in memory.
struct Outline: Codable, Equatable {
    var count = 0                   // how many rows it has
    var asks = 0                    // messages from you, inherited ones too
    var ownAsks = 0                 // the ones typed in this chat (not what a fork inherited)
    var ended = false               // it has a finished turn
    var firstAsk = ""               // the first message in the chat, and the first typed in it (Names, Suggestions)
    var firstOwnAsk = ""
    var lastAskedAt: Date?          // when you last wrote in it
    var lastEndAt: Date?            // when its last turn ended, or failed
    var looksCut = false            // the last message has no end of turn after it (Session.looksCutOff)
    /// The few rows the lists read, in order: your last message, the last replies, the last real row, the last end of
    /// turn and the last row. What works on "the newest rows" of a chat gives the same answer on these.
    var recent: [TItem] = []

    init() {}

    init(_ items: [TItem], past: Past = Past()) {
        count = past.count + items.count
        (asks, ownAsks, ended) = (past.asks, past.ownAsks, past.ended)
        (firstAsk, firstOwnAsk, lastAskedAt) = (past.firstAsk, past.firstOwnAsk, past.lastAskedAt)
        var keep = Set<Int>()
        var lastUser: Int?, lastTopUser: Int?, lastReply: Int?, lastTopReply: Int?, lastTopAny: Int?, lastReal: Int?, lastResult: Int?
        var endedSinceOwnAsk = true
        for (i, it) in items.enumerated() {
            let own = it.meta["inherited"] != "1", top = it.parent == nil
            switch it.kind {
            case .user:
                asks += 1
                if firstAsk.isEmpty { firstAsk = it.text.clipped(2000) }
                lastUser = i
                if top { lastTopUser = i }
                if own {
                    ownAsks += 1
                    if firstOwnAsk.isEmpty { firstOwnAsk = it.text.trimmed.clipped(2000) }
                    lastAskedAt = it.at
                    if top { endedSinceOwnAsk = false }
                }
            case .assistant:
                if top { lastTopAny = i }
                if own, it.text.contains(where: { !$0.isWhitespace }) {
                    lastReply = i
                    if top { lastTopReply = i }
                }
            case .result:
                ended = true
                lastEndAt = it.at
                if own, top { endedSinceOwnAsk = true }
                if top { lastResult = i }
            case .error:
                lastEndAt = it.at
                if own, top { endedSinceOwnAsk = true }
            default: break
            }
            // (A question it left open stands last and is kept below; what happened before it is, too.)
            if top, it.kind != .note, it.kind != .result, it.kind != .thinking, !it.asksLater { lastReal = i }
        }
        looksCut = !endedSinceOwnAsk
        if let i = items.lastIndex(where: \.asksLater) { keep.insert(i) }
        for i in [lastUser, lastTopUser, lastReply, lastTopReply, lastTopAny, lastReal, lastResult, items.indices.last] { if let i { keep.insert(i) } }
        recent = keep.sorted().map { i in
            var it = items[i]
            // The lists read a row's words and what kind it is, never a tool's whole input or output.
            if let t = it.toolInput, t.utf8.count > 2000 { it.toolInput = t.clipped(2000) }
            if let t = it.toolOutput, t.utf8.count > 2000 { it.toolOutput = t.clipped(2000) }
            if it.kind == .user, it.text.utf8.count > 4000 { it.text = it.text.clipped(4000) }
            it.live = false
            if it.status == "running" || it.blocks { it.status = "stopped" }
            return it
        }
    }
}

/// How a file looked when it was last read or written here: another size or time means something else wrote it.
struct FileStamp: Codable, Equatable {
    var size: Int
    var time: Double

    static func of(_ u: URL) -> FileStamp? {
        var st = stat()
        guard stat(u.path, &st) == 0 else { return nil }
        return FileStamp(size: Int(st.st_size), time: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
    }

    /// Times survive a trip through JSON to the microsecond.
    func matches(_ o: FileStamp) -> Bool { size == o.size && abs(time - o.time) < 0.001 }
}

/// A chat without its rows, as `heads/<id>.json` holds it.
struct SessionHead: Codable {
    var format = SessionHead.current
    var record: SessionRecord       // its `items` left empty
    var outline: Outline
    var rows: FileStamp?            // sessions/<id>.json when this was written; nil when that write failed

    static let current = 1          // raised when an Outline means something else: every head is then made again
}

/// The chats on disk. Everything here works on values, away from the main thread.
struct ChatFiles: Sendable {
    let root: URL
    var rowsDir: URL { root.appendingPathComponent("sessions", isDirectory: true) }
    var headsDir: URL { root.appendingPathComponent("heads", isDirectory: true) }
    var wordsDir: URL { root.appendingPathComponent("chat-words", isDirectory: true) }
    var olderDir: URL { root.appendingPathComponent("older", isDirectory: true) }
    func rows(_ id: UUID) -> URL { rowsDir.appendingPathComponent(id.uuidString + ".json") }
    func head(_ id: UUID) -> URL { headsDir.appendingPathComponent(id.uuidString + ".json") }
    func words(_ id: UUID) -> URL { wordsDir.appendingPathComponent(id.uuidString + ".json") }

    func prepare() {
        for d in [rowsDir, headsDir, wordsDir] { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
    }

    /// `later`: its file is there but couldn't be opened just now, and it has no head to go by: left as it is.
    enum Found { case head(SessionHead), unreadable(URL), later(URL) }

    /// Every chat, from its head; one whose head is missing or older than its file is read whole, once, and gets one.
    func loadHeads(keepNew: Bool) -> [Found] {
        let files = ((try? FileManager.default.contentsOfDirectory(at: rowsDir, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
        guard !files.isEmpty else { return [] }
        if keepNew { prepare(); sweep() }
        let out = UnsafeMutableBufferPointer<Found?>.allocate(capacity: files.count)
        out.initialize(repeating: nil)
        defer { out.deinitialize(); out.deallocate() }
        nonisolated(unsafe) let slots = out
        // A few at a time: reading every chat whole at once would hold all of them in memory together.
        let lanes = min(6, max(2, ProcessInfo.processInfo.activeProcessorCount - 2))
        DispatchQueue.concurrentPerform(iterations: lanes) { lane in
            var i = lane
            while i < files.count {
                autoreleasepool { slots[i] = load(files[i], keepNew: keepNew) }
                i += lanes
            }
        }
        return out.compactMap { $0 }
    }

    private func load(_ u: URL, keepNew: Bool) -> Found {
        let stamp = FileStamp.of(u)
        let old = UUID(uuidString: u.deletingPathExtension().lastPathComponent).flatMap { try? Data(contentsOf: head($0)) }
            .flatMap { try? JSONDecoder.iso.decode(SessionHead.self, from: $0) }
        let same = stamp.flatMap { old?.rows?.matches($0) } == true
        if let old, same, old.format == SessionHead.current, !keepNew || FileManager.default.fileExists(atPath: words(old.record.id).path) { return .head(old) }
        // Out of file handles for a moment, say: nothing is wrong with the file.
        guard let d = try? Data(contentsOf: u) else { return old.map(Found.head) ?? .later(u) }
        guard let r = try? JSONDecoder.iso.decode(SessionRecord.self, from: d) else { return .unreadable(u) }
        // The rows are the ones the head was made from, and only what an outline means has changed: its name, pins,
        // archive date and goal may be newer than the ones in the long file.
        let h = SessionHead(record: same ? old!.record : Self.bare(r), outline: Outline(r.items, past: pastOf(r.id, r.past, r.items)), rows: stamp)
        if keepNew { _ = write(h) && writeWords(r.id, r.items) }
        return .head(h)
    }

    /// The one file that held every chat until 4 Dec 2026: put with the older rows, where nothing reads it. It isn't deleted.
    func setAside(_ single: URL) {
        guard FileManager.default.fileExists(atPath: single.path) else { return }
        try? FileManager.default.createDirectory(at: olderDir, withIntermediateDirectories: true)
        try? FileManager.default.moveItem(at: single, to: olderDir.appendingPathComponent(single.lastPathComponent))
    }

    /// What is left of chats that are gone: an older build deletes a chat's own file and knows nothing of the others.
    /// Not of the last week's, whatever happened to them.
    private func sweep() {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: rowsDir.path) else { return }
        let ids = Set(names.map { String($0.prefix(36)) }), old = Date().addingTimeInterval(-7 * 86_400)
        for dir in [headsDir, wordsDir, olderDir] {
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
                let u = dir.appendingPathComponent(name)
                guard UUID(uuidString: String(name.prefix(36))) != nil, !ids.contains(String(name.prefix(36))) || name.hasSuffix(".new"),
                      let at = (try? fm.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date, at < old else { continue }
                try? fm.removeItem(at: u)
            }
        }
    }

    /// A chat's rows, as they were saved. `busy`: the file is there and couldn't be opened just now; what the app shows
    /// instead must never be written over it. One that was read and makes no sense is set aside, and gone.
    enum Loaded { case rows(Rows), gone, busy }
    func loadRows(_ id: UUID) -> Loaded {
        let u = rows(id)
        guard let d = try? Data(contentsOf: u) else { return FileManager.default.fileExists(atPath: u.path) ? .busy : .gone }
        if var r = try? JSONDecoder.iso.decode(Rows.self, from: d) {
            // This build always says what came before the rows of a chat this long.
            r.cut = r.past == nil && r.items.count >= Self.oldLimit && parts(id).isEmpty
            r.past = pastOf(id, r.past, r.items)
            return .rows(r)
        }
        try? FileManager.default.moveItem(at: u, to: u.deletingPathExtension().appendingPathExtension("unread"))
        NSLog("Coworker Code: %@ could not be read and was set aside", u.lastPathComponent)
        return .gone
    }

    /// Whether the build that saved this chat last left background work of it running. The words are looked for first: a chat's
    /// file can be megabytes, and few have both.
    func leftRunning(_ id: UUID) -> Bool {
        guard let d = try? Data(contentsOf: rows(id), options: .mappedIfSafe) else { return false }
        for w in ["\"background\"", "\"running\""] where d.range(of: Data(w.utf8)) == nil { return false }
        guard let r = try? JSONDecoder.iso.decode(Rows.self, from: d) else { return false }
        return r.items.contains { $0.kind == .tool && $0.status == "running" && $0.meta["background"] == "1" }
    }

    /// Its rows as its file has them, for what ran when it was saved (KeptServers.guess).
    func savedRows(_ id: UUID) -> [TItem] {
        guard let d = try? Data(contentsOf: rows(id), options: .mappedIfSafe), d.range(of: Data("\"background\"".utf8)) != nil else { return [] }
        return (try? JSONDecoder.iso.decode(Rows.self, from: d))?.items ?? []
    }

    /// What only the chat's own file holds: the rows, what came before them, and the lists of names the agent reported.
    struct Rows: Decodable, Sendable {
        var items: [TItem]
        var info: InitInfo?
        var past: Past?
        /// Written by a build that kept 1,500 rows and dropped the ones before them (ChatRecovery).
        var cut = false
        enum CodingKeys: String, CodingKey { case items, info, past }
    }
    static let oldLimit = 1500

    // MARK: older rows

    /// 500 of a chat's older rows, and what came before them.
    struct Part: Codable, Sendable { var past: Past; var items: [TItem] }

    func parts(_ id: UUID) -> [(from: Int, to: Int, url: URL)] {
        let dir = olderDir.appendingPathComponent(id.uuidString, isDirectory: true)
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).compactMap { name in
            let n = name.replacingOccurrences(of: ".json", with: "").split(separator: "-").compactMap { Int($0) }
            return name.hasSuffix(".json") && n.count == 2 ? (n[0], n[1], dir.appendingPathComponent(name)) : nil
        }.sorted { $0.from < $1.from }
    }

    /// The part that ends where the rows in memory begin.
    func part(_ id: UUID, endingAt n: Int) -> Part? {
        guard let p = parts(id).last(where: { $0.to == n }), let d = try? Data(contentsOf: p.url) else { return nil }
        return try? JSONDecoder.iso.decode(Part.self, from: d)
    }

    func putAway(_ id: UUID, _ p: Part) -> Bool {
        let dir = olderDir.appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Left by a save that was cut off before the chat's own file was written: these are the same rows.
        for old in parts(id) where old.to > p.past.count { try? FileManager.default.removeItem(at: old.url) }
        let u = dir.appendingPathComponent(String(format: "%08d-%08d.json", p.past.count, p.past.count + p.items.count))
        guard let d = try? JSONEncoder.iso.encode(p), (try? d.write(to: u, options: .atomic)) != nil else { return false }
        // What Search reads of them.
        let mine = Self.words(p.items), ids = Set(mine.map(\.i))
        if !mine.isEmpty, let d = try? JSONEncoder().encode(loadOlderWords(id).filter { !ids.contains($0.i) } + mine) { try? d.write(to: olderWords(id), options: .atomic) }
        return true
    }

    /// All of a chat's older rows at once (ChatRecovery): in a folder beside the chat's, which takes its place once every
    /// part is there. A chat that has parts already keeps them.
    func putAway(_ id: UUID, all list: [Part]) -> Bool {
        let fm = FileManager.default, dir = olderDir.appendingPathComponent(id.uuidString, isDirectory: true)
        let new = olderDir.appendingPathComponent(id.uuidString + ".new", isDirectory: true)
        guard parts(id).isEmpty else { return false }
        try? fm.removeItem(at: new)
        do {
            try fm.createDirectory(at: new, withIntermediateDirectories: true)
            for p in list {
                try JSONEncoder.iso.encode(p).write(to: new.appendingPathComponent(String(format: "%08d-%08d.json", p.past.count, p.past.count + p.items.count)), options: .atomic)
            }
            try? fm.removeItem(at: dir)             // empty: it has no parts
            try fm.moveItem(at: new, to: dir)
        } catch { try? fm.removeItem(at: new); return false }
        if let d = try? JSONEncoder().encode(list.flatMap { Self.words($0.items) }) { try? d.write(to: olderWords(id), options: .atomic) }
        return true
    }

    /// The older rows of a chat a fork is made of, for the fork: clones, which take no room of their own.
    func cloneOlder(from: UUID, to: UUID, upTo n: Int) -> Bool {
        let fm = FileManager.default, dir = olderDir.appendingPathComponent(to.uuidString, isDirectory: true)
        let list = parts(from).filter { $0.to <= n }
        guard list.last?.to == n, parts(to).isEmpty else { return false }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for p in list { try fm.copyItem(at: p.url, to: dir.appendingPathComponent(p.url.lastPathComponent)) }
            return true
        } catch { try? fm.removeItem(at: dir); return false }
    }

    /// What came before the rows in a chat's own file. An older build leaves that out of the file: then it is worked out
    /// from where the parts end.
    private func pastOf(_ id: UUID, _ said: Past?, _ items: [TItem]) -> Past {
        if let said { return said }
        guard let last = parts(id).last, let d = try? Data(contentsOf: last.url), let p = try? JSONDecoder.iso.decode(Part.self, from: d) else { return Past() }
        var past = p.past
        past.add(p.items.prefix { $0.id != items.first?.id })
        return past
    }

    static func bare(_ r: SessionRecord) -> SessionRecord {
        var b = r
        b.items = []
        b.info = r.info?.slim
        return b
    }

    /// A chat to write: its record, its older rows that go to files of their own now, and its outline.
    struct Whole: Sendable { var record: SessionRecord; var parts: [Part] = []; var outline: Outline }

    /// The older rows, then the chat, its head and its words for Search. False when the disk refused any of it.
    func write(_ w: Whole) -> Bool {
        let r = w.record, outline = w.outline
        for p in w.parts where !putAway(r.id, p) { return false }
        guard let data = try? JSONEncoder.iso.encode(r), (try? data.write(to: rows(r.id), options: .atomic)) != nil else { return false }
        let head = write(SessionHead(record: Self.bare(r), outline: outline, rows: FileStamp.of(rows(r.id))))
        return writeWords(r.id, r.items) && head
    }

    /// Only the head: the rows on disk are the ones it describes. False when the disk refused it.
    func write(headOf r: SessionRecord, outline: Outline) -> Bool {
        write(SessionHead(record: r, outline: outline, rows: FileStamp.of(rows(r.id))))
    }

    private func write(_ h: SessionHead) -> Bool {
        (try? JSONEncoder.iso.encode(h)).map { (try? $0.write(to: head(h.record.id), options: .atomic)) != nil } ?? false
    }

    func remove(_ id: UUID) {
        for u in [rows(id), head(id), words(id), olderWords(id), olderDir.appendingPathComponent(id.uuidString)] { try? FileManager.default.removeItem(at: u) }
    }

    // MARK: what Search reads

    /// One message or reply, as Search reads it (ChatSearch): the rows themselves are mostly tool output.
    struct Word: Codable, Sendable { var i: String; var u: Bool; var t: String }

    static func words(_ items: [TItem]) -> [Word] {
        items.filter(ChatText.searched).map { Word(i: $0.id, u: $0.kind == .user, t: $0.text) }
    }

    private func writeWords(_ id: UUID, _ items: [TItem]) -> Bool {
        (try? JSONEncoder().encode(Self.words(items))).map { (try? $0.write(to: words(id), options: .atomic)) != nil } ?? false
    }

    func loadWords(_ id: UUID) -> [Word] { loadOlderWords(id) + read(words(id)) }
    func olderWords(_ id: UUID) -> URL { wordsDir.appendingPathComponent(id.uuidString + ".older.json") }
    func loadOlderWords(_ id: UUID) -> [Word] { read(olderWords(id)) }
    private func read(_ u: URL) -> [Word] { (try? Data(contentsOf: u)).flatMap { try? JSONDecoder().decode([Word].self, from: $0) } ?? [] }
}
