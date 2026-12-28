import SwiftUI
import AppKit

struct SkillPlace: Hashable {
    var label: String       // "Shared", "Claude · Red", "Codex · Main", "Plugin · name", "Project"
    var kind: String        // shared, claude, codex, plugin, project
    var path: String        // the SKILL.md
}

struct SkillInfo: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var description: String
    var places: [SkillPlace]
}

/// Every skill on this Mac, grouped by name, with where each copy lives.
@MainActor
final class SkillStore: ObservableObject {
    @Published var skills: [SkillInfo] = []
    @Published var loading = false

    func refresh() async {
        loading = true
        var roots: [(String, String, String)] = [("Shared", "shared", Paths.home + "/.agents/skills")]
        for a in AppModel.shared.accounts.accounts where a.host == nil {
            roots.append(("\(a.provider.short) · \(a.name)", a.provider.rawValue, a.home + "/skills"))
        }
        let project = AppModel.shared.defaultFolder
        roots.append(("Project", "project", project + "/.claude/skills"))
        roots.append(("Project", "project", project + "/.agents/skills"))
        let list = roots
        let found = await Task.detached(priority: .userInitiated) { Self.scan(list) }.value
        skills = found
        loading = false
    }

    nonisolated static func scan(_ roots: [(String, String, String)]) -> [SkillInfo] {
        let fm = FileManager.default
        var byName: [String: SkillInfo] = [:]
        var seenFiles = Set<String>()
        func add(_ file: String, _ label: String, _ kind: String) {
            let real = (file as NSString).resolvingSymlinksInPath
            let key = label + "|" + real
            guard !seenFiles.contains(key), let text = try? String(contentsOfFile: file, encoding: .utf8) else { return }
            seenFiles.insert(key)
            let (n, d) = frontmatter(text)
            let name = n ?? ((file as NSString).deletingLastPathComponent as NSString).lastPathComponent
            var info = byName[name] ?? SkillInfo(name: name, description: d ?? "", places: [])
            if info.description.isEmpty, let d { info.description = d }
            if !info.places.contains(where: { $0.label == label }) { info.places.append(SkillPlace(label: label, kind: kind, path: file)) }
            byName[name] = info
        }
        for (label, kind, dir) in roots {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where !item.hasPrefix(".") {
                let f = dir + "/" + item + "/SKILL.md"
                if fm.fileExists(atPath: f) { add(f, label, kind) }
            }
        }
        // Plugin skills: <plugins>/**/skills/<name>/SKILL.md, a few levels deep.
        let plugins = Paths.home + "/.claude/plugins"
        if let e = fm.enumerator(at: URL(fileURLWithPath: plugins), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for case let u as URL in e {
                if e.level > 7 { e.skipDescendants(); continue }
                guard u.lastPathComponent == "SKILL.md", u.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "skills" else { continue }
                let comps = u.pathComponents
                let plugin = comps.firstIndex(of: "skills").flatMap { $0 > 0 ? comps[$0 - 1] : nil } ?? "plugin"
                add(u.path, "Plugin · \(plugin)", "plugin")
            }
        }
        return byName.values.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    nonisolated static func frontmatter(_ text: String) -> (String?, String?) {
        let lines = text.components(separatedBy: "\n")
        guard lines.first?.trimmed == "---" else { return (nil, nil) }
        var name: String?, desc: String?
        var i = 1
        while i < lines.count, lines[i].trimmed != "---" {
            let l = lines[i]
            func value(_ key: String) -> String? {
                guard l.hasPrefix(key + ":") else { return nil }
                var v = String(l.dropFirst(key.count + 1)).trimmed
                if v == ">" || v == "|" || v == ">-" || v == "|-" {
                    var parts: [String] = []
                    var j = i + 1
                    while j < lines.count, lines[j].hasPrefix(" ") || lines[j].hasPrefix("\t") { parts.append(lines[j].trimmed); j += 1 }
                    v = parts.joined(separator: " ")
                }
                return v.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            }
            if name == nil, let v = value("name") { name = v }
            if desc == nil, let v = value("description") { desc = v }
            i += 1
        }
        return (name, desc)
    }
}

/// The Skills tab of Skills & MCPs (Library.swift).
struct SkillsList: View {
    @EnvironmentObject var skills: SkillStore
    @State private var query = ""
    @State private var filter = "all"

    var shown: [SkillInfo] {
        skills.skills.filter { s in
            (filter == "all" || s.places.contains { $0.kind == filter })
                && (query.isEmpty || s.name.localizedCaseInsensitiveContains(query) || s.description.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                SearchField(text: $query, prompt: "Search skills")
                FilterChips(selection: $filter, options: [("all", "All"), ("shared", "Shared"), ("claude", "Claude"), ("codex", "Codex"), ("plugin", "Plugins")])
            }
            if skills.loading && skills.skills.isEmpty { ProgressView().frame(maxWidth: .infinity) }
            VStack(spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, s in
                    SkillRow(skill: s)
                    if i < shown.count - 1 { Divider().padding(.leading, 14) }
                }
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            if shown.isEmpty && !skills.loading {
                Text("No skills match.").foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
        }
        .task { if skills.skills.isEmpty { await skills.refresh() } }
    }
}

struct SkillRow: View {
    let skill: SkillInfo
    @State private var hover = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "sparkles").font(.callout).foregroundStyle(.secondary).frame(width: 18).padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(skill.name).font(.callout.weight(.semibold))
                if !skill.description.isEmpty {
                    Text(skill.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(PlaceSummary.text(skill.places.map { ($0.kind, $0.label) }))
                    .font(.caption).foregroundStyle(Theme.text3).lineLimit(1)
                    .help(skill.places.map { "\($0.label): \(Paths.tilde($0.path))" }.joined(separator: "\n"))
            }
            Spacer()
            if hover {
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: skill.places[0].path)]) } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless).help("Show in Finder")
                Button("View") { AppModel.shared.viewSkill(skill.name) }
                    .buttonStyle(QuietButton())
                    .help("Read this skill in the side panel")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { AppModel.shared.viewSkill(skill.name) }
        .help(skill.description)
        .contextMenu {
            ForEach(skill.places, id: \.self) { p in
                Button("Open \(p.label) copy") { NSWorkspace.shared.open(URL(fileURLWithPath: p.path)) }
            }
            Divider()
            Button("Copy Name") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(skill.name, forType: .string) }
        }
    }

    func color(_ kind: String) -> Color {
        switch kind {
        case "claude": return Theme.claude
        case "codex": return Theme.codex
        case "plugin": return .purple
        case "project": return .orange
        default: return .secondary
        }
    }
}

/// Where a skill or MCP server is set up, as one gray sentence: "Claude on 10 accounts, Codex, Plugin context7".
enum PlaceSummary {
    static func text(_ places: [(kind: String, label: String)]) -> String {
        let names = ["claude": "Claude", "codex": "Codex", "antigravity": "Antigravity", "desktop": "Claude desktop",
                     "shared": "Shared", "project": "Project", "plugin": "Plugin"]
        var order: [String] = []
        var groups: [String: [String]] = [:]
        for p in places {
            if groups[p.kind] == nil { order.append(p.kind) }
            groups[p.kind, default: []].append(p.label)
        }
        return order.map { k -> String in
            let labels = groups[k]!
            switch k {
            case "claude", "codex", "antigravity":
                return labels.count == 1 ? names[k]! : "\(names[k]!) on \(labels.count) accounts"
            case "plugin":
                let ps = labels.map { $0.replacingOccurrences(of: "Plugin · ", with: "") }
                return "Plugin " + ps.joined(separator: ", ")
            default:
                if let n = names[k] { return labels.count == 1 ? n : "\(n) (\(labels.count))" }
                return labels.joined(separator: ", ")
            }
        }
        .joined(separator: ", ")
    }
}
