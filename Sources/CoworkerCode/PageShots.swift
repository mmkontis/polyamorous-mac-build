import Foundation

// A picture an agent took of a page is a picture: its buttons do nothing (Minas, 25 Dec 2026: "instead of giving me a live preview
// of the HTML, so I can interactively test this out, it gives me a screenshot"). The app never learns which page it is of, but the
// command that took it nearly always says so: `pageshot page/voice.html out/page.png`, `--screenshot=$D/a.png "file://$F"`,
// `page.goto("http://localhost:4180/")`. Read here, with the command's own folders and variables.
//
// Two answers, never mixed up. The page is the picture's own when the very command that made the picture names it and no other.
// Any other page the agent had open is only offered under the picture, by its name.

/// A page an agent looked at: a file on this Mac, or an address a server on this Mac answers at.
struct SeenPage: Hashable {
    var file = ""
    var address = ""
    /// What followed the file's name: "?mode=swipe", "#end".
    var state = ""

    /// Its name: the page's own title, else its file (with its folder when it is an index), or the address without http.
    var name: String {
        if file.isEmpty { return address.replacingOccurrences(of: #"^https?://"#, with: "", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
        if let t = PageShots.title(file) { return t }
        let last = (file as NSString).lastPathComponent
        return last.hasPrefix("index.") ? ((file as NSString).deletingLastPathComponent as NSString).lastPathComponent + "/" + last : last
    }

    /// It can be opened now: the file is still there, or its server still answers.
    var there: Bool {
        if !file.isEmpty { return FileManager.default.fileExists(atPath: file) }
        guard let u = URL(string: address) else { return false }
        return PageShots.answers(u.port ?? (u.scheme == "https" ? 443 : 80))
    }
}

/// What a run of calls says about pages: the page the picture shown for it was taken of, and the one to offer under it.
struct PagesOfRun: Equatable {
    var ofPicture: SeenPage?
    var offer: SeenPage?
    /// The offer's line stands here: a page has one line in a turn, under the newest calls that had it open.
    var line = false
    /// The page itself stands here, live: the agent made it, had it open and hasn't given it (PageGift.swift).
    var given: SeenPage?
    /// When its file last changed: it is loaded again then.
    var asOf: Date?
    /// The calls whose pictures show what the turn's answer shows itself (ShownTwice.swift).
    var again: Set<String> = []
}

enum PageShots {
    // MARK: a command, read

    /// One simple command: its words as the shell hands them over, `hole` in place of what only the shell knows.
    struct Command: Equatable { var words: [String] = [], folder = "", script = "" }
    /// A longer one isn't read: it is a file being written, more or less.
    static let most = 60_000
    static let hole: Character = "\u{1}"

    /// A command line cut into its simple commands, with ~, its own variables and `cd` worked out. What a here-document holds is
    /// the script of the command it goes to.
    static func commands(_ line: String, in folder: String, home: String = NSHomeDirectory()) -> [Command] { read(line, in: folder, home: home).list }

    /// The same, and the folder the shell stands in after it.
    static func read(_ line: String, in folder: String, home: String = NSHomeDirectory()) -> (list: [Command], end: String) {
        guard line.utf8.count <= most else { return ([], folder) }
        var vars: [String: String] = ["HOME": home, "PWD": folder], cwd = folder
        var kept: [([String: String], String)] = [], out: [Command] = [], words: [String] = []
        var word = "", began = false, waiting: [(end: String, tabs: Bool)] = [], script = ""
        let s = Array(line)
        var i = 0

        func put(_ c: Character) { word.append(c); began = true }
        func endWord() { if began { words.append(word) }; word = ""; began = false }
        func endCommand() {
            endWord()
            defer { words = []; script = "" }
            // NAME=value, alone or before the command.
            var rest = words[...]
            if rest.first == "export" { rest = rest.dropFirst() }
            while let w = rest.first, let e = w.firstIndex(of: "="), e > w.startIndex, w[..<e].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }), !w.first!.isNumber {
                vars[String(w[..<e])] = String(w[w.index(after: e)...]); rest = rest.dropFirst()
            }
            // The words before a command that only say how it is run.
            while let w = rest.first, ["then", "do", "else", "time", "nohup", "nice", "command", "exec", "!", "if", "while"].contains(w) {
                rest = rest.dropFirst()
                while w == "nice", let o = rest.first, o.hasPrefix("-") || Int(o) != nil { rest = rest.dropFirst() }
            }
            guard let first = rest.first else { return }
            if first == "cd" { cwd = place(rest.dropFirst().first { !$0.hasPrefix("-") } ?? home, cwd); vars["PWD"] = cwd; return }
            out.append(Command(words: Array(rest), folder: cwd, script: script))
        }
        /// `$NAME`, `${NAME}`; anything cleverer, and `$(…)`, is a hole.
        func dollar() {
            guard i + 1 < s.count else { put("$"); return }
            began = true
            if s[i + 1] == "(" {
                var deep = 0, j = i + 1
                while j < s.count { if s[j] == "(" { deep += 1 } else if s[j] == ")" { deep -= 1; if deep == 0 { break } }; j += 1 }
                word.append(hole); i = min(j, s.count - 1); return
            }
            if s[i + 1] == "{" {
                let end = s[i...].firstIndex(of: "}") ?? s.count - 1, name = String(s[min(i + 2, end)..<end])
                word += vars[name] ?? String(hole); i = end; return
            }
            var j = i + 1
            while j < s.count, s[j].isASCII, s[j].isLetter || s[j].isNumber || s[j] == "_" { j += 1 }
            guard j > i + 1 else { if s[i + 1].isASCII, "@*#?$!".contains(s[i + 1]) { word.append(hole); i += 1 } else { put("$") }; return }
            word += vars[String(s[(i + 1)..<j])] ?? String(hole)
            i = j - 1
        }

        while i < s.count {
            let c = s[i]
            switch c {
            case "\\":
                if i + 1 < s.count { i += 1; if s[i] != "\n" { put(s[i]) } }
            case "'":
                began = true
                let end = s[(i + 1)...].firstIndex(of: "'") ?? s.count
                word += String(s[min(i + 1, end)..<end]); i = end
            case "\"":
                began = true; i += 1
                while i < s.count, s[i] != "\"" {
                    if s[i] == "\\", i + 1 < s.count, "\"\\$`\n".contains(s[i + 1]) { i += 1; if s[i] != "\n" { word.append(s[i]) } }
                    else if s[i] == "$" { dollar() }
                    else { word.append(s[i]) }
                    i += 1
                }
            case "$": dollar()
            case "`":
                i = s[(i + 1)...].firstIndex(of: "`") ?? s.count; word.append(hole); began = true
            case "~" where !began || word.hasSuffix("="):
                if i + 1 == s.count || "/ \n;".contains(s[i + 1]) { word += home; began = true } else { put(c) }
            case "#" where !began:
                while i < s.count, s[i] != "\n" { i += 1 }
                continue
            case "<" where i + 1 < s.count && s[i + 1] == "<" && !(i + 2 < s.count && s[i + 2] == "<"):
                endWord(); i += 2
                let tabs = i < s.count && s[i] == "-"
                if tabs { i += 1 }
                while i < s.count, s[i] == " " { i += 1 }
                var end = ""
                while i < s.count, !" \n;|&<>()".contains(s[i]) { if !"'\"\\".contains(s[i]) { end.append(s[i]) }; i += 1 }
                if !end.isEmpty { waiting.append((end, tabs)) }
                continue
            case "\n" where !waiting.isEmpty:
                // What follows is text for the command before it, up to a line with nothing but the word.
                i += 1
                for w in waiting {
                    while i < s.count {
                        let end = s[i...].firstIndex(of: "\n") ?? s.count, l = String(s[i..<end])
                        i = min(end + 1, s.count)
                        if (w.tabs ? l.trimmingCharacters(in: .whitespaces) : l) == w.end { break }
                        script += l + "\n"
                    }
                }
                waiting = []
                endCommand()
                continue
            case " ", "\t", "\r": endWord()
            case ">", "<":
                // Where its output goes is no word of the command.
                if word.allSatisfy(\.isNumber) { word = ""; began = false }
                endWord(); i += 1
                while i < s.count, "> &|".contains(s[i]) { i += 1 }
                while i < s.count, !" \n;|&<>()".contains(s[i]) { i += 1 }
                continue
            case ";", "\n", "&", "|":
                // The rest of this line belongs to it still when a here-document is on its way.
                if waiting.isEmpty { endCommand() } else { endWord(); words.append("|") }
            case "(" where !began: endCommand(); kept.append((vars, cwd))
            case "(": word = ""; began = false; words = []          // NAME() { … }
            case ")": endCommand(); if let k = kept.popLast() { (vars, cwd) = k }
            case "{" where !began && (i + 1 == s.count || " \n".contains(s[i + 1])), "}" where !began: endCommand()
            default: put(c)
            }
            i += 1
        }
        endCommand()
        while let k = kept.popLast() { (vars, cwd) = k }
        return (out, cwd)
    }

    /// A path as the command means it: from its folder, /tmp as macOS has it, no "..".
    static func place(_ p: String, _ folder: String) -> String {
        if p.contains(hole) { return p }
        guard p.hasPrefix("/") || !folder.contains(hole) else { return folder + "/" + p }
        let full = p.hasPrefix("/") ? p : folder + "/" + p
        let s = (full as NSString).standardizingPath
        for t in ["/tmp", "/var"] where s == t || s.hasPrefix(t + "/") { return "/private" + s }
        return s
    }

    // MARK: pages and pictures in it

    /// Commands that only move, list, print or change files: a page they name isn't one the agent looked at.
    static let quiet: Set<String> = ["cp", "mv", "rm", "ls", "cat", "git", "rsync", "zip", "unzip", "tar", "scp", "grep", "rg", "sed", "stat", "file", "ditto", "touch", "du", "find", "chmod", "curl", "wget",
                                     "wc", "head", "tail", "diff", "cmp", "tidy", "prettier", "eslint", "jq", "md5", "shasum", "xattr", "test", "[", "[[", "echo", "printf", "trash", "ln", "awk", "perl", "tee", "cut",
                                     "sort", "for", "mkdir", "xargs", "sips", "mdls", "kill", "pkill", "pgrep", "lsof", "magick", "convert", "montage", "compare", "ffmpeg", "ffprobe", "strings", "export", "set", "unset", "less", "bat", "code", "|"]
    /// Of those, the ones that leave a picture as it was: the search for what made it goes on before them.
    static let harmless: Set<String> = ["ls", "cat", "grep", "stat", "file", "du", "find", "wc", "head", "tail", "md5", "shasum", "test", "[", "[[", "echo", "printf", "mdls", "open", "rm", "mkdir", "touch", "git", "diff", "cmp", "for"]

    static func program(_ c: Command) -> String { (c.words.first.map { ($0 as NSString).lastPathComponent }) ?? "" }

    /// The page a word is, when it is one: an .html file, or an address on this Mac. `known` keeps a hole out.
    static func page(_ word: String, in folder: String) -> SeenPage? {
        var w = word
        if w.hasPrefix("-"), let e = w.firstIndex(of: "=") { w = String(w[w.index(after: e)...]) }
        guard !w.contains(hole), w.count < 1000, !w.contains(where: { $0.isWhitespace || "<>{}`|*".contains($0) }) else { return nil }
        if let u = URL(string: w), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            guard let h = u.host?.lowercased(), ["localhost", "127.0.0.1", "0.0.0.0", "[::1]", "::1"].contains(h) || h.hasSuffix(".localhost") else { return nil }
            // What a program asks for is no page to look at.
            let ext = (u.path as NSString).pathExtension.lowercased(), parts = u.path.split(separator: "/")
            guard ext.isEmpty || ext == "html" || ext == "htm", !parts.contains(where: { ["api", "json", "health", "healthz", "_next"].contains($0) }) else { return nil }
            return SeenPage(address: w)
        }
        var state = ""
        if let q = w.firstIndex(where: { $0 == "?" || $0 == "#" }) { state = String(w[q...]); w = String(w[..<q]) }
        guard w.lowercased().hasSuffix(".html") || w.lowercased().hasSuffix(".htm") else { return nil }
        if w.lowercased().hasPrefix("file://") { w = String(w.dropFirst(7)); w = w.removingPercentEncoding ?? w; if !w.hasPrefix("/") { return nil } }
        else if w.contains("://") { return nil }
        let p = place(w, folder)
        return p.hasPrefix("/") && !p.contains(hole) && (p as NSString).deletingPathExtension.last != "/" ? SeenPage(file: p, state: state) : nil
    }

    private static let opens = try! NSRegularExpression(pattern: #"(?:(?:\b(?:goto|navigate|visit|loadURL|newPage)|(?<!\bio|codecs)\.open)\s*\(\s*f?|["']?\b(?:url|page|address)["']?\s*[:=]\s*f?)["'`]([^"'`\s]+)["'`]"#)
    /// The pages a script opens: page.goto("…"), {"page": "…"}. Python's own open("…") only reads the file.
    static func scriptPages(_ s: String, in folder: String, home: String = NSHomeDirectory()) -> [SeenPage] {
        guard s.contains("htm") || s.contains("://") else { return [] }
        var out: [SeenPage] = []
        let ns = s as NSString
        for m in opens.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let w = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: "$HOME", with: home)
            // Something only the script knows: another page, but which one can't be told.
            let p = w.contains("$") || w.contains("{") ? (w.contains("htm") || w.contains("://") ? SeenPage(address: "?") : nil) : page(w, in: folder)
            if let p, !out.contains(p) { out.append(p) }
        }
        return out
    }

    /// Does a word of a command mean this picture? A hole in front of a whole name is passed over: `$D/a.png` is /…/shot.Ocod/a.png.
    static func means(_ word: String, _ picture: String, in folder: String) -> Bool {
        var w = word
        if let e = w.lastIndex(of: "="), w.hasPrefix("-") || w[..<e].allSatisfy({ $0.isLetter || $0.isNumber || "_-".contains($0) }) { w = String(w[w.index(after: e)...]) }
        if let h = w.lastIndex(of: hole) {
            let rest = w[w.index(after: h)...]
            return rest.hasPrefix("/") && rest.count > 4 && picture.hasSuffix(rest)
        }
        return place(w, folder) == place(picture, "/")
    }

    /// What a command says about a picture it made or touched.
    enum Word: Equatable { case nothing, page(SeenPage), unsure }

    static func about(_ picture: String, _ list: [Command]) -> Word {
        let name = (picture as NSString).lastPathComponent
        var said = Word.nothing
        for c in list {
            let p = program(c)
            if c.words.contains(where: { means($0, picture, in: c.folder) }) {
                if harmless.contains(p) { continue }
                let pages = Set(c.words.dropFirst().compactMap { page($0, in: c.folder) })
                // Written again later in the same line: the later one counts.
                said = pages.count == 1 && !quiet.contains(p) && c.script.isEmpty ? .page(pages.first!) : .unsure
            } else if let s = ([c.script] + c.words.filter { $0.contains(name) }).first(where: { $0.contains(name) }) {
                if harmless.contains(p) { continue }
                let pages = scriptPages(s, in: c.folder)
                said = pages.count == 1 && pages[0].address != "?" && shoots(s, name) && !assembles(s) ? .page(pages[0]) : .unsure
            }
        }
        return said
    }

    /// In a script: the picture's name stands right after the word that takes it.
    static func shoots(_ s: String, _ name: String) -> Bool {
        s.range(of: #"(?i)(?:screenshot|snapshot|capture|\bshot)[^\n]{0,60}["'`/]"# + NSRegularExpression.escapedPattern(for: name), options: .regularExpression) != nil
    }
    /// It puts pictures together: what it makes is of more than a page.
    static func assembles(_ s: String) -> Bool { s.range(of: #"cv2\.|Image\.|hstack|vstack|montage|magick|sharp\("#, options: .regularExpression) != nil }

    /// The pages a command line had open, the newest last.
    static func opened(_ list: [Command]) -> [SeenPage] {
        var out: [SeenPage] = []
        for c in list {
            var here: [SeenPage] = []
            if !quiet.contains(program(c)), c.script.isEmpty { here = c.words.dropFirst().compactMap { page($0, in: c.folder) } }
            // One that only writes a script into a file hasn't run it yet.
            if !["cat", "tee"].contains(program(c)) { for s in [c.script] + c.words.filter({ $0.contains("\"") || $0.contains("'") }) { here += scriptPages(s, in: c.folder).filter { $0.address != "?" } } }
            for p in here { out.removeAll { $0 == p }; out.append(p) }
        }
        return out
    }

    // MARK: a call

    /// The command line of a call, nil for one that runs none.
    static func line(_ it: TItem) -> String? {
        guard it.kind == .tool, let input = it.toolInput, let n = it.toolName?.lowercased(), n.hasPrefix("bash") || n == "shell" || n.contains("command") || n == "exec" else { return nil }
        guard input.hasPrefix("{"), let j = JSONText.decode(input) else { return input }
        return j.s("command") ?? j.s("cmd") ?? (j["command"] as? [String])?.last
    }

    /// The file a call read a picture from.
    static func picture(_ it: TItem) -> String? {
        guard it.kind == .tool, it.meta["images"]?.isEmpty == false, let input = it.toolInput else { return nil }
        guard input.hasPrefix("{"), let j = JSONText.decode(input) else { return input.hasPrefix("/") && !input.contains("\n") ? input : nil }
        return ["file_path", "path", "AbsolutePath"].lazy.compactMap { j.s($0) }.first { $0.hasPrefix("/") }
    }

    /// A browser's own call (an MCP server's): its server, the page it goes to, its tab, and whether it is a picture.
    static func browser(_ it: TItem) -> (server: String, page: SeenPage?, tab: String?, shot: Bool, acts: Bool)? {
        guard it.kind == .tool, let n = it.toolName, n.hasPrefix("mcp__") else { return nil }
        let parts = n.dropFirst(5).components(separatedBy: "__")
        guard parts.count >= 2, let tool = parts.last?.lowercased() else { return nil }
        let j = it.toolInput.flatMap(JSONText.decode) ?? [:]
        let tab = j.s("tab") ?? j.s("tabId") ?? (j["tabId"] as? NSNumber)?.stringValue
        let shot = tool.contains("screenshot") || j.s("action") == "screenshot"
        let looks = shot || ["snapshot", "read_text", "read_page", "tabs", "wait_for", "console", "network", "map", "get_page_text", "resize_window", "scroll"].contains(tool)
        return (parts.dropLast().joined(separator: "__"), j.s("url").flatMap { page($0, in: "/") }, tab, shot, !looks)
    }

    // MARK: small facts

    private static let titleTag = try! NSRegularExpression(pattern: "<title[^>]*>([^<]{1,200})</title>", options: [.caseInsensitive])
    /// A page's title, from its first few thousand letters.
    static func title(_ file: String) -> String? {
        guard let h = FileHandle(forReadingAtPath: file) else { return nil }
        defer { try? h.close() }
        let s = String(decoding: (try? h.read(upToCount: 6000)) ?? Data(), as: UTF8.self)
        guard let m = titleTag.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range(at: 1), in: s) else { return nil }
        var t = s[r].split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for (a, b) in [("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " ")] { t = t.replacingOccurrences(of: a, with: b) }
        return t.isEmpty || t.contains("{{") || t.contains("${") || t.contains("__") ? nil : t
    }

    /// Is something listening at this port of this Mac? Answered at once: a closed one refuses, and 60 ms is the most it takes.
    static func answers(_ port: Int) -> Bool {
        guard let port = UInt16(exactly: port) else { return false }
        func tried(_ family: Int32, _ go: (Int32) -> Int32) -> Bool {
            let s = socket(family, SOCK_STREAM, 0)
            guard s >= 0 else { return false }
            defer { close(s) }
            _ = fcntl(s, F_SETFL, O_NONBLOCK)
            if go(s) == 0 { return true }
            guard errno == EINPROGRESS else { return false }
            var p = pollfd(fd: s, events: Int16(POLLOUT), revents: 0), e: Int32 = 0, n = socklen_t(MemoryLayout<Int32>.size)
            return poll(&p, 1, 60) == 1 && getsockopt(s, SOL_SOCKET, SO_ERROR, &e, &n) == 0 && e == 0
        }
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1"); a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        if tried(AF_INET, { s in withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } }) { return true }
        var b = sockaddr_in6(); b.sin6_family = sa_family_t(AF_INET6); b.sin6_port = port.bigEndian; b.sin6_addr = in6addr_loopback; b.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        return tried(AF_INET6) { s in withUnsafePointer(to: &b) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } } }
    }
}

/// What the calls of one chat said about pages, each call read once.
final class PageBook {
    private var opened: [String: [SeenPage]] = [:]
    private var read: [String: (list: [PageShots.Command], end: String)] = [:]
    private var shot: [String: SeenPage?] = [:]
    /// The pages the tags of a reply give, by the reply, as long as it was then.
    var tags: [String: (long: Int, pages: [SeenPage], all: ShownInTurn)] = [:]
    /// What the picture of a call was made from.
    var trails: [String: Trail] = [:]
    /// The page nobody gave, and what the chat was like when it was looked for.
    var wanted: (page: SeenPage, call: String)?, wantedAt = ""
    /// How many calls back the one that made a picture is looked for.
    static let back = 160

    func said(_ it: TItem, _ items: [TItem], _ cwd: String) -> [PageShots.Command] {
        if let r = read[it.id] { return r.list }
        guard let l = PageShots.line(it) else { return [] }
        // Claude Code's shell stays where a command left it while that is in the chat's folder, and goes back there otherwise. It
        // matters only for a page named without its folder: the same name can be there in two copies of a project.
        let bare = l.range(of: #"(?:^|[\s"'=])(?![/~$]|\w+:)[^\s"'`<>|;$]+\.html?\b"#, options: .regularExpression) != nil
        let r = PageShots.read(l, in: bare ? folder(before: it, items, cwd) : cwd)
        if it.status != "running" { read[it.id] = r }
        return r.list
    }

    private func folder(before it: TItem, _ items: [TItem], _ cwd: String) -> String {
        guard let at = items.lastIndex(where: { $0.id == it.id }) else { return cwd }
        for x in items[max(0, at - Self.back)..<at].reversed() where x.parent == it.parent && !x.isError {
            guard let l = PageShots.line(x), l.contains("cd ") else { continue }
            let end = PageShots.read(l, in: cwd).end
            return end.contains(PageShots.hole) || end == cwd || end.hasPrefix(cwd + "/") ? end : cwd
        }
        return cwd
    }

    /// The pages a call had open.
    func opened(_ it: TItem, in items: [TItem], _ cwd: String) -> [SeenPage] {
        if let o = opened[it.id] { return o }
        // Not while it runs: the page may be written by that very command. One that failed showed nothing.
        guard it.kind == .tool, it.status != "running" else { return [] }
        var o: [SeenPage] = []
        if !it.isError, it.status != "failed", let input = it.toolInput, input.contains(".htm") || input.contains("localhost") || input.contains("127.0.0.1") || input.contains("0.0.0.0") {
            o = PageShots.line(it) != nil ? PageShots.opened(said(it, items, cwd)) : PageShots.browser(it)?.page.map { [$0] } ?? []
            o.removeAll { !$0.file.isEmpty && !FileManager.default.fileExists(atPath: $0.file) }
        }
        opened[it.id] = o
        return o
    }

    /// The page the last picture of a call was taken of, when that is certain.
    func page(ofPicture it: TItem, in items: [TItem], _ cwd: String) -> SeenPage? {
        if let s = shot[it.id] { return s }
        guard it.kind == .tool, it.meta["images"]?.isEmpty == false, it.status != "running", let at = items.lastIndex(where: { $0.id == it.id }) else { return nil }
        let p = look(it, items, at, cwd).flatMap { $0.file.isEmpty || FileManager.default.fileExists(atPath: $0.file) ? $0 : nil }
        shot[it.id] = .some(p)
        return p
    }

    func look(_ it: TItem, _ items: [TItem], _ at: Int, _ cwd: String) -> SeenPage? {
        let before = items[max(0, at - Self.back)..<at].reversed()
        if let b = PageShots.browser(it), b.shot {
            // The page that browser went to last, in the same tab, with nothing done on it since.
            for x in before {
                guard let c = PageShots.browser(x), c.server == b.server else { continue }
                if let t = b.tab, c.tab != t, x.toolOutput?.contains(t) != true { continue }
                if let p = c.page { return p }
                if c.acts { return nil }
            }
            return nil
        }
        guard let pic = PageShots.picture(it) else { return nil }
        let name = (pic as NSString).lastPathComponent
        for x in before where x.kind == .tool && x.toolName != "Read" {
            guard let input = x.toolInput, input.contains(name) || x.toolOutput?.contains(name) == true else { continue }
            if PageShots.line(x) == nil {
                // A script written into a file that takes the picture, or something else that made it.
                guard input.contains(name) else { continue }
                guard let s = JSONText.decode(input)?.s("content"), s.contains(name) else { if ["Grep", "Glob", "Edit"].contains(x.toolName ?? "") { continue }; return nil }
                let pages = PageShots.scriptPages(s, in: cwd)
                return pages.count == 1 && pages[0].address != "?" && PageShots.shoots(s, name) && !PageShots.assembles(s) ? pages[0] : nil
            }
            let list = said(x, items, cwd)
            switch PageShots.about(pic, list) {
            case .page(let p): return x.isError ? nil : p
            case .unsure: return nil
            case .nothing:
                // Its name is only in what the command printed: that one made it and doesn't say from what, or just listed it.
                if !list.allSatisfy({ PageShots.harmless.contains(PageShots.program($0)) }) || list.isEmpty { return nil }
            }
        }
        return nil
    }
}
