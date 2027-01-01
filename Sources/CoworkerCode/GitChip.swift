import SwiftUI

// The branch under the message box: the one the chat's folder is on (or its worktree). What it opens is in BranchPanel.swift.
// Fork, spin-off and fan-out live in the session's ⋯ menu.

struct GitInfo: Equatable {
    var root: String                // this checkout's top folder
    var branch: String              // "HEAD" when it is on none (what git calls detached)
    var head: String                // "" before the first commit
    var changed: Int
    var isWorktree: Bool            // a linked worktree, not the repo's main checkout
    var worktrees: [Worktree]
    var branches: [Branch]
    var repo = ""                   // the repository's name: its main checkout's folder, or origin's owner/name
    var ahead: Int?                 // commits not pushed (nil: no upstream branch)
    var behind: Int?
    var base = ""                   // the project's own branch: main, or master
    var names: Set<String> = []     // every branch's name

    /// The branch has never been pushed when it has no upstream.
    var unpushedBranch: Bool { ahead == nil && branch != "HEAD" }

    struct Worktree: Equatable, Identifiable {
        var path: String
        var branch: String          // "" when it is on none
        var head = ""
        var when: Date?             // its last commit
        var id: String { path }
    }

    struct Branch: Equatable, Identifiable {
        var name: String
        var when: Date?
        var id: String { name }
    }

    /// The project's own folder: git lists it first.
    var main: String { worktrees.first?.path ?? root }

    @MainActor private static var cache: [String: (at: Date, info: GitInfo?)] = [:]
    /// Changes each time a folder's state is read afresh, so views showing it read it again.
    @MainActor static var stamp = 0

    /// The folder's git state, read at most every 15 seconds (opening a session would otherwise run nine git
    /// commands each time). `fresh` reads it now (after a turn, after switching branch).
    @MainActor static func cached(_ dir: String, fresh: Bool = false) async -> GitInfo? {
        if !fresh, let c = cache[dir], Date().timeIntervalSince(c.at) < 15 { return c.info }
        let info = await load(dir)
        if fresh, cache[dir]?.info != info { stamp += 1 }
        cache[dir] = (Date(), info)
        return info
    }

    static func load(_ dir: String) async -> GitInfo? {
        guard let (root, _) = await Git.root(of: dir) else { return nil }
        // The branch's name before its first commit too, which rev-parse calls HEAD, as if it were on none.
        async let b = Git.run(["symbolic-ref", "--short", "-q", "HEAD"], in: root, timeout: 10)
        async let h = Git.run(["rev-parse", "--short", "HEAD"], in: root, timeout: 10)
        async let st = Git.run(["status", "--porcelain", "--untracked-files=normal"], in: root, timeout: 20)
        async let gd = Git.run(["rev-parse", "--git-dir"], in: root, timeout: 10)
        async let wt = Git.run(["worktree", "list", "--porcelain"], in: root, timeout: 10)
        // All of them, so that each can be found by its name (a thousand take 25 ms).
        async let br = Git.run(["for-each-ref", "--sort=-committerdate",
                                "--format=%(refname:lstrip=2)\t%(committerdate:unix)", "refs/heads"], in: root, timeout: 10)
        async let up = Git.run(["rev-list", "--left-right", "--count", "@{upstream}...HEAD"], in: root, timeout: 10)
        async let common = Git.run(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: root, timeout: 10)
        async let origin = Git.run(["remote", "get-url", "origin"], in: root, timeout: 10)
        let (branch, head, status, gitDir, trees, refs) = await (b, h, st, gd, wt, br)
        let (upstream, commonDir, originURL) = await (up, common, origin)
        let counts = upstream.ok ? upstream.out.split(whereSeparator: { $0 == "\t" || $0 == " " }).compactMap { Int($0.trimmed) } : []
        let branches = refs.out.split(separator: "\n").map { l -> Branch in
            let p = l.split(separator: "\t", maxSplits: 1).map(String.init)
            return Branch(name: p.first ?? "", when: p.count > 1 ? TimeInterval(p[1]).map(Date.init(timeIntervalSince1970:)) : nil)
        }.filter { !$0.name.isEmpty }
        var worktrees = Self.worktrees(trees.out)
        let dates = Dictionary(branches.map { ($0.name, $0.when) }, uniquingKeysWith: { a, _ in a })
        for i in worktrees.indices { worktrees[i].when = dates[worktrees[i].branch] ?? nil }
        let on = branch.out.trimmed, place = await GitPlace.info(root)
        return GitInfo(root: root, branch: branch.ok && !on.isEmpty ? on : "HEAD", head: head.ok ? head.out.trimmed : "",
                       changed: status.out.split(separator: "\n").count, isWorktree: gitDir.out.contains("/worktrees/"),
                       worktrees: worktrees, branches: branches,
                       repo: repoName(origin: originURL.ok ? originURL.out.trimmed : "", commonDir: commonDir.out.trimmed, root: root),
                       ahead: counts.count == 2 ? counts[1] : nil, behind: counts.count == 2 ? counts[0] : nil,
                       base: place?.defaultBranch ?? "", names: Set(branches.map(\.name)))
    }

    /// `git worktree list --porcelain`. One whose folder is gone is left out: no chat can work there.
    static func worktrees(_ out: String) -> [Worktree] {
        var all: [Worktree] = [], cur: Worktree?, gone = false
        func close() { if let c = cur, !gone { all.append(c) }; (cur, gone) = (nil, false) }
        for line in out.split(separator: "\n").map(String.init) {
            if line.hasPrefix("worktree ") { close(); cur = Worktree(path: String(line.dropFirst(9)), branch: "") }
            else if line.hasPrefix("HEAD ") { cur?.head = String(line.dropFirst(5).prefix(7)) }
            else if line.hasPrefix("branch ") { cur?.branch = String(line.dropFirst(7)).replacingOccurrences(of: "refs/heads/", with: "") }
            else if line.hasPrefix("prunable") { gone = true }
        }
        close()
        return all
    }

    /// owner/name from a GitHub-style remote, else the main checkout's folder name.
    static func repoName(origin: String, commonDir: String, root: String) -> String {
        if let r = origin.range(of: #"[:/]([^/:]+/[^/]+?)(\.git)?/?$"#, options: .regularExpression) {
            let part = String(origin[r]).dropFirst()
            return part.hasSuffix(".git") ? String(part.dropLast(4)) : String(part)
        }
        let main = commonDir.hasSuffix("/.git") ? (commonDir as NSString).deletingLastPathComponent : root
        return (main as NSString).lastPathComponent
    }
}

/// `info` is read and kept by the line it stands on (UnderLine), which needs the name to share out its room.
struct BranchChip: View {
    @ObservedObject var session: AgentSession
    let name: String
    let worktree: Bool
    /// The project's folder, when it doesn't use Git: the panel says what that means and can set it up.
    var none: String?
    /// The room its name gets; nil: only its sign.
    let wide: CGFloat?
    let info: GitInfo?
    let reload: () async -> Void
    @State private var open = false
    @State private var word = PopoverWord()

    var body: some View {
        FootWord(symbol: (worktree ? BranchList.Kind.worktree : .branch).sign, text: name, wide: wide, open: open,
                 help: none != nil ? "This project doesn't use Git\nClick to see what that means" : info.map(Self.help) ?? (worktree ? "Worktree on " : "Branch ") + name,
                 label: none != nil ? name : "Branch: " + name) {
            if open { open = false } else if info != nil || none != nil { open = true; Task { await reload() } } else { Task { await reload(); open = true } }
        }
        .background(PopoverWord.Mark(word: word))
        .popover(isPresented: $open, arrowEdge: .top) {
            Group {
                if let info { BranchPanel(session: session, info: info, reload: reload, done: { open = false }) }
                else if let none { NoGitPanel(folder: none, reload: reload) }
                else { Text("Git can't read this folder").font(.system(size: 13)).foregroundStyle(.secondary).padding(14) }
            }
            .background(PopoverWord.Stays(word: word))
        }
    }

    static func help(_ i: GitInfo) -> String {
        var lines = [i.branch == "HEAD" ? BranchWords.offBranch(i.head) : "Branch " + i.branch]
        lines.append((i.isWorktree ? "Worktree " : "") + Paths.tilde(i.root))
        if i.changed > 0 { lines.append("\(BranchWords.changes(i.changed)) not committed") }
        if let a = i.ahead, a > 0 { lines.append("\(a) commit\(a == 1 ? "" : "s") not pushed") }
        else if i.unpushedBranch { lines.append("Never pushed: only on this Mac") }
        if let b = i.behind, b > 0 { lines.append("\(b) behind the remote") }
        return lines.joined(separator: "\n")
    }
}

/// Where a session's folder sits in git, read from the files under .git (no git command, so every sidebar row can
/// ask): its checkout's branch, whether that checkout is a linked worktree, and the branches the project's main
/// checkout and its remote default are on. Read again at most every 20 s per folder.
@MainActor
enum GitPlace {
    struct Info: Equatable {
        var root: String               // the checkout's top folder
        var branch: String             // "" when detached
        var head: String               // the commit, when detached
        var worktree: Bool             // a linked worktree (a copy of the repo), not its main checkout
        var mainRoot: String           // the main checkout's top folder
        var mainBranch: String         // the branch the main checkout is on
        var defaultBranch: String      // origin's default branch (main or master)

        /// Not on the project's own line of work: a separate worktree, another branch than the default, or detached.
        var elsewhere: Bool { worktree || branch != defaultBranch }

        /// One line for a tooltip.
        var line: String {
            let on = branch.isEmpty ? "no branch (commit \(head))" : "branch \(branch)"
            if worktree { return "In a worktree, on \(on): \(Paths.tilde(root)) (the project's own folder is on \(mainBranch.isEmpty ? "no branch" : mainBranch))" }
            if branch != defaultBranch { return "On \(on), not \(defaultBranch)" }
            return "On \(branch)"
        }
    }

    private static var cache: [String: (at: Double, info: Info?)] = [:]

    static func info(_ cwd: String) -> Info? {
        let now = ProcessInfo.processInfo.systemUptime
        if let c = cache[cwd], now - c.at < 20 { return c.info }
        let i = read(cwd)
        cache[cwd] = (now, i)
        return i
    }

    static func read(_ cwd: String) -> Info? {
        let fm = FileManager.default
        var dir = (cwd as NSString).standardizingPath
        var isDir: ObjCBool = false
        while !dir.isEmpty {
            let dotGit = dir + "/.git"
            if fm.fileExists(atPath: dotGit, isDirectory: &isDir) {
                if isDir.boolValue {
                    let (b, h) = head(dotGit)
                    return Info(root: dir, branch: b, head: h, worktree: false, mainRoot: dir, mainBranch: b, defaultBranch: defaultBranch(dotGit))
                }
                // A linked worktree: ".git" is a file pointing at <main>/.git/worktrees/<name>.
                guard let s = try? String(contentsOfFile: dotGit, encoding: .utf8), let first = s.split(separator: "\n").first,
                      first.hasPrefix("gitdir:") else { return nil }
                var gitDir = String(first.dropFirst(7)).trimmed
                if !gitDir.hasPrefix("/") { gitDir = (dir as NSString).appendingPathComponent(gitDir) }
                gitDir = (gitDir as NSString).standardizingPath
                var common = ((gitDir as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
                if let c = try? String(contentsOfFile: gitDir + "/commondir", encoding: .utf8) {
                    let t = c.trimmed
                    common = t.hasPrefix("/") ? t : ((gitDir as NSString).appendingPathComponent(t) as NSString).standardizingPath
                }
                let (b, h) = head(gitDir)
                return Info(root: dir, branch: b, head: h, worktree: true, mainRoot: (common as NSString).deletingLastPathComponent,
                            mainBranch: head(common).0, defaultBranch: defaultBranch(common))
            }
            let up = (dir as NSString).deletingLastPathComponent
            if up == dir { return nil }
            dir = up
        }
        return nil
    }

    /// The branch HEAD names, or "" and the commit when it is detached.
    static func head(_ gitDir: String) -> (String, String) {
        guard let s = try? String(contentsOfFile: gitDir + "/HEAD", encoding: .utf8) else { return ("", "") }
        let t = s.trimmed
        if t.hasPrefix("ref: refs/heads/") { return (String(t.dropFirst(16)), "") }
        return ("", String(t.prefix(7)))
    }

    static func defaultBranch(_ common: String) -> String {
        if let s = try? String(contentsOfFile: common + "/refs/remotes/origin/HEAD", encoding: .utf8) {
            let t = s.trimmed
            if t.hasPrefix("ref: refs/remotes/origin/") { return String(t.dropFirst(25)) }
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: common + "/refs/heads/main") { return "main" }
        if fm.fileExists(atPath: common + "/refs/heads/master") { return "master" }
        if let p = try? String(contentsOfFile: common + "/packed-refs", encoding: .utf8) {
            if p.contains(" refs/heads/main\n") { return "main" }
            if p.contains(" refs/heads/master\n") { return "master" }
        }
        return "main"
    }
}
