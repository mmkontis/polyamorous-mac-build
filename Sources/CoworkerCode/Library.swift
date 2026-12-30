import SwiftUI
import AppKit

// Skills & MCPs: one sidebar row, one page with a tab for each (as Accounts has Subscriptions, VPS and Vault): the apps of
// your Humanlike server (IntegrationCatalogView.swift), Skills, MCPs and the plugins from Claude Code and Codex marketplaces (PluginsView.swift).

enum LibraryTab: String, CaseIterable, Identifiable {
    case apps = "Apps", skills = "Skills", mcps = "MCPs", plugins = "Plugins"
    var id: String { rawValue }
    var item: SidebarItem {
        switch self { case .apps: return .apps; case .skills: return .skills; case .mcps: return .mcps; case .plugins: return .plugins }
    }
    static var last: LibraryTab { LibraryTab(rawValue: UserDefaults.standard.string(forKey: "libraryTab") ?? "") ?? .skills }
}

struct LibraryView: View {
    let tab: LibraryTab
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var skills: SkillStore
    @EnvironmentObject var mcps: MCPStore
    @EnvironmentObject var plugins: PluginStore
    @ObservedObject private var apps = Integrations.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageHead(title: "Library", help: "Apps, skills, MCP servers and plugins") {
                    if skills.loading || mcps.loading || plugins.loading { ProgressView().controlSize(.small) }
                    QuietIcon(symbol: "arrow.clockwise", size: 12, help: "Look for new ones") { Task { if tab == .apps { await apps.refresh(); return }; await skills.refresh(); await mcps.refresh(); if tab == .plugins { await plugins.refresh() } } }
                        .disabled(skills.loading || mcps.loading || plugins.loading)
                }
                PageTabs(tabs: [(LibraryTab.apps.rawValue, apps.added.count), (LibraryTab.skills.rawValue, skills.skills.count), (LibraryTab.mcps.rawValue, mcps.servers.count),
                                (LibraryTab.plugins.rawValue, plugins.pluginCount)],
                         selection: tab.rawValue) { picked in
                    UserDefaults.standard.set(picked, forKey: "libraryTab")
                    model.selection = (LibraryTab(rawValue: picked) ?? .skills).item
                }
                .padding(.top, 14)
                Group {
                    switch tab {
                    case .apps: AppsList()
                    case .skills: SkillsList()
                    case .mcps: MCPList()
                    case .plugins: PluginsList()
                    }
                }
                .padding(.top, 18)
            }
            .pageBody()
        }
        .onAppear { UserDefaults.standard.set(tab.rawValue, forKey: "libraryTab") }
    }
}

/// Tabs inside a page: text buttons, the open one on a light see-through gray, never the blue accent.
struct PageTabs: View {
    var tabs: [(String, Int)]
    var selection: String
    var pick: (String) -> Void

    /// Without the counts where they don't fit beside the names.
    var body: some View { ViewThatFits(in: .horizontal) { row(counts: true); row(counts: false) } }

    private func row(counts: Bool) -> some View {
        HStack(spacing: 6) {
            ForEach(tabs, id: \.0) { t in
                let on = selection == t.0
                Button { pick(t.0) } label: {
                    HStack(spacing: 5) {
                        Text(t.0).font(.callout.weight(.medium)).fixedSize()
                        if counts { Text("\(t.1)").font(.caption.monospacedDigit()).foregroundStyle(Theme.text3).fixedSize() }
                    }
                    .foregroundStyle(on ? Color.primary : Color.secondary)
                    .padding(.horizontal, 13).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(on ? 0.1 : 0)))
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
    }
}

/// A plain search field on a light gray.
struct SearchField: View {
    @Binding var text: String
    var prompt: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text, prompt: Text("")).textFieldStyle(.plain).hint(prompt, text.isEmpty, .body)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                    .buttonStyle(.plain).help("Clear")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

/// Filters as small text chips, the picked one on gray.
struct FilterChips: View {
    @Binding var selection: String
    var options: [(String, String)]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { o in
                let on = selection == o.0
                Button { selection = o.0 } label: {
                    Text(o.1).font(.caption.weight(.medium))
                        .foregroundStyle(on ? Color.primary : Color.secondary)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(on ? 0.09 : 0)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .fixedSize()
    }
}

// MARK: - Testing an MCP server

struct MCPTestButton: View {
    let server: MCPServer
    @EnvironmentObject var model: AppModel

    var body: some View {
        Button("Test") { model.testMCP(server) }
            .buttonStyle(QuietButton())
            .help("Open a chat in the side panel that lists this server's tools and tries one that only reads")
    }
}

struct MCPTestPlan {
    var provider: Provider
    var accountId: String
    var mcpJSON: String?     // Claude --mcp-config with this one server (and --strict-mcp-config)
}

extension MCPStore {
    /// How to try a server: a Claude chat given just this server, from the first config that has it in JSON; a
    /// Codex chat on the account whose config.toml sets it up otherwise.
    nonisolated static func testPlan(_ m: MCPServer, accounts: [Account]) -> MCPTestPlan {
        for kind in ["claude", "project", "desktop", "other", "plugin"] {
            for p in m.places where p.kind == kind {
                if let cfg = rawConfig(m.name, p), case let json = JSONText.encode(["mcpServers": [m.name: cfg]]), !json.isEmpty {
                    return MCPTestPlan(provider: .claude, accountId: "", mcpJSON: json)
                }
            }
        }
        if let p = m.places.first(where: { $0.kind == "codex" }) {
            let a = accounts.first { $0.provider == .codex && $0.home + "/config.toml" == p.file }
            return MCPTestPlan(provider: .codex, accountId: a?.id ?? "", mcpJSON: nil)
        }
        return MCPTestPlan(provider: .claude, accountId: "", mcpJSON: nil)
    }

    /// A server's own config from a JSON file, in the shape Claude Code's --mcp-config takes. It goes to the CLI
    /// only; the app never shows it.
    nonisolated static func rawConfig(_ name: String, _ place: MCPPlace) -> JSON? {
        guard place.kind != "codex", let j = JSONText.read(place.file) else { return nil }
        var found: JSON? = j.d("mcpServers")?.d(name)
        if found == nil, place.kind == "plugin" { found = j.d(name) }
        if found == nil {
            for (_, v) in j.d("projects") ?? [:] {
                if let d = (v as? JSON)?.d("mcpServers")?.d(name) { found = d; break }
            }
        }
        guard var c = found else { return nil }
        if place.kind == "plugin" {
            let root = (place.file as NSString).deletingLastPathComponent
            func sub(_ s: String) -> String { s.replacingOccurrences(of: "${CLAUDE_PLUGIN_ROOT}", with: root) }
            if let cmd = c.s("command") { c["command"] = sub(cmd) }
            if let args = c.a("args") as? [String] { c["args"] = args.map(sub) }
            if let env = c.d("env") as? [String: String] { c["env"] = env.mapValues(sub) }
        }
        // Gemini's httpUrl and Cursor's serverUrl are Claude's url.
        if let u = c.s("httpUrl") { c["url"] = u; c["type"] = "http"; c.removeValue(forKey: "httpUrl") }
        if let u = c.s("serverUrl"), c.s("url") == nil { c["url"] = u; c.removeValue(forKey: "serverUrl") }
        if c.s("type") == nil {
            if let u = c.s("url") { c["type"] = u.contains("/sse") ? "sse" : "http" }
            else if c.s("command") != nil { c["type"] = "stdio" }
        }
        return c
    }

    nonisolated static func testPrompt(_ name: String) -> String {
        """
        Test the MCP server "\(name)".
        1. List its tools: the name and what each does, one line each.
        2. Call one or two tools that only read, with harmless inputs, to check that it answers. Never call a tool that sends, posts, writes, deletes, pays or changes anything.
        3. End with one line: Works, Partly works or Doesn't work, and why.
        If the server is missing or failed to connect, say so and quote the error.
        """
    }
}

extension AppModel {
    /// Test opens a chat in the side panel, given just this server where it can be, and sends the test at once.
    func testMCP(_ m: MCPServer) {
        let plan = MCPStore.testPlan(m, accounts: accounts.accounts)
        let folder = Paths.support.appendingPathComponent("mcp-tests").path
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let s = sessions.create(provider: plan.provider, cwd: folder, accountId: plan.accountId, title: "Test: \(m.name)")
        s.side = true
        if let json = plan.mcpJSON {
            s.config.mcpConfig = json
            s.config.strictMCP = true
            s.config.model = ModelCatalog.sonnet
            s.config.effort = "low"
        }
        sessions.save()
        openDock(.chat(s.id))
        Task { await sessions.send(s, MCPStore.testPrompt(m.name)) }
    }
}

/// A small text button on a light gray that darkens under the pointer (Test, View).
struct QuietButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        QuietLabel(configuration: configuration)
    }

    struct QuietLabel: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        var body: some View {
            configuration.label
                .font(.caption.weight(.medium))
                .foregroundStyle(hovering ? Color.primary : Color.secondary)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : hovering ? 0.1 : 0.06)))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}
