import Foundation

/// A project's own keys in the cloud (31 Dec 2026). Nothing of `.env` goes there, so a chat over there could write code for a service and
/// not try it. Which keys may go is said by the project, in a file `.env.cloud` in its top folder, one a line:
/// - a name alone takes the value that the project's own files have (`held`);
/// - NAME=value is another one just for the cloud: a key that can do less than the one on this Mac.
/// The page Cloud Keys writes it (CloudKeysPage.swift), an agent that is told to (CloudKeysChat.swift), or anybody by hand.
///
/// Read as a run starts, they are in that run's environment only, as GitHub's sign-in is (CloudGitHub.swift): never on the machine's disk,
/// never in the conversation, never logged. A file that git tracks isn't read: what is in it would lie on GitHub too.
enum CloudKeys {
    static let file = ".env.cloud"
    /// Where projects keep their keys. What stands first counts, as in the tools that read them.
    static let sources = [".env.local", ".env", ".dev.vars"]

    struct Keys: Equatable {
        var env: [String: String] = [:]
        var missing: [String] = []       // named, and the project has no value for it
        var rest: [String] = []          // what it has besides, which stays on the Mac
        var tracked = false
        var names: [String] { env.keys.sorted() }
    }

    /// A key a project has on this Mac. `from`: its file, by its path in the project.
    struct Held: Equatable {
        var name: String
        var value: String
        var from: String
    }

    /// Names that belong to the run itself.
    static func reserved(_ n: String) -> Bool {
        ["PATH", "HOME", "USER", "SHELL", "PWD", "GH_TOKEN", "GITHUB_TOKEN", "IFS", "ENV", "BASH_ENV", "LD_PRELOAD", "LD_LIBRARY_PATH", "NODE_OPTIONS", "PYTHONPATH"].contains(n)
            || ["CC_", "CLAUDE", "ANTHROPIC", "GIT_", "DYLD_"].contains { n.hasPrefix($0) }
    }

    /// The lines of an env file: NAME=value, `export` and quotes as they are usual, also a value of several lines in quotes; nil for a name alone.
    static func lines(_ text: String) -> [(name: String, value: String?)] {
        var out: [(name: String, value: String?)] = [], rows = text.split(whereSeparator: \.isNewline).map(String.init)[...]
        while let raw = rows.popFirst() {
            var l = raw.trimmingCharacters(in: .whitespaces)
            guard !l.isEmpty, !l.hasPrefix("#") else { continue }
            if l.hasPrefix("export ") { l = l.dropFirst(7).trimmingCharacters(in: .whitespaces) }
            let at = l.firstIndex(of: "="), name = String(at.map { l[..<$0] } ?? l[...]).trimmingCharacters(in: .whitespaces)
            guard isName(name) else { continue }
            guard let at else { out.append((name, nil)); continue }
            var v = l[l.index(after: at)...].trimmingCharacters(in: .whitespaces)
            if let q = v.first, q == "\"" || q == "'" {
                // Its end may be some lines down, as in a private key.
                if !v.dropFirst().contains(q), let end = rows.firstIndex(where: { $0.contains(q) }) {
                    v += "\n" + rows[...end].joined(separator: "\n")
                    rows = rows[(end + 1)...]
                }
                if let end = v.dropFirst().firstIndex(of: q) {
                    v = String(v[v.index(after: v.startIndex)..<end])
                    if q == "\"" { v = v.replacingOccurrences(of: "\\n", with: "\n") }
                }
            } else if let c = v.range(of: " #") { v = v[..<c.lowerBound].trimmingCharacters(in: .whitespaces) }
            out.append((name, v))
        }
        return out
    }
    static func isName(_ n: String) -> Bool { n.range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil }

    /// The project's keys: those of its top folder, then of the folders right in it. One that several files have has the value of the first.
    static func held(_ root: String) -> [Held] {
        var out: [Held] = [], seen: Set<String> = []
        // The home folder is no project, and macOS asks before an app may look into what is in it.
        let inner = root == Git.realPath(NSHomeDirectory()) || root == NSHomeDirectory() ? [] : (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
        for dir in [""] + inner.filter({ !$0.hasPrefix(".") && !CloudFolders.skip.contains($0) }).sorted().map({ $0 + "/" }) {
            for f in sources {
                guard let text = try? String(contentsOfFile: root + "/" + dir + f, encoding: .utf8) else { continue }
                var mine: [Held] = []
                for (n, v) in lines(text) where !seen.contains(n) {
                    guard let v, !v.isEmpty else { continue }
                    if let i = mine.firstIndex(where: { $0.name == n }) { mine[i].value = v } else { mine.append(Held(name: n, value: v, from: dir + f)) }
                }
                seen.formUnion(mine.map(\.name))
                out += mine
            }
        }
        return out
    }

    static func pick(_ cloud: String, from held: [Held]) -> Keys {
        var out = Keys()
        let here = Dictionary(held.map { ($0.name, $0.value) }) { a, _ in a }
        for (n, v) in lines(cloud) where !reserved(n) {
            if let v = v ?? here[n], !v.isEmpty { out.env[n] = v } else if !out.missing.contains(n) { out.missing.append(n) }
        }
        out.rest = held.map(\.name).filter { out.env[$0] == nil && !reserved($0) }.sorted()
        return out
    }
    static func pick(_ cloud: String, from env: String) -> Keys {
        pick(cloud, from: Array(Dictionary(lines(env).compactMap { l in l.value.flatMap { $0.isEmpty ? nil : (l.name, Held(name: l.name, value: $0, from: ".env")) } }) { $1 }.values))
    }

    /// The folder whose `.env.cloud` counts for this one. A worktree has that of its project, for the file is in no branch, unless it has its own.
    static func home(_ dir: String) async -> String {
        let top = await Git.root(of: dir)?.root ?? dir
        if FileManager.default.fileExists(atPath: top + "/" + file) { return top }
        let r = await Git.run(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: top, timeout: 15), common = r.out.trimmed
        return r.ok && common.hasSuffix("/.git") ? String(common.dropLast(5)) : top
    }

    static func isTracked(_ root: String) async -> Bool { await Git.run(["ls-files", "--error-unmatch", "--", file], in: root, timeout: 15).ok }

    /// Of the project in this folder.
    static func of(_ dir: String) async -> Keys {
        let root = await home(dir), cloud = try? String(contentsOfFile: root + "/" + file, encoding: .utf8)
        if cloud != nil, await isTracked(root) { return Keys(tracked: true) }
        return pick(cloud ?? "", from: held(root))
    }

    /// What the agent hears.
    static func words(_ k: Keys) -> String {
        var out: [String] = []
        if !k.env.isEmpty {
            out.append("The user gave this project keys for the cloud. They are in the environment of this run, under these names: \(k.names.joined(separator: ", ")). Use them by their names (tools like wrangler read them by themselves); never print one, write one into a file or repeat one. There is no .env file here, so a program that wants one gets its values from the environment.")
        }
        if !k.rest.isEmpty {
            out.append("The project's other keys stayed on the Mac: \(k.rest.prefix(40).joined(separator: ", "))\(k.rest.count > 40 ? " and \(k.rest.count - 40) more" : ""). What can't be done without one of them is done on the Mac. If it comes to that, say in your answer which key it was, and that the user can let it go to the cloud as well: Cloud under the text box, then Cloud Keys.")
        }
        if k.tracked { out.append("The project's \(file) isn't read, because git tracks it. Tell the user to take it out of git, and to make its keys anew.") }
        if !k.missing.isEmpty { out.append("Named in the project's \(file), but without a value on the Mac: \(k.missing.joined(separator: ", ")).") }
        return out.joined(separator: " ")
    }

    // MARK: changing it

    /// The file's text with this key in it or not. Every other line, comments too, stays as it is. Nil: a value no such file can hold.
    static func set(_ text: String, _ name: String, on: Bool, value: String? = nil) -> String? {
        var rows = text.components(separatedBy: "\n")
        if rows.last == "" { rows.removeLast() }
        rows.removeAll { lines($0).first?.name == name }
        if on {
            guard let value else { return (rows + [name]).joined(separator: "\n") + "\n" }
            guard let v = quoted(value) else { return nil }
            rows.append(name + "=" + v)
        }
        return rows.isEmpty ? "" : rows.joined(separator: "\n") + "\n"
    }

    /// A value as `lines` reads it back.
    static func quoted(_ v: String) -> String? {
        let tries = [v, "'" + v + "'", "\"" + v.replacingOccurrences(of: "\n", with: "\\n") + "\""]
        return tries.first { t in !t.contains(where: \.isNewline) && lines("A=" + t).first?.value == v }
    }

    /// Puts it in the project's folder: only you can read it, and git passes it over.
    static func write(_ text: String, in root: String) async throws {
        let path = root + "/" + file
        if text.isEmpty { if FileManager.default.fileExists(atPath: path) { try FileManager.default.removeItem(atPath: path) }; return }
        await hide(root)
        guard FileManager.default.createFile(atPath: path + ".new", contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]), rename(path + ".new", path) == 0 else {
            throw EngineError("The keys couldn't be saved in \(Paths.tilde(path)).")
        }
    }

    /// In this Mac's own list of what git passes over, so the project's files stay as they are.
    static func hide(_ root: String) async {
        guard await Git.root(of: root) != nil, await !Git.run(["check-ignore", "-q", "--", file], in: root, timeout: 15).ok else { return }
        let r = await Git.run(["rev-parse", "--path-format=absolute", "--git-path", "info/exclude"], in: root, timeout: 15), path = r.out.trimmed
        guard r.ok, path.hasPrefix("/") else { return }
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let old = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        try? (old + (old.isEmpty || old.hasSuffix("\n") ? "" : "\n") + file + "\n" + file + ".new\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    // MARK: the page's rows

    struct Row: Identifiable, Equatable {
        enum Kind: Equatable { case held, own, missing, never }
        var id: String { name }
        var name: String
        var from: String                 // its file, or empty
        var kind: Kind
        var on: Bool
    }

    /// Those only the cloud has first, then the project's in the order of its files. None moves when it is switched.
    static func rows(_ cloud: String, held: [Held]) -> [Row] {
        var named: [String: String?] = [:], order: [String] = []
        for (n, v) in lines(cloud) where !reserved(n) { if named[n] == nil { order.append(n) }; named[n] = .some(v) }
        let here = Set(held.map(\.name))
        let extra = order.filter { !here.contains($0) }.map { n in Row(name: n, from: "", kind: (named[n] ?? nil) == nil ? .missing : .own, on: true) }
        return extra + held.map { h in
            if reserved(h.name) { return Row(name: h.name, from: h.from, kind: .never, on: false) }
            guard let v = named[h.name] else { return Row(name: h.name, from: h.from, kind: .held, on: false) }
            return Row(name: h.name, from: h.from, kind: v == nil ? .held : .own, on: true)
        }
    }
}
