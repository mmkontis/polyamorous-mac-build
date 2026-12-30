import Foundation
import SwiftUI

// Plugins: the third tab of Skills & MCPs. Coworker Code has no plugin format of its own. It shows the marketplaces
// the agent CLIs already use (a folder or git repo with .claude-plugin/marketplace.json, or Codex's
// .agents/plugins/marketplace.json) and runs their own commands, claude plugin and codex plugin, on every signed-in
// account of this Mac. Antigravity keeps its own plugins (agy plugin) and is left alone.

/// What a plugin adds, found in its folder and manifests.
struct PluginContents: Equatable {
    var skills: [String] = []
    var commands: [String] = []
    var agents: [String] = []
    var mcpServers: [String] = []
    var hooks: [String] = []
    var lspServers: [String] = []
    /// False when the plugin's files are elsewhere (a git repo, npm) and it isn't installed yet.
    var known = true

    var isEmpty: Bool { skills.isEmpty && commands.isEmpty && agents.isEmpty && mcpServers.isEmpty && hooks.isEmpty && lspServers.isEmpty }

    /// "33 skills, 1 MCP server".
    var summary: String {
        guard known else { return "Its contents show once it is installed" }
        func n(_ c: Int, _ one: String, _ many: String) -> String? { c == 0 ? nil : "\(c) \(c == 1 ? one : many)" }
        let parts = [n(skills.count, "skill", "skills"), n(commands.count, "command", "commands"), n(agents.count, "agent", "agents"),
                     n(mcpServers.count, "MCP server", "MCP servers"), n(hooks.count, "hook", "hooks"),
                     n(lspServers.count, "language server", "language servers")].compactMap { $0 }
        return parts.isEmpty ? "Nothing listed" : parts.joined(separator: ", ")
    }

    /// The detail lines: a title and the names.
    var groups: [(String, [String])] {
        [("Skills", skills), ("Commands", commands), ("Agents", agents), ("MCP servers", mcpServers), ("Hooks", hooks),
         ("Language servers", lspServers)].filter { !$0.1.isEmpty }
    }
}

/// One plugin a marketplace lists.
struct PluginEntry: Identifiable, Equatable {
    var name: String
    var marketplace: String
    var description = ""
    var version: String?
    var category: String?
    var author: String?
    /// Where its files come from, as shown: a folder, "GitHub owner/repo", a URL.
    var source = ""
    /// A local copy of the plugin's files, when the marketplace has one.
    var folder: String?
    var contents = PluginContents()
    var id: String { name + "@" + marketplace }
}

/// Where a marketplace comes from, in the shapes Claude Code keeps (known_marketplaces.json) and the user types.
struct MarketplaceSource: Equatable {
    enum Kind: String { case github, git, url, directory, file }
    var kind: Kind
    var value: String
    var ref: String?

    /// As shown: owner/repo, a URL or a folder with ~.
    var display: String {
        switch kind {
        case .directory, .file: return Paths.tilde(value)
        default: return value + (ref.map { "#" + $0 } ?? "")
        }
    }

    /// What `claude plugin marketplace add` and `codex plugin marketplace add` take.
    var argument: String {
        switch kind {
        case .directory, .file: return value
        default: return value + (ref.map { "#" + $0 } ?? "")
        }
    }

    static func from(json j: JSON?) -> MarketplaceSource? {
        guard let j, let kind = j.s("source") else { return nil }
        switch kind {
        case "github": return j.s("repo").map { MarketplaceSource(kind: .github, value: $0, ref: j.s("ref")) }
        case "git": return j.s("url").map { MarketplaceSource(kind: .git, value: $0, ref: j.s("ref")) }
        case "url": return j.s("url").map { MarketplaceSource(kind: .url, value: $0, ref: nil) }
        case "directory", "local": return (j.s("path") ?? j.s("source")).map { MarketplaceSource(kind: .directory, value: $0, ref: nil) }
        case "file": return j.s("path").map { MarketplaceSource(kind: .file, value: $0, ref: nil) }
        default: return nil
        }
    }

    /// What the user typed in Add Marketplace: owner/repo (with #ref), a git or https URL, or a folder.
    static func parse(_ input: String) -> Result<MarketplaceSource, PluginError> {
        let s = input.trimmed
        if s.isEmpty { return .failure(PluginError("Type a GitHub repo (owner/repo), a git URL or a folder.")) }
        if s.hasPrefix("/") || s.hasPrefix("~") || s.hasPrefix("./") {
            let path = s.hasPrefix("~") ? Paths.home + s.dropFirst() : (s.hasPrefix("./") ? FileManager.default.currentDirectoryPath + s.dropFirst(1) : s)
            let clean = (path as NSString).standardizingPath
            return .success(MarketplaceSource(kind: clean.hasSuffix(".json") ? .file : .directory, value: clean, ref: nil))
        }
        if s.hasPrefix("git@") || s.hasPrefix("ssh://") || ((s.hasPrefix("https://") || s.hasPrefix("http://")) && s.hasSuffix(".git")) {
            let parts = s.split(separator: "#", maxSplits: 1).map(String.init)
            return .success(MarketplaceSource(kind: .git, value: parts[0], ref: parts.count > 1 ? parts[1] : nil))
        }
        if s.hasPrefix("https://") || s.hasPrefix("http://") {
            // A GitHub repo page is the repo; any other link is read as a marketplace.json.
            if let u = URL(string: s), u.host == "github.com" {
                let comps = u.path.split(separator: "/").map(String.init)
                if comps.count == 2 { return .success(MarketplaceSource(kind: .github, value: comps.joined(separator: "/"), ref: u.fragment)) }
            }
            return .success(MarketplaceSource(kind: .url, value: s, ref: nil))
        }
        if s.range(of: #"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+([#@][^\s]+)?$"#, options: .regularExpression) != nil {
            let cut = s.firstIndex { $0 == "#" || $0 == "@" }
            let repo = cut.map { String(s[..<$0]) } ?? s
            return .success(MarketplaceSource(kind: .github, value: repo, ref: cut.map { String(s[s.index(after: $0)...]) }))
        }
        return .failure(PluginError("That isn't a GitHub repo (owner/repo), a git URL or a folder."))
    }
}

struct PluginError: Error, Equatable {
    var text: String
    init(_ text: String) { self.text = text }
}

// MARK: - Reading a marketplace

enum PluginCatalog {
    /// Where a marketplace keeps its list: Claude Code's place, then Codex's.
    static let files = [".claude-plugin/marketplace.json", ".agents/plugins/marketplace.json"]

    static func file(in root: String) -> String? {
        if root.hasSuffix(".json") { return FileManager.default.fileExists(atPath: root) ? root : nil }
        return files.map { root + "/" + $0 }.first { FileManager.default.fileExists(atPath: $0) }
    }

    struct Parsed: Equatable {
        var name: String
        var description = ""
        var owner: String?
        var plugins: [PluginEntry] = []
    }

    /// A marketplace.json. `root` is the folder it was read from, so plugins with a relative source get their files.
    static func parse(_ data: Data, root: String?) -> Result<Parsed, PluginError> {
        guard let j = (try? JSONSerialization.jsonObject(with: data)) as? JSON else {
            return .failure(PluginError("Its marketplace.json isn't valid JSON."))
        }
        guard let name = j.s("name")?.trimmed, !name.isEmpty else { return .failure(PluginError("Its marketplace.json has no name.")) }
        let meta = j.d("metadata") ?? [:]
        var out = Parsed(name: name)
        out.description = j.s("description") ?? meta.s("description") ?? j.d("interface")?.s("description") ?? ""
        out.owner = j.d("owner")?.s("name") ?? j.s("owner")
        let pluginRoot = meta.s("pluginRoot")
        for case let e as JSON in j.a("plugins") ?? [] {
            guard let pname = e.s("name"), !pname.isEmpty else { continue }
            var p = PluginEntry(name: pname, marketplace: name)
            (p.source, p.folder) = place(e["source"], root: root, pluginRoot: pluginRoot)
            let manifest = p.folder.flatMap(manifest(in:))
            p.description = e.s("description") ?? manifest?.s("description") ?? ""
            p.version = manifest?.s("version") ?? e.s("version")
            p.category = e.s("category")
            p.author = person(e["author"]) ?? person(manifest?["author"])
            p.contents = contents(folder: p.folder, declared: [e, manifest].compactMap { $0 })
            out.plugins.append(p)
        }
        out.plugins.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return .success(out)
    }

    /// A plugin's source as shown, and its folder when it is inside the marketplace.
    static func place(_ src: Any?, root: String?, pluginRoot: String?) -> (String, String?) {
        func local(_ rel: String) -> (String, String?) {
            guard let root else { return (rel, nil) }
            var r = rel.hasPrefix("./") ? String(rel.dropFirst(2)) : rel
            if !rel.hasPrefix("./"), !rel.hasPrefix("/"), let pr = pluginRoot { r = (pr.hasPrefix("./") ? String(pr.dropFirst(2)) : pr) + "/" + r }
            let path = rel.hasPrefix("/") ? rel : ((root as NSString).appendingPathComponent(r) as NSString).standardizingPath
            return (Paths.tilde(path), path)
        }
        if let s = src as? String { return local(s) }
        guard let d = src as? JSON else { return ("", nil) }
        switch d.s("source") ?? "" {
        case "local", "directory": return local(d.s("path") ?? ".")
        case "github": return ("GitHub " + (d.s("repo") ?? ""), nil)
        case "url", "git": return (d.s("url") ?? "", nil)
        case "git-subdir": return ([d.s("url"), d.s("path")].compactMap { $0 }.joined(separator: ", "), nil)
        case "npm": return ("npm " + (d.s("package") ?? ""), nil)
        case let k: return (k, nil)
        }
    }

    static func manifest(in folder: String) -> JSON? {
        JSONText.read(folder + "/.claude-plugin/plugin.json") ?? JSONText.read(folder + "/.codex-plugin/plugin.json")
    }

    static func person(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        return (v as? JSON)?.s("name")
    }

    /// What a plugin adds: its default folders (skills/, commands/, agents/, hooks/hooks.json, .mcp.json, .lsp.json)
    /// and what its manifest or marketplace entry declare.
    static func contents(folder: String?, declared: [JSON]) -> PluginContents {
        let fm = FileManager.default
        var c = PluginContents()
        let keys = ["skills", "commands", "agents", "hooks", "mcpServers", "lspServers"]
        c.known = folder != nil || declared.contains { d in keys.contains { d[$0] != nil } }
        func paths(_ v: Any?) -> [String] { (v as? String).map { [$0] } ?? (v as? [String]) ?? [] }
        func abs(_ p: String) -> String? { folder.map { ($0 as NSString).appendingPathComponent(p.hasPrefix("./") ? String(p.dropFirst(2)) : p) } }
        func isDir(_ p: String) -> Bool { var d: ObjCBool = false; return fm.fileExists(atPath: p, isDirectory: &d) && d.boolValue }
        func skillDirs(_ dir: String) -> [String] {
            if fm.fileExists(atPath: dir + "/SKILL.md") { return [(dir as NSString).lastPathComponent] }
            return ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { fm.fileExists(atPath: dir + "/" + $0 + "/SKILL.md") }
        }
        func markdown(_ p: String) -> [String] {
            if !isDir(p) { return p.hasSuffix(".md") && fm.fileExists(atPath: p) ? [((p as NSString).lastPathComponent as NSString).deletingPathExtension] : [] }
            return ((try? fm.contentsOfDirectory(atPath: p)) ?? []).filter { $0.hasSuffix(".md") }.map { ($0 as NSString).deletingPathExtension }
        }
        /// Server names from a config: its mcpServers (or lspServers) object, or the file's own keys.
        func servers(_ v: Any?, key: String) -> [String] {
            var obj = v as? JSON
            if let p = v as? String, let a = abs(p) { obj = JSONText.read(a) }
            guard let o = obj else { return [] }
            return Array((o.d(key) ?? o).keys)
        }
        func hookEvents(_ v: Any?) -> [String] {
            var obj = v as? JSON
            if let p = v as? String, let a = abs(p) { obj = JSONText.read(a) }
            guard let o = obj else { return [] }
            return Array((o.d("hooks") ?? o).keys)
        }
        if let f = folder {
            c.skills += skillDirs(f + "/skills")
            c.commands += markdown(f + "/commands")
            c.agents += markdown(f + "/agents")
            c.hooks += hookEvents(fm.fileExists(atPath: f + "/hooks/hooks.json") ? "./hooks/hooks.json" : nil)
            c.mcpServers += servers(fm.fileExists(atPath: f + "/.mcp.json") ? "./.mcp.json" : nil, key: "mcpServers")
            c.lspServers += servers(fm.fileExists(atPath: f + "/.lsp.json") ? "./.lsp.json" : nil, key: "lspServers")
        }
        for d in declared {
            for p in paths(d["skills"]) { if let a = abs(p) { c.skills += skillDirs(a) } }
            for p in paths(d["commands"]) { if let a = abs(p) { c.commands += markdown(a) } }
            if let cmds = d["commands"] as? JSON { c.commands += cmds.keys }
            for p in paths(d["agents"]) { if let a = abs(p) { c.agents += markdown(a) } }
            if d["hooks"] != nil { c.hooks += hookEvents(d["hooks"]) }
            if d["mcpServers"] != nil { c.mcpServers += servers(d["mcpServers"], key: "mcpServers") }
            if d["lspServers"] != nil { c.lspServers += servers(d["lspServers"], key: "lspServers") }
        }
        func tidy(_ a: [String]) -> [String] {
            var seen = Set<String>()
            return a.filter { seen.insert($0).inserted }.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        }
        c.skills = tidy(c.skills); c.commands = tidy(c.commands); c.agents = tidy(c.agents)
        c.mcpServers = tidy(c.mcpServers); c.hooks = tidy(c.hooks); c.lspServers = tidy(c.lspServers)
        return c
    }
}

// MARK: - What each account has

/// One account's plugin state, read from its files: the marketplaces it knows and the plugins it has on.
struct AccountPlugins: Equatable {
    struct Known: Equatable {
        var source: MarketplaceSource?
        var root: String?
        var updated: Date?
    }
    struct Installed: Equatable {
        var version: String?
        var path: String?
    }
    var accountId: String
    var provider: Provider
    var label: String
    var marketplaces: [String: Known] = [:]
    /// Installed and turned on for this account.
    var installed: [String: Installed] = [:]

    /// Claude Code: plugins/known_marketplaces.json and plugins/installed_plugins.json (often one folder that every
    /// Coworker profile links to), and the profile's own settings.json, whose enabledPlugins says what is on here.
    static func claude(home: String, accountId: String, label: String) -> AccountPlugins {
        var out = AccountPlugins(accountId: accountId, provider: .claude, label: label)
        let dir = home + "/plugins"
        for (name, v) in JSONText.read(dir + "/known_marketplaces.json") ?? [:] {
            guard let m = v as? JSON else { continue }
            out.marketplaces[name] = Known(source: MarketplaceSource.from(json: m.d("source")), root: m.s("installLocation"),
                                           updated: Dates.parse(m.s("lastUpdated")))
        }
        let settings = JSONText.read(home + "/settings.json") ?? [:]
        for (name, v) in settings.d("extraKnownMarketplaces") ?? [:] where out.marketplaces[name] == nil {
            out.marketplaces[name] = Known(source: MarketplaceSource.from(json: (v as? JSON)?.d("source")), root: nil, updated: nil)
        }
        let on = Set((settings.d("enabledPlugins") ?? [:]).compactMap { ($0.value as? Bool) == true ? $0.key : nil })
        for (id, v) in JSONText.read(dir + "/installed_plugins.json")?.d("plugins") ?? [:] where on.contains(id) {
            let entries = (v as? [JSON]) ?? []
            guard let e = entries.first(where: { $0.s("scope") == "user" }) ?? entries.first else { continue }
            out.installed[id] = Installed(version: e.s("version"), path: e.s("installPath"))
        }
        return out
    }

    /// Codex: config.toml's [marketplaces.NAME] and [plugins."ID"] tables, the versions from plugins/cache, and the
    /// marketplace folders `codex plugin marketplace list --json` reports. Codex's own OpenAI marketplaces are left out.
    static func codex(home: String, accountId: String, label: String, configToml: String, marketplaceList: String) -> AccountPlugins {
        var out = AccountPlugins(accountId: accountId, provider: .codex, label: label)
        let toml = TOMLTables.parse(configToml)
        for (table, kv) in toml {
            if table.hasPrefix("marketplaces.") {
                let name = TOMLTables.unquote(String(table.dropFirst("marketplaces.".count)))
                let src = kv["source"].map { s -> MarketplaceSource in
                    switch kv["source_type"] ?? "" {
                    case "local": return MarketplaceSource(kind: .directory, value: s, ref: nil)
                    default: return MarketplaceSource.parse(s).successValue ?? MarketplaceSource(kind: .git, value: s, ref: kv["ref"])
                    }
                }
                out.marketplaces[name] = Known(source: src, root: nil, updated: nil)
            } else if table.hasPrefix("plugins."), kv["enabled"] == "true" {
                let id = TOMLTables.unquote(String(table.dropFirst("plugins.".count)))
                let parts = id.split(separator: "@", maxSplits: 1).map(String.init)
                var inst = Installed()
                if parts.count == 2 {
                    let dir = home + "/plugins/cache/\(parts[1])/\(parts[0])"
                    let versions = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
                    if let v = versions.last { inst = Installed(version: v, path: dir + "/" + v) }
                }
                out.installed[id] = inst
            }
        }
        for case let m as JSON in JSONText.decode(marketplaceList)?.a("marketplaces") ?? [] {
            guard let name = m.s("name") else { continue }
            var k = out.marketplaces[name] ?? Known()
            k.root = m.s("root")
            if k.source == nil, let s = m.d("marketplaceSource"), let src = s.s("source") {
                k.source = s.s("sourceType") == "local" ? MarketplaceSource(kind: .directory, value: src, ref: nil) : MarketplaceSource.parse(src).successValue
            }
            out.marketplaces[name] = k
        }
        out.marketplaces = out.marketplaces.filter { !$0.key.hasPrefix("openai-") }
        out.installed = out.installed.filter { !$0.key.contains("@openai-") }
        return out
    }
}

extension Result {
    var successValue: Success? { if case .success(let v) = self { return v }; return nil }
}

/// Just enough TOML for Codex's config: [table] headers and key = "string" or bare values.
enum TOMLTables {
    static func parse(_ text: String) -> [String: [String: String]] {
        var out: [String: [String: String]] = [:]
        var table = ""
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmed
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") && !line.hasPrefix("[[") && line.hasSuffix("]") {
                table = String(line.dropFirst().dropLast()).trimmed
                if out[table] == nil { out[table] = [:] }
                continue
            }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = unquote(line[..<eq].trimmed)
            out[table, default: [:]][k] = unquote(line[line.index(after: eq)...].trimmed)
        }
        return out
    }

    static func unquote(_ s: String) -> String {
        if s.count >= 2, (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) { return String(s.dropFirst().dropLast()) }
        return s
    }
}

/// A marketplace as the Plugins tab shows it: what it lists and which accounts have it.
struct Marketplace: Identifiable, Equatable {
    var name: String
    var source: MarketplaceSource?
    var root: String?
    var description = ""
    var plugins: [PluginEntry] = []
    /// Accounts that have it added.
    var accountIds: [String] = []
    var providers: [Provider] = []
    var updated: Date?
    /// Why its list couldn't be read.
    var problem: String?
    var id: String { name }
}

enum PluginStatus: Equatable {
    case notInstalled
    /// On some of the accounts it goes to.
    case partial(Int, of: Int)
    case installed
    case update(from: String, to: String)
}

enum PluginState {
    /// Every marketplace any account has, its list read once (from the first folder that has it).
    static func build(_ accounts: [AccountPlugins], read: (String) -> Result<PluginCatalog.Parsed, PluginError>?) -> [Marketplace] {
        var byName: [String: Marketplace] = [:]
        for a in accounts {
            for (name, k) in a.marketplaces {
                var m = byName[name] ?? Marketplace(name: name)
                m.accountIds.append(a.accountId)
                if !m.providers.contains(a.provider) { m.providers.append(a.provider) }
                if m.source == nil { m.source = k.source }
                if m.root == nil, let r = k.root { m.root = r }
                if let u = k.updated, u > (m.updated ?? .distantPast) { m.updated = u }
                byName[name] = m
            }
        }
        for (name, var m) in byName {
            let root = m.root ?? (m.source?.kind == .directory || m.source?.kind == .file ? m.source?.value : nil)
            switch root.flatMap(read) {
            case .success(let p)?:
                m.description = p.description
                m.plugins = p.plugins.map { var e = $0; e.marketplace = name; return e }
            case .failure(let e)?: m.problem = e.text
            case nil: m.problem = "Its plugin list isn't on this Mac yet. Update the marketplace to fetch it."
            }
            m.providers.sort { $0.rawValue < $1.rawValue }
            byName[name] = m
        }
        // Your own (a folder) first, then by name.
        return byName.values.sorted {
            let l0 = $0.source?.kind == .directory, l1 = $1.source?.kind == .directory
            return l0 != l1 ? l0 : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// The accounts a plugin goes to: every account of each CLI that has its marketplace.
    static func targets(_ m: Marketplace, _ accounts: [AccountPlugins]) -> [AccountPlugins] {
        accounts.filter { m.providers.contains($0.provider) }
    }

    static func status(_ p: PluginEntry, _ m: Marketplace, _ accounts: [AccountPlugins]) -> PluginStatus {
        let all = targets(m, accounts)
        let have = all.filter { $0.installed[p.id] != nil }
        if have.isEmpty { return .notInstalled }
        if let latest = p.version, let old = have.compactMap({ $0.installed[p.id]?.version }).first(where: { bare($0) != bare(latest) && !looksLikeCommit($0) }) {
            return .update(from: bare(old), to: latest)
        }
        return have.count < all.count ? .partial(have.count, of: all.count) : .installed
    }

    /// Codex adds "+codex.<time>" to a version.
    static func bare(_ v: String) -> String { v.split(separator: "+").first.map(String.init) ?? v }
    /// A version Claude Code made from a commit (no version in the manifest) can't be compared with the list's.
    static func looksLikeCommit(_ v: String) -> Bool { v.count >= 7 && v.allSatisfy(\.isHexDigit) }
}

// MARK: - The store and the CLI calls

@MainActor
final class PluginStore: ObservableObject {
    @Published var marketplaces: [Marketplace] = []
    @Published var accounts: [AccountPlugins] = []
    @Published var loading = false
    @Published var loaded = false
    /// Plugin IDs and marketplace names with a command running.
    @Published var busy: Set<String> = []
    /// What is running now, as one line ("Installing github on Red, 2 of 7").
    @Published var working: String?
    /// Failures, one plain sentence each, until dismissed.
    @Published var errors: [String] = []

    var pluginCount: Int { marketplaces.reduce(0) { $0 + $1.plugins.count } }

    /// The local, signed-in Claude and Codex accounts.
    var localAccounts: [Account] {
        if !testAccounts.isEmpty { return testAccounts }
        let store = AppModel.shared.accounts
        return store.accounts.filter { $0.host == nil && ($0.provider == .claude || $0.provider == .codex) && store.isSignedIn($0.id) }
    }

    /// A refresh asked for while one runs makes that one read again when it ends, so two never overlap.
    private var again = false
    /// Adding the default marketplaces, once at a time.
    private(set) var seeding = false

    func refresh() async {
        if loading { again = true; return }
        loading = true
        repeat {
            again = false
            await read()
        } while again
        loading = false
        loaded = true
        if !seeding { await addDefaults() }
    }

    private func read() async {
        let list = localAccounts
        var codexLists: [String: (String, String)] = [:]
        for a in list where a.provider == .codex {
            let toml = (try? String(contentsOfFile: a.home + "/config.toml", encoding: .utf8)) ?? ""
            var out = ""
            if let l = Launcher.codex(a, ["plugin", "marketplace", "list", "--json"], cwd: nil) {
                out = await Shell.run(l, timeout: 30).out
            }
            codexLists[a.id] = (toml, out)
        }
        let (states, places) = await Task.detached(priority: .userInitiated) { () -> ([AccountPlugins], [Marketplace]) in
            let states = list.map { a -> AccountPlugins in
                if a.provider == .claude { return AccountPlugins.claude(home: a.home, accountId: a.id, label: a.label) }
                let c = codexLists[a.id] ?? ("", "")
                return AccountPlugins.codex(home: a.home, accountId: a.id, label: a.label, configToml: c.0, marketplaceList: c.1)
            }
            var places = PluginState.build(states) { root in
                guard let f = PluginCatalog.file(in: root), let d = FileManager.default.contents(atPath: f) else { return nil }
                return PluginCatalog.parse(d, root: root.hasSuffix(".json") ? (root as NSString).deletingLastPathComponent : root)
            }
            // A plugin whose files aren't in its marketplace shows what its installed copy holds.
            for i in places.indices {
                for j in places[i].plugins.indices where !places[i].plugins[j].contents.known {
                    let id = places[i].plugins[j].id
                    if let path = states.lazy.compactMap({ $0.installed[id]?.path }).first(where: { FileManager.default.fileExists(atPath: $0) }) {
                        places[i].plugins[j].contents = PluginCatalog.contents(folder: path, declared: PluginCatalog.manifest(in: path).map { [$0] } ?? [])
                    }
                }
            }
            return (states, places)
        }.value
        accounts = states
        marketplaces = places
    }

    func status(_ p: PluginEntry, in m: Marketplace) -> PluginStatus { PluginState.status(p, m, accounts) }

    // MARK: actions

    func install(_ p: PluginEntry, in m: Marketplace) async {
        let todo = PluginState.targets(m, accounts).filter { $0.installed[p.id] == nil }
        await run(p.id, todo, verb: "Installing \(p.name)", fail: "install \(p.name)") { a, acct in
            if a.marketplaces[m.name] == nil, let src = m.source {
                let r = await self.cli(acct, add: src)
                if let e = r { return e }
            }
            return await self.cli(acct, acct.provider == .claude ? ["plugin", "install", p.id, "--json"] : ["plugin", "add", p.id])
        }
    }

    func update(_ p: PluginEntry, in m: Marketplace) async {
        let have = PluginState.targets(m, accounts).filter { $0.installed[p.id] != nil }
        await run(p.id, have, verb: "Updating \(p.name)", fail: "update \(p.name)") { _, acct in
            if acct.provider == .claude { return await self.cli(acct, ["plugin", "update", p.id, "--json"]) }
            // Codex has no update: the plugin goes back on from the marketplace's newest copy.
            if let e = await self.cli(acct, ["plugin", "remove", p.id]) { return e }
            return await self.cli(acct, ["plugin", "add", p.id])
        }
    }

    func remove(_ p: PluginEntry, in m: Marketplace) async {
        let have = accounts.filter { $0.installed[p.id] != nil }
        await run(p.id, have, verb: "Removing \(p.name)", fail: "remove \(p.name)") { _, acct in
            let e = await self.cli(acct, acct.provider == .claude ? ["plugin", "uninstall", p.id, "--json"] : ["plugin", "remove", p.id])
            // Profiles that share one plugins folder: the first removal takes it from the others too, and the CLI then
            // refuses there and leaves the plugin turned on in their settings.json.
            guard let e, Self.alreadyGone(e) else { return e }
            if acct.provider == .claude { ClaudeSettings.forget(home: acct.home, plugin: p.id) }
            return nil
        }
    }

    /// Adds a marketplace to every account. Returns the failures (empty when it worked everywhere).
    @discardableResult
    func addMarketplace(_ src: MarketplaceSource) async -> [String] {
        if src.kind == .directory || src.kind == .file, PluginCatalog.file(in: src.value) == nil {
            let e = "\(src.display) has no .claude-plugin/marketplace.json."
            errors.append(e)
            return [e]
        }
        let before = errors.count
        await run("add:" + src.argument, accounts, verb: "Adding \(src.display)", fail: "add \(src.display)") { _, acct in
            let e = await self.cli(acct, add: src)
            return e.flatMap { $0.lowercased().contains("already") ? nil : $0 }
        }
        return Array(errors.dropFirst(before))
    }

    func updateMarketplace(_ m: Marketplace) async {
        let have = accounts.filter { m.accountIds.contains($0.accountId) }
        // Claude profiles that share a plugins folder share the copy: one update each folder.
        var seen = Set<String>()
        let once = have.filter { a in
            guard a.provider == .claude, let acct = account(a.accountId) else { return true }
            let dir = ((acct.home + "/plugins") as NSString).resolvingSymlinksInPath
            return seen.insert(dir).inserted
        }
        await run(m.name, once, verb: "Updating \(m.name)", fail: "update \(m.name)") { _, acct in
            if acct.provider == .claude { return await self.cli(acct, ["plugin", "marketplace", "update", m.name, "--json"]) }
            if m.source?.kind == .directory { return nil }   // A folder is read as it is.
            return await self.cli(acct, ["plugin", "marketplace", "upgrade", m.name])
        }
    }

    func removeMarketplace(_ m: Marketplace) async {
        let have = accounts.filter { m.accountIds.contains($0.accountId) }
        await run(m.name, have, verb: "Removing \(m.name)", fail: "remove \(m.name)") { _, acct in
            let e = await self.cli(acct, acct.provider == .claude ? ["plugin", "marketplace", "remove", m.name, "--json"]
                                                                  : ["plugin", "marketplace", "remove", m.name])
            // As for plugins: in a profile that shares the folder its declaration would add it back at the next start.
            guard let e, Self.alreadyGone(e) else { return e }
            if acct.provider == .claude { ClaudeSettings.forget(home: acct.home, marketplace: m.name) }
            return nil
        }
        if let src = m.source { markDefaultDone(src.argument) }
    }

    /// Runs one step on each account in turn (they can share files), then reads everything again.
    private func run(_ key: String, _ list: [AccountPlugins], verb: String, fail: String,
                     _ step: @escaping (AccountPlugins, Account) async -> String?) async {
        guard !busy.contains(key) else { return }
        busy.insert(key)
        defer { busy.remove(key); working = nil }
        for (i, a) in list.enumerated() {
            guard let acct = account(a.accountId) else { continue }
            working = list.count > 1 ? "\(verb) on \(acct.label), \(i + 1) of \(list.count)" : "\(verb) on \(acct.label)"
            if let e = await step(a, acct) { errors.append("Couldn't \(fail) on \(acct.label): \(e)") }
        }
        working = nil
        await refresh()
    }

    private func account(_ id: String) -> Account? {
        testAccounts.isEmpty ? AppModel.shared.accounts.account(id) : testAccounts.first { $0.id == id }
    }

    /// `marketplace add` for one account.
    private func cli(_ acct: Account, add src: MarketplaceSource) async -> String? {
        await cli(acct, acct.provider == .claude ? ["plugin", "marketplace", "add", src.argument, "--json"]
                                                : ["plugin", "marketplace", "add", src.argument])
    }

    /// Runs the account's CLI and returns what went wrong, if anything, as one plain line.
    private func cli(_ acct: Account, _ args: [String]) async -> String? {
        let launch = acct.provider == .claude ? Launcher.claude(acct, args, cwd: Paths.home) : Launcher.codex(acct, args, cwd: Paths.home)
        guard let l = launch else { return "the \(acct.provider.short) CLI isn't installed" }
        let r = await Shell.run(l, timeout: 300)
        return Self.failure(status: r.status, out: r.out, err: r.err)
    }

    /// The error from a CLI run: the message of its --json line when it says so, else the last line it printed.
    nonisolated static func failure(status: Int32, out: String, err: String) -> String? {
        let last = out.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        if let j = JSONText.decode(last), let outcome = j.s("outcome") {
            if outcome == "ok" || outcome == "noop" || outcome == "already" { return nil }
            return (j.s("error") ?? j.s("message") ?? outcome).trimmed
        }
        if status == 0 { return nil }
        let lines = (err + "\n" + out).split(whereSeparator: \.isNewline).map { $0.trimmed }.filter { !$0.isEmpty }
        let line = lines.first { $0.lowercased().contains("error") } ?? lines.last ?? "it stopped with code \(status)"
        return line.replacingOccurrences(of: "✘ ", with: "").replacingOccurrences(of: "Error: ", with: "").clipped(300)
    }

    nonisolated static func alreadyGone(_ e: String) -> Bool {
        let l = e.lowercased()
        return l.contains("not found") || l.contains("not installed") || l.contains("no such") || l.contains("is not configured")
    }

    // MARK: marketplaces added by default

    /// plugin-marketplaces.json in the data folder: sources (owner/repo, a URL or a folder) every account gets once,
    /// such as your own marketplace. None are built into the app. One you remove stays removed.
    static var defaultsFile: URL { Paths.support.appendingPathComponent("plugin-marketplaces.json") }
    private static let doneKey = "pluginMarketplacesAdded"

    /// Runs on throwaway profiles keep it in memory.
    private var testDone: [String] = []
    private var defaultsDone: [String] {
        get { testAccounts.isEmpty ? UserDefaults.standard.stringArray(forKey: Self.doneKey) ?? [] : testDone }
        set { if testAccounts.isEmpty { UserDefaults.standard.set(newValue, forKey: Self.doneKey) } else { testDone = newValue } }
    }

    func markDefaultDone(_ arg: String) {
        if !defaultsDone.contains(arg) { defaultsDone.append(arg) }
    }

    private func addDefaults() async {
        seeding = true
        defer { seeding = false }
        guard !accounts.isEmpty, let d = try? Data(contentsOf: Self.defaultsFile),
              let list = (try? JSONSerialization.jsonObject(with: d)) as? [String] else { return }
        let done = Set(defaultsDone)
        for raw in list {
            guard let src = MarketplaceSource.parse(raw).successValue, !done.contains(src.argument) else { continue }
            let known = marketplaces.contains { m in m.source.map { $0.argument == src.argument } ?? false }
            if !known { await addMarketplace(src) }
            markDefaultDone(src.argument)
        }
    }

    // MARK: checks and screenshots on throwaway profiles

    /// COWORKER_PLUGIN_TEST_HOMES="claude:/path,codex:/path" puts the store on those profiles in place of this Mac's.
    var testAccounts: [Account] = []

    /// Only those profiles: the app's own account scan doesn't replace them.
    func useTestHomes() -> Bool {
        let raw = ProcessInfo.processInfo.environment["COWORKER_PLUGIN_TEST_HOMES"] ?? ""
        let list = raw.split(separator: ",").compactMap { part -> Account? in
            let kv = part.split(separator: ":", maxSplits: 1).map(String.init)
            guard kv.count == 2, let p = Provider(rawValue: kv[0]) else { return nil }
            let name = (kv[1] as NSString).lastPathComponent
            return Account(id: "\(p.rawValue):\(kv[1])", provider: p, home: kv[1], host: nil, name: name, email: name + "@test")
        }
        guard !list.isEmpty else { return false }
        testAccounts = list
        return true
    }
}

/// What the claude CLI leaves behind in a profile whose plugins folder another profile already changed: the plugin
/// still on in enabledPlugins, the marketplace still declared in extraKnownMarketplaces. Removed from settings.json
/// with the file copied first to settings.json.coworker-backup.
enum ClaudeSettings {
    static func forget(home: String, plugin: String) { edit(home) { s in remove(&s, "enabledPlugins", plugin) } }

    static func forget(home: String, marketplace: String) {
        edit(home) { s in
            var changed = remove(&s, "extraKnownMarketplaces", marketplace)
            for id in (s.d("enabledPlugins") ?? [:]).keys where id.hasSuffix("@" + marketplace) {
                changed = remove(&s, "enabledPlugins", id) || changed
            }
            return changed
        }
    }

    @discardableResult
    private static func remove(_ s: inout JSON, _ key: String, _ name: String) -> Bool {
        guard var d = s.d(key), d[name] != nil else { return false }
        d.removeValue(forKey: name)
        if d.isEmpty { s.removeValue(forKey: key) } else { s[key] = d }
        return true
    }

    private static func edit(_ home: String, _ change: (inout JSON) -> Bool) {
        let path = home + "/settings.json"
        guard let data = FileManager.default.contents(atPath: path),
              var s = (try? JSONSerialization.jsonObject(with: data)) as? JSON, change(&s),
              let out = try? JSONSerialization.data(withJSONObject: s, options: [.prettyPrinted, .withoutEscapingSlashes]) else { return }
        try? data.write(to: URL(fileURLWithPath: path + ".coworker-backup"))
        try? (out + Data("\n".utf8)).write(to: URL(fileURLWithPath: path))
    }
}
