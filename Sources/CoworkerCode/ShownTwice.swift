import Foundation

// A picture an agent took to check its page, right over the page itself in the answer: the same thing twice (Minas, 26 Dec 2026: "it's
// weird that it has the artifact, very nice, same page, but it also shows a preview of it"). Once an answer shows something, the
// pictures of its turn that were made from it are left out of the folded calls; opened, the calls still have them.
//
// What a picture was made from is read from the calls before it, back through what stood in between: a page that only frames the
// real one in light and dark, a script that takes the pictures, a sheet put together from several.

/// What a turn's answers show that can be looked at: the names of its files, and its pages.
struct ShownInTurn {
    var files: Set<String> = [], pages: [SeenPage] = []
    var isEmpty: Bool { files.isEmpty && pages.isEmpty }

    mutating func add(_ p: SeenPage) { pages.append(p); if !p.file.isEmpty { files.insert(Trail.key(p.file)) } }
    mutating func add(_ s: ShownInTurn) { files.formUnion(s.files); pages += s.pages }

    init() {}
    init(_ refs: [ArtifactRef]) {
        for r in refs {
            if let p = SeenPage(r) { add(p); continue }
            for path in r.paths.isEmpty ? [r.path] : r.paths where !path.isEmpty {
                let f = ArtifactRef(path: path)
                // A table, a document or a sound isn't seen in the chat: a picture of it says more.
                if f.kind == .image || f.kind == .pdf || (f.kind == .web && !ArtifactRef.sounds.contains(f.ext)) { files.insert(Trail.key(path)) }
            }
        }
    }
}

/// What a picture was made from, as far as the calls before it tell.
struct Trail {
    var files: Set<String> = [], pages: [SeenPage] = []

    func leads(to s: ShownInTurn) -> Bool { !files.isDisjoint(with: s.files) || pages.contains { p in s.pages.contains { $0.same(as: p) } } }

    /// A file by its name; an index by its folder too, for there are many.
    static func key(_ path: String) -> String {
        let last = (path as NSString).lastPathComponent
        return last.hasPrefix("index.") ? ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent + "/" + last : last
    }

    static let pageEnds: Set<String> = ["html", "htm"], scriptEnds: Set<String> = ["js", "mjs", "cjs", "ts", "py", "sh", "rb", "swift"], pictureEnds: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "svg", "tiff"]
    static func end(_ name: String) -> String { (name as NSString).pathExtension.lowercased() }

    private static let named = try! NSRegularExpression(pattern: #"[^\s"'`=<>|;()\[\]{},]+\.(?:html?|svg|png|jpe?g|webp|gif|tiff|pdf|mp4|mov|m4v|webm|[mc]?js|ts|py|sh|rb|swift)\b"#, options: [.caseInsensitive])
    private static let address = try! NSRegularExpression(pattern: #"https?://(?:localhost|127\.0\.0\.1|0\.0\.0\.0)[^\s"'`<>()|;]*"#)
    private static let frame = try! NSRegularExpression(pattern: #"<(?:iframe|frame|embed|object)\b[^>]*?\b(?:src|data)\s*=\s*["']?([^"'\s>]+)"#, options: [.caseInsensitive])

    private static func all(_ r: NSRegularExpression, _ s: String, _ group: Int = 0) -> [String] {
        let ns = s as NSString
        return r.matches(in: s, range: NSRange(location: 0, length: min(ns.length, PageShots.most))).map { ns.substring(with: $0.range(at: group)) }
    }
    /// The files a text names, from the folder it is read in.
    static func names(_ s: String, in folder: String) -> [String] {
        guard s.contains(".") else { return [] }
        return all(named, s).map { w in PageShots.place(w.hasPrefix("file://") ? String(w.dropFirst(7)) : w, folder) }
    }
    static func pages(_ s: String) -> [SeenPage] { s.contains("://") ? all(address, s).map { SeenPage(address: $0) } : [] }

    /// What a page shows that isn't its own: what it frames, and in one without a word of its own all it names.
    static func held(_ html: String, in folder: String) -> (files: [String], pages: [SeenPage]) {
        let words = html.replacingOccurrences(of: #"(?is)<(style|script|title)\b.*?</\1>|<[^>]*>|\s+"#, with: "", options: .regularExpression)
        let s = words.count < 120 ? html : all(frame, html, 1).joined(separator: "\n")
        return (names(s, in: folder), pages(s))
    }

    /// What a command line writes into a file by `>` or tee: the text of its here-document, or the line that makes it.
    static func written(_ name: String, _ line: String) -> (text: String, here: Bool)? {
        guard let r = line.range(of: #"(?:>{1,2}|\btee(?:\s+-a)?\s)[ \t]*["']?[^\s"'<>|;&]*"# + NSRegularExpression.escapedPattern(for: name) + #"(?![\w.])"#, options: .regularExpression) else { return nil }
        let row = line.lineRange(for: r), whole = String(line[row])
        guard let h = whole.range(of: #"<<-?\s*["'\\]?[A-Za-z_]\w*"#, options: .regularExpression) else { return (whole, false) }
        let word = whole[h].drop { !($0.isLetter || $0 == "_") }
        var out = ""
        for l in line[row.upperBound...].split(separator: "\n", omittingEmptySubsequences: false) { if l.trimmingCharacters(in: .whitespaces) == word { break }; out += l + "\n" }
        return (out, true)
    }

    /// `out-$t.png` can be out-light.png.
    static func fits(_ word: String, _ name: String) -> Bool {
        guard word.contains(PageShots.hole) else { return false }
        let last = String(word.split(separator: "=").last ?? "").split(separator: "/").last.map(String.init) ?? ""
        let parts = last.split(separator: PageShots.hole, omittingEmptySubsequences: false).map(String.init)
        guard end(last) == end(name), (last as NSString).deletingPathExtension.filter({ $0.isLetter || $0.isNumber }).count > 1 else { return false }
        return name.range(of: "^" + parts.map(NSRegularExpression.escapedPattern).joined(separator: ".+") + "$", options: .regularExpression) != nil
    }

    /// Is this text in that one? Over the bytes: a chat's calls are long, and there are many.
    static func has(_ s: String, _ part: String) -> Bool {
        var s = s, part = part
        return s.withUTF8 { a in part.withUTF8 { b in b.count > 0 && b.count <= a.count && memmem(a.baseAddress!, a.count, b.baseAddress!, b.count) != nil } }
    }

    static let shoots = #"(?i)screenshot|pageshot|snapshot|\bshots?\b|playwright|puppeteer|chromium"#
}

extension PageBook {
    /// What a reply's tags show, read once for as long as the reply doesn't grow.
    func shown(_ it: TItem) -> (pages: [SeenPage], all: ShownInTurn) {
        let long = it.text.utf8.count
        if let t = tags[it.id], t.long == long { return (t.pages, t.all) }
        let refs = it.text.contains("<artifact") ? Artifacts.split(it.text).refs : []
        let p = refs.compactMap { SeenPage($0) }, s = ShownInTurn(refs)
        tags[it.id] = (long, p, s)
        return (p, s)
    }

    /// Marks the pictures that a turn's answers show already, and takes away the line to a page they give.
    func twice(_ out: inout [String: PagesOfRun], _ rows: [TranscriptRow], in items: [TItem], _ cwd: String) {
        func turn(_ part: ArraySlice<TranscriptRow>) {
            var shown = ShownInTurn()
            for case .item(let i) in part where i.kind == .assistant { shown.add(self.shown(i).all) }
            // The page the app put there itself. A server's can go again, so only the calls it stands under count on it.
            var gift: (page: SeenPage, row: String)?
            for r in part { if let p = out[r.id]?.given { gift = (p, r.id); break } }
            guard !shown.isEmpty || gift != nil else { return }
            for case .tools(let calls) in part {
                guard let first = calls.first, !AgentRun.starts(first) else { continue }
                let id = TranscriptRow.tools(calls).id
                var s = shown
                if let gift, !gift.page.file.isEmpty || gift.row == id { s.add(gift.page) }
                guard !s.isEmpty else { continue }
                // Only the newest one is drawn: looked at from there back, until one shows something else.
                var again: Set<String> = []
                for c in calls.reversed() where c.meta["images"]?.isEmpty == false {
                    guard again.count < Self.looks else { again.formUnion(calls.map(\.id)); break }
                    guard trail(c, items, cwd).leads(to: s) else { break }
                    again.insert(c.id)
                }
                if !again.isEmpty { out[id, default: PagesOfRun()].again = again }
                if let o = out[id]?.offer, s.pages.contains(where: { $0.same(as: o) }) { out[id]?.line = false }
            }
        }
        var from = rows.startIndex
        for i in rows.indices { if case .item(let x) = rows[i], x.kind == .user { turn(rows[from..<i]); from = i } }
        turn(rows[from...])
    }

    /// How many of a run's pictures are looked at, and how far back their makers are looked for.
    private static let looks = 3, far = 60

    func trail(_ it: TItem, _ items: [TItem], _ cwd: String) -> Trail {
        if let t = trails[it.id] { return t }
        guard it.status != "running", let at = items.lastIndex(where: { $0.id == it.id }) else { return Trail() }
        let t = follow(it, items, at, cwd)
        trails[it.id] = t
        return t
    }

    private func follow(_ it: TItem, _ items: [TItem], _ at: Int, _ cwd: String) -> Trail {
        var out = Trail()
        let before = items[max(0, at - Self.far)..<at]
        if let b = PageShots.browser(it), b.shot {
            // The page that browser went to last: what was pressed on it since doesn't make it another.
            if let p = b.page ?? before.reversed().lazy.compactMap({ x -> SeenPage? in
                guard let c = PageShots.browser(x), c.server == b.server, b.tab == nil || c.tab == b.tab || x.toolOutput?.contains(b.tab!) == true else { return nil }
                return c.page
            }).first { out.pages = [p]; if !p.file.isEmpty { out.files = [Trail.key(p.file)] } }
            return out
        }
        guard let pic = PageShots.picture(it) else { return out }
        let own = (pic as NSString).lastPathComponent
        out.files = [Trail.key(pic)]
        /// Names whose makers are still looked for, with how many steps they are from the picture.
        var want = [own: 0], known: Set<String> = [own], maker: String?
        func take(_ files: [String], _ pages: [SeenPage], _ step: Int, only: Set<String>? = nil) {
            for f in files where known.count < 40 {
                let n = (f as NSString).lastPathComponent, e = Trail.end(n)
                guard only?.contains(e) != false, known.insert(n).inserted else { continue }
                out.files.insert(Trail.key(f))
                if step < 4, Trail.pageEnds.contains(e) || Trail.scriptEnds.contains(e) || Trail.pictureEnds.contains(e) { want[n] = step + 1 }
            }
            if only == nil { for p in pages where !out.pages.contains(p) && out.pages.count < 12 { out.pages.append(p) } }
        }
        // Certain of which page it is: that page, and what it only frames.
        if let p = look(it, items, at, cwd) {
            (want, maker) = ([:], it.id)
            if p.file.isEmpty { out.pages = [p]; return out }
            take([p.file], [], 0); out.pages.append(p)
        }
        for x in before.reversed() where x.kind == .tool && x.toolName != "Read" && !want.isEmpty {
            guard let input = x.toolInput else { continue }
            let line = PageShots.line(x)
            var tried: Set<String> = []
            while let (name, step) = want.first(where: { !tried.contains($0.key) }) {
                tried.insert(name)
                let e = Trail.end(name), picture = Trail.pictureEnds.contains(e)
                let inside = Trail.has(input, name)
                guard inside || picture else { continue }
                guard let line else {
                    guard inside, let j = JSONText.decode(input) else { continue }
                    if let f = j.s("file_path") ?? j.s("path"), (f as NSString).lastPathComponent == name {
                        guard let s = j.s("content") ?? j.s("new_string") else { continue }
                        let folder = (f as NSString).deletingLastPathComponent
                        if Trail.pageEnds.contains(e) { let h = Trail.held(s, in: folder); take(h.files, h.pages, step) }
                        else if Trail.scriptEnds.contains(e) { take(Trail.names(s, in: folder), Trail.pages(s), step) }
                        if j.s("content") != nil { want[name] = nil }
                    } else if picture, j.s("file_path") == nil { take(Trail.names(input, in: cwd), Trail.pages(input), step); want[name] = nil }
                    continue
                }
                if !picture {
                    if let w = Trail.written(name, line) {
                        if !w.here { take(Trail.names(w.text, in: cwd), [], step, only: Trail.pageEnds) }
                        else if Trail.pageEnds.contains(e) { let h = Trail.held(w.text, in: cwd); take(h.files, h.pages, step) }
                        else { take(Trail.names(w.text, in: cwd), Trail.pages(w.text), step) }
                        want[name] = nil
                    } else if Trail.pageEnds.contains(e) {
                        for c in said(x, items, cwd) where ["cp", "mv", "python3", "python", "node", "perl", "ditto"].contains(PageShots.program(c)) {
                            let s = c.words.joined(separator: " ") + "\n" + c.script
                            if s.contains(name) { take(Trail.names(s, in: c.folder), [], step, only: Trail.pageEnds) }
                        }
                    }
                    continue
                }
                let made = said(x, items, cwd).filter { !PageShots.harmless.contains(PageShots.program($0)) }
                var texts = made.filter { c in c.script.contains(name) || c.words.contains { $0.contains(name) || Trail.fits($0, name) } }.map { ($0.words.joined(separator: " ") + "\n" + $0.script, $0.folder) }
                // Its name is only in what a command printed.
                if texts.isEmpty, !made.isEmpty, x.toolOutput.map({ Trail.has($0, name) }) == true { texts = [(line, cwd)] }
                guard !texts.isEmpty else { continue }
                for (s, folder) in texts { take(Trail.names(s, in: folder), Trail.pages(s), step) }
                // The pages of the whole line: `$m.png` of `for m in light dark`, or a script that was only just started.
                for c in made { take(Trail.names(c.words.joined(separator: " "), in: c.folder), [], step, only: Trail.pageEnds) }
                want[name] = nil
                if name == own { maker = x.id }
            }
        }
        // No page on the way, as when a script numbers its pictures: the newest command that takes any, in that folder, unless the
        // picture was made after it.
        if out.pages.isEmpty, !out.files.contains(where: { Trail.pageEnds.contains(Trail.end($0)) }) {
            let folder = (PageShots.place(pic, "/") as NSString).deletingLastPathComponent
            for x in before.reversed() where x.kind == .tool && x.toolName != "Read" {
                if x.id == maker { break }
                guard PageShots.line(x)?.range(of: Trail.shoots, options: .regularExpression) != nil else { continue }
                let list = said(x, items, cwd), all = list.map { ($0.words.joined(separator: " ") + "\n" + $0.script, $0.folder) }
                guard list.contains(where: { c in
                    (folder + "/").hasPrefix(c.folder + "/") || c.words.contains { w in w.contains("/") && { $0 == folder || $0.hasPrefix(folder + "/") }(PageShots.place(w.split(separator: "=").last.map(String.init) ?? w, c.folder)) }
                }) else { continue }
                for (s, f) in all { out.files.formUnion(Trail.names(s, in: f).map(Trail.key)); out.pages += Trail.pages(s) }
                break
            }
        }
        return out
    }
}
