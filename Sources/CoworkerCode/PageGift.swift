import SwiftUI

// A page an agent made and looked at belongs in the chat. Agents are told to give it at once (AgentPrompts.artifacts), and they
// forget: a page with voice samples was ready at 15:12 and still not in its chat at 15:54, another came five minutes after it
// was done (Minas, 26 Dec 2026: "they prepared the page for the samples but don't give me the page inside the chat"). So the app
// puts it there itself, live, under the calls that had it open, and by the answer once the turn is over. It goes when the agent
// gives a page of its own.
//
// Only one at a time, and never a page the agent only looked at: its file changed since the chat began, isn't in a folder for
// passing things and wasn't brought from the web, or a server of this Mac gives it. `--page-gifts DIR` tells what it does to saved chats.

extension SeenPage {
    /// The same page, by whatever way it was opened: its file, or the server that gives that file.
    func same(as o: SeenPage) -> Bool {
        if file.isEmpty == o.file.isEmpty { return file.isEmpty ? port != nil && port == o.port : file == o.file }
        return stem == o.stem
    }

    var port: Int? { URL(string: address).flatMap(PageTrouble.port) }
    /// "listen" of /x/listen.html and of http://localhost:4000/listen; an address with no name is its index.
    private var stem: String {
        let path = file.isEmpty ? URL(string: address)?.path ?? "" : file
        let last = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return last.isEmpty || last == "/" ? "index" : last.lowercased()
    }

    /// A page of a tag, nil for a tag of anything else.
    init?(_ ref: ArtifactRef) {
        if ref.isPage, let u = ref.options["url"] { self.init(address: u) }
        else if ref.widget == nil, ["html", "htm"].contains(ref.ext) { self.init(file: PageShots.place(ref.path, "/")) }
        else { return nil }
    }

    /// Made in this chat, as far as its file tells; for passing things, or somebody else's code, it isn't one to show.
    func made(since: Date, in cwd: String) -> Bool {
        guard !file.isEmpty else { return true }
        let own = PageShots.place(cwd, "/"), parts = Set(file.split(separator: "/").map(String.init))
        guard file.hasPrefix(own + "/") || !["/private/tmp/", "/private/var/", "/tmp/"].contains(where: file.hasPrefix) else { return false }
        guard parts.isDisjoint(with: ["node_modules", ".build", "coverage", "playwright-report", "test-results", "fixtures"]) else { return false }
        return changed.map { $0 >= since } ?? false
    }

    /// As you would open it: without what a test puts behind its address.
    var plain: SeenPage { SeenPage(file: file, address: String(address.prefix { $0 != "?" && $0 != "#" })) }

    var changed: Date? { file.isEmpty ? nil : (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date }
}

extension TranscriptRow {
    /// Its first item, by its id.
    var first: String? { switch self { case .item(let i): i.id; case .tools(let c): c.first?.id } }
}

extension PageBook {
    private func given(_ it: TItem) -> [SeenPage] { shown(it).pages }

    /// Puts the page nobody gave into the run it belongs to, when that one is drawn.
    /// `used`: you are doing something in it, so it stays where it is.
    func gift(_ out: inout [String: PagesOfRun], _ rows: [TranscriptRow], in items: [TItem], _ cwd: String, now: Date, used: (SeenPage) -> Bool) {
        let end = items.last, top = rows.first.flatMap(\.first), sign = "\(top ?? "") \(items.count) \(end?.id ?? "") \(end?.status ?? "") \(end.map { $0.kind == .assistant ? given($0).count : 0 } ?? 0)"
        if wantedAt != sign {
            let was = wanted
            (wantedAt, wanted) = (sign, find(items, cwd, now, top: top))
            if let was, let w = wanted, was.page == w.page, was.call != w.call, used(w.page) { wanted = was }
        }
        guard let (page, call) = wanted, let home = rows.last(where: { if case .tools(let c) = $0 { return c.contains { $0.id == call } }; return false }) else { return }
        for (id, r) in out where r.offer?.same(as: page) == true { out[id]?.line = false }        // no second way to it
        out[home.id, default: PagesOfRun()].given = page
        out[home.id]?.asOf = page.changed
    }

    private static let along = 10

    /// The page to put into the chat, and a call of the run it stands under: while a turn works, its first calls that had the page
    /// open, and in a long one every tenth run after them; once turns have ended, the last calls of the newest one, so it is by the
    /// answer. Never past what you wrote next.
    /// `top`: the first item drawn. A page that would stand over what you wrote above it isn't looked for.
    private func find(_ items: [TItem], _ cwd: String, _ now: Date, top: String? = nil) -> (page: SeenPage, call: String)? {
        guard let began = items.first?.at else { return nil }
        let rows = TranscriptWindow.rows(items)
        func calls(_ i: Int) -> [TItem]? { if case .tools(let c) = rows[i], let f = c.first, !AgentRun.starts(f) { return c }; return nil }
        func kind(_ i: Int) -> TItem.Kind? { if case .item(let x) = rows[i] { return x.kind }; return nil }
        var page: SeenPage?, last = 0, first = 0, over = top == nil
        for i in rows.indices.reversed() {
            if rows[i].first == top { over = true }
            if page == nil, over, top != nil, kind(i) == .user { return nil }
            if let page {
                if kind(i) == .user || kind(i) == .result { break }
                if let c = calls(i), looked(c, page, items, cwd) { first = i }
            } else if let c = calls(i), let p = c.reversed().lazy.compactMap({ x in self.opened(x, in: items, cwd).last { !$0.file.isEmpty || now.timeIntervalSince(x.at) < Self.served } }).first,
                      p.made(since: began, in: cwd), looked(c, p, items, cwd), !fetched(p, items) { (page, last, first) = (p, i, i) }
        }
        guard let page, let at = calls(first)?.first.flatMap({ c in items.lastIndex { $0.id == c.id } }) else { return nil }
        // Given already since you last wrote, or any page given after this one was open: the agent has chosen.
        let asked = items[..<at].lastIndex { $0.kind == .user && $0.parent == nil } ?? 0
        for i in items.indices[asked...] where items[i].kind == .assistant && items[i].parent == nil {
            let tags = given(items[i])
            if i > at ? !tags.isEmpty : tags.contains(where: { $0.same(as: page) }) { return nil }
        }
        let end = rows.indices[last...].dropFirst().first { kind($0) == .user } ?? rows.count
        let ended = rows.indices[last..<end].last { kind($0) == .result }
        var home = ended.flatMap { r in rows.indices[last..<r].last { calls($0) != nil } } ?? first
        // A turn can go on for an hour, over many accounts.
        let since = rows.indices[home..<end].filter { calls($0) != nil }
        home = since[(since.count - 1) / Self.along * Self.along]
        return calls(home)?.first.map { (page.plain, $0.id) }
    }

    /// Some call of the run had it on a screen. A script that only has an address in it, as when code is being changed, had not.
    private func looked(_ calls: [TItem], _ p: SeenPage, _ items: [TItem], _ cwd: String) -> Bool {
        calls.contains { it in
            guard opened(it, in: items, cwd).contains(where: { $0.same(as: p) }) else { return false }
            guard PageShots.line(it) != nil else { return true }
            return said(it, items, cwd).contains { c in
                if c.script.isEmpty, !PageShots.quiet.contains(PageShots.program(c)), c.words.dropFirst().contains(where: { PageShots.page($0, in: c.folder)?.same(as: p) == true }) { return true }
                return ([c.script] + c.words).contains { s in
                    s.range(of: Self.browsers, options: .regularExpression) != nil && PageShots.scriptPages(s, in: c.folder).contains { $0.same(as: p) }
                }
            }
        }
    }
    private static let browsers = #"(?i)playwright|puppeteer|selenium|chromium|webkit|\bgoto\s*\(|newPage|loadURL|Page\.navigate|safari"#

    /// Brought from the web by the chat, not made in it: somebody else's page is never opened for you.
    private func fetched(_ p: SeenPage, _ items: [TItem]) -> Bool {
        guard !p.file.isEmpty else { return false }
        let name = (p.file as NSString).lastPathComponent
        return items.contains { it in
            guard it.kind == .tool, let s = it.toolInput, s.contains(name), let l = PageShots.line(it), l.range(of: Self.brings, options: .regularExpression) != nil else { return false }
            // Cut at the ends of commands only: an address has & in it.
            return l.components(separatedBy: CharacterSet(charactersIn: ";\n")).flatMap { $0.components(separatedBy: " && ") }.contains { part in
                part.contains(name) && part.range(of: #"\b(?:curl|wget)\b"#, options: .regularExpression) != nil && part.range(of: Self.elsewhere, options: .regularExpression) != nil
            } || (l.range(of: #"urlopen|urlretrieve|requests\.get|httpx\."#, options: .regularExpression) != nil && l.range(of: Self.elsewhere, options: .regularExpression) != nil)
        }
    }
    private static let brings = #"\b(?:curl|wget)\b|urlopen|urlretrieve|requests\.get|httpx\."#
    /// An address that isn't on this Mac, or one only the shell knows.
    private static let elsewhere = #"https?://(?!localhost|127\.|0\.0\.0\.0|\[::1)|\$\{?\w*(?i:url)"#
}

/// The page the app put into the chat: as one the agent gave. A server that stopped takes it away again: nobody promised it.
struct GivenPage: View {
    let page: SeenPage
    let asOf: Date?
    let chat: UUID
    @ObservedObject private var live: LivePage
    /// The picture its calls had, for when the page is gone.
    private let instead: ToolPicture?
    private let ref: ArtifactRef, place: FilePlace

    /// One place for as long as it is the same page, so it moves down with the chat without being loaded again.
    private static func place(_ ref: ArtifactRef, _ chat: UUID) -> FilePlace { FilePlace(chat: chat, item: "given", file: ref.id) }
    static func used(_ page: SeenPage, _ chat: UUID) -> Bool {
        LivePages.shared.known(place(page.ref(), chat)).map { $0.web != nil && ($0.touched || $0.playing) } ?? false
    }

    init(page: SeenPage, asOf: Date?, chat: UUID, instead: ToolPicture? = nil) {
        (self.page, self.asOf, self.chat, self.instead) = (page, asOf, chat, instead)
        let ref = page.ref(), place = Self.place(ref, chat)
        (self.ref, self.place) = (ref, place)
        live = ref.isPage ? LivePages.shared.page(place, ref, URL(string: page.address) ?? ref.url, .remote) : LivePages.shared.page(place, ref, ref.pageURL, .page)
    }

    var body: some View {
        if live.trouble != .stopped, live.arrived || page.there {
            FileOnPage(ref: ref, place: place).onChange(of: asOf) { live.renewUnlessUsed() }
        } else if let instead { instead }
    }
}
