import Foundation
import CryptoKit
import SwiftUI

enum Provider: String, Codable, CaseIterable, Identifiable {
    case claude, codex, antigravity
    var id: String { rawValue }
    var name: String {
        switch self { case .claude: return "Claude Code"; case .codex: return "Codex"; case .antigravity: return "Antigravity" }
    }
    var short: String {
        switch self { case .claude: return "Claude"; case .codex: return "Codex"; case .antigravity: return "Antigravity" }
    }
    var symbol: String {
        switch self { case .claude: return "asterisk"; case .codex: return "chevron.left.forwardslash.chevron.right"; case .antigravity: return "arrow.up.circle" }
    }
    var tint: Color {
        switch self { case .claude: return Theme.claude; case .codex: return Theme.codex; case .antigravity: return Theme.antigravity }
    }
    /// The company and the CLI, as the model picker heads each group.
    var maker: String {
        switch self { case .claude: return "Anthropic · Claude Code"; case .codex: return "OpenAI · Codex"; case .antigravity: return "Google · Antigravity" }
    }
    /// Providers Coworker Code can make extra profiles for (Add Account, servers, Agents VPS). Antigravity has one
    /// sign-in per Mac (~/.gemini), used as it is.
    var addable: Bool { self != .antigravity }
    static var addableCases: [Provider] { allCases.filter(\.addable) }
}

/// One signed-in profile of a CLI: a Claude config folder (CLAUDE_CONFIG_DIR) or a Codex home (CODEX_HOME),
/// on this Mac or on a VPS reached over SSH.
struct Account: Identifiable, Codable, Hashable {
    var id: String
    var provider: Provider
    var home: String
    var host: String?
    var name: String
    var email: String?
    /// What the app shows for the account: its email (profile names like "H3" stay internal), else the name.
    var label: String { email.flatMap { $0.trimmed.isEmpty ? nil : $0 } ?? name }
    var org: String?
    var plan: String?
    var routing: Bool = true
    /// For a VPS account: the local account whose plan limits it shares (same Anthropic account).
    var limitsFrom: String? = nil

    var isDefaultHome: Bool { provider == .claude && host == nil && home == Paths.home + "/.claude" }
    var isVPS: Bool { host?.hasPrefix("vps:") ?? false }
    var vpsMachine: String? { isVPS ? String(host!.dropFirst(4)) : nil }
    var place: String { isVPS ? "Agents VPS" : (host ?? "This Mac") }
    var hostLabel: String? { isVPS ? "VPS · \(vpsMachine ?? "")" : host }
    /// Profiles signed in to the same account and organization share one set of limits.
    var identity: String { "\(provider.rawValue)|\(email?.lowercased() ?? id)|\(org ?? "")" }
    var subtitle: String {
        [email, org].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct AuthInfo: Hashable {
    var signedIn = false
    var method: String?
    var expires: Date?
    var email: String?
    var org: String?
    var plan: String?
    var tokenStore = ""
    var tokenLocal = false
    var note: String?
}

struct AccountHint: Identifiable, Hashable {
    var id: String { email }
    var email: String
    var provider: Provider
    var org: String
    var note: String
}

struct SignInState {
    var text: String
    var running: Bool
    var ok: Bool?
}

enum ClaudeKeychain {
    /// Claude Code keeps each profile's sign-in in its own Keychain item: "Claude Code-credentials" for ~/.claude,
    /// otherwise the same name plus the first 8 hex digits of sha256(CLAUDE_CONFIG_DIR).
    static func service(_ a: Account) -> String {
        if a.isDefaultHome { return "Claude Code-credentials" }
        let digest = SHA256.hash(data: Data(a.home.precomposedStringWithCanonicalMapping.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "Claude Code-credentials-" + hex.prefix(8)
    }

    struct OAuth {
        var token: String
        var expires: Date?
        var plan: String?
        var tier: String?
    }

    /// Reads the token through /usr/bin/security, the same tool Claude Code uses, so no extra Keychain prompt.
    static func read(_ a: Account) async -> OAuth? {
        let r = await Shell.run("/usr/bin/security", ["find-generic-password", "-s", service(a), "-a", NSUserName(), "-w"], timeout: 10)
        guard r.ok, let j = JSONText.decode(r.out.trimmed), let o = j.d("claudeAiOauth"), let t = o.s("accessToken") else { return nil }
        return OAuth(token: t, expires: Dates.epoch(o.n("expiresAt")), plan: o.s("subscriptionType"), tier: o.s("rateLimitTier"))
    }

    static func exists(_ a: Account) async -> Bool {
        await Shell.run("/usr/bin/security", ["find-generic-password", "-s", service(a), "-a", NSUserName()], timeout: 10).ok
    }
}

/// A new Claude profile starts with the main profile's setup, so every account runs with the same tools: the user
/// MCP servers and project settings from ~/.claude.json (not its sign-in, IDs or caches), settings.json without other
/// apps' hooks and status line (Orca's), and links to the main skills, plugins, agents, commands and output styles.
/// Anything the profile already has is kept.
/// Where Coworker Code keeps the profiles it owns, apart from every other app's.
enum CoworkerProfiles {
    /// COWORKER_CODE_PROFILES: a check's own folder.
    static let folder = ProcessInfo.processInfo.environment["COWORKER_CODE_PROFILES"] ?? Paths.home + "/.coworker-code/profiles"
}

enum ProfileSeed {
    static func mirrorMain(into home: String) {
        let fm = FileManager.default
        let main = Paths.home + "/.claude"
        try? fm.createDirectory(atPath: home, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: home + "/.claude.json"), let src = JSONText.read(Paths.home + "/.claude.json") {
            var out: JSON = ["hasCompletedOnboarding": true]
            for k in ["mcpServers", "projects", "theme"] { if let v = src[k] { out[k] = v } }
            write(out, to: home + "/.claude.json")
        }
        if !fm.fileExists(atPath: home + "/settings.json"), var s = JSONText.read(main + "/settings.json") {
            if let hooks = s.d("hooks") {
                var kept: JSON = [:]
                for (event, value) in hooks {
                    let matchers = ((value as? [JSON]) ?? []).compactMap { m -> JSON? in
                        let own = ((m.a("hooks") as? [JSON]) ?? []).filter { !otherApp($0.s("command") ?? $0.s("url") ?? "") }
                        guard !own.isEmpty else { return nil }
                        var m = m
                        m["hooks"] = own
                        return m
                    }
                    if !matchers.isEmpty { kept[event] = matchers }
                }
                if kept.isEmpty { s.removeValue(forKey: "hooks") } else { s["hooks"] = kept }
            }
            if let line = s.d("statusLine"), otherApp(line.s("command") ?? "") { s.removeValue(forKey: "statusLine") }
            write(s, to: home + "/settings.json")
        }
        for name in ["skills", "plugins", "agents", "commands", "output-styles"] {
            let src = main + "/" + name, dst = home + "/" + name
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: src, isDirectory: &isDir), isDir.boolValue,
                  (try? fm.attributesOfItem(atPath: dst)) == nil else { continue }
            try? fm.createSymbolicLink(atPath: dst, withDestinationPath: src)
        }
    }

    /// The profiles go on having the main profile's MCP servers: one taken out of ~/.claude.json is taken out of them, one
    /// put in is put in. They were copied once, so a browser disconnected everywhere else went on being used here
    /// (24 Dec 2026). What a profile has of its own, or has changed, stays. Before any agent runs.
    static func follow() {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: CoworkerProfiles.folder),
              let main = JSONText.read(Paths.home + "/.claude.json")?.d("mcpServers") else { return }
        let note = CoworkerProfiles.folder + "/main-servers.json"
        let before = JSONText.read(note)
        // The first time nobody knows what came from the main profile: only the one that is known to have gone.
        let old = before ?? main.merging([BrowserController.harnessServer: NSNull()]) { a, _ in a }
        for n in names {
            let f = CoworkerProfiles.folder + "/" + n + "/.claude.json"
            guard var j = JSONText.read(f), let has = j.d("mcpServers") else { continue }
            let next = followed(has, old: old, main: main)
            guard !same(next, has) else { continue }
            j["mcpServers"] = next
            write(j, to: f)
        }
        if before.map({ !same($0, main) }) ?? true { write(main, to: note) }
    }

    /// A profile's servers after the main profile's went from `old` to `main`. A null in `old`: whatever it looks like.
    nonisolated static func followed(_ has: JSON, old: JSON, main: JSON) -> JSON {
        var out = has
        for (k, v) in old where main[k] == nil { if let mine = has[k], v is NSNull || same(mine, v) { out[k] = nil } }
        for (k, v) in main {
            if let mine = has[k] { if let was = old[k], !same(was, v), same(mine, was) { out[k] = v } }
            else if old[k] == nil { out[k] = v }
        }
        return out
    }
    nonisolated private static func same(_ a: Any, _ b: Any) -> Bool { NSDictionary(dictionary: ["v": a]).isEqual(to: ["v": b]) }

    /// Hooks and status lines other agent apps install into the main profile (Orca's).
    static func otherApp(_ command: String) -> Bool { command.lowercased().contains("orca") }

    /// Private files: they can hold MCP server keys.
    static func write(_ obj: JSON, to path: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return }
        FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600])
    }
}

@MainActor
final class AccountStore: ObservableObject {
    @Published private(set) var accounts: [Account] = []
    @Published var auth: [String: AuthInfo] = [:]
    @Published var signIn: [String: SignInState] = [:]
    @Published var refreshing = false

    private var saved: [Account] = []
    private var procs: [String: LineProcess] = [:]
    private let file = Paths.support.appendingPathComponent("accounts.json")

    /// Accounts this Mac's user was invited to, from account-hints.json in the data folder ([{"email", "provider",
    /// "org", "note"}]). None are built into the app: it is downloaded by anyone.
    static var suggested: [AccountHint] {
        struct H: Decodable { let email: String; let provider: String; let org: String?; let note: String? }
        guard let d = try? Data(contentsOf: Paths.support.appendingPathComponent("account-hints.json")),
              let list = try? JSONDecoder().decode([H].self, from: d) else { return [] }
        return list.compactMap { h in Provider(rawValue: h.provider).map { AccountHint(email: h.email, provider: $0, org: h.org ?? "", note: h.note ?? "") } }
    }

    init() { load() }

    var hints: [AccountHint] {
        let known = Set(accounts.compactMap { $0.email?.lowercased() })
        return Self.suggested.filter { !known.contains($0.email.lowercased()) }
    }

    /// The self-test's accounts (signed in), in place of the ones on this Mac. Returns what it replaced.
    @discardableResult
    func setForTests(_ list: [Account]) -> ([Account], [String: AuthInfo]) {
        let old = (accounts, auth)
        testing = true
        accounts = list
        auth = Dictionary(uniqueKeysWithValues: list.map { ($0.id, AuthInfo(signedIn: true)) })
        return old
    }

    func restoreForTests(_ old: ([Account], [String: AuthInfo])) { testing = false; accounts = old.0; auth = old.1 }
    /// The list is a test's own: looking at this Mac's profiles again would put them in its place.
    private(set) var testing = false

    func account(_ id: String?) -> Account? {
        guard let id else { return nil }
        return accounts.first { $0.id == id }
    }

    func isSignedIn(_ id: String) -> Bool { auth[id]?.signedIn == true }

    func accounts(for p: Provider) -> [Account] { accounts.filter { $0.provider == p } }

    // MARK: discovery

    func refresh() async {
        guard !testing else { return }
        refreshing = true
        var found = Self.discoverLocal()
        for s in saved {
            if let i = found.firstIndex(where: { $0.id == s.id }) {
                found[i].name = s.name
                found[i].routing = s.routing
                if found[i].email == nil { found[i].email = s.email }
            } else {
                found.append(s)
            }
        }
        found.sort { ($0.provider.rawValue, $0.host ?? "", $0.home) < ($1.provider.rawValue, $1.host ?? "", $1.home) }
        accounts = found
        let list = found
        await withTaskGroup(of: (String, AuthInfo).self) { g in
            for a in list { g.addTask { (a.id, await Self.checkAuth(a)) } }
            for await (id, info) in g {
                auth[id] = info
                if let i = accounts.firstIndex(where: { $0.id == id }) {
                    if let e = info.email { accounts[i].email = e }
                    if let o = info.org { accounts[i].org = o }
                    if let p = info.plan { accounts[i].plan = p }
                }
            }
        }
        refreshing = false
    }

    nonisolated static func discoverLocal() -> [Account] {
        let fm = FileManager.default
        let home = Paths.home
        var out: [Account] = []
        let names = ((try? fm.contentsOfDirectory(atPath: home)) ?? []).sorted()
        // The CLIs' own default profiles (~/.claude, ~/.codex) and plain Codex profiles (~/.codex-<name>). The other
        // ~/.claude-<name> folders belong to the Claude desktop copies (Red, Green, Diamond…), which sign them in
        // their own way: Coworker Code doesn't use them; Add Account › Copy from a Claude App makes its own copy.
        for n in names {
            let path = home + "/" + n
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { continue }
            if n == ".claude" {
                var a = Account(id: "claude:" + path, provider: .claude, home: path, host: nil, name: "Main")
                if let j = JSONText.read(home + "/.claude.json"), let o = j.d("oauthAccount") {
                    a.email = o.s("emailAddress"); a.org = o.s("organizationName")
                }
                out.append(a)
            } else if n == ".codex" || n.hasPrefix(".codex-") {
                guard fm.fileExists(atPath: path + "/auth.json") || fm.fileExists(atPath: path + "/config.toml") else { continue }
                out.append(Account(id: "codex:" + path, provider: .codex, home: path, host: nil, name: label(n, base: ".codex")))
            }
        }
        // Antigravity: one sign-in per Mac, in ~/.gemini (the agy CLI and the Antigravity app share it).
        if fm.fileExists(atPath: home + "/.gemini/antigravity") || Shell.which("agy") != nil {
            var a = Account(id: "antigravity:" + home + "/.gemini", provider: .antigravity, home: home + "/.gemini", host: nil, name: "Main")
            a.email = AntigravityEngine.signedInEmail()
            out.append(a)
        }
        // Coworker Code's own profiles: ~/.coworker-code/profiles/claude-<name> and codex-<name>.
        for n in ((try? fm.contentsOfDirectory(atPath: CoworkerProfiles.folder)) ?? []).sorted() {
            let path = CoworkerProfiles.folder + "/" + n
            if fm.fileExists(atPath: path + "/.phone-pending") { continue }
            if n.hasPrefix("claude-") {
                var a = Account(id: "claude:" + path, provider: .claude, home: path, host: nil, name: label(n, base: "claude"))
                if let j = JSONText.read(path + "/.claude.json"), let o = j.d("oauthAccount") {
                    a.email = o.s("emailAddress"); a.org = o.s("organizationName")
                }
                out.append(a)
            } else if n.hasPrefix("codex-") {
                out.append(Account(id: "codex:" + path, provider: .codex, home: path, host: nil, name: label(n, base: "codex")))
            }
        }
        // Profiles other apps keep (Orca's Claude profiles; CodexBar's, Univation Chat's and Claude Diamond's Codex
        // homes) are left alone on purpose: those apps own and sign in their folders.
        return out
    }

    /// The Claude desktop copies' profiles (~/.claude-red, ~/.claude-diamond…), with the account each app is signed in
    /// as: the ones Add Account › Copy from a Claude App can copy.
    nonisolated static func claudeAppProfiles() -> [(name: String, path: String, email: String?)] {
        let fm = FileManager.default
        let home = Paths.home
        return ((try? fm.contentsOfDirectory(atPath: home)) ?? []).sorted().compactMap { n in
            guard n.hasPrefix(".claude-"), n != ".claude-code-router" else { return nil }
            let path = home + "/" + n
            guard fm.fileExists(atPath: path + "/.claude.json") || fm.fileExists(atPath: path + "/settings.json") else { return nil }
            let email = JSONText.read(path + "/.claude.json")?.d("oauthAccount")?.s("emailAddress")
            return (label(n, base: ".claude"), path, email)
        }
    }

    nonisolated static func label(_ folder: String, base: String) -> String {
        if folder == base { return "Main" }
        let rest = folder.dropFirst(base.count + 1)
        return rest.prefix(1).uppercased() + rest.dropFirst()
    }

    nonisolated static func checkAuth(_ a: Account) async -> AuthInfo {
        var info = AuthInfo()
        if a.isVPS && a.provider == .codex {
            info.signedIn = SecretStore.has(AgentsVPS.codexMarker(a.id))
            info.method = "ChatGPT one-time code"
            info.email = a.email
            info.plan = a.plan
            info.tokenLocal = false
            info.tokenStore = "On the VPS machine's disk, in \(a.home)/auth.json. It never passes through this Mac."
            if !info.signedIn { info.note = "Signed out. Add it again from Agents VPS." }
            return info
        }
        if a.isVPS {
            info.signedIn = SecretStore.has(AgentsVPS.tokenName(a.id))
            info.method = "long-lived token"
            info.email = a.email
            info.tokenLocal = true
            info.tokenStore = "This Mac's Keychain (from claude setup-token). Sent to the VPS machine only as an environment variable for each run, never written there."
            if !info.signedIn { info.note = "No token saved. Remove this account and add it again from Agents VPS." }
            return info
        }
        switch a.provider {
        case .claude:
            guard let l = Launcher.claude(a, ["auth", "status"], cwd: nil) else {
                info.note = "Claude Code CLI not found"; return info
            }
            let r = await Shell.run(l, timeout: 25)
            let j = JSONText.decode(r.out) ?? [:]
            info.signedIn = j.b("loggedIn") ?? false
            info.method = j.s("authMethod")
            info.email = j.s("email")
            info.org = j.s("orgName")
            info.plan = j.s("subscriptionType")
            info.expires = Dates.parse(j.s("loginExpiresAt"))
            if a.host == nil {
                let svc = ClaudeKeychain.service(a)
                info.tokenLocal = await ClaudeKeychain.exists(a)
                info.tokenStore = info.tokenLocal ? "macOS Keychain, item “\(svc)”"
                    : "No CLI sign-in stored. The Claude desktop app signs this profile in for its own sessions."
            } else {
                info.tokenStore = "On \(a.host!), file \(a.home)/.credentials.json"
            }
            if j.isEmpty { info.note = (r.err.trimmed.isEmpty ? r.out : r.err).trimmed.clipped(240) }
        case .codex:
            guard let l = Launcher.codex(a, ["login", "status"], cwd: nil) else {
                info.note = "Codex CLI not found"; return info
            }
            let r = await Shell.run(l, timeout: 20)
            let text = (r.out + r.err).trimmed
            info.signedIn = r.ok && text.localizedCaseInsensitiveContains("logged in")
            info.method = text.localizedCaseInsensitiveContains("chatgpt") ? "ChatGPT" : (text.localizedCaseInsensitiveContains("api key") ? "API key" : nil)
            if a.host == nil {
                let fileExists = FileManager.default.fileExists(atPath: a.home + "/auth.json")
                info.tokenLocal = true
                info.tokenStore = fileExists ? "File \(Paths.tilde(a.home))/auth.json (plain JSON, readable only by you)"
                    : "macOS Keychain, item “Codex Auth”"
            } else {
                info.tokenStore = "On \(a.host!), file \(a.home)/auth.json"
            }
            if !info.signedIn { info.note = text.clipped(240) }
        case .antigravity:
            guard let l = Launcher.agy(a, ["usage", "--output-format", "json"], cwd: nil) else {
                info.note = "Antigravity CLI (agy) not found"; return info
            }
            let r = await Shell.run(l, timeout: 25)
            let j = JSONText.decode(r.out.trimmed) ?? [:]
            info.signedIn = j.s("status") == "SUCCESS"
            info.method = "Google"
            info.email = AntigravityEngine.signedInEmail()
            info.tokenLocal = true
            info.tokenStore = "Kept by the Antigravity CLI and app in \(Paths.tilde(a.home))"
            if !info.signedIn { info.note = (j.s("response") ?? j.s("error") ?? (r.err.trimmed.isEmpty ? r.out : r.err)).trimmed.clipped(240) }
        }
        return info
    }

    // MARK: sign in / out

    func startSignIn(_ a: Account, email: String? = nil) {
        if Guests.isGuest(a) { return GuestJoin.shared.start() }
        let l: Launch?
        switch a.provider {
        case .claude:
            var args = ["auth", "login", "--claudeai"]
            if let e = email ?? a.email, !e.isEmpty { args += ["--email", e] }
            l = Launcher.claude(a, args, cwd: nil)
        case .codex:
            l = Launcher.codex(a, a.host == nil ? ["login"] : ["login", "--device-auth"], cwd: nil)
        case .antigravity:
            // agy signs in from its own screen: open it in Terminal and read the result when it closes.
            AntigravityEngine.openInTerminal()
            signIn[a.id] = SignInState(text: "Antigravity opened in Terminal. Sign in with Google there, then come back and press Refresh.\n", running: false, ok: nil)
            return
        }
        guard let l else {
            signIn[a.id] = SignInState(text: "\(a.provider.name) CLI not found on \(a.place).", running: false, ok: false)
            return
        }
        procs[a.id]?.terminate()
        let p = LineProcess(l)
        signIn[a.id] = SignInState(text: "Opening the sign-in page in your browser…\n", running: true, ok: nil)
        let id = a.id
        p.onLine = { [weak self] line in self?.appendSignIn(id, line) }
        p.onStderr = { [weak self] text in self?.appendSignIn(id, text) }
        p.onExit = { [weak self] code in
            guard let self else { return }
            self.signIn[id]?.running = false
            self.signIn[id]?.ok = code == 0
            self.appendSignIn(id, code == 0 ? "Signed in." : "Sign-in ended (exit \(code)).")
            self.procs[id] = nil
            Task { await self.refresh(); await AppModel.shared.usage.refreshAll() }
        }
        do {
            try p.start()
            procs[a.id] = p
        } catch {
            signIn[a.id] = SignInState(text: error.localizedDescription, running: false, ok: false)
        }
    }

    /// Some sign-in flows show a code to paste back into the CLI.
    func sendSignInInput(_ id: String, _ text: String) { procs[id]?.send(text) }

    func cancelSignIn(_ id: String) {
        procs[id]?.terminate()
        procs[id] = nil
        signIn[id]?.running = false
    }

    private func appendSignIn(_ id: String, _ text: String) {
        let clean = text.replacingOccurrences(of: #"\u001B\[[0-9;?]*[A-Za-z]"#, with: "", options: .regularExpression)
        var s = signIn[id] ?? SignInState(text: "", running: true, ok: nil)
        s.text = String((s.text + clean + (clean.hasSuffix("\n") ? "" : "\n")).suffix(4000))
        signIn[id] = s
    }

    func signOut(_ a: Account) async {
        if Guests.isGuest(a) { return remove(a) }
        if a.isVPS {
            // Codex: logs out on the machine, which revokes the sign-in. Claude: forgets the long-lived token here.
            if a.provider == .codex { await AppModel.shared.vps.signOutCodex(a) } else { SecretStore.delete(AgentsVPS.tokenName(a.id)) }
            await refresh()
            return
        }
        let l: Launch?
        switch a.provider {
        case .claude: l = Launcher.claude(a, ["auth", "logout"], cwd: nil)
        case .codex: l = Launcher.codex(a, ["logout"], cwd: nil)
        case .antigravity:
            // agy has no logout command: its own screen does it (/logout).
            AntigravityEngine.openInTerminal()
            signIn[a.id] = SignInState(text: "Antigravity opened in Terminal. Type /logout there to sign out.\n", running: false, ok: nil)
            return
        }
        if let l { _ = await Shell.run(l, timeout: 20) }
        await refresh()
    }

    // MARK: adding

    /// With no name the folder gets the next free number (claude-2, claude-3…) and the account is called "New account"
    /// until the sign-in says who it is.
    @discardableResult
    func create(provider: Provider, name: String, email: String?, host: String?) async -> Account {
        let slug = name.lowercased().filter { $0.isLetter || $0.isNumber }
        // On this Mac, in Coworker Code's own folder; on a server, next to that server's other profiles.
        let base = host == nil ? CoworkerProfiles.folder + "/" + (provider == .claude ? "claude-" : "codex-")
            : "~/" + (provider == .claude ? ".claude-" : ".codex-")
        var tail = slug
        if tail.isEmpty {
            var n = 2
            while (host == nil && FileManager.default.fileExists(atPath: base + "\(n)")) || accounts.contains(where: { $0.home == base + "\(n)" }) { n += 1 }
            tail = "\(n)"
        }
        let home = base + tail
        let name = name.trimmed.isEmpty ? "New account" : name.trimmed
        if host == nil {
            try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
            if provider == .claude { ProfileSeed.mirrorMain(into: home) }
        } else if let host {
            _ = await Shell.run(Launcher.ssh(host, "mkdir -p " + Launcher.qPath(home)), timeout: 20)
        }
        var a = Account(id: "\(provider.rawValue):" + (host.map { $0 + ":" } ?? "") + home, provider: provider, home: home, host: host, name: name)
        a.email = (email?.trimmed.isEmpty ?? true) ? nil : email?.trimmed
        saved.removeAll { $0.id == a.id }
        saved.append(a)
        save()
        if !accounts.contains(where: { $0.id == a.id }) { accounts.append(a) }
        return a
    }

    /// Lists Claude and Codex profiles on a VPS and adds them.
    func addHost(_ host: String) async -> String {
        let cmd = "for d in ~/.claude ~/.claude-* ~/.codex ~/.codex-*; do [ -d \"$d\" ] && echo \"$d\"; done; true"
        let r = await Shell.run(Launcher.ssh(host, cmd), timeout: 25)
        guard r.ok else { return r.err.trimmed.isEmpty ? "Could not reach \(host)." : r.err.trimmed.clipped(300) }
        let remoteHome = r.out.split(separator: "\n").first.map { String($0) } ?? ""
        var added = 0
        for line in r.out.split(separator: "\n").map(String.init) {
            let folder = (line as NSString).lastPathComponent
            guard folder != ".claude-code-router" else { continue }
            let provider: Provider = folder.hasPrefix(".claude") ? .claude : .codex
            let base = provider == .claude ? ".claude" : ".codex"
            let home = "~/" + folder
            let a = Account(id: "\(provider.rawValue):\(host):\(home)", provider: provider, home: home, host: host,
                            name: "\(host) " + Self.label(folder, base: base))
            if !saved.contains(where: { $0.id == a.id }) { saved.append(a); added += 1 }
        }
        _ = remoteHome
        save()
        await refresh()
        return added == 0 ? "No new Claude or Codex profiles found on \(host)." : "Added \(added) profile\(added == 1 ? "" : "s") from \(host)."
    }

    /// Coworker Code's own profile for the account a Claude desktop copy is signed in as. Its sign-in, settings and
    /// sessions stay with that app; the new profile is set up like Main and signs in once with the same email.
    @discardableResult
    func copyIn(name: String, email: String?) async -> Account {
        if let e = email?.lowercased(), let have = accounts.first(where: { $0.provider == .claude && !$0.isVPS && $0.host == nil
            && $0.home.hasPrefix(CoworkerProfiles.folder) && $0.email?.lowercased() == e }) {
            return have
        }
        let a = await create(provider: .claude, name: name, email: email, host: nil)
        await refresh()
        return a
    }

    /// The link chose a fresh UUID before login. Never let a device select a path or replace a desktop profile.
    static func phoneHome(_ provider: Provider, _ id: UUID) -> String {
        CoworkerProfiles.folder + "/" + provider.rawValue + "-phone" + id.uuidString.lowercased()
    }

    func importPhone(_ provider: Provider, id: UUID, name: String) async -> Bool {
        guard provider == .claude || provider == .codex else { return false }
        let home = Self.phoneHome(provider, id)
        let pending = home + "/.phone-pending"
        let fm = FileManager.default
        guard fm.fileExists(atPath: pending),
              (try? fm.attributesOfItem(atPath: home)[.type] as? FileAttributeType) == .typeDirectory else { return false }
        var a = Account(id: provider.rawValue + ":" + home, provider: provider, home: home, host: nil,
                        name: name.trimmed.isEmpty ? "Phone " + String(id.uuidString.prefix(4)) : String(name.trimmed.prefix(32)))
        let info = await Self.checkAuth(a)
        guard info.signedIn, fm.fileExists(atPath: pending) else { return false }
        if provider == .claude { ProfileSeed.mirrorMain(into: home) }
        a.email = info.email
        a.org = info.org
        a.plan = info.plan
        do { try fm.removeItem(atPath: pending) } catch { return false }
        if !accounts.contains(where: { $0.id == a.id }) { accounts.append(a) }
        auth[a.id] = info
        update(a)
        Task { await AppModel.shared.usage.refresh(a) }
        return true
    }

    func addSaved(_ a: Account) async {
        saved.removeAll { $0.id == a.id }
        saved.append(a)
        save()
        await refresh()
    }

    func update(_ a: Account) {
        if let i = accounts.firstIndex(where: { $0.id == a.id }) { accounts[i] = a }
        saved.removeAll { $0.id == a.id }
        saved.append(a)
        save()
    }

    func remove(_ a: Account) {
        if a.isVPS { SecretStore.delete(AgentsVPS.tokenName(a.id)); SecretStore.delete(AgentsVPS.codexMarker(a.id)) }
        if let id = Guests.number(a) { GuestKey.forget(id) }
        // Coworker Code's own profiles come back from their folder on every refresh: the folder goes to the Trash.
        if Self.isOwn(a) { try? FileManager.default.trashItem(at: URL(fileURLWithPath: a.home), resultingItemURL: nil) }
        saved.removeAll { $0.id == a.id }
        save()
        accounts.removeAll { $0.id == a.id }
    }

    /// A profile Coworker Code made in its own folder (removing it trashes the folder).
    nonisolated static func isOwn(_ a: Account) -> Bool { a.host == nil && a.home.hasPrefix(CoworkerProfiles.folder + "/") }

    func applyMeta(_ id: String, email: String?, plan: String?) {
        guard let i = accounts.firstIndex(where: { $0.id == id }) else { return }
        if let email, !email.isEmpty { accounts[i].email = email }
        if let plan, !plan.isEmpty { accounts[i].plan = plan }
    }

    private func load() {
        guard let data = try? Data(contentsOf: file) else { return }
        saved = (try? JSONDecoder().decode([Account].self, from: data)) ?? []
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? data.write(to: file, options: .atomic)
    }
}
