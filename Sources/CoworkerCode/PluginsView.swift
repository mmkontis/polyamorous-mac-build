import SwiftUI
import AppKit

/// The Plugins tab of Skills & MCPs (Library.swift): each marketplace as a section of plugin rows, with Install,
/// Update and Remove for every signed-in Claude and Codex account at once (Plugins.swift).
struct PluginsList: View {
    @EnvironmentObject var store: PluginStore
    @State private var query = ""
    @State private var filter = "all"
    @State private var adding = false

    func shown(_ m: Marketplace) -> [PluginEntry] {
        m.plugins.filter { p in
            let st = store.status(p, in: m)
            let pass: Bool
            switch filter {
            case "installed": pass = st != .notInstalled
            case "updates": if case .update = st { pass = true } else { pass = false }
            default: pass = true
            }
            return pass && (query.isEmpty || p.name.localizedCaseInsensitiveContains(query) || p.description.localizedCaseInsensitiveContains(query)
                            || m.name.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                SearchField(text: $query, prompt: "Search plugins")
                FilterChips(selection: $filter, options: [("all", "All"), ("installed", "Installed"), ("updates", "Updates")])
                Button { adding = true } label: { Label("Add Marketplace", systemImage: "plus") }
                    .buttonStyle(QuietButton())
                    .help("Add a marketplace from GitHub, a git URL or a folder to every account")
            }
            if let w = store.working {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(w).font(.callout).foregroundStyle(.secondary)
                }
            }
            ForEach(Array(store.errors.enumerated()), id: \.offset) { i, e in
                PluginProblem(text: e) { store.errors.remove(at: i) }
            }
            if store.loaded && store.accounts.isEmpty {
                Text("Sign in to a Claude or Codex account to add marketplaces and install plugins.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 20)
            }
            if store.loading && !store.loaded { ProgressView().frame(maxWidth: .infinity) }
            ForEach(store.marketplaces) { m in
                let list = shown(m)
                if !list.isEmpty || (query.isEmpty && filter == "all") {
                    MarketplaceSection(market: m, plugins: list)
                }
            }
            if store.loaded && !store.accounts.isEmpty && store.marketplaces.isEmpty {
                Text("No marketplaces yet. Add one to browse its plugins.").foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
            if !store.accounts.isEmpty, AppModel.shared.accounts.accounts.contains(where: { $0.provider == .antigravity }) {
                Text("Antigravity keeps its own plugins (agy plugin) and isn't changed here.")
                    .font(.caption).foregroundStyle(Theme.text3)
            }
        }
        .sheet(isPresented: $adding) { AddMarketplaceSheet() }
        .task { if !store.loaded { await store.refresh() } }
    }
}

/// A failure as one plain line on a light orange, with a close button.
struct PluginProblem: View {
    let text: String
    let close: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            Text(text).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            Button(action: close) { Image(systemName: "xmark").font(.caption) }.buttonStyle(.borderless).help("Dismiss")
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.12)))
    }
}

struct MarketplaceSection: View {
    let market: Marketplace
    let plugins: [PluginEntry]
    @EnvironmentObject var store: PluginStore
    @State private var all = false
    @State private var confirmRemove = false
    static let first = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text(market.name).font(.callout.weight(.semibold))
                if let s = market.source {
                    Text(s.display).font(.caption).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.middle)
                }
                ForEach(market.providers, id: \.self) { p in
                    Text(p.short).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.07)))
                }
                Spacer()
                if store.busy.contains(market.name) { ProgressView().controlSize(.small) }
                Button("Update") { Task { await store.updateMarketplace(market) } }
                    .buttonStyle(QuietButton()).disabled(store.busy.contains(market.name))
                    .help(market.updated.map { "Fetch its newest plugin list. Last fetched \(Dates.ago($0))." } ?? "Fetch its newest plugin list")
                Menu {
                    if let r = market.root ?? market.source.flatMap({ $0.kind == .directory ? $0.value : nil }) {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: r)]) }
                    }
                    if let s = market.source {
                        Button("Copy Source") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s.argument, forType: .string) }
                    }
                    Divider()
                    Button("Remove Marketplace…", role: .destructive) { confirmRemove = true }
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            .padding(.horizontal, 4)
            if !market.description.isEmpty {
                Text(market.description).font(.caption).foregroundStyle(.secondary).lineLimit(2).padding(.horizontal, 4)
            }
            if let p = market.problem {
                Text(p).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
            let list = all ? plugins : Array(plugins.prefix(Self.first))
            if !list.isEmpty {
                LazyVStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, p in
                        PluginRow(plugin: p, market: market)
                        if i < list.count - 1 { Divider().padding(.leading, 52) }
                    }
                }
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            } else if market.problem == nil {
                Text("No plugins listed.").font(.caption).foregroundStyle(Theme.text3).padding(.horizontal, 4)
            }
            if plugins.count > Self.first {
                Button(all ? "Show fewer" : "Show all \(plugins.count)") { all.toggle() }
                    .buttonStyle(.borderless).font(.caption).padding(.horizontal, 4)
            }
        }
        .padding(.bottom, 8)
        .confirmationDialog("Remove \(market.name) from \(market.accountIds.count == 1 ? "1 account" : "\(market.accountIds.count) accounts")?",
                            isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { Task { await store.removeMarketplace(market) } }
        } message: {
            Text("Its plugins stop being offered. Plugins already installed from it are removed by Claude Code too.")
        }
    }
}

struct PluginRow: View {
    let plugin: PluginEntry
    let market: Marketplace
    @EnvironmentObject var store: PluginStore
    @State private var open = false
    @State private var confirmRemove = false

    var status: PluginStatus { store.status(plugin, in: market) }
    var busy: Bool { store.busy.contains(plugin.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                Text(plugin.name.prefix(1).uppercased()).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text2)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.soft))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(plugin.name).font(.callout.weight(.semibold))
                        if case .update(let from, let to) = status {
                            Text("\(from) to \(to)").font(.caption).foregroundStyle(Theme.text3)
                        } else if let v = plugin.version {
                            Text(v).font(.caption).foregroundStyle(Theme.text3)
                        }
                    }
                    if !plugin.description.isEmpty {
                        Text(plugin.description).font(.caption).foregroundStyle(.secondary).lineLimit(open ? nil : 1)
                    }
                    Text(plugin.contents.summary).font(.caption).foregroundStyle(Theme.text3)
                }
                Spacer(minLength: 8)
                actions.padding(.top, 2)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.snappy(duration: 0.18)) { open.toggle() } }
            if open { detail.padding(.leading, 50).padding(.trailing, 12).padding(.bottom, 12) }
        }
        .confirmationDialog("Remove \(plugin.name) from every account?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { Task { await store.remove(plugin, in: market) } }
        }
    }

    @ViewBuilder var actions: some View {
        HStack(spacing: 6) {
            if busy {
                ProgressView().controlSize(.small)
            } else {
                switch status {
                case .notInstalled:
                    Button("Install") { Task { await store.install(plugin, in: market) } }
                        .buttonStyle(PluginPrimaryButton())
                        .help("Install on every \(market.providers.map(\.short).joined(separator: " and ")) account")
                case .partial(let n, let of):
                    Text("On \(n) of \(of)").font(.caption).foregroundStyle(.secondary)
                    Button("Install on all") { Task { await store.install(plugin, in: market) } }.buttonStyle(QuietButton())
                case .installed:
                    Label("Installed", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                        .labelStyle(InstalledLabel())
                case .update:
                    Button("Update") { Task { await store.update(plugin, in: market) } }.buttonStyle(PluginUpdateButton())
                }
                if status != .notInstalled {
                    Menu {
                        if let path = installPath ?? plugin.folder {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                        }
                        Button("Copy ID") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(plugin.id, forType: .string) }
                        Divider()
                        Button("Remove from All Accounts…", role: .destructive) { confirmRemove = true }
                    } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
            }
        }
    }

    var installPath: String? { store.accounts.lazy.compactMap { $0.installed[plugin.id]?.path }.first }

    var detail: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(plugin.contents.groups, id: \.0) { g in
                line(g.0, g.1.count > 12 ? g.1.prefix(10).joined(separator: ", ") + " and \(g.1.count - 10) more" : g.1.joined(separator: ", "))
            }
            if !plugin.source.isEmpty { line("From", plugin.source) }
            if let a = plugin.author { line("By", a) }
            Text(whereInstalled).font(.caption).foregroundStyle(Theme.text3).padding(.top, 3)
        }
        .textSelection(.enabled)
    }

    func line(_ title: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary).frame(width: 96, alignment: .leading)
            Text(text).font(.caption).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// "On all 7 accounts" or "On Red and Green. Not on H3."
    var whereInstalled: String {
        let all = PluginState.targets(market, store.accounts)
        let on = all.filter { $0.installed[plugin.id] != nil }.map(\.label)
        let off = all.filter { $0.installed[plugin.id] == nil }.map(\.label)
        if all.isEmpty { return "No signed-in account has this marketplace." }
        if off.isEmpty { return all.count == 1 ? "On \(on[0])." : "On all \(all.count) accounts." }
        if on.isEmpty { return all.count == 1 ? "Installs on \(off[0])." : "Installs on all \(all.count) accounts." }
        return "On \(on.joined(separator: ", ")). Not on \(off.joined(separator: ", "))."
    }
}

/// A checkmark in green beside a gray "Installed".
struct InstalledLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon.foregroundStyle(.green); configuration.title }
    }
}

/// Install: the one dark button in a row.
struct PluginPrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.caption.weight(.semibold))
            .foregroundStyle(Theme.canvas)
            .padding(.horizontal, 11).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(configuration.isPressed ? 0.7 : 0.85)))
            .contentShape(Rectangle())
    }
}

/// Update: ink words on a soft fill.
struct PluginUpdateButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.caption.weight(.semibold))
            .foregroundStyle(Theme.text1)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.soft.opacity(configuration.isPressed ? 0.6 : 1)))
            .contentShape(Rectangle())
    }
}

struct AddMarketplaceSheet: View {
    @EnvironmentObject var store: PluginStore
    @Environment(\.dismiss) var dismiss
    @State private var text = ""
    @State private var problem: String?
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add Marketplace").font(.headline)
            Text("A GitHub repo, a git URL or a folder that has .claude-plugin/marketplace.json. It is added to every Claude and Codex account.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("owner/repo, a git URL or a folder", text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit(add)
            Text("Examples: anthropics/claude-plugins-official, owner/repo#branch, https://gitlab.com/team/plugins.git, ~/Projects/my-plugins")
                .font(.caption).foregroundStyle(Theme.text3).fixedSize(horizontal: false, vertical: true)
            if let problem {
                Text(problem).font(.callout).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if working, let w = store.working {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(w).font(.caption).foregroundStyle(.secondary) }
            }
            HStack {
                Button("Choose Folder...") { chooseFolder() }.disabled(working)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add", action: add).keyboardShortcut(.defaultAction).disabled(working || text.trimmed.isEmpty)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 460)
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.message = "Choose a folder that has .claude-plugin/marketplace.json"
        if panel.runModal() == .OK, let url = panel.url { text = Paths.tilde(url.path) }
    }

    func add() {
        switch MarketplaceSource.parse(text) {
        case .failure(let e): problem = e.text
        case .success(let src):
            problem = nil
            working = true
            Task {
                let fails = await store.addMarketplace(src)
                working = false
                if fails.isEmpty { dismiss() } else {
                    problem = fails.joined(separator: "\n")
                    store.errors.removeAll { fails.contains($0) }
                }
            }
        }
    }
}
