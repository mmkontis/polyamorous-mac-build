import SwiftUI
import AppKit

/// What the running agent exposes (tools, MCP servers, commands, agents) and what you can change before the next start.
struct InspectorView: View {
    @ObservedObject var session: AgentSession
    @EnvironmentObject var sessions: SessionStore
    @EnvironmentObject var mcps: MCPStore
    @EnvironmentObject var model: AppModel
    @State private var tab = 0
    @State private var draft = SessionConfig()
    @State private var loaded = false
    @State private var open: Set<String> = []      // Overview lines expanded
    @State private var openServers: Set<String> = []
    @State private var query = ""
    /// The panel's home shows only the three overview lines and a way to the rest.
    var compact = false

    var body: some View {
        if compact { compactBody } else { fullBody }
    }

    var compactBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            overviewTab
            Button { model.openDock(.info) } label: {
                Text("Advanced settings").font(.caption)
            }
            .buttonStyle(.plain).foregroundStyle(Theme.text2)
            .padding(.top, 2)
        }
        .onAppear { if !loaded { draft = session.config; loaded = true } }
        .onChange(of: session.id) { draft = session.config }
    }

    var fullBody: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(Array(["Overview", "Advanced", "Info"].enumerated()), id: \.offset) { i, t in
                    Button { tab = i } label: {
                        Text(t).font(.callout.weight(.medium))
                            .foregroundStyle(tab == i ? Color.primary : Color.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(tab == i ? 0.08 : 0)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch tab {
                    case 0: overviewTab
                    case 1: advancedTab
                    default: infoTab
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear { if !loaded { draft = session.config; loaded = true } }
        .onChange(of: session.id) { draft = session.config }
    }

    // MARK: overview

    var disabled: Set<String> {
        Set(draft.disallowedTools.split(separator: ",").map { String($0).trimmed }.filter { !$0.isEmpty })
    }

    /// The MCP server a tool comes from (mcp__server__tool), or nil for a built-in one.
    func server(of tool: String) -> String? {
        guard tool.hasPrefix("mcp__") else { return nil }
        return tool.dropFirst(5).components(separatedBy: "__").first
    }

    /// Three gray summary lines; each opens its list. Tool switches only where the CLI takes --disallowedTools.
    @ViewBuilder var overviewTab: some View {
        if let info = session.info, !info.tools.isEmpty || !info.mcp.isEmpty {
            let builtIn = info.tools.filter { server(of: $0) == nil }
            let fromMCP = info.tools.count - builtIn.count
            let failed = info.mcp.filter { statusColor($0.value) == .red }.map(\.key).sorted()
            let connected = info.mcp.count - failed.count
            VStack(alignment: .leading, spacing: 2) {
                if draft != session.config {
                    HStack { Text("Changes apply on the next start.").font(.caption).foregroundStyle(.secondary); Spacer(); applyButton }
                        .padding(.bottom, 6)
                }
                line("tools", "\(info.tools.count) tools", fromMCP > 0 ? "\(builtIn.count) built in, \(fromMCP) from MCP servers" : "built in")
                if open.contains("tools") { toolList(info, builtIn: builtIn) }
                if !info.mcp.isEmpty {
                    line("mcp", "\(info.mcp.count) MCP server\(info.mcp.count == 1 ? "" : "s")",
                         failed.isEmpty ? "all connected" : "\(connected) connected", red: failed.isEmpty ? nil : "\(failed.count) failed")
                    if open.contains("mcp") { mcpList(info) }
                }
                let extras = [(info.agents.count, "subagents"), (info.commands.count, "commands"), (info.plugins.count, "plugins")]
                    .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
                if !info.skills.isEmpty || !extras.isEmpty {
                    line("more", info.skills.isEmpty ? "Subagents and commands" : "\(info.skills.count) skills", extras)
                    if open.contains("more") {
                        VStack(alignment: .leading, spacing: 10) {
                            if !info.skills.isEmpty { list("Skills", info.skills) }
                            if !info.agents.isEmpty { list("Subagents", info.agents) }
                            if !info.commands.isEmpty { list("Slash commands", info.commands.map { $0.hasPrefix("/") ? $0 : "/" + $0 }) }
                            if !info.plugins.isEmpty { list("Plugins", info.plugins) }
                        }
                        .padding(.leading, 14).padding(.vertical, 6)
                    }
                }
            }
        } else {
            Text("Tools, MCP servers and skills show here once the agent starts (after your first message).")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    func line(_ key: String, _ title: String, _ detail: String, red: String? = nil) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.15)) { if open.contains(key) { open.remove(key) } else { open.insert(key) } }
        } label: {
            HStack(spacing: 6) {
                Text(title).foregroundStyle(.primary)
                Text(detail).foregroundStyle(.secondary).lineLimit(1)
                if let red { Text(red).foregroundStyle(.red) }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(open.contains(key) ? 90 : 0))
            }
            .font(.callout)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Tools grouped by where they come from, with a search; one switch per MCP server, its tools under it.
    func toolList(_ info: InitInfo, builtIn: [String]) -> some View {
        let q = query.trimmed.lowercased()
        let match: (String) -> Bool = { q.isEmpty || $0.lowercased().contains(q) }
        let groups = Dictionary(grouping: info.tools.filter { server(of: $0) != nil }, by: { server(of: $0)! })
        let canSwitch = session.provider == .claude
        return VStack(alignment: .leading, spacing: 4) {
            TextField("Search tools", text: $query).textFieldStyle(.roundedBorder).font(.caption)
            let shown = builtIn.filter(match)
            if !shown.isEmpty {
                Text("Built in").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
                ForEach(shown, id: \.self) { t in toolRow(t, short: t, canSwitch: canSwitch) }
            }
            ForEach(groups.keys.sorted(), id: \.self) { name in
                let tools = groups[name]!.filter { match($0) || match(name) }
                if !tools.isEmpty {
                    let off = groups[name]!.filter { disabled.contains($0) }.count
                    HStack(spacing: 6) {
                        Button {
                            if openServers.contains(name) { openServers.remove(name) } else { openServers.insert(name) }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary)
                                    .rotationEffect(.degrees(openServers.contains(name) || !q.isEmpty ? 90 : 0))
                                Text(name).font(.caption.weight(.semibold))
                                Text("\(groups[name]!.count)" + (off > 0 ? ", \(off) off" : "")).font(.caption).foregroundStyle(Theme.text3)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Spacer()
                        if canSwitch {
                            Toggle("", isOn: Binding(get: { off < groups[name]!.count },
                                                     set: { on in for t in groups[name]! { setTool(t, on: on) } }))
                                .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                                .help(off < groups[name]!.count ? "Turn off every tool of \(name)" : "Turn on every tool of \(name)")
                        }
                    }
                    .padding(.top, 4)
                    if openServers.contains(name) || !q.isEmpty {
                        ForEach(tools, id: \.self) { t in
                            toolRow(t, short: t.components(separatedBy: "__").last ?? t, canSwitch: canSwitch).padding(.leading, 14)
                        }
                    }
                }
            }
        }
        .padding(.leading, 14).padding(.vertical, 6)
    }

    func toolRow(_ t: String, short: String, canSwitch: Bool) -> some View {
        HStack(spacing: 6) {
            Text(short).font(.caption).foregroundStyle(disabled.contains(t) ? .tertiary : .secondary).lineLimit(1)
            Spacer()
            if canSwitch {
                Toggle("", isOn: Binding(get: { !disabled.contains(t) }, set: { setTool(t, on: $0) }))
                    .toggleStyle(.checkbox).labelsHidden()
            }
        }
        .help(t)
    }

    func mcpList(_ info: InitInfo) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(info.mcp.keys.sorted(), id: \.self) { k in
                HStack(spacing: 6) {
                    Text(k).font(.caption).lineLimit(1)
                    let st = info.mcp[k] ?? ""
                    if statusColor(st) != .green { Text(st).font(.caption2).foregroundStyle(statusColor(st) == .red ? Color.red : Color.secondary) }
                    Spacer()
                    if let server = mcps.servers.first(where: { $0.name == k }) {
                        Button("Test") { model.testMCP(server) }
                            .buttonStyle(.plain).font(.caption2).foregroundStyle(.secondary)
                            .help("Open a chat in the side panel that tries this server")
                    }
                }
            }
        }
        .padding(.leading, 14).padding(.vertical, 6)
    }

    func list(_ title: String, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(title) (\(items.count))").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(items.joined(separator: "  ")).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    func statusColor(_ s: String) -> Color {
        let l = s.lowercased()
        if l.contains("connected") || l.contains("ready") || l == "ok" { return .green }
        if l.contains("fail") || l.contains("error") { return .red }
        if l.contains("pending") || l.contains("auth") { return .orange }
        return .secondary
    }

    func setTool(_ t: String, on: Bool) {
        var set = disabled
        if on { set.remove(t) } else { set.insert(t) }
        draft.disallowedTools = set.sorted().joined(separator: ",")
    }

    // MARK: advanced

    /// What the model chip doesn't cover. Model, effort, permissions and account live only in the model chip.
    @ViewBuilder var advancedTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            if session.provider == .antigravity {
                editor("Extra instructions", $draft.appendSystemPrompt, "Appended to Antigravity's system prompt when the chat starts")
            } else if session.provider == .claude {
                editor("Extra instructions", $draft.appendSystemPrompt, "Appended to the system prompt")
                field("Extra folders", $draft.addDirs, "Comma separated paths")
                field("MCP config file", $draft.mcpConfig, "A JSON file's path or inline JSON")
                DisclosureGroup("Tool rules and custom subagents") {
                    VStack(alignment: .leading, spacing: 12) {
                        field("Allowed tools", $draft.allowedTools, "Comma separated, e.g. Bash(git *),Read")
                        field("Turned off tools", $draft.disallowedTools, "Comma separated (Overview › tools sets these)")
                        editor("Custom subagents (JSON)", $draft.agentsJSON, #"{"reviewer": {"description": "…", "prompt": "…", "tools": ["Read"], "model": "sonnet"}}"#, mono: true)
                    }
                    .padding(.top, 8)
                }
                .font(.caption.weight(.semibold))
            } else {
                editor("Developer instructions", $draft.appendSystemPrompt, "Sent when the thread starts")
                picker("Sandbox", $draft.sandbox, ["read-only", "workspace-write", "danger-full-access"])
            }
            HStack {
                Button("Revert") { draft = session.config }.disabled(draft == session.config)
                Spacer()
                applyButton
            }
            Text("Applying restarts the agent and continues the same conversation.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    var applyButton: some View {
        Button("Apply") {
            session.config = draft
            sessions.save()
            Task { await sessions.restart(session) }
        }
        .buttonStyle(InkButtonStyle(height: 24))
        .disabled(draft == session.config || session.state.busy)
    }

    func field(_ label: String, _ value: Binding<String>, _ hint: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption.weight(.semibold))
            TextField(hint, text: value).textFieldStyle(.roundedBorder).font(.caption)
        }
    }

    func picker(_ label: String, _ value: Binding<String>, _ options: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption.weight(.semibold))
            Picker("", selection: value) { ForEach(options, id: \.self) { Text($0).tag($0) } }.labelsHidden()
        }
    }

    func editor(_ label: String, _ value: Binding<String>, _ hint: String, mono: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption.weight(.semibold))
            TextEditor(text: value)
                .font(mono ? .caption.monospaced() : .caption)
                .frame(height: 80)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
            Text(hint).font(.caption2).foregroundStyle(Theme.text3)
        }
    }

    // MARK: info

    @ViewBuilder var infoTab: some View {
        let accounts = AppModel.shared.accounts
        VStack(alignment: .leading, spacing: 8) {
            Detail(label: "Agent", value: session.provider.name + (session.info?.version.map { " \($0)" } ?? ""))
            Detail(label: "Account", value: accounts.account(session.accountId).map { "\($0.name) · \($0.subtitle)" } ?? "Auto")
            Detail(label: "Model", value: session.info?.model ?? "Default")
            Detail(label: "Folder", value: Paths.tilde(session.cwd))
            Detail(label: session.provider == .codex ? "Thread id" : "Session id", value: session.engineId ?? "Starts with the first message")
            Detail(label: "Kind", value: session.kind.title)
            if let v = session.appVersion { Detail(label: "Made on", value: "\(AppInfo.name) " + v) }
            let builds = AppInfo.turnBuilds(session.items)
            if !builds.isEmpty { Detail(label: "Turns ran on", value: builds.joined(separator: ", ")) }
            if let p = session.parentId, let parent = sessions.session(p) { Detail(label: "Parent", value: parent.title) }
            if let note = session.routeNote { Detail(label: "Routing", value: note) }
            if session.tokens > 0 { Detail(label: "Tokens", value: "\(session.tokens)") }
            if session.cost > 0 { Detail(label: "API cost", value: String(format: "$%.3f (not billed on subscriptions)", session.cost)) }
        }
        if session.provider == .claude, let sid = session.engineId, let a = accounts.account(session.accountId), a.host == nil {
            Button("Show Transcript in Finder") {
                let projects = URL(fileURLWithPath: a.home).appendingPathComponent("projects")
                let dirs = (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
                if let f = dirs.map({ $0.appendingPathComponent(sid + ".jsonl") }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                    NSWorkspace.shared.activateFileViewerSelecting([f])
                }
            }
            .controlSize(.small)
        }
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel(text: "Command line")
            CodeBlock(text: commandLine, maxHeight: 120)
        }
    }

    var commandLine: String {
        let c = session.config
        if session.provider == .claude {
            var parts = ["claude -p --input-format stream-json --output-format stream-json --verbose --include-partial-messages --permission-prompt-tool stdio"]
            if let id = session.engineId { parts.append("--resume \(id)") }
            if !c.model.isEmpty { parts.append("--model \(c.model)") }
            if !c.effort.isEmpty { parts.append("--effort \(c.effort)") }
            if c.permissionMode != "default" { parts.append("--permission-mode \(c.permissionMode)") }
            if !c.disallowedTools.isEmpty { parts.append("--disallowedTools \(c.disallowedTools)") }
            return parts.joined(separator: " \\\n  ")
        }
        if session.provider == .antigravity {
            return "agy acp\n# session/\(session.engineId == nil ? "new" : "resume") {cwd}\(c.model.isEmpty ? "" : "\n# model: \(c.model)")\n# mode: \(AntigravityEngine.agyMode(c.permissionMode))"
        }
        return "codex app-server --listen stdio://\n# thread/start {cwd, approvalPolicy: \(c.approval), sandbox: \(c.sandbox)\(c.model.isEmpty ? "" : ", model: \(c.model)")}"
    }
}
