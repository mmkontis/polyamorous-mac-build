import SwiftUI
import AppKit

struct MCPPlace: Hashable {
    var label: String       // "Claude · Main", "Codex · Main", "Claude desktop", "Project · HumanlikeAI", "Plugin · x"
    var kind: String        // claude, codex, desktop, project, plugin, other
    var file: String        // the config file it is set in
}

struct MCPServer: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var transport: String   // stdio, http, sse
    var summary: String     // what runs, with anything secret-looking left out
    var envNames: [String]  // names only, never values
    var places: [MCPPlace]
}

/// Every MCP server configured on this Mac, grouped by name, with where each one is set up.
@MainActor
final class MCPStore: ObservableObject {
    @Published var servers: [MCPServer] = []
    @Published var loading = false

    func refresh() async {
        loading = true
        var claude: [(String, String)] = []
        var codex: [(String, String)] = []
        for a in AppModel.shared.accounts.accounts where a.host == nil {
            if a.provider == .claude {
                claude.append(("Claude · \(a.label)", a.isDefaultHome ? Paths.home + "/.claude.json" : a.home + "/.claude.json"))
            } else {
                codex.append(("Codex · \(a.label)", a.home + "/config.toml"))
            }
        }
        let project = AppModel.shared.defaultFolder
        let found = await Task.detached(priority: .userInitiated) { Self.scan(claude: claude, codex: codex, project: project) }.value
        servers = found
        loading = false
    }

    nonisolated static func scan(claude: [(String, String)], codex: [(String, String)], project: String) -> [MCPServer] {
        var byName: [String: MCPServer] = [:]
        func add(_ name: String, _ cfg: JSON, _ place: MCPPlace) {
            var s = byName[name] ?? describe(name, cfg)
            if !s.places.contains(where: { $0.label == place.label }) { s.places.append(place) }
            byName[name] = s
        }
        func addJSONServers(_ dict: JSON?, _ place: MCPPlace) {
            for (name, v) in dict ?? [:] { if let cfg = v as? JSON { add(name, cfg, place) } }
        }
        // Claude Code profiles: user scope, and local scope per project.
        for (label, file) in claude {
            guard let j = JSONText.read(file) else { continue }
            addJSONServers(j.d("mcpServers"), MCPPlace(label: label, kind: "claude", file: file))
            for (path, v) in j.d("projects") ?? [:] {
                guard let p = v as? JSON, let servers = p.d("mcpServers"), !servers.isEmpty else { continue }
                addJSONServers(servers, MCPPlace(label: "\(label) · \((path as NSString).lastPathComponent)", kind: "project", file: file))
            }
        }
        // Project scope.
        let pj = project + "/.mcp.json"
        addJSONServers(JSONText.read(pj)?.d("mcpServers"), MCPPlace(label: "Project · \((project as NSString).lastPathComponent)", kind: "project", file: pj))
        // Codex homes.
        for (label, file) in codex {
            guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { continue }
            for (name, cfg) in codexServers(text) { add(name, cfg, MCPPlace(label: label, kind: "codex", file: file)) }
        }
        // Claude desktop apps, Cursor, Gemini CLI.
        let support = Paths.home + "/Library/Application Support"
        for dir in ((try? FileManager.default.contentsOfDirectory(atPath: support)) ?? []).sorted() where dir.hasPrefix("Claude") {
            let f = "\(support)/\(dir)/claude_desktop_config.json"
            let label = dir == "Claude" ? "Claude desktop" : "Claude desktop · \(dir.replacingOccurrences(of: "Claude ", with: "").replacingOccurrences(of: "Claude-", with: ""))"
            addJSONServers(JSONText.read(f)?.d("mcpServers"), MCPPlace(label: label, kind: "desktop", file: f))
        }
        let cursor = Paths.home + "/.cursor/mcp.json"
        addJSONServers(JSONText.read(cursor)?.d("mcpServers"), MCPPlace(label: "Cursor", kind: "other", file: cursor))
        let gemini = Paths.home + "/.gemini/settings.json"
        addJSONServers(JSONText.read(gemini)?.d("mcpServers"), MCPPlace(label: "Gemini CLI", kind: "other", file: gemini))
        // Plugins: <plugins>/**/.mcp.json, a few levels deep.
        let plugins = Paths.home + "/.claude/plugins"
        if let e = FileManager.default.enumerator(at: URL(fileURLWithPath: plugins), includingPropertiesForKeys: nil) {
            for case let u as URL in e {
                if e.level > 6 { e.skipDescendants(); continue }
                guard u.lastPathComponent == ".mcp.json", let j = JSONText.read(u.path) else { continue }
                let plugin = u.deletingLastPathComponent().lastPathComponent
                let servers = j.d("mcpServers") ?? j
                addJSONServers(servers, MCPPlace(label: "Plugin · \(plugin)", kind: "plugin", file: u.path))
            }
        }
        return byName.values.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    /// `[mcp_servers.<name>]` tables in a Codex config.toml. Sub-tables such as `.env` belong to their server.
    nonisolated static func codexServers(_ text: String) -> [(String, JSON)] {
        var out: [(String, JSON)] = []
        var current: String?
        var cfg: JSON = [:]
        var envNames: [String] = []
        var inEnv = false
        func flush() {
            if let c = current {
                if !envNames.isEmpty { cfg["env"] = Dictionary(uniqueKeysWithValues: envNames.map { ($0, "") }) }
                out.append((c, cfg))
            }
        }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmed
            if line.hasPrefix("[") {
                let header = line.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
                guard header.hasPrefix("mcp_servers.") else { flush(); current = nil; cfg = [:]; envNames = []; inEnv = false; continue }
                let rest = String(header.dropFirst("mcp_servers.".count))
                let name: String
                var sub = ""
                if rest.hasPrefix("\""), let end = rest.dropFirst().firstIndex(of: "\"") {
                    name = String(rest[rest.index(after: rest.startIndex)..<end])
                    sub = String(rest[rest.index(after: end)...]).trimmingCharacters(in: CharacterSet(charactersIn: "."))
                } else {
                    let parts = rest.split(separator: ".", maxSplits: 1).map(String.init)
                    name = parts[0]
                    sub = parts.count > 1 ? parts[1] : ""
                }
                if name != current { flush(); current = name; cfg = [:]; envNames = [] }
                inEnv = sub == "env"
                continue
            }
            guard current != nil, let eq = line.firstIndex(of: "="), !line.hasPrefix("#") else { continue }
            let key = String(line[..<eq]).trimmed
            let value = String(line[line.index(after: eq)...]).trimmed
            if inEnv { envNames.append(key); continue }
            switch key {
            case "command", "url":
                cfg[key] = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            case "args":
                let items = value.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).split(separator: ",")
                    .map { $0.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
                cfg["args"] = items
            case "env":
                // Inline table: env = { A = "...", B = "..." } -> names only.
                let names = value.split(separator: ",").compactMap { $0.split(separator: "=").first.map { $0.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "{ \"")) } }
                envNames += names.filter { !$0.isEmpty }
            default:
                break
            }
        }
        flush()
        return out
    }

    nonisolated static func describe(_ name: String, _ cfg: JSON) -> MCPServer {
        let envNames = (Array((cfg.d("env") ?? [:]).keys) + Array((cfg.d("headers") ?? [:]).keys)).sorted()
        if let url = cfg.s("url") ?? cfg.s("serverUrl") ?? cfg.s("httpUrl"), let u = URL(string: url) {
            let type = cfg.s("type") ?? (url.contains("/sse") ? "sse" : "http")
            let safe = "\(u.scheme ?? "https")://\(u.host ?? "")\(u.path)"
            return MCPServer(name: name, transport: type, summary: safe, envNames: envNames, places: [])
        }
        let command = (cfg.s("command") ?? "")
        var summary = (command as NSString).lastPathComponent
        let args = (cfg.a("args") as? [String]) ?? []
        if let pkg = args.first(where: looksLikePackage) {
            summary += " " + (pkg.hasPrefix("/") ? Paths.tilde(pkg) : pkg)
        }
        return MCPServer(name: name, transport: "stdio", summary: summary.trimmed, envNames: envNames, places: [])
    }

    /// A package or script path is safe to show; tokens, keys and flags are not.
    nonisolated static func looksLikePackage(_ s: String) -> Bool {
        if s.hasPrefix("-") || s.count > 120 { return false }
        let lower = s.lowercased()
        if lower.contains("key") || lower.contains("token") || lower.contains("secret") || lower.hasPrefix("sk-") || lower.hasPrefix("ghp_") { return false }
        return s.contains("@") || s.contains("/") || s.hasSuffix(".js") || s.hasSuffix(".mjs") || s.hasSuffix(".py")
    }
}

/// The MCPs tab of Skills & MCPs (Library.swift). Test opens a chat in the side panel that tries the server.
struct MCPList: View {
    @EnvironmentObject var mcps: MCPStore
    @EnvironmentObject var sessions: SessionStore
    @State private var query = ""
    @State private var filter = "all"

    var shown: [MCPServer] {
        mcps.servers.filter { s in
            (filter == "all" || s.places.contains { $0.kind == filter })
                && (query.isEmpty || s.name.localizedCaseInsensitiveContains(query) || s.summary.localizedCaseInsensitiveContains(query))
        }
    }

    /// Live status reported by running sessions (Claude's system/init, Codex's mcpServerStatus/list).
    var live: [String: String] {
        var out: [String: String] = [:]
        for s in sessions.sessions { for (k, v) in s.info?.mcp ?? [:] where !v.isEmpty { out[k] = v } }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                SearchField(text: $query, prompt: "Search MCP servers")
                FilterChips(selection: $filter, options: [("all", "All"), ("claude", "Claude"), ("codex", "Codex"), ("desktop", "Desktop"), ("project", "Project"), ("plugin", "Plugins")])
            }
            if mcps.loading && mcps.servers.isEmpty { ProgressView().frame(maxWidth: .infinity) }
            VStack(spacing: 0) {
                let status = live
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, s in
                    MCPRow(server: s, status: status[s.name])
                    if i < shown.count - 1 { Divider().padding(.leading, 14) }
                }
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            if shown.isEmpty && !mcps.loading {
                Text("No MCP servers match.").foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
        }
        .task { if mcps.servers.isEmpty { await mcps.refresh() } }
    }
}

struct MCPRow: View {
    let server: MCPServer
    let status: String?
    @State private var hover = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: server.transport == "stdio" ? "puzzlepiece.extension" : "network")
                .font(.callout).foregroundStyle(.secondary).frame(width: 18).padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(server.name).font(.callout.weight(.semibold))
                    // The status only when it isn't connected.
                    if let status, color(status) != .green {
                        Text(status).font(.caption).foregroundStyle(color(status) == .red ? Color.red : Color.secondary)
                            .help("Reported by a running chat")
                    }
                }
                if !server.summary.isEmpty {
                    Text(server.summary).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Text(PlaceSummary.text(server.places.map { ($0.kind, $0.label) }))
                    .font(.caption).foregroundStyle(Theme.text3).lineLimit(1)
                    .help(server.places.map { "\($0.label): \(Paths.tilde($0.file))" }.joined(separator: "\n"))
            }
            Spacer()
            MCPTestButton(server: server).opacity(hover ? 1 : 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .help(server.envNames.isEmpty ? server.summary : "\(server.summary)\nEnvironment: \(server.envNames.joined(separator: ", ")) (values hidden)")
        .contextMenu {
            ForEach(server.places, id: \.self) { p in
                Button("Show \(p.label) config") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p.file)]) }
            }
            Divider()
            Button("Copy Name") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(server.name, forType: .string) }
        }
    }

    func color(_ status: String) -> Color {
        let l = status.lowercased()
        if l.contains("connect") || l.contains("ready") || l == "ok" { return .green }
        if l.contains("fail") || l.contains("error") { return .red }
        return .orange
    }

    func color(kind: String) -> Color {
        switch kind {
        case "claude": return Theme.claude
        case "codex": return Theme.codex
        case "desktop": return .blue
        case "plugin": return .purple
        case "project": return .orange
        default: return .secondary
        }
    }
}
