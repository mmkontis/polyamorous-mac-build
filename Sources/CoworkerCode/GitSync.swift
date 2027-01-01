import Foundation

/// The git half of the cloud hand-off (docs/cloud/index.html). The Mac's working tree goes to the machine as a
/// snapshot commit S on top of HEAD, built through a scratch index so the user's own staging is never touched; the
/// machine gets the files of HEAD the first time, with only the newest history (load), and after that only what it lacks of HEAD and S,
/// whatever branch they are on: a pack made while it is sent, so nothing of it is written to this Mac's disk. It checks out HEAD and lays S's changes on top as
/// uncommitted edits, so the agent sees the same `git status` as on the Mac. At the end of the cloud turn the machine
/// commits its tree as W (on top of any commits the agent made) and sends back a bundle. The Mac applies it: as it is while its own
/// tree is still S, else joined with what changed here meanwhile, as git joins two branches; what doesn't join is kept on a branch.
enum GitSync {
    /// Never sent: env files, keys and certificates (as Anthropic's own bundles skip them), and dependency folders.
    static let excludes = ["--", ".",
                           ":(exclude,glob)**/node_modules", ":(exclude,glob)**/.env", ":(exclude,glob)**/.env.*",
                           ":(exclude,glob)**/*.pem", ":(exclude,glob)**/*.key", ":(exclude,glob)**/*.p12",
                           ":(exclude,glob)**/id_rsa*", ":(exclude,glob)**/id_ed25519*", ":(exclude,glob)**/.npmrc"]
    /// New files bigger than this stay on the Mac (videos, models, archives).
    static let maxNewFile = 5_000_000
    static let ident = ["-c", "user.name=Coworker Code", "-c", "user.email=coworker-code@localhost", "-c", "commit.gpgsign=false"]

    struct Snapshot: Codable, Equatable {
        var root: String          // the repo's top folder on the Mac (and on the machine: the same path)
        var head: String          // HEAD when the hand-off left
        var branch: String?       // its branch, nil when detached
        var commit: String        // S: HEAD plus every uncommitted change and new file (minus the excluded)
        var tree: String          // S's tree, to tell later whether the Mac's files changed
        var away: [String: Int]?  // new files left out for their size, and that size
    }

    static func run(_ args: [String], in dir: String, env: [String: String] = [:], timeout: TimeInterval = 120) async -> ShellResult {
        await Git.run(args, in: dir, env: env, timeout: timeout)
    }

    /// HEAD, or for a repository without a commit yet an empty first one: the same each time, so it stands for HEAD here and there.
    static func head(_ root: String) async -> String? {
        let h = await run(["rev-parse", "--verify", "-q", "HEAD"], in: root, timeout: 15).out.trimmed
        if h.count >= 40 { return h }
        let t = await run(["hash-object", "-w", "-t", "tree", "/dev/null"], in: root, timeout: 15).out.trimmed
        guard t.count >= 40 else { return nil }
        let who = ["GIT_AUTHOR_NAME": "Coworker Code", "GIT_AUTHOR_EMAIL": "coworker-code@localhost", "GIT_AUTHOR_DATE": "2026-01-01T00:00:00Z",
                   "GIT_COMMITTER_NAME": "Coworker Code", "GIT_COMMITTER_EMAIL": "coworker-code@localhost", "GIT_COMMITTER_DATE": "2026-01-01T00:00:00Z"]
        let c = await run(ident + ["commit-tree", t, "-m", "Start"], in: root, env: who, timeout: 15).out.trimmed
        return c.count >= 40 ? c : nil
    }

    /// The repo's tree as it is now (tracked edits plus new files, same rules as the snapshot), through a scratch
    /// copy of the index. Nil outside a repository.
    static func currentTree(root: String) async -> (tree: String, away: [String: Int])? {
        let r = await run(["rev-parse", "--git-path", "index"], in: root, timeout: 15)
        var index = r.out.trimmed
        guard r.ok, !index.isEmpty else { return nil }
        if !index.hasPrefix("/") { index = root + "/" + index }
        let scratch = NSTemporaryDirectory() + "coworker-cloud-index-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        if FileManager.default.fileExists(atPath: index) { try? FileManager.default.copyItem(atPath: index, toPath: scratch) }
        let env = ["GIT_INDEX_FILE": scratch]
        // A repo with no index yet starts the scratch one from HEAD.
        if !FileManager.default.fileExists(atPath: scratch) { _ = await run(["read-tree", "HEAD"], in: root, env: env) }
        // Big new files stay out.
        let others = await run(["ls-files", "--others", "--exclude-standard", "-z"] + excludes, in: root, timeout: 120)
        var big: [String] = [], away: [String: Int] = [:]
        for rel in others.out.split(separator: "\0").map(String.init) where !rel.isEmpty {
            let size = ((try? FileManager.default.attributesOfItem(atPath: root + "/" + rel))?[.size] as? Int) ?? 0
            if size > maxNewFile { big.append(":(exclude,literal)" + rel); away[rel] = size }
        }
        let add = await run(["add", "-A"] + excludes + big, in: root, env: env, timeout: 300)
        guard add.ok else { return nil }
        let w = await run(["write-tree"], in: root, env: env, timeout: 120)
        guard w.ok, !w.out.trimmed.isEmpty else { return nil }
        return (w.out.trimmed, away)
    }

    /// Builds S and keeps it under refs/coworker/handoff/<id> (so it survives gc until the work comes back).
    static func snapshot(cwd: String, id: String) async -> Snapshot? {
        guard let (root, _) = await Git.root(of: cwd) else { return nil }
        guard let head = await head(root) else { return nil }
        let b = await run(["symbolic-ref", "--short", "-q", "HEAD"], in: root, timeout: 15).out.trimmed
        guard let (tree, away) = await currentTree(root: root) else { return nil }
        let c = await run(ident + ["commit-tree", tree, "-p", head, "-m", "Coworker Code: hand-off to the cloud (uncommitted changes)"], in: root)
        let commit = c.out.trimmed
        guard c.ok, commit.count >= 40 else { return nil }
        await keep(commit, root: root, id: id)
        return Snapshot(root: root, head: head, branch: b.isEmpty ? nil : b, commit: commit, tree: tree, away: away.isEmpty ? nil : away)
    }

    /// Holds a commit for a chat that is there, so it survives gc until the work comes back.
    static func keep(_ commit: String, root: String, id: String) async { _ = await run(["update-ref", "refs/coworker/handoff/" + id, commit], in: root) }

    /// `b` was made on top of `a`.
    static func leads(_ a: String, to b: String, in root: String) async -> Bool { await run(["merge-base", "--is-ancestor", a, b], in: root).ok }

    /// Mac and machine are the same again as of W: what the folder's other chats there have changed is counted from here on.
    static func after(_ s: Snapshot, w: String, cloudHead: String) async -> Snapshot? {
        let t = await run(["rev-parse", w + "^{tree}"], in: s.root, timeout: 15).out.trimmed
        return t.count >= 40 ? Snapshot(root: s.root, head: cloudHead, branch: s.branch, commit: w, tree: t) : nil
    }

    struct TooBig: LocalizedError {
        var size: Int, limit: Int
        var errorDescription: String? { "the project is too big to copy to the cloud machine (\(size / 1_000_000) MB, at most \(limit / 1_000_000))" }
    }

    /// HEAD alone, for a copy made ahead of a hand-off.
    static func headOnly(_ root: String) async -> Snapshot? {
        guard let head = await head(root) else { return nil }
        let b = await run(["symbolic-ref", "--short", "-q", "HEAD"], in: root, timeout: 15).out.trimmed
        return Snapshot(root: root, head: head, branch: b.isEmpty ? nil : b, commit: head, tree: "")
    }

    /// What the machine lacks of HEAD and S, given the commit it has (nil: nothing). Their files and folders, whether or not HEAD comes
    /// after `base` (a branch was switched, commits were rewritten). Of the history only what no remote has yet, down to the commits a
    /// remote knows: GitHub refuses a push from a copy that is cut later than that (30 Dec 2026).
    struct Load {
        var list: String     // a file with the objects' names; whoever asked removes it
        var size: Int        // about what the pack weighs
        var files: Int       // what its files take once they are checked out
        var ends: [String]   // commits its history may end at
    }

    /// The most that history may weigh; a longer one stays here.
    static let historyLimit = 200_000_000

    /// `most`: history that would make the pack bigger than this stays here too.
    static func load(_ s: Snapshot, base: String?, most: Int = CloudHandoff.seedLimit, history: Int = historyLimit) async -> Load? {
        let list = NSTemporaryDirectory() + "coworker-load-\(UUID().uuidString)"
        let r = await Shell.run("/bin/bash", ["-c", """
        set -o pipefail; r="$1"; t="$5"; trap 'rm -f "$t.a" "$t.b" "$t.c" "$t.d"' EXIT
        git=("$0" -C "$r")
        weigh() { cut -d' ' -f1 "$1" | "${git[@]}" cat-file --batch-check='%(objecttype) %(objectsize:disk) %(objectsize)' | awk '{ d += $2; if ($1 == "blob") f += $3 } END { printf "%d %d", d, f }'; }
        "${git[@]}" rev-list --objects --no-walk "$2" "$3" > "$t.a" || exit 1
        { [ -n "$4" ] && "${git[@]}" rev-list --objects --no-walk "$4" 2>/dev/null; } > "$t.b"
        # The history: what neither a remote nor the machine has.
        known=(--not --remotes); if [ -n "$4" ] && "${git[@]}" cat-file -e "$4^{commit}" 2>/dev/null; then known+=("$4"); fi
        : > "$t.c"; : > "$t.d"; ends=; n=$("${git[@]}" rev-list --count "$2" "${known[@]}" 2>/dev/null) || n=0
        if [ "$n" -gt 0 ] && [ "$n" -le 5000 ]; then
          ends=$("${git[@]}" rev-list --boundary "$2" "${known[@]}" | sed -n 's/^-//p')
          if [ "$(echo "$ends" | wc -l)" -gt 500 ]; then ends=
          else
            { "${git[@]}" rev-list --objects "$2" "${known[@]}" && { [ -z "$ends" ] || "${git[@]}" rev-list --objects --no-walk $ends; }; } > "$t.c" || exit 1
            # A copy that is cut itself ends where it is cut.
            ends="$ends $(cat "$("${git[@]}" rev-parse --path-format=absolute --git-path shallow)" 2>/dev/null | head -500)"
          fi
        fi
        awk -v B="$t.b" -v A="$t.a" -v D="$t.d" 'FILENAME == B { have[$1]; next } ($1 in have) { next } { have[$1]; if (FILENAME == A) print; else print > D }' "$t.b" "$t.a" "$t.c" > "$t" || exit 1
        now=$(weigh "$t") && past=$(weigh "$t.d") || exit 1
        past=${past%% *}
        if [ "$past" -le "$7" ] && [ $((${now%% *} + past)) -le "$6" ]; then cat "$t.d" >> "$t"; else past=0; ends=; fi
        echo "$now $past" $ends
        """, Git.exe, s.root, s.head, s.commit, base ?? "", list, String(most), String(history)], timeout: 180)
        let f = r.out.trimmed.split(separator: " ").map(String.init), n = f.prefix(3).compactMap { Int($0) }
        guard r.ok, n.count == 3 else { try? FileManager.default.removeItem(atPath: list); return nil }
        return Load(list: list, size: n[0] + n[2], files: n[1], ends: Array(f.dropFirst(3)))
    }

    /// Packs a load and hands it over in parts as they come out of git. How many there were.
    static func stream(_ load: Load, root: String, part: Int = 32 << 20, send: @escaping @Sendable (Int, Data) async throws -> Void) async throws -> Int {
        // No search for better deltas: what git has is used as it is, and 1.7 GB are out in seconds. Its own packs are read through a window
        // of 256 MB: git maps all it touches otherwise, and stood at more than 2 GB (26 Dec 2026).
        try await parts(Git.exe, ["-c", "core.packedGitLimit=256m", "-c", "core.packedGitWindowSize=16m", "-C", root, "pack-objects", "--stdout", "-q", "--window=0", "--delta-base-offset"], input: load.list, part: part, what: "the project", send: send)
    }

    /// What a program prints, in parts as they come, three on their way at once: nothing of it touches the disk or stays in memory.
    static func parts(_ exe: String, _ args: [String], input: String? = nil, part: Int, what: String, send: @escaping @Sendable (Int, Data) async throws -> Void) async throws -> Int {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardInput = try input.map { try FileHandle(forReadingFrom: URL(fileURLWithPath: $0)) } ?? FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        let end = ProgramEnd(p)
        try p.run()
        defer { if p.isRunning { p.terminate() } }
        let from = out.fileHandleForReading
        // Reading waits for the program: on a thread of its own.
        @Sendable func next() async throws -> Data {
            try await withCheckedThrowingContinuation { c in
                DispatchQueue.global(qos: .utility).async {
                    c.resume(with: Result {
                        var d = Data(capacity: part), over = false
                        // Each piece is let go of at once; this thread would keep them all until it has nothing left to do.
                        while d.count < part, !over {
                            try autoreleasepool {
                                if let more = try from.read(upToCount: min(part - d.count, 1 << 20)), !more.isEmpty { d.append(more) } else { over = true }
                            }
                        }
                        return d
                    })
                }
            }
        }
        return try await withThrowingTaskGroup(of: Void.self) { g in
            var n = 0, going = 0
            while true {
                let d = try await next()
                if d.isEmpty { break }
                if going == 3 { try await g.next(); going -= 1 }
                let i = n
                g.addTask { try await send(i, d) }
                n += 1; going += 1
            }
            try await g.waitForAll()
            let code: Int32 = await withCheckedContinuation { c in DispatchQueue.global().async { end.wait(); c.resume(returning: p.terminationStatus) } }
            guard code == 0, n > 0 else { throw EngineError("couldn't pack \(what) (exit \(code))") }
            return n
        }
    }

    static func partName(_ i: Int) -> String { "part-" + String(format: "%05d", i) }

    /// The machine's half: the parts in $D become a pack of the repository in $R. `first`: a new repository there; `beside`: one of
    /// another working copy of the same project, whose files needn't come again.
    /// `ends`: where the history that came along may end (Load).
    static func landing(_ s: Snapshot, id: String, parts: Int, first: Bool, beside: String? = nil, ends: [String] = []) -> String {
        let q = Launcher.q
        var out = """
        sudo mkdir -p "$R"; sudo chown "$(id -u):$(id -g)" "$R"

        """
        if first {
            out += "rm -rf \"$R/.git\"; git init -q \"$R\"\n"
            if let b = beside {
                out += "mkdir -p \"$R/.git/objects/info\"; echo \(q(b + "/.git/objects")) > \"$R/.git/objects/info/alternates\"; cat \(q(b + "/.git/shallow")) > \"$R/.git/shallow\" 2>/dev/null || true\n"
            }
        }
        return out + """
        K="$R/.git/objects/pack"; mkdir -p "$K"; rm -f "$K"/coworker-in.*; n=0
        # Joined one by one, each gone at once: the disk never holds the project twice.
        for f in "$D"/part-*; do if [ -e "$f" ]; then cat "$f" >> "$K/coworker-in.pack"; rm -f "$f"; n=$((n + 1)); fi; done
        if [ "$n" -ne \(parts) ]; then echo "only $n of \(parts) parts arrived"; exit 4; fi
        h=$(git -C "$R" index-pack "$K/coworker-in.pack"); h=${h##*[[:space:]]}
        for x in pack rev idx; do if [ -e "$K/coworker-in.$x" ]; then mv -f "$K/coworker-in.$x" "$K/pack-$h.$x"; fi; done
        # The older history stays on the Mac: a commit is marked as a first one where what is before it isn't here.
        s="$R/.git/shallow"; : > "$s.new"
        for c in $( { cat "$s" 2>/dev/null; printf '%s\\n' \(([s.head] + ends).joined(separator: " ")); } | sort -u); do
          for p in $(git -C "$R" cat-file -p "$c" 2>/dev/null | sed -n '/^$/q; s/^parent //p'); do
            if ! git -C "$R" cat-file -e "$p" 2>/dev/null; then echo "$c" >> "$s.new"; break; fi
          done
        done
        if [ -s "$s.new" ]; then mv -f "$s.new" "$s"; else rm -f "$s.new" "$s"; fi
        git -C "$R" update-ref \(q("refs/coworker/handoff/" + id)) \(s.commit)

        """
    }

    /// Checks HEAD out on its branch, as the Mac has it.
    static func checkout(_ s: Snapshot) -> String {
        (s.branch.map { "git checkout -q -f -B \(Launcher.q($0)) \(s.head)" } ?? "git checkout -q -f --detach \(s.head)") + "; git clean -fdq"
    }

    /// What changed on the Mac since both sides were the same (`was`), laid over a folder that chats work in there: nothing is checked out,
    /// so their work stays. A commit made here since goes along while none was made there. Prints "clash" when the two don't fit.
    static func joining(_ s: Snapshot, was: Snapshot) -> String {
        """
        h=$(git rev-parse HEAD)
        if [ "$h" != \(was.head) ] && [ \(s.head) != \(was.head) ]; then echo clash commits; exit 5; fi
        git diff --binary --no-renames \(was.commit) \(s.commit) > "$D/join.patch"
        if [ -s "$D/join.patch" ]; then
          git apply --check --whitespace=nowarn "$D/join.patch" 2> "$D/join.err" || { echo clash files; exit 5; }
          git apply --whitespace=nowarn "$D/join.patch"
        fi
        if [ \(s.head) != \(was.head) ]; then git update-ref HEAD \(s.head) \(was.head); git read-tree \(s.head); fi
        rm -f "$D/join.patch" "$D/join.err"
        """
    }

    /// The folder all working copies of a repository share on this Mac.
    static func common(_ root: String) async -> String? {
        let r = await run(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: root, timeout: 15)
        return r.ok ? Git.realPath(r.out.trimmed) : nil
    }

    enum Applied: Equatable {
        case applied(commits: Int, files: Int)   // the Mac's tree now has W's changes (and HEAD moved by the cloud's commits)
        case branch(String, why: String)         // the Mac's files changed in the same places meanwhile: W is kept on this branch
        case nothing                             // the cloud changed no files and made no commits
        case failed(String)
    }

    /// Brings the cloud's result back: fetches W from the machine's bundle and applies it. When files changed here since S (its main chat
    /// went on, another sub-chat came back), both changes are joined first; where they don't join, or commits were made on both sides,
    /// the files are left alone and W goes on a branch.
    static func apply(bundle: URL, snapshot s: Snapshot, id: String, w: String, cloudHead: String) async -> Applied {
        let root = s.root
        let f = await run(["fetch", "-q", "--no-tags", bundle.path, "refs/coworker/w/\(id):refs/coworker/cloud/\(id)"], in: root, timeout: 300)
        guard f.ok else { return .failed("Couldn't read the cloud's changes: " + f.err.trimmed.clipped(200)) }
        defer { Task { _ = await run(["update-ref", "-d", "refs/coworker/cloud/" + id], in: root) } }
        let got = await run(["rev-parse", "refs/coworker/cloud/" + id], in: root).out.trimmed
        guard got == w else { return .failed("The cloud's result didn't match what it reported.") }
        let commits = Int(await run(["rev-list", "--count", s.head + ".." + cloudHead], in: root).out.trimmed) ?? 0
        let filesOut = await run(["diff", "--name-only", "--no-renames", "-z", s.commit, w], in: root, timeout: 120).out
        let files = filesOut.split(separator: "\0").count
        if commits == 0 && files == 0 { return .nothing }

        func keepOnBranch(_ why: String) async -> Applied {
            var name = "coworker/cloud-" + String(id.prefix(8))
            var n = 2
            while await run(["rev-parse", "--verify", "-q", "refs/heads/" + name], in: root).ok { name = "coworker/cloud-\(id.prefix(8))-\(n)"; n += 1 }
            let b = await run(["branch", name, w], in: root)
            return b.ok ? .branch(name, why: why) : .failed("Couldn't keep the cloud's work on a branch: " + b.err.trimmed.clipped(200))
        }

        guard let headNow = await head(root), let now = await currentTree(root: root) else { return await keepOnBranch("the files on this Mac couldn't be read") }
        guard commits == 0 || headNow == s.head else { return await keepOnBranch("commits were made on this Mac while the cloud worked") }
        var from = s.commit, to = w
        if now.tree != s.tree {
            guard let both = await joined(s, now: now.tree, w) else { return await keepOnBranch("the same files changed on this Mac while the cloud worked") }
            (from, to) = (now.tree, both)
        }
        let patch = NSTemporaryDirectory() + "coworker-cloud-\(UUID().uuidString).patch"
        defer { try? FileManager.default.removeItem(atPath: patch) }
        let d = await run(["diff", "--binary", "--no-renames", "--output=" + patch, from, to], in: root, timeout: 300)
        guard d.ok else { return .failed("Couldn't read the cloud's changes: " + d.err.trimmed.clipped(200)) }
        let size = ((try? FileManager.default.attributesOfItem(atPath: patch))?[.size] as? Int) ?? 0
        if size > 0 {
            let check = await run(["apply", "--check", "--whitespace=nowarn", patch], in: root, timeout: 300)
            guard check.ok else { return await keepOnBranch("the changes didn't apply cleanly: " + check.err.trimmed.clipped(120)) }
        }
        if commits > 0 {
            // The cloud's commits: the branch moves to them only if it is still where it was (compare-and-swap).
            let born = await run(["rev-parse", "--verify", "-q", "HEAD"], in: root).ok
            let u = await run(["update-ref", "-m", "Coworker Code: commits made in the cloud", "HEAD", cloudHead, born ? s.head : String(repeating: "0", count: s.head.count)], in: root)
            guard u.ok else { return await keepOnBranch("commits were made on this Mac while the cloud worked") }
            _ = await run(["read-tree", cloudHead], in: root)
        }
        if size > 0 {
            let a = await run(["apply", "--whitespace=nowarn", patch], in: root, timeout: 300)
            guard a.ok else { return .failed("The cloud's changes stopped half way: " + a.err.trimmed.clipped(200)) }
        }
        return .applied(commits: commits, files: files)
    }

    /// The tree with both changes since S in it: the Mac's (`now`) and the cloud's. Nil when they touch the same lines.
    private static func joined(_ s: Snapshot, now: String, _ w: String) async -> String? {
        // Both as if made on top of S, so that git counts from there. (It can be told so only since 2.40.)
        var sides: [String] = []
        for tree in [now, w + "^{tree}"] {
            let c = await run(ident + ["commit-tree", tree, "-p", s.commit, "-m", "Coworker Code: one side"], in: s.root)
            guard c.ok else { return nil }
            sides.append(c.out.trimmed)
        }
        let m = await run(["merge-tree", "--write-tree", "--no-messages"] + sides, in: s.root, timeout: 300)
        guard m.ok, let t = m.out.split(separator: "\n").first.map({ String($0).trimmed }), t.count >= 40 else { return nil }
        return t
    }

    /// What stayed on the Mac for its size, for git on the machine to pass over: downloaded there again, it would come back with the work,
    /// and as it lies here already nothing of that work could be put into the files.
    static func passOver(_ away: [String]) -> String {
        guard !away.isEmpty else { return ":" }
        let lines = away.sorted().prefix(400).map { p in "/" + p.map { "\\*?[".contains($0) ? "\\\($0)" : String($0) }.joined() }.filter { !$0.contains("\n") }
        return "X=$(git rev-parse --git-path info/exclude); mkdir -p \"$(dirname \"$X\")\"; { cat \"$X\" 2>/dev/null || true; printf '%s\\n' " + lines.map(Launcher.q).joined(separator: " ") + "; } | sort -u > \"$X.new\"; mv -f \"$X.new\" \"$X\""
    }

    /// Forgets S once the work is back.
    static func cleanUp(root: String, id: String) async {
        _ = await run(["update-ref", "-d", "refs/coworker/handoff/" + id], in: root)
    }
}
