import AppKit
import SwiftUI

/// Checks for GitHub in the cloud (CloudGitHub.swift).
///   --units                   addresses, what goes along with a run, what the agent hears; no `gh`, no server
///   --handofftest offline     a copy as the machine gets it pushes to a repository here; what is made there is linked here
extension CloudTests {
    static func gitHubUnits(_ check: (String, Bool, String) -> Void) {
        typealias G = CloudGitHub
        let ways = ["https://github.com/harbor/site.git", "https://github.com/harbor/site", "https://someone:word@github.com/harbor/site/", "git@github.com:harbor/site.git",
                    "ssh://git@github.com/harbor/site.git", "ssh://git@github.com:22/harbor/site", "git://github.com/harbor/site.git"].map { G.address($0) ?? "none" }
        check("github: a repository's address, however git has it, without a sign-in in it", ways.allSatisfy { $0 == "https://github.com/harbor/site.git" }, "\(ways)")
        let others = ["https://gitlab.com/harbor/site.git", "/tmp/hub.git", "https://github.com.example.com/harbor/site", "https://github.com@example.com/harbor/site", "https://example.com/github.com/harbor/site",
                      "git@github.com-work:harbor/site.git", "https://github.com/harbor", "https://github.com/harbor/..", "https://github.com/harbor/site/tree/main"].compactMap(G.address)
        check("github: no other address counts as one", others.isEmpty, "\(others)")
        let links = G.links("origin\tgit@github.com:harbor/site.git (fetch)\norigin\tgit@github.com:harbor/site.git (push)\nhub\t/tmp/hub.git (fetch)\n-x\thttps://github.com/harbor/x (fetch)\nnew.one\thttps://github.com/harbor/new (fetch)\n")
        check("github: a project's links there, each once", links == [.init(name: "origin", url: "https://github.com/harbor/site.git"), .init(name: "new.one", url: "https://github.com/harbor/new.git")], "\(links)")
        check("github: said short", G.short("https://github.com/harbor/my.github.io.git") == "github.com/harbor/my.github.io", G.short("https://github.com/harbor/my.github.io.git"))

        let me = G.Login(name: "harbor", token: "made-up"), env = G.env(me)
        check("github: switched off or signed out nothing goes along, and the agent hears nothing", G.env(nil).isEmpty && G.words(nil).isEmpty, "")
        check("github: the sign-in goes along once, for gh, and git asks gh", env.filter { $0.value.contains("made-up") }.map(\.key) == ["GH_TOKEN"] && env["GIT_CONFIG_COUNT"] == "4"
              && env["GIT_CONFIG_VALUE_1"] == "!gh auth git-credential" && env["GIT_CONFIG_KEY_4"] == nil && env["GIT_TERMINAL_PROMPT"] == "0", "\(env.keys.sorted())")
        let words = G.words(me)
        check("github: the agent hears who it is, and that public is the user's call", words.contains("signed in as harbor") && words.contains("public, or delete one, only when the user asked") && !words.contains("made-up")
              && !words.contains { "\u{2013}\u{2014}".contains($0) } && !G.words(.init(name: "", token: "x")).contains(" as ,"), words)

        let c = String(repeating: "c", count: 40)
        let text = G.linking(links, .init(branch: "it's", remote: "origin", merge: "refs/heads/main", ref: "refs/remotes/origin/main", commit: c))
        check("github: the copy gets the project's links and no others", text.contains("git remote add 'origin' 'https://github.com/harbor/site.git'") && text.contains("case ' origin new.one ' in") && text.contains("'branch.it'\\''s.merge' 'refs/heads/main'"), text)
        check("github: a branch that follows none of them stays alone", !G.linking(links, .init(branch: "a", remote: "hub", merge: "refs/heads/a", ref: "refs/remotes/hub/a", commit: c)).contains("update-ref") && !G.linking([], nil).contains("remote add"), "")
        let run = CloudHandoff.runner
        check("github: the sign-in is gone before the work is packed", (run.range(of: "ANTHROPIC_API_KEY GH_TOKEN")?.lowerBound ?? run.endIndex) < (run.range(of: "git add -A")?.lowerBound ?? run.startIndex), "")
        let ask = G.signIn("/opt/it's/gh")
        check("github: connecting asks for repositories and their tests", ask.hasPrefix("#!/bin/bash\n") && ask.contains("gh='/opt/it'\\''s/gh'") && ask.contains("--scopes repo,workflow") && ask.contains("--web"), ask)
    }

    /// GitHub is a second folder here.
    static func gitHubRounds(_ check: (String, Bool, String) -> Void) async {
        typealias G = CloudGitHub
        let fm = FileManager.default, q = Launcher.q
        let base = Git.realPath(fm.temporaryDirectory.path) + "/cc-github-" + UUID().uuidString.prefix(6)
        let mac = base + "/mac", there = base + "/there", hub = base + "/hub.git", runs = base + "/home/.coworker-cloud", run = runs + "/sid"
        for d in [mac, run] { try? fm.createDirectory(atPath: d, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(atPath: base) }
        var env = stands(base)
        _ = await sh("git init -q --bare \(q(hub)); git init -q -b main && git config user.email t@t && git config user.name t && for i in 1 2 3; do echo $i > f$i; git add . && git commit -qm c$i; done; "
                     + "git remote add origin \(q(hub)) && git push -q -u origin main && for i in 4 5; do echo $i > f$i; git add . && git commit -qm c$i; done; echo open >> f1", in: mac)
        guard let seed = await GitSync.headOnly(mac), let snap = await GitSync.snapshot(cwd: mac, id: "sid"), let track = await G.track(snap.branch, in: mac),
              let all = await GitSync.load(seed, base: nil), let cut = await GitSync.load(seed, base: nil, history: 0) else { check("github: a project here", false, "none"); return }
        for l in [all, cut] { try? fm.removeItem(atPath: l.list) }
        check("github: commits that no remote has go along, down to one it knows, unless they weigh too much", all.ends == [track.commit] && all.files == cut.files && cut.ends.isEmpty && cut.size < all.size, "\(all) \(cut) \(track)")

        let first = await landed(seed, id: "seed", base: nil, first: true, there: there, dir: base + "/seed")
        let load = await sent(snap, base: seed.head, dir: run)
        let script = CloudHandoff.prepareScript(sid: "sid", epoch: 1, snap: snap, cwd: mac, parts: load.parts, sub: false, ends: load.ends, links: G.linking([.init(name: "origin", url: hub)], track))
            .replacingOccurrences(of: CloudHandoff.runsDir, with: runs).replacingOccurrences(of: mac, with: there)
        let laid = await Shell.run("/bin/bash", ["-c", script], env: env, cwd: base, timeout: 60)
        var look = await sh("git log --format=%s; git status -sb", in: there).out
        check("github: the copy knows where it stands to GitHub", first.ok && laid.out.contains("ready") && look == "c5\nc4\nc3\n## main...origin/main [ahead 2]\n M f1\n", "\(first.out) \(laid.out) \(laid.err) \(look)")
        look = await sh("git add -A && git commit -qm cloud && git push -q 2>&1; git -C \(q(hub)) log --format=%s main", in: there).out
        check("github: a push from there arrives whole", look == "cloud\nc5\nc4\nc3\nc2\nc1\n", look)

        // One that was never pushed anywhere.
        _ = await sh("git remote remove origin", in: mac)
        let new = await landed(seed, id: "seed-2", base: nil, first: true, there: base + "/there2", dir: base + "/seed2")
        look = await sh("\(GitSync.checkout(seed)); git init -q --bare ../new.git && git push -q ../new.git HEAD:refs/heads/main 2>&1; git -C ../new.git log --format=%s main", in: base + "/there2").out
        check("github: a project that was never pushed goes whole into a new repository", new.ok && look == "c5\nc4\nc3\nc2\nc1\n", new.out + look)

        // git asks gh, with what the run's environment says.
        try? "#!/bin/bash\n[ \"$*\" = 'auth git-credential get' ] && printf 'username=harbor\\npassword=%s\\n' \"$GH_TOKEN\"\n".write(toFile: base + "/bin/gh", atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: base + "/bin/gh")
        env.merge(G.env(.init(name: "harbor", token: "made-up"))) { $1 }
        look = await Shell.run("/bin/bash", ["-c", "printf 'protocol=https\\nhost=github.com\\n\\n' | git credential fill; git ls-remote --get-url git@github.com:harbor/site.git"], env: env, cwd: there, timeout: 20).out
        check("github: git signs in there with it, also where the address is one for a key", look.contains("password=made-up") && look.contains("\nhttps://github.com/harbor/site.git"), look)

        // Made over there: linked here, and only that.
        try? CloudHandoff.runner.write(toFile: base + "/run.sh", atomically: true, encoding: .utf8)
        _ = await sh("git remote add fresh git@github.com:harbor/fresh.git", in: there)
        _ = await Shell.run("/bin/bash", [base + "/run.sh", "sid", "1", "pack", there], env: env, cwd: base, timeout: 60)
        let w = ((try? String(contentsOfFile: run + "/w", encoding: .utf8)) ?? "").split(separator: "\n", maxSplits: 1).map(String.init)
        let made = await G.adopt(G.links(w.last ?? ""), root: mac), again = await G.adopt(G.links(w.last ?? ""), root: mac)
        look = await sh("git remote -v", in: mac).out
        check("github: a repository made there is linked here, once, and nothing else is", (w.first ?? "").split(separator: " ").count == 2 && made.map(\.name) == ["fresh"] && again.isEmpty
              && look.contains("github.com") && look.contains("harbor/fresh.git") && !look.contains("origin"), "\(w) \(made) \(look)")
    }
}

/// `--look-shots DIR accounts`, page `github`: the line in Accounts › Agents VPS, connected, signed out and without its tool.
@MainActor
enum CloudGitHubShots {
    private static var window: NSWindow?

    static func pages() -> [LookShots.Page] {
        [LookShots.Page(name: "github", wait: 0.6, window: { window }) {
            window?.close()
            let v = VStack(spacing: 12) {
                ForEach([CloudGitHubRow.Look.name("alex-harbor"), .out, .missing], id: \.self) { l in ListBox { CloudGitHubRow(look: l, fixed: true) } }
            }.padding(20).frame(width: 560)
            let w = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 560, height: 200), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.title = "Accounts"
            w.contentView = NSHostingView(rootView: v)
            w.orderFront(nil)
            window = w
        }]
    }
}
