import AppKit
import SwiftUI

/// GitHub in the cloud (30 Dec 2026). A chat over there makes repositories, pushes, changes them and runs their tests with the account that
/// GitHub's own tool (`gh`) is signed in with on this Mac:
/// - The sign-in is read as a run starts and goes along in that run's environment only, like Claude's (CloudHandoff.swift). `gh` takes it from
///   there, and git asks `gh`. Nothing of it is written to the machine's disk, and it is gone when the turn ends.
/// - The copy over there has the project's links to GitHub, and the commits that no remote has yet (GitSync.load): without them GitHub
///   refuses a push from it, as its history is cut.
/// - A repository made there is linked to the project here as well once the turn is back (`adopt`).
enum CloudGitHub {
    /// Off in Accounts › Agents VPS: nothing goes along.
    static var on: Bool { UserDefaults.standard.object(forKey: CloudPrefs.github) as? Bool ?? true }

    // MARK: the sign-in

    struct Login: Equatable { var name: String, token: String }

    /// This Mac's account on GitHub, as `gh` has it; nil when it is off, or nobody is signed in. Asks no server. Never logged.
    static func login(asked: Bool = false) async -> Login? {
        guard asked || on, let gh = Shell.which("gh") else { return nil }
        async let t = Shell.run(gh, ["auth", "token", "--hostname", "github.com"], timeout: 10)
        async let n = Shell.run(gh, ["config", "get", "-h", "github.com", "user"], timeout: 10)
        let (token, name) = await (t, n)
        guard token.ok, !token.out.trimmed.isEmpty else { return nil }
        return Login(name: name.ok ? name.out.trimmed : "", token: token.out.trimmed)
    }

    /// What signs `gh` and git in for one run. git hears it by its environment too, so no settings file is written there; an address
    /// for a key of this Mac's (git@github.com) becomes the one a sign-in works with.
    static func env(_ l: Login?) -> [String: String] {
        guard let l else { return [:] }
        let set = [("credential.https://github.com.helper", ""), ("credential.https://github.com.helper", "!gh auth git-credential"),
                   ("url.https://github.com/.insteadOf", "git@github.com:"), ("url.https://github.com/.insteadOf", "ssh://git@github.com/")]
        var out = ["GH_TOKEN": l.token, "GIT_TERMINAL_PROMPT": "0", "GIT_CONFIG_COUNT": String(set.count)]
        for (i, (key, value)) in set.enumerated() {
            out["GIT_CONFIG_KEY_\(i)"] = key
            out["GIT_CONFIG_VALUE_\(i)"] = value
        }
        return out
    }

    /// What the agent hears of it.
    static func words(_ l: Login?) -> String {
        guard let l else { return "" }
        return "GitHub works here as on the user's Mac: gh and git are signed in\(l.name.isEmpty ? "" : " as \(l.name)"), by the environment of this run. So you can create repositories, push, open pull requests, change a repository's settings and start and read its Actions, whenever the conversation asks for that. Make a repository public, or delete one, only when the user asked for exactly that. This copy may lack the project's older history: when a push is refused as “shallow”, run git fetch --unshallow origin and push again. A remote you add here is added on the Mac too. Never print the sign-in or write it to a file."
    }

    // MARK: links

    struct Link: Equatable { var name: String, url: String }

    /// The address of a repository on GitHub, whichever way git has it written and without a sign-in in it; nil for any other.
    static func address(_ url: String) -> String? {
        let from = #"^(?:https?://(?:[^/@\s]+@)?(?:www\.)?github\.com/|git://github\.com/|ssh://(?:[\w.-]+@)?github\.com(?::\d+)?/|[\w.-]+@github\.com:/?)([A-Za-z0-9][A-Za-z0-9-]*)/([\w.-]+?)(?:\.git)?/?$"#
        guard let r = try? NSRegularExpression(pattern: from), let m = r.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)),
              let owner = Range(m.range(at: 1), in: url), let repo = Range(m.range(at: 2), in: url), url[repo].contains(where: { $0 != "." }) else { return nil }
        return "https://github.com/\(url[owner])/\(url[repo]).git"
    }

    /// Out of `git remote -v`: those on GitHub.
    static func links(_ text: String) -> [Link] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let f = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
            guard f.count == 3, f[2] == "(fetch)", f[0].range(of: #"^[A-Za-z0-9][\w.-]*$"#, options: .regularExpression) != nil, let url = address(f[1]) else { return nil }
            return Link(name: f[0], url: url)
        }
    }

    static func links(in root: String) async -> [Link] { links(await GitSync.run(["remote", "-v"], in: root, timeout: 15).out) }

    /// Where the branch is pushed to, and what this Mac last saw there.
    struct Track: Equatable { var branch: String, remote: String, merge: String, ref: String, commit: String }

    static func track(_ branch: String?, in root: String) async -> Track? {
        guard let branch else { return nil }
        let r = await GitSync.run(["for-each-ref", "--format=%(upstream:remotename)%09%(upstream:remoteref)%09%(upstream)", "refs/heads/" + branch], in: root, timeout: 15)
        let f = r.out.trimmed.split(separator: "\t").map(String.init)
        guard r.ok, f.count == 3, f[2].hasPrefix("refs/remotes/") else { return nil }
        let c = await GitSync.run(["rev-parse", "--verify", "-q", f[2]], in: root, timeout: 15).out.trimmed
        return c.count >= 40 ? Track(branch: branch, remote: f[0], merge: f[1], ref: f[2], commit: c) : nil
    }

    /// The machine's half: the copy gets the links the project has here and no others. Its branch follows the one it follows here, where that
    /// commit came along.
    static func linking(_ links: [Link], _ t: Track?) -> String {
        let q = Launcher.q
        var out = "for x in $(git remote); do case \(q(" " + links.map(\.name).joined(separator: " ") + " ")) in *\" $x \"*) ;; *) git remote remove \"$x\" || true;; esac; done\n"
        for l in links { out += "git remote add \(q(l.name)) \(q(l.url)) 2>/dev/null || git remote set-url \(q(l.name)) \(q(l.url))\n" }
        if let t, links.contains(where: { $0.name == t.remote }) {
            out += "if git cat-file -e \(q(t.commit + "^{commit}")) 2>/dev/null; then git update-ref \(q(t.ref)) \(q(t.commit)); git config \(q("branch.\(t.branch).remote")) \(q(t.remote)); git config \(q("branch.\(t.branch).merge")) \(q(t.merge)); fi\n"
        }
        return out
    }

    /// Links that were made over there and that the project here lacks. A name it has already is left as it is.
    static func adopt(_ there: [Link], root: String) async -> [Link] {
        guard !there.isEmpty else { return [] }
        let mine = Set(await GitSync.run(["remote"], in: root, timeout: 15).out.split(whereSeparator: \.isNewline).map(String.init))
        var out: [Link] = []
        for l in there where !mine.contains(l.name) {
            if await GitSync.run(["remote", "add", l.name, l.url], in: root, timeout: 15).ok { out.append(l) }
        }
        return out
    }

    /// "github.com/owner/repo"
    static func short(_ url: String) -> String { url.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: ".git", with: "", options: [.anchored, .backwards]) }

    // MARK: connecting

    /// `gh` signs in from a terminal, with a code for the browser. `workflow`: without it GitHub refuses a push that changes its tests.
    static func signIn(_ gh: String) -> String {
        """
        #!/bin/bash
        cd "$HOME"; gh=\(Launcher.q(gh))
        if "$gh" auth login --hostname github.com --git-protocol https --web --scopes repo,workflow; then
          "$gh" auth setup-git --hostname github.com; echo; echo "Connected. You can close this window."
        fi

        """
    }

    @MainActor static func connect(_ gh: String) {
        let file = Paths.support.appendingPathComponent("github-sign-in.command")
        FileManager.default.createFile(atPath: file.path, contents: Data(signIn(gh).utf8), attributes: [.posixPermissions: 0o755])
        NSWorkspace.shared.open(file)
    }
}

/// Accounts › Agents VPS: whose GitHub account the chats in the cloud work with. One line.
struct CloudGitHubRow: View {
    enum Look: Hashable { case unknown, missing, out, name(String) }

    @AppStorage(CloudPrefs.github) private var on = true
    @State var look = Look.unknown
    /// Pictures show a given one.
    var fixed = false

    private var line: (String, String) {
        switch look {
        case .unknown: return ("GitHub", "")
        case .missing: return ("GitHub", "Needs GitHub's own tool, gh")
        case .out: return ("GitHub", "Not connected")
        case .name(let n): return (n.isEmpty ? "GitHub" : n, on ? "Cloud chats can create repositories, push and run tests" : "Cloud chats can't use it")
        }
    }

    private var ready: Bool { if case .name = look { return on } else { return false } }

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(ready ? Color.green : .secondary).frame(width: 7, height: 7)
            Text(line.0).font(.callout).lineLimit(1).layoutPriority(1)
            Text(line.1).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 4)
            switch look {
            case .unknown: EmptyView()
            case .missing: Button("Get It…") { NSWorkspace.shared.open(URL(string: "https://cli.github.com")!) }.controlSize(.small)
            case .out: Button("Connect…") { if let gh = Shell.which("gh") { CloudGitHub.connect(gh) } }.controlSize(.small)
            case .name: Toggle("Use GitHub in the cloud", isOn: $on).toggleStyle(.switch).controlSize(.mini).labelsHidden()
            }
        }
        .frame(minHeight: 20)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .help("The account this Mac's gh is signed in with. The sign-in goes along with each cloud turn and is never saved on the machine.")
        .task { await read() }
        // Back from the terminal and the browser.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await read() } }
    }

    private func read() async {
        guard !fixed else { return }
        guard Shell.which("gh") != nil else { look = .missing; return }
        look = await CloudGitHub.login(asked: true).map { .name($0.name) } ?? .out
    }
}
