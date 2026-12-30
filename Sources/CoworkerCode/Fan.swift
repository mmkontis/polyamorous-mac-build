import Foundation

// MARK: - Model

/// One fan-out: the same prompt run in parallel, each run in its own child session on its own account and, inside a
/// git repository, in its own copy of the repo. The compare view tests, judges, picks and merges them.
struct FanGroup: Codable, Identifiable, Hashable {
    var id = UUID()
    var parentId: UUID
    var prompt: String
    var created = Date()
    var runIds: [UUID] = []
    var repo: String?                        // top folder of the repo the runs were copied from
    var subpath = ""                         // the session folder inside that repo ("" for the top)
    var copies: [String: RunCopy] = [:]      // run id -> its own copy
    var tests: [String: TestResult] = [:]    // run id -> its last test run
    var testCommand = ""                     // empty: detected per run
    var judgeModel = "claude-fable-5-2"
    var judgeSessionId: UUID?
    var verdict: Verdict?
    var picked: UUID?
    var merged: UUID?
    var mergeNote: String?
    var note: String?                        // why the runs share one folder, or what went wrong making copies
    var preparing = false

    var title: String { SessionStore.titleFrom(prompt) }
    var isolated: Bool { !copies.isEmpty }
    func copy(_ run: UUID) -> RunCopy? { copies[run.uuidString] }
    func test(_ run: UUID) -> TestResult? { tests[run.uuidString] }
}

struct RunCopy: Codable, Hashable {
    var path: String      // top folder of the run's copy (a git worktree)
    var base: String      // commit the run started from: the repo as it was, uncommitted changes included
}

struct TestResult: Codable, Hashable {
    enum State: String, Codable { case running, passed, failed, error }
    var state: State
    var passed: Int?
    var failed: Int?
    var total: Int?
    var commands: [String] = []
    var output = ""
    var at = Date()
    var seconds = 0.0

    var badge: String {
        switch state {
        case .running: return "Testing…"
        case .error: return "Didn't run"
        case .passed:
            if let t = total, t > 0 { return "\(passed ?? t)/\(t)" }
            return "Passed"
        case .failed:
            if let t = total, t > 0, let f = failed, f > 0 { return "\(max(0, t - f))/\(t) · \(f) fail\(f == 1 ? "s" : "")" }
            return "Failed"
        }
    }
}

struct Verdict: Codable, Hashable {
    var pick: UUID?
    var pickNumber: Int?
    var reasons: [String] = []
    var risk: String?
    var model: String
    var raw = ""
    var at = Date()
}

struct FileStat: Codable, Hashable, Identifiable {
    var id: String { path }
    var path: String
    var added: Int
    var removed: Int
    var binary = false

    var folder: String { path.contains("/") ? String(path[...path.lastIndex(of: "/")!]) : "" }
    var name: String { path.contains("/") ? String(path[path.index(after: path.lastIndex(of: "/")!)...]) : path }
}

/// What a run says it did: the block each run is asked to end its reply with, or a guess from its last reply.
struct RunSummary: Hashable {
    var title: String
    var description: String
    var points: [String]

    static let open = "<run-summary>", close = "</run-summary>"

    static let instruction = """
    You are one of several runs doing the same task in parallel; the user compares the runs side by side and picks one. \
    When you finish, end your final reply with this block, filled in, as the very last thing:
    <run-summary>
    title: what you did, in at most 6 words
    description: one sentence of at most 16 words on how it works
    - key point, at most 6 words
    - key point
    - key point
    </run-summary>
    """

    /// The summary block in a reply (also while it is still streaming), and the reply without it. Only an opening tag
    /// on a line of its own counts: a reply that mentions the tag in a sentence keeps its full text.
    static func split(_ text: String) -> (RunSummary?, String) {
        var lines = text.components(separatedBy: "\n")
        guard var start = lines.lastIndex(where: { $0.trimmed == open }) else { return (nil, text) }
        var end = lines[(start + 1)...].firstIndex { $0.trimmed == close }
        let body = lines[(start + 1)..<(end ?? lines.count)]
        var title = "", desc = ""
        var points: [String] = []
        for raw in body {
            let l = raw.trimmed
            let low = l.lowercased()
            if low.hasPrefix("title:") { title = l.dropFirst(6).trimmed }
            else if low.hasPrefix("description:") { desc = l.dropFirst(12).trimmed }
            else if l.hasPrefix("- ") || l.hasPrefix("* ") || l.hasPrefix("• ") { points.append(l.dropFirst(2).trimmed) }
        }
        guard !title.isEmpty || !desc.isEmpty || !points.isEmpty else { return (nil, text) }
        // A block wrapped in a code fence takes its fence lines with it.
        if let e = end, e + 1 < lines.count, lines[e + 1].trimmed.hasPrefix("```") { end = e + 1 }
        if start > 0, lines[start - 1].trimmed.hasPrefix("```") { start -= 1 }
        lines.removeSubrange(start..<((end ?? lines.count - 1) + 1))
        let s = RunSummary(title: title, description: desc, points: Array(points.filter { !$0.isEmpty }.prefix(3)))
        return (s, lines.joined(separator: "\n").trimmed)
    }

    /// For a reply without the block: its first line as the title, the next sentence, and its first bullets.
    static func guess(_ text: String) -> RunSummary? {
        let lines = text.split(separator: "\n").map { $0.trimmed }.filter { !$0.isEmpty && !$0.hasPrefix("```") }
        guard let first = lines.first else { return nil }
        func plain(_ s: String) -> String {
            s.replacingOccurrences(of: #"^#{1,6}\s*"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"^\s*[-*•]\s+"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        }
        let title = plain(first)
        let bullets = lines.dropFirst().filter { $0.range(of: #"^[-*•]\s+"#, options: .regularExpression) != nil }.map(plain)
        let prose = lines.dropFirst().first { $0.range(of: #"^[-*•#|]"#, options: .regularExpression) == nil }.map(plain) ?? ""
        let sentence = prose.split(separator: ".", maxSplits: 1).first.map { String($0).trimmed } ?? ""
        return RunSummary(title: title.clipped(70), description: sentence.isEmpty ? "" : (sentence + ".").clipped(140),
                          points: bullets.prefix(3).map { $0.clipped(60) })
    }
}

// MARK: - Repo copies (git worktrees)

enum Git {
    /// Paths to leave out of every add and diff: dependency folders linked in from the main copy.
    static let excludes = ["--", ".", ":(exclude,glob)**/node_modules"]

    static var exe: String { Shell.which("git") ?? "/usr/bin/git" }

    static func run(_ args: [String], in dir: String, env extra: [String: String] = [:], timeout: TimeInterval = 60) async -> ShellResult {
        var env = Shell.baseEnv()
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        for (k, v) in extra { env[k] = v }
        return await Shell.run(exe, args, env: env, cwd: dir, timeout: timeout)
    }

    /// The repo's top folder and the folder's path inside it, or nil outside a git repository.
    static func root(of dir: String) async -> (root: String, prefix: String)? {
        guard FileManager.default.fileExists(atPath: dir) else { return nil }
        let r = await run(["rev-parse", "--show-toplevel", "--show-prefix"], in: dir, timeout: 15)
        let lines = r.out.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard r.ok, let top = lines.first, !top.isEmpty else { return nil }
        var prefix = lines.count > 1 ? lines[1] : ""
        if prefix.hasSuffix("/") { prefix.removeLast() }
        return (top, prefix)
    }

    /// Where the copies of a repo go: its own ignored .claude/worktrees folder when it has one, else ~/.coworker-code.
    static func copiesFolder(root: String) async -> String {
        if await run(["check-ignore", "-q", ".claude/worktrees/probe"], in: root, timeout: 10).ok {
            return root + "/.claude/worktrees"
        }
        return Paths.home + "/.coworker-code/worktrees/" + (root as NSString).lastPathComponent
    }

    static func realPath(_ p: String) -> String {
        guard let r = realpath(p, nil) else { return p }
        defer { free(r) }
        return String(cString: r)
    }

    /// A git worktree of `root` as it is now: its last commit plus uncommitted changes and new files under `prefix`
    /// (up to 1 MB each, 100 MB in all). That starting point is committed inside the copy, so the run's own changes
    /// diff cleanly against it. Dependency folders (node_modules) are linked in from the main copy.
    static func makeCopy(root: String, at path: String, prefix: String) async throws -> (RunCopy, [String]) {
        var notes: [String] = []
        let head = await run(["rev-parse", "HEAD"], in: root).out.trimmed
        guard !head.isEmpty else { throw EngineError("This repository has no commits yet.") }
        let fm = FileManager.default
        try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let add = await run(["worktree", "add", "--detach", "--quiet", path, head], in: root, timeout: 600)
        guard add.ok else { throw EngineError("Could not make a copy of the repo: " + (add.err.trimmed.isEmpty ? add.out : add.err).trimmed.clipped(300)) }

        // Uncommitted changes to tracked files, as a binary patch written straight to a file (no text decoding).
        var carried = false
        let patch = NSTemporaryDirectory() + "coworker-wip-\(UUID().uuidString).patch"
        let diff = await run(["diff", "--binary", "--no-renames", "--output=" + patch, "HEAD"], in: root, timeout: 300)
        if diff.ok, let size = (try? fm.attributesOfItem(atPath: patch))?[.size] as? Int, size > 0 {
            let ap = await run(["apply", "--whitespace=nowarn", patch], in: path, timeout: 300)
            if ap.ok { carried = true } else { notes.append("Your uncommitted changes could not be copied: " + ap.err.trimmed.clipped(200)) }
        }
        try? fm.removeItem(atPath: patch)

        // New files that are not committed yet, under the session folder.
        let list = await run(["ls-files", "--others", "--exclude-standard", "-z", "--", prefix.isEmpty ? "." : prefix], in: root, timeout: 120)
        var total = 0, skipped = 0
        for rel in list.out.split(separator: "\0").map(String.init) where !rel.isEmpty {
            let src = root + "/" + rel, dst = path + "/" + rel
            let size = ((try? fm.attributesOfItem(atPath: src))?[.size] as? Int) ?? 0
            if size > 1_000_000 || total + size > 100_000_000 { skipped += 1; continue }
            try? fm.createDirectory(atPath: (dst as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            if (try? fm.copyItem(atPath: src, toPath: dst)) != nil { total += size; carried = true }
        }
        if skipped > 0 { notes.append("\(skipped) large new file\(skipped == 1 ? " was" : "s were") not copied (over 1 MB).") }

        var base = head
        if carried {
            _ = await run(["add", "-A"] + excludes, in: path, timeout: 300)
            let c = await run(["-c", "user.name=Coworker Code", "-c", "user.email=coworker-code@localhost", "-c", "commit.gpgsign=false",
                               "commit", "--no-verify", "-q", "-m", "Coworker Code: starting point (uncommitted changes)"], in: path, timeout: 300)
            if c.ok { base = await run(["rev-parse", "HEAD"], in: path).out.trimmed }
        }
        linkDependencies(root: root, copy: path)
        return (RunCopy(path: path, base: base), notes)
    }

    /// Links node_modules folders (up to three levels deep) from the main copy, so tests run without installing.
    static func linkDependencies(root: String, copy: String) {
        let fm = FileManager.default
        func visit(_ rel: String, depth: Int) {
            let dir = rel.isEmpty ? root : root + "/" + rel
            let nm = dir + "/node_modules"
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: nm, isDirectory: &isDir), isDir.boolValue {
                let target = (rel.isEmpty ? copy : copy + "/" + rel)
                if fm.fileExists(atPath: target), !fm.fileExists(atPath: target + "/node_modules") {
                    try? fm.createSymbolicLink(atPath: target + "/node_modules", withDestinationPath: nm)
                }
            }
            guard depth < 3, let kids = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for k in kids where !k.hasPrefix(".") && k != "node_modules" && k != "build" && k != "dist" {
                var d: ObjCBool = false
                let p = dir + "/" + k
                if fm.fileExists(atPath: p, isDirectory: &d), d.boolValue {
                    visit(rel.isEmpty ? k : rel + "/" + k, depth: depth + 1)
                }
            }
        }
        visit("", depth: 0)
    }

    /// Runs `body` with a private copy of the copy's index, so reading the run's changes never touches its staging.
    static func withScratchIndex<T>(_ copy: RunCopy, _ body: ([String: String]) async -> T) async -> T? {
        let r = await run(["rev-parse", "--git-path", "index"], in: copy.path, timeout: 10)
        var index = r.out.trimmed
        guard r.ok, !index.isEmpty else { return nil }
        if !index.hasPrefix("/") { index = copy.path + "/" + index }
        let scratch = NSTemporaryDirectory() + "coworker-index-\(UUID().uuidString)"
        try? FileManager.default.copyItem(atPath: index, toPath: scratch)
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let env = ["GIT_INDEX_FILE": scratch]
        _ = await run(["add", "-A"] + excludes, in: copy.path, env: env, timeout: 300)
        return await body(env)
    }

    /// Files the run changed since its starting point, with lines added and removed.
    static func stats(_ copy: RunCopy) async -> [FileStat]? {
        await withScratchIndex(copy) { env -> [FileStat] in
            let r = await run(["diff", "--cached", "--numstat", "--no-renames", "-z", copy.base] + excludes, in: copy.path, env: env, timeout: 120)
            var out: [FileStat] = []
            for rec in r.out.split(separator: "\0") {
                let parts = rec.split(separator: "\t", maxSplits: 2).map(String.init)
                guard parts.count == 3 else { continue }
                let bin = parts[0] == "-"
                out.append(FileStat(path: parts[2], added: Int(parts[0]) ?? 0, removed: Int(parts[1]) ?? 0, binary: bin))
            }
            return out.sorted { $0.path < $1.path }
        }
    }

    /// The run's changes as text, for the judge.
    static func diffText(_ copy: RunCopy, limit: Int) async -> String {
        await withScratchIndex(copy) { env -> String in
            let r = await run(["diff", "--cached", "--no-renames", "-U3", copy.base] + excludes, in: copy.path, env: env, timeout: 120)
            return r.out.clipped(limit)
        } ?? ""
    }

    /// Writes the run's changes as a binary patch file and returns its path.
    static func patchFile(_ copy: RunCopy) async -> String? {
        let file = NSTemporaryDirectory() + "coworker-merge-\(UUID().uuidString).patch"
        let ok = await withScratchIndex(copy) { env -> Bool in
            await run(["diff", "--cached", "--binary", "--no-renames", "--output=" + file, copy.base] + excludes,
                      in: copy.path, env: env, timeout: 300).ok
        } ?? false
        return ok ? file : nil
    }

    static func removeCopy(root: String, path: String) async {
        let r = await run(["worktree", "remove", "--force", path], in: root, timeout: 120)
        if !r.ok { try? FileManager.default.removeItem(atPath: path) }
        _ = await run(["worktree", "prune"], in: root, timeout: 60)
    }
}

// MARK: - Tests

enum TestRunner {
    struct Target: Hashable { var dir: String; var command: String }   // dir relative to the copy's top

    /// What to run for a run: the nearest folder with a test setup above each changed file (at most three), or the
    /// session folder when nothing changed. A command typed by the user runs in the session folder instead.
    static func targets(copyRoot: String, prefix: String, changed: [String], override: String) -> [Target] {
        if !override.trimmed.isEmpty { return [Target(dir: prefix, command: override.trimmed)] }
        var out: [Target] = []
        var starts = changed.map { ($0 as NSString).deletingLastPathComponent }
        if starts.isEmpty { starts = [prefix] }
        for start in starts {
            var rel = start
            while true {
                if let cmd = detect(rel.isEmpty ? copyRoot : copyRoot + "/" + rel, root: copyRoot) {
                    let t = Target(dir: rel, command: cmd)
                    if !out.contains(t) { out.append(t) }
                    break
                }
                if rel.isEmpty { break }
                rel = (rel as NSString).deletingLastPathComponent
            }
            if out.count >= 3 { break }
        }
        return out
    }

    /// The test command a folder's own setup names, if any.
    static func detect(_ dir: String, root: String) -> String? {
        let fm = FileManager.default
        func has(_ f: String) -> Bool { fm.fileExists(atPath: dir + "/" + f) }
        if has("package.json"), let pkg = JSONText.read(dir + "/package.json"), let test = pkg.d("scripts")?.s("test"),
           !test.contains("no test specified") {
            var d = dir
            while d.hasPrefix(root) {
                if fm.fileExists(atPath: d + "/pnpm-lock.yaml") { return "pnpm test" }
                if fm.fileExists(atPath: d + "/yarn.lock") { return "yarn test" }
                if fm.fileExists(atPath: d + "/bun.lockb") || fm.fileExists(atPath: d + "/bun.lock") { return "bun run test" }
                if d == root { break }
                d = (d as NSString).deletingLastPathComponent
            }
            return "npm test"
        }
        if has("Package.swift") { return "swift test" }
        if has("Cargo.toml") { return "cargo test" }
        if has("go.mod") { return "go test ./..." }
        if has("pytest.ini") || has("conftest.py") || has("pyproject.toml") || has("setup.py") || has("tox.ini") {
            return "python3 -m pytest -q"
        }
        if has("Makefile"), let mk = try? String(contentsOfFile: dir + "/Makefile", encoding: .utf8),
           mk.range(of: #"(?m)^test:"#, options: .regularExpression) != nil {
            return "make test"
        }
        return nil
    }

    static func run(_ targets: [Target], in copyRoot: String) async -> TestResult {
        guard !targets.isEmpty else {
            return TestResult(state: .error, output: "No test setup found near the changed files. Set a test command with the arrow next to Test all.")
        }
        let start = Date()
        var result = TestResult(state: .passed)
        var outputs: [String] = []
        for t in targets {
            var env = Shell.baseEnv()
            env["CI"] = "1"
            env["NO_COLOR"] = "1"
            env["FORCE_COLOR"] = "0"
            let dir = t.dir.isEmpty ? copyRoot : copyRoot + "/" + t.dir
            let r = await Shell.run("/bin/zsh", ["-lc", t.command], env: env, cwd: dir, timeout: 900)
            let text = clean(r.out + "\n" + r.err)
            let counts = parse(text)
            result.commands.append((t.dir.isEmpty ? "" : t.dir + ": ") + t.command)
            if let p = counts.passed { result.passed = (result.passed ?? 0) + p }
            if let f = counts.failed { result.failed = (result.failed ?? 0) + f }
            if let n = counts.total ?? counts.passed.map({ $0 + (counts.failed ?? 0) }) { result.total = (result.total ?? 0) + n }
            if !r.ok {
                let sawTests = counts.total != nil || counts.passed != nil || counts.failed != nil
                result.state = sawTests || result.state == .failed ? .failed : (result.state == .passed ? .error : result.state)
            }
            outputs.append("$ \(t.command)   (in \(t.dir.isEmpty ? "the repo's top folder" : t.dir), exit \(r.status))\n" + text.suffixClipped(6000))
        }
        if result.state == .passed, let f = result.failed, f > 0 { result.state = .failed }
        result.output = outputs.joined(separator: "\n\n")
        result.seconds = Date().timeIntervalSince(start)
        result.at = Date()
        return result
    }

    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: #"\u001B\[[0-9;?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
    }

    /// Passed, failed and total counts from the summary lines of common test runners (the last one wins).
    static func parse(_ text: String) -> (passed: Int?, failed: Int?, total: Int?) {
        func num(_ pattern: String, in s: String) -> Int? {
            guard let r = s.range(of: pattern, options: .regularExpression) else { return nil }
            let m = String(s[r])
            return m.range(of: #"\d+"#, options: .regularExpression).flatMap { Int(m[$0]) }
        }
        let lines = text.split(separator: "\n").map { $0.trimmed }
        // vitest: "Tests  1 failed | 15 passed (16)"
        if let l = lines.last(where: { $0.hasPrefix("Tests ") && $0.contains("(") && ($0.contains("passed") || $0.contains("failed")) }) {
            return (num(#"\d+ passed"#, in: l), num(#"\d+ failed"#, in: l), num(#"\(\d+\)"#, in: l))
        }
        // jest: "Tests:       1 failed, 15 passed, 16 total"
        if let l = lines.last(where: { $0.hasPrefix("Tests:") }) {
            return (num(#"\d+ passed"#, in: l), num(#"\d+ failed"#, in: l), num(#"\d+ total"#, in: l))
        }
        // node --test: "# tests 3", "# pass 3", "# fail 0" (also "ℹ tests 3")
        if let t = lines.last(where: { $0.range(of: #"^(#|ℹ) tests \d+"#, options: .regularExpression) != nil }) {
            let p = lines.last { $0.range(of: #"^(#|ℹ) pass \d+"#, options: .regularExpression) != nil }
            let f = lines.last { $0.range(of: #"^(#|ℹ) fail \d+"#, options: .regularExpression) != nil }
            return (p.flatMap { num(#"\d+"#, in: $0) }, f.flatMap { num(#"\d+"#, in: $0) }, num(#"\d+"#, in: t))
        }
        // XCTest: "Executed 18 tests, with 1 failure"
        if let l = lines.last(where: { $0.hasPrefix("Executed ") && $0.contains(" test") }) {
            let total = num(#"Executed \d+"#, in: l), failed = num(#"\d+ failure"#, in: l) ?? 0
            return (total.map { $0 - failed }, failed, total)
        }
        // Swift Testing: "Test run with 18 tests passed after 0.1 seconds."
        if let l = lines.last(where: { $0.contains("Test run with ") && $0.contains(" test") }) {
            let total = num(#"with \d+ test"#, in: l)
            let failedCount = l.contains("failed") ? (num(#"\d+ issue"#, in: l) ?? 1) : 0
            return (total.map { max(0, $0 - failedCount) }, failedCount, total)
        }
        // cargo: "test result: ok. 18 passed; 0 failed;" (one line per test binary)
        let cargo = lines.filter { $0.hasPrefix("test result:") }
        if !cargo.isEmpty {
            let p = cargo.compactMap { num(#"\d+ passed"#, in: $0) }.reduce(0, +)
            let f = cargo.compactMap { num(#"\d+ failed"#, in: $0) }.reduce(0, +)
            return (p, f, p + f)
        }
        // pytest: "=== 15 passed, 1 failed in 2.31s ==="
        if let l = lines.last(where: { $0.range(of: #"\d+ (passed|failed).* in [\d.]+s"#, options: .regularExpression) != nil }) {
            let p = num(#"\d+ passed"#, in: l), f = (num(#"\d+ failed"#, in: l) ?? 0) + (num(#"\d+ error"#, in: l) ?? 0)
            return (p, f, (p ?? 0) + f)
        }
        return (nil, nil, nil)
    }
}

// MARK: - Fan-out in the session store

extension SessionStore {
    struct FanSlot: Hashable {
        var provider: Provider
        var model = ""
    }

    func fan(_ id: UUID?) -> FanGroup? {
        guard let id else { return nil }
        return fans.first { $0.id == id }
    }

    func fans(of s: AgentSession) -> [FanGroup] {
        fans.filter { $0.parentId == s.id }.sorted { $0.created < $1.created }
    }

    func group(ofRun s: AgentSession) -> FanGroup? { fans.first { $0.runIds.contains(s.id) } }

    func runs(_ g: FanGroup) -> [AgentSession] { g.runIds.compactMap { session($0) } }

    /// Children shown in the sidebar tree: fan-out runs and judges sit inside their group's row instead.
    func treeChildren(of s: AgentSession) -> [AgentSession] {
        let hidden = Set(fans.flatMap { $0.runIds + ($0.judgeSessionId.map { [$0] } ?? []) })
        return children(of: s).filter { !hidden.contains($0.id) }
    }

    func updateFan(_ id: UUID, _ f: (inout FanGroup) -> Void) {
        guard let i = fans.firstIndex(where: { $0.id == id }) else { return }
        f(&fans[i])
        save()
    }

    /// The same prompt on the same number of accounts of this session's provider.
    func fanOut(_ s: AgentSession, prompt: String, count: Int) async {
        await fanOut(s, prompt: prompt, slots: Array(repeating: FanSlot(provider: s.provider), count: count))
    }

    /// A chat that something outside started runs in Claude Code only, and so do its copies (switchProvider).
    static func allowed(_ slots: [FanSlot], for s: AgentSession) -> [FanSlot] {
        s.config.outside == nil ? slots : slots.map { $0.provider == .claude ? $0 : FanSlot(provider: .claude) }
    }

    /// Each run on an account of its own where there are enough, and none on a machine the chat may not run on (Router.away).
    static func picks(_ slots: [FanSlot], for s: AgentSession) -> [(slot: FanSlot, account: Account?)] {
        let away = Router.away(s)
        var used = away
        return slots.map { slot in
            let pick = Router.pick(slot.provider, excluding: used) ?? Router.pick(slot.provider, excluding: away)
            if let pick { used.insert(pick.account.id) }
            return (slot, pick?.account)
        }
    }

    /// Runs one prompt several times in parallel, each run in its own child session on its own account and, inside a
    /// git repository, in its own copy of the repo. Opens the compare view.
    @discardableResult
    func fanOut(_ s: AgentSession, prompt: String, slots: [FanSlot]) async -> UUID? {
        guard !slots.isEmpty else { return nil }
        let asked = slots, slots = Self.allowed(slots, for: s)
        if slots != asked, s.items.last?.text != Self.staysHere { s.append(.note(Self.staysHere)) }
        var group = FanGroup(parentId: s.id, prompt: prompt)
        group.judgeModel = Self.judge(UserDefaults.standard.string(forKey: Prefs.judgeModel) ?? group.judgeModel, of: s)
        group.preparing = true

        let picks = Self.picks(slots, for: s)

        // Own copies of the repo for runs on this Mac, when the session folder is in a git repository.
        let local = picks.contains { $0.account?.host == nil }
        var repo: (root: String, prefix: String)?
        if local { repo = await Git.root(of: s.cwd) }
        var folder: String?
        if let repo { folder = await Git.copiesFolder(root: repo.root) }
        group.repo = repo?.root
        group.subpath = repo?.prefix ?? ""
        if repo == nil { group.note = "The runs share \(Paths.tilde(s.cwd)): it is not in a git repository, so each run can't get its own copy." }
        let short = String(group.id.uuidString.prefix(6)).lowercased()

        var kids: [AgentSession] = []
        var copyNotes: [UUID: String] = [:]
        for (i, p) in picks.enumerated() {
            let title = "Run \(i + 1) · " + Self.titleFrom(prompt)
            let accountId = p.account?.id ?? ""
            var cwd = s.cwd
            var copyPath: String?
            if let repo, let folder, p.account?.host == nil {
                copyPath = folder + "/fan-\(short)-\(i + 1)"
                cwd = repo.prefix.isEmpty ? copyPath! : copyPath! + "/" + repo.prefix
            }
            let child: AgentSession
            if p.slot.provider == s.provider, s.engineId != nil {
                child = fork(s, accountId: accountId.isEmpty ? s.accountId : accountId, kind: .fan, title: title, cwd: cwd, carry: false)
            } else {
                child = create(provider: p.slot.provider, cwd: cwd, accountId: accountId, parent: s, kind: .fan, title: title)
                if p.slot.provider != s.provider {
                    child.config = SessionConfig()
                    PermissionModes.carry(s.config, from: s.provider, into: &child.config, for: p.slot.provider)
                    child.config.appendSystemPrompt = AgentPrompts.withoutSub(s.config.appendSystemPrompt)
                }
                if s.engineId != nil, !s.items.isEmpty { child.recap = s.recapText() }
            }
            if !p.slot.model.isEmpty { child.config.model = p.slot.model }
            var extra = [RunSummary.instruction]
            if copyPath != nil {
                let note = "You are working in your own copy of the repository at \(cwd), made for this run so parallel runs don't collide. Make every change inside \(cwd). The conversation may mention \(s.cwd): that is the user's main copy; leave it alone."
                extra.append(note)
                copyNotes[child.id] = note
            }
            child.config.appendSystemPrompt = ([child.config.appendSystemPrompt] + extra).filter { !$0.trimmed.isEmpty }.joined(separator: "\n\n")
            child.routeNote = p.account.map { "Fan-out run on \($0.name)" }
            child.banner = copyPath == nil ? nil : "Making this run's own copy of the repo…"
            kids.append(child)
        }
        group.runIds = kids.map(\.id)
        fans.append(group)
        save()
        let gid = group.id
        // The note first: the parent then has something in it and is no longer a draft when the page changes.
        s.append(.note("Fanned out to \(kids.count) runs: " + kids.compactMap { AppModel.shared.accounts.account($0.accountId)?.label ?? $0.provider.short }.joined(separator: ", ")))
        AppModel.shared.selection = .fan(gid)

        // Make the copies in parallel (a large repo takes several seconds each), then start every run.
        if let repo {
            let jobs = kids.filter { $0.cwd != s.cwd }.map { k in
                (k.id, repo.prefix.isEmpty ? k.cwd : String(k.cwd.dropLast(repo.prefix.count + 1)))
            }
            let made = await withTaskGroup(of: (UUID, RunCopy?, [String]).self) { tg -> [(UUID, RunCopy?, [String])] in
                for (id, top) in jobs {
                    tg.addTask {
                        do {
                            let (copy, notes) = try await Git.makeCopy(root: repo.root, at: top, prefix: repo.prefix)
                            return (id, copy, notes)
                        } catch {
                            return (id, nil, [error.localizedDescription])
                        }
                    }
                }
                var out: [(UUID, RunCopy?, [String])] = []
                for await r in tg { out.append(r) }
                return out
            }
            var notes: [String] = []
            for (id, copy, n) in made {
                guard let k = kids.first(where: { $0.id == id }) else { continue }
                notes += n
                if let copy {
                    updateFan(gid) { $0.copies[id.uuidString] = copy }
                } else {
                    // No copy: this run works in the main folder, so its prompt must not say otherwise.
                    k.cwd = s.cwd
                    if let note = copyNotes[id] {
                        k.config.appendSystemPrompt = k.config.appendSystemPrompt.replacingOccurrences(of: "\n\n" + note, with: "")
                    }
                }
                k.banner = nil
            }
            let unique = (NSOrderedSet(array: notes).array as? [String]) ?? notes
            updateFan(gid) { $0.note = unique.isEmpty ? nil : unique.joined(separator: " ") }
        }
        // Forks carry the conversation: the transcript goes to each run's account and folder.
        for k in kids where k.forkFrom == nil && k.recap == nil && s.engineId != nil && k.provider == s.provider {
            carryConversation(from: s, to: k)
        }
        updateFan(gid) { $0.preparing = false }
        await withTaskGroup(of: Void.self) { g in
            for k in kids { g.addTask { await self.sendToRun(k, prompt) } }
        }
        return gid
    }

    /// Sends a prompt to a fan-out run. The chat shows the prompt as typed; the run also gets its instructions (which
    /// copy to work in, the summary block) inside the message, because a resumed Claude fork keeps the original
    /// session's --append-system-prompt and ignores a new one (checked with claude 2.1.325).
    func sendToRun(_ run: AgentSession, _ text: String) async {
        let t = text.trimmed
        guard !t.isEmpty else { return }
        var notes: [String] = []
        if let g = group(ofRun: run), g.copy(run.id) != nil, let parent = session(g.parentId), run.cwd != parent.cwd {
            notes.append("You are working in your own copy of the repository at \(run.cwd), made for this run so parallel runs don't collide. Make every change inside \(run.cwd). The conversation may mention \(parent.cwd): that is the user's main copy; leave it alone.")
        }
        notes.append(RunSummary.instruction)
        let it = TItem(kind: .user, text: t)
        run.append(it)
        await send(run, t + "\n\n---\n" + notes.joined(separator: "\n\n"), echo: false, row: it.id)
    }

    /// Picks a run (the one Merge brings in). Only one run of a group is picked at a time.
    func pick(_ g: FanGroup, _ run: AgentSession) {
        updateFan(g.id) { $0.picked = run.id }
        for k in runs(g) { k.pinnedWinner = (k.id == run.id) }
        if let parent = session(g.parentId) {
            parent.append(.note("Picked “\(run.title)” on \(AppModel.shared.accounts.account(run.accountId)?.label ?? run.provider.short)"))
        }
        save()
    }

    // MARK: files changed

    func refreshStats(_ g: FanGroup) async {
        for r in runs(g) { await refreshStats(r, in: g) }
    }

    func refreshStats(_ run: AgentSession, in g: FanGroup) async {
        if let copy = g.copy(run.id) {
            if let s = await Git.stats(copy) { fanStats[run.id] = s }
        } else {
            fanStats[run.id] = Self.estimatedStats(run)
        }
    }

    /// Files a run changed, from its own edit steps (for runs without their own copy): exact for Codex diffs and
    /// Claude edits, a lower bound for whole-file writes.
    static func estimatedStats(_ run: AgentSession) -> [FileStat] {
        var byPath: [String: FileStat] = [:]
        func lines(_ s: String?) -> Int { s.map { $0.isEmpty ? 0 : $0.split(separator: "\n", omittingEmptySubsequences: false).count } ?? 0 }
        func rel(_ p: String) -> String { p.hasPrefix(run.cwd + "/") ? String(p.dropFirst(run.cwd.count + 1)) : Paths.tilde(p) }
        func add(_ path: String, _ a: Int, _ r: Int) {
            var f = byPath[path] ?? FileStat(path: path, added: 0, removed: 0)
            f.added += a; f.removed += r
            byPath[path] = f
        }
        for it in run.items where it.kind == .tool && it.meta["inherited"] != "1" && it.status != "failed" && it.status != "denied" {
            let name = it.toolName ?? ""
            if name == "Edit files" {
                let paths = (it.toolInput ?? "").split(separator: "\n").compactMap { $0.split(separator: " ", maxSplits: 1).last.map(String.init) }
                var a = 0, r = 0
                for l in (it.toolOutput ?? "").split(separator: "\n") {
                    if l.hasPrefix("+") && !l.hasPrefix("+++") { a += 1 } else if l.hasPrefix("-") && !l.hasPrefix("---") { r += 1 }
                }
                for (i, p) in paths.enumerated() { add(rel(p), i == 0 ? a : 0, i == 0 ? r : 0) }
                continue
            }
            guard let j = JSONText.decode(it.toolInput ?? ""), let path = j.s("file_path") ?? j.s("notebook_path") else { continue }
            switch name {
            case "Edit": add(rel(path), lines(j.s("new_string")), lines(j.s("old_string")))
            case "MultiEdit":
                for e in (j.a("edits") as? [JSON]) ?? [] { add(rel(path), lines(e.s("new_string")), lines(e.s("old_string"))) }
            case "Write": add(rel(path), lines(j.s("content")), 0)
            case "NotebookEdit": add(rel(path), lines(j.s("new_source")), 0)
            default: break
            }
        }
        return byPath.values.sorted { $0.path < $1.path }
    }

    // MARK: test all

    func testAll(_ g: FanGroup) async {
        guard g.isolated else { return }
        let list = runs(g).filter { g.copy($0.id) != nil }
        for r in list { updateFan(g.id) { $0.tests[r.id.uuidString] = TestResult(state: .running) } }
        for r in list {
            guard let copy = g.copy(r.id) else { continue }
            await refreshStats(r, in: g)
            let changed = (fanStats[r.id] ?? []).map(\.path)
            let targets = TestRunner.targets(copyRoot: copy.path, prefix: g.subpath, changed: changed, override: fan(g.id)?.testCommand ?? "")
            let result = await TestRunner.run(targets, in: copy.path)
            updateFan(g.id) { $0.tests[r.id.uuidString] = result }
        }
        if let parent = session(g.parentId), let fresh = fan(g.id) {
            let parts = runs(fresh).compactMap { r -> String? in
                guard let t = fresh.test(r.id) else { return nil }
                return "\(AppModel.shared.accounts.account(r.accountId)?.label ?? r.provider.short) \(t.badge)"
            }
            parent.append(.note("Tested the fan-out runs: " + parts.joined(separator: " · ")))
        }
    }

    /// The commands Test all would run for each run, for the test command popover.
    func plannedTests(_ g: FanGroup) -> [String] {
        var out: [String] = []
        for r in runs(g) {
            guard let copy = g.copy(r.id) else { continue }
            let t = TestRunner.targets(copyRoot: copy.path, prefix: g.subpath, changed: (fanStats[r.id] ?? []).map(\.path), override: "")
            for x in t where !out.contains((x.dir.isEmpty ? "" : x.dir + ": ") + x.command) {
                out.append((x.dir.isEmpty ? "" : x.dir + ": ") + x.command)
            }
        }
        return out
    }

    // MARK: judge

    /// Who can judge the runs of this chat. In one that something outside started they may repeat what a stranger wrote, and
    /// only Claude Code can be held to reading.
    static func judges(_ parent: AgentSession?) -> [ModelOption] { ModelCatalog.main.filter { parent?.config.outside == nil || $0.provider == .claude } }
    static func judge(_ model: String, of parent: AgentSession) -> String {
        parent.config.outside == nil || ModelCatalog.provider(of: model) == .claude ? model : FanGroup(parentId: parent.id, prompt: "").judgeModel
    }

    /// Asks a model to pick the best run. It runs as a hidden sub-session (read-only), so its reasoning can be opened.
    func judge(_ g: FanGroup) async {
        guard let parent = session(g.parentId) else { return }
        let model = Self.judge(g.judgeModel, of: parent)
        let provider: Provider = ModelCatalog.provider(of: model)
        var sections: [String] = []
        for (i, r) in runs(g).enumerated() {
            let acct = AppModel.shared.accounts.account(r.accountId)?.label ?? r.provider.short
            let m = ModelCatalog.name(r.config.model.isEmpty ? (r.info?.model ?? "") : r.config.model)
            let last = r.items.last { $0.kind == .assistant && $0.meta["inherited"] != "1" }?.text ?? ""
            let (summary, reply) = RunSummary.split(last)
            var block = "## Run \(i + 1) · \(acct) (\(r.provider.name), \(m))\n"
            block += "State: \(r.state.busy ? "still running" : (r.state.isFailed ? "failed" : "finished"))\n"
            if let t = g.test(r.id) { block += "Tests: \(t.badge)\(t.commands.isEmpty ? "" : " (" + t.commands.joined(separator: "; ") + ")")\n" }
            else { block += "Tests: not run\n" }
            if let summary { block += "Summary: \(summary.title). \(summary.description) " + summary.points.joined(separator: "; ") + "\n" }
            block += "Final reply (shortened):\n" + reply.clipped(2500) + "\n"
            if let copy = g.copy(r.id) {
                let diff = await Git.diffText(copy, limit: 14000)
                block += "Changes:\n```diff\n" + (diff.isEmpty ? "(no changes)" : diff) + "\n```\n"
            } else {
                let files = Self.estimatedStats(r).map { "\($0.path) +\($0.added) −\($0.removed)" }
                block += "Files changed: " + (files.isEmpty ? "none" : files.joined(separator: ", ")) + "\n"
            }
            sections.append(block)
        }
        let prompt = """
        You are judging \(sections.count) runs of the same coding task, done in parallel by different agents. Pick the one to merge. \
        Judge correctness first, then test results, then the smallest safe change. Do not edit any files.

        # Task
        \(g.prompt)

        \(sections.joined(separator: "\n"))
        Reply in exactly this form and nothing else:
        PICK: Run <number>
        - <reason, at most 15 words>
        - <reason>
        - <reason>
        RISK: <the main risk of the pick in one sentence, or "none">
        """
        // A new verdict replaces the last one, judge session included.
        if let old = g.judgeSessionId.flatMap({ session($0) }) {
            old.engine?.stop()
            sessions.removeAll { $0.id == old.id }
        }
        let j = create(provider: provider, cwd: g.repo.map { g.subpath.isEmpty ? $0 : $0 + "/" + g.subpath } ?? parent.cwd,
                       accountId: "", parent: parent, kind: .sub, title: "Judge · " + g.title)
        j.config = SessionConfig()
        j.config.model = model
        j.config.disallowedTools = "Bash,Edit,Write,MultiEdit,NotebookEdit,Task,Agent"
        j.config.sandbox = "read-only"
        j.config.approval = "never"
        if parent.config.outside != nil { j.config.onlyReads() }
        j.persistent = false        // its one answer is the verdict: a second turn wrote over it
        updateFan(g.id) { $0.judgeSessionId = j.id; $0.judgeModel = model; $0.verdict = nil }
        // What a stranger wrote names no file, and Claude Code doesn't tell the judge that you did.
        await send(j, parent.config.outside == nil ? prompt : JobTrigger.unnamed(prompt))
    }

    /// Called when a judge session finishes a turn: reads its PICK line.
    func applyVerdict(_ judge: AgentSession) {
        guard let g = fans.first(where: { $0.judgeSessionId == judge.id }) else { return }
        let text = judge.items.last { $0.kind == .assistant }?.text ?? ""
        var v = Verdict(model: g.judgeModel, raw: text)
        for raw in text.split(separator: "\n") {
            let l = raw.trimmed
            if l.uppercased().hasPrefix("PICK:") {
                if let r = l.range(of: #"\d+"#, options: .regularExpression), let n = Int(l[r]) {
                    v.pickNumber = n
                    if n >= 1, n <= g.runIds.count { v.pick = g.runIds[n - 1] }
                }
            } else if l.hasPrefix("- ") || l.hasPrefix("* ") {
                if v.reasons.count < 3 { v.reasons.append(l.dropFirst(2).trimmed) }
            } else if l.uppercased().hasPrefix("RISK:") {
                let risk = l.dropFirst(5).trimmed
                if !risk.isEmpty && risk.lowercased() != "none" { v.risk = risk }
            }
        }
        updateFan(g.id) { $0.verdict = v }
        if let parent = session(g.parentId) {
            let name = v.pick.flatMap { session($0) }.flatMap { AppModel.shared.accounts.account($0.accountId)?.label }
            parent.append(.note("Judge (\(ModelCatalog.name(g.judgeModel))) picked " + (v.pickNumber.map { "Run \($0)" } ?? "no run") + (name.map { " on \($0)" } ?? "")))
        }
    }

    // MARK: merge

    /// Brings the picked run's changes into the main copy as uncommitted edits (nothing is committed).
    func merge(_ g: FanGroup) async -> String {
        guard let id = g.picked, let run = session(id), let repo = g.repo, let copy = g.copy(id) else {
            return "Pick a run first."
        }
        await refreshStats(run, in: g)
        let stats = fanStats[id] ?? []
        guard !stats.isEmpty else { return "That run changed no files." }
        guard let file = await Git.patchFile(copy) else { return "Could not read the run's changes." }
        defer { try? FileManager.default.removeItem(atPath: file) }
        let r = await Git.run(["apply", "--whitespace=nowarn", file], in: repo, timeout: 300)
        let name = AppModel.shared.accounts.account(run.accountId)?.label ?? run.provider.short
        if !r.ok {
            let why = r.err.trimmed.clipped(400)
            updateFan(g.id) { $0.mergeNote = "Couldn't merge: \(why)" }
            return "Couldn't merge \(name)'s run: files it changed were also changed in your copy. Its changes stay in its own copy.\n\n" + why
        }
        let add = stats.map(\.added).reduce(0, +), del = stats.map(\.removed).reduce(0, +)
        let msg = "Merged \(name)'s run into \(Paths.tilde(repo)): \(stats.count) file\(stats.count == 1 ? "" : "s"), +\(add) −\(del). Not committed."
        updateFan(g.id) { $0.merged = id; $0.mergeNote = msg }
        session(g.parentId)?.append(.note(msg))
        return msg
    }

    // MARK: delete

    /// Stops and deletes the runs and the judge, and removes the runs' copies of the repo.
    func deleteFan(_ g: FanGroup) {
        for r in runs(g) { r.engine?.stop(); sessions.removeAll { $0.id == r.id } }
        if let j = g.judgeSessionId, let s = session(j) { s.engine?.stop(); sessions.removeAll { $0.id == s.id } }
        fans.removeAll { $0.id == g.id }
        if case .fan(let id) = AppModel.shared.selection, id == g.id { AppModel.shared.selection = .session(g.parentId) }
        save()
        if let repo = g.repo {
            let paths = g.copies.values.map(\.path)
            Task { for p in paths { await Git.removeCopy(root: repo, path: p) } }
        }
    }

    // MARK: carrying the conversation

    /// A forked run starts from the parent's conversation: Claude's transcript is copied into the run's account and
    /// folder (Claude finds transcripts by folder); Codex forks the thread, copied into the run's account first. The copy is made
    /// away from the main thread, and the run's first CLI waits for it (bringContext).
    func carryConversation(from s: AgentSession, to k: AgentSession) {
        guard let sid = s.engineId else { return }
        // The parent's conversation, and what was said in it.
        (k.tablesTold, k.tablesSaid) = (s.tablesTold && !s.tablesSaid, s.tablesSaid)
        // What it had cost so far isn't the copy's: Claude Code counts on from there (ClaudeEngine.spent).
        k.costSeen = s.costSeen
        if k.accountId == s.accountId, s.provider != .claude || k.cwd == s.cwd { k.forkFrom = sid; return }
        let accounts = AppModel.shared.accounts
        guard let a = accounts.account(s.accountId), let b = accounts.account(k.accountId), a.host == nil, b.host == nil,
              s.provider == .claude && hasClaudeTranscript(sid, for: s) || s.provider == .codex && CodexThreads.known(sid, in: [a.home] + codexHomes) else {
            k.recap = s.recapText()
            return
        }
        k.forkFrom = sid
        // Taken before anything else can ask for it: a copy that is there from an earlier time isn't the conversation so far.
        let first = k.road.enterNow(), claude = s.provider == .claude, (cwd, to) = (s.cwd, k.cwd), others = codexHomes
        Task {
            if !first { await k.road.enter() }
            defer { k.road.leave() }
            let there: Bool
            if claude {
                there = await Transcripts.offMain { Transcripts.bring(sid, from: [a.home], to: b.home, fromCwd: cwd, toCwd: to) }
            } else {
                there = await Transcripts.offMain { CodexThreads.copy(sid, from: a.home, to: b.home) && CodexThreads.ensure(sid, in: b.home, from: others) }
            }
            // Put on another account meanwhile: that one gets it when its agent starts.
            guard !there, k.forkFrom == sid, k.accountId == b.id else { return }
            (k.forkFrom, k.resumeAt, k.forkTurn) = (nil, nil, nil)
            k.recap = s.recapText()
            save()
        }
    }

    /// Claude Code's transcript folder name for a working folder: every character that is not a letter or digit
    /// becomes "-".
    nonisolated static func projectFolder(_ cwd: String) -> String {
        cwd.replacingOccurrences(of: "[^A-Za-z0-9]", with: "-", options: .regularExpression)
    }
}
