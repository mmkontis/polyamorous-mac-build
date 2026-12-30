import Foundation
import AppKit

/// Self-test checks (--units) for Plugins (Plugins.swift): reading a marketplace.json, what each account has, and what
/// the Install button says. They build a marketplace and two profiles in a scratch folder; no CLI runs.
@MainActor
enum PluginTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("cc-plugin-units-\(UUID().uuidString)").path
        defer { try? fm.removeItem(atPath: root) }
        func write(_ rel: String, _ text: String) {
            let p = root + "/" + rel
            try? fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            fm.createFile(atPath: p, contents: Data(text.utf8))
        }

        // A marketplace with a local plugin, one on GitHub and one with its MCP server in the entry.
        let mk = root + "/market"
        write("market/.claude-plugin/marketplace.json", """
        {"name":"house","owner":{"name":"Minas"},"metadata":{"description":"House plugins"},
         "plugins":[
          {"name":"skills-pack","source":"./plugins/skills-pack","description":"Skills","version":"0.2.0"},
          {"name":"remote","source":{"source":"github","repo":"acme/remote"},"description":"Far away"},
          {"name":"inline-mcp","source":"./plugins/inline","mcpServers":{"db":{"command":"db-mcp"}},"commands":["./extra/go.md"]},
          {"source":"./no-name"}
         ]}
        """)
        write("market/plugins/skills-pack/.claude-plugin/plugin.json", #"{"name":"skills-pack","version":"0.3.0","author":{"name":"Minas"}}"#)
        write("market/plugins/skills-pack/skills/alpha/SKILL.md", "---\nname: alpha\n---")
        write("market/plugins/skills-pack/skills/beta/SKILL.md", "---\nname: beta\n---")
        write("market/plugins/skills-pack/skills/not-a-skill/readme.txt", "")
        write("market/plugins/skills-pack/commands/ship.md", "Ship it")
        write("market/plugins/skills-pack/agents/reviewer.md", "Review")
        write("market/plugins/skills-pack/hooks/hooks.json", #"{"hooks":{"PreToolUse":[],"Stop":[]}}"#)
        write("market/plugins/skills-pack/.mcp.json", #"{"mcpServers":{"one":{},"two":{}}}"#)
        write("market/plugins/inline/extra/go.md", "Go")

        let data = fm.contents(atPath: PluginCatalog.file(in: mk) ?? "") ?? Data()
        let parsed = PluginCatalog.parse(data, root: mk).successValue
        check("plugins: marketplace.json is read with its name and description", parsed?.name == "house" && parsed?.description == "House plugins", "\(String(describing: parsed?.name))")
        check("plugins: an entry without a name is skipped", parsed?.plugins.map(\.name) == ["inline-mcp", "remote", "skills-pack"], "\(parsed?.plugins.map(\.name) ?? [])")
        let pack = parsed?.plugins.first { $0.name == "skills-pack" }
        check("plugins: a local plugin's skills, command, agent, hooks and MCP servers are found",
              pack?.contents.skills == ["alpha", "beta"] && pack?.contents.commands == ["ship"] && pack?.contents.agents == ["reviewer"]
              && pack?.contents.hooks == ["PreToolUse", "Stop"] && pack?.contents.mcpServers == ["one", "two"], "\(String(describing: pack?.contents))")
        check("plugins: the summary counts them", pack?.contents.summary == "2 skills, 1 command, 1 agent, 2 MCP servers, 2 hooks", pack?.contents.summary ?? "")
        check("plugins: plugin.json's version wins over the entry's", pack?.version == "0.3.0" && pack?.author == "Minas", pack?.version ?? "")
        let remote = parsed?.plugins.first { $0.name == "remote" }
        check("plugins: a GitHub plugin shows its repo and says its contents come after install",
              remote?.source == "GitHub acme/remote" && remote?.folder == nil && remote?.contents.known == false
              && remote?.contents.summary == "Its contents show once it is installed", "\(String(describing: remote))")
        let inline = parsed?.plugins.first { $0.name == "inline-mcp" }
        check("plugins: MCP servers and commands declared in the entry count", inline?.contents.mcpServers == ["db"] && inline?.contents.commands == ["go"], "\(String(describing: inline?.contents))")
        check("plugins: bad JSON says so", PluginCatalog.parse(Data("{".utf8), root: nil) == .failure(PluginError("Its marketplace.json isn't valid JSON.")), "")
        check("plugins: a list with no name says so", PluginCatalog.parse(Data(#"{"plugins":[]}"#.utf8), root: nil) == .failure(PluginError("Its marketplace.json has no name.")), "")

        // Codex's own format: .agents/plugins/marketplace.json, {"source":"local","path":...}, .codex-plugin/plugin.json.
        write("codexm/.agents/plugins/marketplace.json", #"{"name":"personal","plugins":[{"name":"wa","source":{"source":"local","path":"./plugins/wa"}}]}"#)
        write("codexm/plugins/wa/.codex-plugin/plugin.json", #"{"name":"wa","version":"0.1.0","description":"WhatsApp"}"#)
        let cx = PluginCatalog.parse(fm.contents(atPath: PluginCatalog.file(in: root + "/codexm") ?? "") ?? Data(), root: root + "/codexm").successValue
        check("plugins: a Codex marketplace and plugin manifest are read too", cx?.plugins.first?.description == "WhatsApp" && cx?.plugins.first?.version == "0.1.0", "\(String(describing: cx))")

        // What the user types in Add Marketplace.
        typealias S = MarketplaceSource
        check("plugins: owner/repo is a GitHub marketplace", S.parse("anthropics/claude-plugins-official").successValue == S(kind: .github, value: "anthropics/claude-plugins-official", ref: nil), "")
        check("plugins: owner/repo#branch keeps the branch", S.parse("acme/plugins#beta").successValue?.argument == "acme/plugins#beta", "")
        check("plugins: a GitHub page link is the repo", S.parse("https://github.com/acme/plugins").successValue?.kind == .github, "")
        check("plugins: a .git URL is git", S.parse("https://gitlab.com/team/plugins.git").successValue?.kind == .git, "")
        check("plugins: ~/folder is a folder with ~ expanded", S.parse("~/Projects/x").successValue == S(kind: .directory, value: Paths.home + "/Projects/x", ref: nil), "")
        check("plugins: nonsense is refused in plain words", S.parse("not a repo").failureText == "That isn't a GitHub repo (owner/repo), a git URL or a folder.", "")
        check("plugins: empty asks for something", S.parse("  ").failureText != nil, "")

        // Two Claude profiles sharing one plugins folder (as Coworker's profiles do) and a Codex home.
        let shared = root + "/main/plugins"
        write("main/plugins/known_marketplaces.json", """
        {"house":{"source":{"source":"directory","path":"\(mk)"},"installLocation":"\(mk)","lastUpdated":"2026-12-09T22:12:27.433Z"}}
        """)
        write("main/plugins/installed_plugins.json", """
        {"version":2,"plugins":{"skills-pack@house":[{"scope":"user","installPath":"\(shared)/cache/house/skills-pack/0.3.0","version":"0.3.0"}],
         "inline-mcp@house":[{"scope":"user","version":"0.0.1"}]}}
        """)
        write("main/settings.json", #"{"enabledPlugins":{"skills-pack@house":true,"inline-mcp@house":true}}"#)
        try? fm.createDirectory(atPath: root + "/b", withIntermediateDirectories: true)
        try? fm.createSymbolicLink(atPath: root + "/b/plugins", withDestinationPath: shared)
        write("b/settings.json", #"{"enabledPlugins":{"inline-mcp@house":true}}"#)
        let a = AccountPlugins.claude(home: root + "/main", accountId: "a", label: "Red")
        let b = AccountPlugins.claude(home: root + "/b", accountId: "b", label: "Green")
        check("plugins: a profile's installs are what its settings turn on", Set(a.installed.keys) == ["skills-pack@house", "inline-mcp@house"] && Set(b.installed.keys) == ["inline-mcp@house"], "\(b.installed.keys)")
        check("plugins: a linked plugins folder shares the marketplaces", b.marketplaces["house"]?.root == mk && b.marketplaces["house"]?.source?.kind == .directory, "")

        let toml = """
        model = "gpt-6"
        [marketplaces.house]
        source_type = "local"
        source = "\(mk)"

        [plugins."skills-pack@house"]
        enabled = true

        [plugins."visualize@openai-bundled"]
        enabled = true
        """
        write("codex/plugins/cache/house/skills-pack/0.3.0+codex.20261209/x", "")
        let c = AccountPlugins.codex(home: root + "/codex", accountId: "c", label: "Codex", configToml: toml,
                                     marketplaceList: #"{"marketplaces":[{"name":"house","root":"\#(mk)"},{"name":"openai-bundled","root":"/x"}]}"#)
        check("plugins: Codex's config.toml gives its marketplaces and plugins, without OpenAI's own",
              Array(c.marketplaces.keys) == ["house"] && Array(c.installed.keys) == ["skills-pack@house"] && c.marketplaces["house"]?.root == mk, "\(c)")
        check("plugins: a Codex version from its cache", c.installed["skills-pack@house"]?.version == "0.3.0+codex.20261209", "")

        let places = PluginState.build([a, b, c]) { r in
            PluginCatalog.file(in: r).flatMap { fm.contents(atPath: $0) }.map { PluginCatalog.parse($0, root: r) }
        }
        let house = places.first { $0.name == "house" }
        check("plugins: one marketplace for every account that has it", places.count == 1 && house?.accountIds.sorted() == ["a", "b", "c"] && house?.providers == [.claude, .codex], "\(places.map(\.name))")
        if let house, let pack = house.plugins.first(where: { $0.name == "skills-pack" }),
           let inl = house.plugins.first(where: { $0.name == "inline-mcp" }), let rem = house.plugins.first(where: { $0.name == "remote" }) {
            check("plugins: on 2 of the 3 accounts says so", PluginState.status(pack, house, [a, b, c]) == .partial(2, of: 3), "\(PluginState.status(pack, house, [a, b, c]))")
            check("plugins: Codex's +codex suffix is the same version", PluginState.status(pack, house, [a, c]) == .installed, "\(PluginState.status(pack, house, [a, c]))")
            check("plugins: nowhere is Install", PluginState.status(rem, house, [a, b, c]) == .notInstalled, "")
            var newer = inl; newer.version = "0.0.2"
            check("plugins: an older copy offers Update", PluginState.status(newer, house, [a, b]) == .update(from: "0.0.1", to: "0.0.2"), "\(PluginState.status(newer, house, [a, b]))")
            var sha = AccountPlugins(accountId: "s", provider: .claude, label: "S")
            sha.installed["skills-pack@house"] = .init(version: "205b6e0b3036", path: nil)
            check("plugins: a commit-made version isn't called out of date", PluginState.status(pack, house, [sha]) == .installed, "")
            check("plugins: Install goes to Claude and Codex accounts that have the marketplace", PluginState.targets(house, [a, b, c]).count == 3, "")
        } else {
            check("plugins: the marketplace's plugins were read", false, "\(String(describing: house))")
        }

        // A linked profile after another profile removed the plugin and the marketplace: its settings are cleaned.
        write("linked/settings.json", #"{"model":"opus","enabledPlugins":{"x@house":true,"y@house":true,"z@other":true},"extraKnownMarketplaces":{"house":{"source":{"source":"directory","path":"/m"}}}}"#)
        ClaudeSettings.forget(home: root + "/linked", plugin: "x@house")
        var linked = JSONText.read(root + "/linked/settings.json") ?? [:]
        check("plugins: a plugin the CLI can't remove from a linked profile is turned off in its settings",
              linked.d("enabledPlugins")?.keys.sorted() == ["y@house", "z@other"] && linked.s("model") == "opus"
              && fm.fileExists(atPath: root + "/linked/settings.json.coworker-backup"), "\(linked)")
        ClaudeSettings.forget(home: root + "/linked", marketplace: "house")
        linked = JSONText.read(root + "/linked/settings.json") ?? [:]
        check("plugins: so is the marketplace, with its plugins", linked.d("enabledPlugins")?.keys.sorted() == ["z@other"] && linked["extraKnownMarketplaces"] == nil, "\(linked)")

        // The CLI's answers.
        check("plugins: an ok --json line is no error",
              PluginStore.failure(status: 0, out: #"{"command":"install","outcome":"ok"}"#, err: "") == nil, "")
        check("plugins: a failed --json line gives its message",
              PluginStore.failure(status: 1, out: "noise\n" + #"{"outcome":"error","error":"Plugin \"x\" not found in marketplace \"y\""}"#, err: "") == #"Plugin "x" not found in marketplace "y""#, "")
        check("plugins: without JSON the error line is used",
              PluginStore.failure(status: 1, out: "", err: "Fetching...\nError: could not reach github.com\n") == "could not reach github.com", "")
        check("plugins: removing what another profile already removed is fine", PluginStore.alreadyGone("Plugin \"x@y\" is not installed"), "")
        check("plugins: TOML tables and quoted keys", TOMLTables.parse("[plugins.\"a@b\"]\nenabled = true")["plugins.\"a@b\""]?["enabled"] == "true", "")
    }
}

extension PluginTests {
    /// --rail-shots DIR with COWORKER_PLUGIN_TEST_HOMES set: only the Plugins tab, on those throwaway profiles. It
    /// refreshes (which adds the data folder's plugin-marketplaces.json), installs COWORKER_PLUGIN_TEST_INSTALL
    /// (plugin@marketplace) through the store as the Install button does, then saves light and dark shots and prints
    /// what each account has.
    static func shots(dir: String) {
        let model = AppModel.shared
        let store = model.plugins
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func window() -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.contentView != nil && $0.frame.width > 600 } }
        func shot(_ name: String, _ appearance: NSAppearance.Name) async {
            NSApp.appearance = NSAppearance(named: appearance)
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if let w = window() { w.setContentSize(NSSize(width: 1320, height: 860)); try? await Task.sleep(nanoseconds: 400_000_000); Shots.capture(w, dir + "/" + name) }
        }
        // Never this Mac's profiles: every account must be one of the throwaway homes.
        let homes = (ProcessInfo.processInfo.environment["COWORKER_PLUGIN_TEST_HOMES"] ?? "").split(separator: ",").map { String($0.split(separator: ":", maxSplits: 1).last ?? "") }
        guard !store.localAccounts.isEmpty, store.localAccounts.allSatisfy({ homes.contains($0.home) }) else { SelfTest.log("refused: not on the test homes"); exit(2) }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard store.localAccounts.allSatisfy({ homes.contains($0.home) }) else { SelfTest.log("refused: not on the test homes"); exit(2) }
            model.showDock = false
            model.showSidebar = true
            model.railPage = .library
            model.selection = .plugins
            await store.refresh()
            while store.seeding || store.loading || !store.busy.isEmpty { try? await Task.sleep(nanoseconds: 300_000_000) }
            if let id = ProcessInfo.processInfo.environment["COWORKER_PLUGIN_TEST_INSTALL"],
               let m = store.marketplaces.first(where: { id.hasSuffix("@" + $0.name) }), let p = m.plugins.first(where: { $0.id == id }) {
                await store.install(p, in: m)
            }
            while store.seeding || store.loading || !store.busy.isEmpty { try? await Task.sleep(nanoseconds: 300_000_000) }
            for a in store.accounts { SelfTest.log("account \(a.label) [\(a.provider.rawValue)]: marketplaces \(a.marketplaces.keys.sorted()), on \(a.installed.keys.sorted())") }
            for m in store.marketplaces { SelfTest.log("marketplace \(m.name): \(m.plugins.count) plugins, \(m.providers.map(\.rawValue)), \(m.problem ?? "ok")") }
            for e in store.errors { SelfTest.log("error: \(e)") }
            await shot("light-plugins.png", .aqua)
            await shot("dark-plugins.png", .darkAqua)
            exit(store.errors.isEmpty ? 0 : 1)
        }
    }
}

extension Result where Failure == PluginError {
    var failureText: String? { if case .failure(let e) = self { return e.text }; return nil }
}
