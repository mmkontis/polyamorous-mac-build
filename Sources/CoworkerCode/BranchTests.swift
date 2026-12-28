import SwiftUI

extension GitInfo {
    /// Made-up projects for the checks and the pictures.
    private static func made(_ branch: String, head: String = "4e6e36f", changed: Int = 0, trees: [(String, String, Double)] = [], others: [(String, Double)] = []) -> GitInfo {
        let now = Date(), root = "/Users/alex/Projects/Harbor"
        func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400 - 60) }
        let all = trees.map { Worktree(path: $0.0, branch: $0.1, head: "f04befb", when: $0.1.isEmpty ? nil : ago($0.2)) }
        let named = [(branch, 0.1)] + all.filter { !$0.branch.isEmpty }.map { w in (w.branch, now.timeIntervalSince(w.when ?? now) / 86_400) } + others
        let branches = head.isEmpty ? [] : named.filter { $0.0 != "HEAD" }.map { Branch(name: $0.0, when: ago($0.1)) }
        return GitInfo(root: root, branch: branch, head: head, changed: changed, isWorktree: false, worktrees: [Worktree(path: root, branch: branch == "HEAD" ? "" : branch)] + all,
                       branches: branches, repo: "acme/harbor", base: "main", names: Set(branches.map(\.name)))
    }
    private static let wrapped = "/Users/alex/.codex/worktrees/"
    /// As in a project many agents work on.
    static let many = made("codex/backup-20261215", changed: 170, trees: [
        (wrapped + "cw-android/Harbor", "claude/coworker-android-0.8.20", 2), (wrapped + "live-decisions/Harbor", "codex/coworker-live-decisions", 0.2),
        (wrapped + "corrections/Harbor", "codex/cw-corrections-off", 4), ("/Users/alex/Projects/Harbor-worktrees/avatars-site", "", 0), ("/Users/alex/Projects/Harbor-worktrees/fix-list", "claude/migrations-applied", 1),
        (wrapped + "alert-sync/Harbor", "codex/coworker-alert-sync", 5), ("/Users/alex/Projects/Harbor-worktrees/hero", "claude/hero-versions", 9),
    ], others: [("main", 3), ("claude/login-ipad", 0.5), ("feature/invoices", 1.5), ("codex/hero-versions", 20), ("release", 40)])
    /// On no branch, with few places to go.
    static let off = made("HEAD", trees: [("/Users/alex/Projects/Harbor-worktrees/avatars-site", "", 0)], others: [("main", 3), ("release", 40)])
    static let one = made("main")
    static let first = made("master", head: "", changed: 12)
}

/// Self-test checks (--units) for the branch under the message box: names, what its panel lists, and what git really says.
@MainActor
enum BranchTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        names(check)
        list(check)
        real(check)
    }

    private static func names(_ check: (String, Bool, String) -> Void) {
        let W = BranchWords.self
        check("branch names: the agent's own name before them goes, a word of yours stays", W.short("codex/coworker-live-decisions") == "coworker-live-decisions" && W.short("claude/a/b") == "a/b" && W.short("feature/invoices") == "feature/invoices" && W.short("main") == "main" && W.short("claude/") == "claude/", "")
        check("branch names: two that would read the same keep it", W.short("claude/hero", among: ["claude/hero", "codex/hero"]) == "claude/hero" && W.short("claude/hero", among: ["claude/hero", "hero"]) == "claude/hero" && W.short("claude/hero", among: ["claude/hero", "main"]) == "hero", "")
        check("worktree names: a folder called like the project takes the name around it", W.folder("/u/.codex/worktrees/story/App", main: "/u/App") == "story" && W.folder("/u/App-worktrees/hero", main: "/u/App") == "hero" && W.folder("/u/App", main: "/u/App") == "App", "")
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let ages = [20, 300, 7_300, 90_000, 86_400 * 20, 86_400 * 800].map { W.age(now.addingTimeInterval(-Double($0)), now: now) }
        check("branch ages are short", ages == ["now", "5 min", "2 h", "1 d", "2 w", "2 y"] && W.age(nil, now: now) == "", "\(ages)")
    }

    private static func list(_ check: (String, Bool, String) -> Void) {
        let l = BranchList.make(.many)
        check("branch panel: first where the chat works, with what is not committed", l.here.map(\.title) == ["backup-20261215"] && l.here[0].note == "170 changes", "\(l.here)")
        check("branch panel: then the newest worktrees by name, a few of them", l.trees.map(\.title) == ["coworker-live-decisions", "migrations-applied", "coworker-android-0.8.20", "cw-corrections-off"], "\(l.trees.map(\.title))")
        check("branch panel: then branches, main first, none that a worktree has", l.branches.map(\.title) == ["main", "login-ipad", "feature/invoices"], "\(l.branches.map(\.title))")
        check("branch panel: every place has the sign of what it is", l.trees.allSatisfy { $0.kind == .worktree } && l.branches.allSatisfy { $0.kind == .branch } && l.here[0].kind == .branch && (l.more + l.new).allSatisfy { $0.kind == nil } && Set(BranchList.Kind.allCases.map(\.sign)).count == 2, "")
        check("branch panel: one row shows the rest, one makes a new one", l.more.map(\.title) == ["Show all"] && l.more[0].note == "12" && l.new.map(\.title) == ["New…"] && l.rows.last?.choice == .new, "\(l.more) \(l.new)")
        let all = BranchList.make(.many, whole: true)
        check("branch panel: Show all shows every one, each once", all.more.isEmpty && all.trees.count == 7 && all.branches.count == 5 && Set(all.rows.map(\.id)).count == all.rows.count, "\(all.rows.map(\.id))")
        check("branch panel: a worktree on no branch has its folder's name and says so", all.trees.first { $0.title == "avatars-site" }?.note == "no branch", "")
        check("branch panel: two called the same keep their agents' names", all.trees.contains { $0.title == "claude/hero-versions" } && all.branches.contains { $0.title == "codex/hero-versions" }, "\(all.rows.map(\.title))")
        let find = BranchList.make(.many, typed: "sync cow")
        check("branch panel: typing finds by any words of the name", find.places.map(\.title) == ["coworker-alert-sync"], "\(find.places.map(\.title))")
        check("branch panel: and by the folder", BranchList.make(.many, typed: "fix-list").trees.map(\.title) == ["migrations-applied"], "")
        check("branch panel: a name nothing has can be made, spaces and all", BranchList.make(.many, typed: "invoice export").rows.map(\.title) == ["New “invoice-export”…"], "")
        check("branch panel: a name that is taken is not offered again", BranchList.make(.many, typed: "release").new.isEmpty && BranchList.make(.many, typed: "login-ipad").new.isEmpty && !BranchList.make(.many, typed: "relea").new.isEmpty, "")
        check("branch panel: a name that can't be used is refused in words, not git's", BranchList.taken("release", .branch, .many) == "There is a branch called “release” already." && BranchList.taken("release", .worktree, .many) == nil
              && BranchList.taken("codex/cw-corrections-off", .worktree, .many)?.contains("has a worktree") == true && BranchList.taken("main", .worktree, .one)?.contains("This folder is on") == true && BranchList.taken("master", .branch, .first) != nil && BranchList.taken("new", .branch, .many) == nil, "")
        let busy = BranchList.make(.many, working: [GitInfo.many.worktrees[2].path])
        check("branch panel: a worktree a chat works in says so", busy.trees.first?.note == "working", "\(busy.trees)")
        let one = BranchList.make(.one)
        check("branch panel: a project with only main has two rows", one.rows.map(\.title) == ["main", "New…"], "\(one.rows.map(\.title))")
        let first = BranchList.make(.first)
        check("branch panel: before the first commit it names the branch too", first.rows.map(\.title) == ["master", "New…"], "\(first.rows)")
        check("branch panel: one that is left out shows itself, not a row that says so", BranchList.make(.off).more.isEmpty && BranchList.make(.off).places.count == 4, "\(BranchList.make(.off).places.map(\.title))")
        check("branch panel: on no branch it says that, never “detached” alone", BranchList.make(.off).here.first?.title == "No branch" && BranchChip.help(.off).contains("Not on a branch"), BranchChip.help(.off))
        check("branch panel: the new one's words say what happens to your changes", BranchPanel.about(.worktree, .many, moves: true) == "Makes a second folder, so two chats can work at once. Starts from backup-20261215. This chat moves there. Your 170 changes stay here."
              && BranchPanel.about(.branch, .one, moves: false) == "Stays in this folder. Starts from main.", BranchPanel.about(.worktree, .many, moves: true))
    }

    /// Against git itself, in a throwaway repository.
    private static func real(_ check: (String, Bool, String) -> Void) {
        let base = Git.realPath(NSTemporaryDirectory()) + "/cc-branches-\(UUID().uuidString.prefix(6))", repo = base + "/App"
        let fm = FileManager.default
        defer { try? fm.removeItem(atPath: base) }
        func git(_ args: String...) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", repo, "-c", "user.email=t@t", "-c", "user.name=t"] + args
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try? p.run(); p.waitUntilExit()
        }
        func load(_ dir: String) -> GitInfo? {
            var got: GitInfo?, done = false
            Task { got = await GitInfo.load(dir); done = true }
            let end = Date().addingTimeInterval(20)
            while !done, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            return got
        }
        /// What a project's card says.
        func card(_ dir: String) -> String? {
            var got: RepoInfo?
            Task { got = await WorkspaceGit.read(dir) }
            let end = Date().addingTimeInterval(20)
            while got == nil, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            return got.map { $0.isRepo ? $0.branch ?? BranchWords.offName : BranchWords.noGit }
        }
        try? fm.createDirectory(atPath: repo, withIntermediateDirectories: true)
        check("git: a folder without it has no branch to show", load(repo) == nil, "")
        git("init", "-q", "-b", "main")
        let new = load(repo)
        check("git: before the first commit it is on its branch, not on none", new?.branch == "main" && new?.head == "" && new.map { BranchList.make($0).here.first?.title == "main" } == true, "\(String(describing: new))")
        let early = card(repo)
        git("commit", "-q", "--allow-empty", "-m", "one")
        git("branch", "codex/later")
        git("worktree", "add", "-q", "-b", "claude/hero", base + "/wrapped/hero-tree/App")
        git("worktree", "add", "-q", "--detach", base + "/avatars")
        git("worktree", "add", "-q", "-b", "gone", base + "/gone")
        try? fm.removeItem(atPath: base + "/gone")
        guard let i = load(repo) else { check("git: a repository is read", false, ""); return }
        let l = BranchList.make(i)
        check("git: its worktrees by name, without the one whose folder was deleted", l.trees.map(\.title) == ["hero", "avatars"] && l.trees.map(\.note) == ["now", "no branch"], "\(l.trees)")
        check("git: and the branches no worktree has", l.branches.map(\.title).sorted() == ["gone", "later"] && i.names.count == 4 && i.base == "main", "\(l.branches) \(i.names)")
        let cards = [early, card(repo), card(base + "/avatars"), card(base)]
        check("git: a project's card names the branch, before the first commit too, and never says HEAD", cards == ["main", "main", "No branch", "No Git"], "\(cards)")
        // One outside the project's folder was a second project of the same name.
        let projects = AppModel.shared.workspaces, app = projects.add(repo, name: "App")
        defer { projects.remove(app.id) }
        let hero = projects.workspace(for: base + "/wrapped/hero-tree/App"), around = projects.workspace(for: base)
        check("git: a worktree is its project's wherever its folder is, and the folder around both is not", hero?.id == app.id && around?.id != app.id, "\(hero?.path ?? "none") \(around?.path ?? "none")")
        let at = load(base + "/avatars")
        check("git: from a worktree on no branch the project's own folder is first, and has a branch's sign", at?.branch == "HEAD" && at.map { x in let l = BranchList.make(x); return l.here.first?.title == "avatars" && l.here.first?.note == "no branch" && l.here.first?.kind == .worktree && l.trees.first?.title == "main" && l.trees.first?.note == "main folder" && l.trees.first?.kind == .branch && l.trees.last?.kind == .worktree } == true, "\(String(describing: at.map { BranchList.make($0) }))")
    }
}
