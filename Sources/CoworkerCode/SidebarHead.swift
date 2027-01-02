import AppKit
import SwiftUI

// The Chats list's head and first row, as in Codex (Minas, 11 Dec 2026: "do a", docs/sidebar-codex A). The project
// shown alone, or Chats, in large type with ⌄: a click switches project, a right-click is the project's own menu (it
// has no header of its own while it shows alone). Sort and search sit at the right. New session is the list's first
// row, above the Assistant.

struct ChatsHead: View {
    let focus: Workspace?
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var workspaces: WorkspaceStore
    @ObservedObject private var jobStore = AppModel.shared.jobs
    @ObservedObject private var order = SidebarOrder.shared
    @State private var hovering = false
    @State private var editing = false
    @State private var switching = false

    var body: some View {
        HStack(spacing: 4) {
            HStack(spacing: 6) {
                // The projects are hidden: its logo is here.
                if let focus, !model.showRail { ProjectIconTile(workspace: focus, side: 24).padding(.trailing, 2) }
                Text(focus?.name ?? "All chats")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Theme.text1)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(hovering ? Theme.text1 : Theme.text2)
                    .padding(.top, 3)
            }
            .contentShape(Rectangle())
            // A panel with every project's icon, a search field and unread counts (A/B vote, 12 Dec 2026).
            .onTapGesture { switching = true }
            .popover(isPresented: $switching, arrowEdge: .bottom) { ProjectSwitcher(focus: focus) { switching = false }.modifier(AsWindow()) }
            .onHover { hovering = $0 }
            .help(focus == nil ? "Show one project" : "Switch project, or show every project. Right-click for this project's menu")
            .rightClickMenu { projectMenu ?? switcher }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { switching = true }
            if let focus { ProjectCloudPill(project: focus).padding(.leading, 4) }
            Spacer(minLength: 6)
            // The project's recurring jobs, which the project header showed.
            if let focus { JobsClock(workspace: focus, jobs: jobStore) }
            let sort = SidebarSort.current
            PanelIconMenu(symbol: "line.3.horizontal.decrease", size: 14,
                          help: "Sorted by \(sort.title)" + (model.hideSubSessions ? ", main chats only" : "")) {
                Picker("Sort By", selection: Binding(get: { SidebarSort.current }, set: { m in withAnimation(.snappy(duration: 0.2)) { order.setMode(m) } })) {
                    ForEach(SidebarSort.allCases) { m in Text(m.title).tag(m) }
                }
                .pickerStyle(.inline)
                Divider()
                Toggle("Main Chats Only", isOn: Binding(get: { model.hideSubSessions },
                                                           set: { on in withAnimation(.snappy(duration: 0.2)) { model.foldAll(on) } }))
                if sort == .custom {
                    Divider()
                    Text("Drag a chat or sub-chat to move it")
                }
            }
            PanelIconButton(symbol: "magnifyingglass", size: 14, help: "Search chats, projects and pages (⌘K)") { model.showSearch = true }
        }
        .frame(height: 36)
        .padding(.leading, 18).padding(.trailing, 10)
        .padding(.bottom, 4)
        .sheet(isPresented: $editing) {
            if let focus { WorkspaceEditor(workspace: focus).modifier(AsWindow()) }
        }
    }

    /// Every project to switch to, the one shown ticked.
    var switcher: [MenuEntry] {
        let m = model
        var e: [MenuEntry] = [
            .item("All Chats", focus == nil ? "checkmark" : "square.stack") {
                m.projectFocus = nil
                m.railPage = .chats
            },
        ]
        let live = workspaces.workspaces.filter { !$0.isAssistant && !$0.isArchived }
        if !live.isEmpty { e.append(.divider) }
        for w in live {
            e.append(.item(w.name, focus?.id == w.id ? "checkmark" : (w.symbol ?? "folder")) {
                if m.projectFocus != w.id || m.railPage != .chats { RailProjects.pick(w, model: m) }
            })
        }
        return e
    }

    /// The project shown alone: its own drop-down (new session, color, website, name and the rest).
    var projectMenu: [MenuEntry]? {
        guard let focus else { return nil }
        return WorkspaceHeader.entries(for: focus, store: workspaces, model: model) { editing = true }
    }
}

/// The list's first row, as Codex's New chat: a new chat in the project shown, else in the current workspace (⌘N), and under
/// the pointer a new employee at its right. Right-click for one of the CLIs by name.
struct NewSessionRow: View {
    let focus: Workspace?
    @State private var hovering = false
    @State private var starting = false
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var workspaces: WorkspaceStore

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "square.and.pencil").font(.system(size: 15)).frame(width: 22, height: 20).foregroundStyle(Color.secondary).padding(.trailing, 10)
            Text("New chat").fixedSize()
            Spacer(minLength: 2)
            if hovering { HireButton(project: focus) }
        }
            .sidebarAction { model.newSession(workspace: focus) }
            .onHover { hovering = $0 }
            .help("A new chat in \(focus?.name ?? workspaces.current?.name ?? "the default folder") (⌘N). Right-click for one of the CLIs")
            .rightClickMenu { NewChatMenu.entries(focus) { starting = true } }
            .modifier(StartsOn(open: $starting))
    }
}

/// A project shown alone with no chats yet: three ways to start, each a new session there that starts working at once
/// (A/B vote, 12 Dec 2026: "Empty project" B).
struct StarterRows: View {
    let workspace: Workspace
    @EnvironmentObject var model: AppModel

    static let starters: [(symbol: String, title: String, prompt: String)] = [
        ("text.magnifyingglass", "Explain this repo", "Explain this repository: what it does, how it is laid out, and how to run it."),
        ("ladybug", "Find bugs", "Look through this repository for bugs and risky code. List the most important ones with file and line, and how to fix each."),
        ("checkmark.seal", "Write tests", "Find the most important code here that has no tests, write tests for it, and run them."),
    ]

    var body: some View {
        Text("Start with").font(.caption).foregroundStyle(Theme.text3).selectionDisabled()
        ForEach(Self.starters, id: \.title) { s in
            NavRow(title: s.title, symbol: s.symbol) { EmptyView() }
                .sidebarAction { start(s.title, s.prompt) }
                .help(s.prompt)
        }
    }

    func start(_ title: String, _ prompt: String) { Self.start(title, prompt, in: workspace) }

    static func start(_ title: String, _ prompt: String, in workspace: Workspace) {
        let model = AppModel.shared
        model.newSession(workspace: workspace)
        guard let s = model.selectedSession else { return }
        s.title = title
        Task { await model.sessions.send(s, prompt) }
    }
}

/// The head's ⌄: every project with its icon, what is unread or working in it, and a search field that has the keys
/// at once (Return opens the first match).
struct ProjectSwitcher: View {
    let focus: Workspace?
    /// In the slim list's head it holds the sort too (SlimSort).
    var slim = false
    var close: () -> Void
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var workspaces: WorkspaceStore
    @EnvironmentObject var sessions: SessionStore
    @ObservedObject private var needs = NeedsYouIndex.shared
    @State private var query = ""
    @State private var hovered: UUID?
    @FocusState private var typing: Bool
    /// Room for the four words of SlimSort in one line.
    static let slimWidth: CGFloat = 314
    /// A project's logo beside its name.
    private var tile: CGFloat { slim && RailProjects.tiles ? 22 : 18 }

    var body: some View {
        let live = workspaces.workspaces.filter { !$0.isAssistant && !$0.isArchived }
        let q = query.trimmingCharacters(in: .whitespaces)
        let shown = q.isEmpty ? live : live.filter { $0.name.localizedCaseInsensitiveContains(q) }
        let counts = RailProjects.counts(live, sessions: sessions.sessions, workspaces: workspaces), asks = RailProjects.asking(needs.items, workspaces)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.tertiary)
                TextField("Find a project", text: $query, prompt: Text(""))
                    .textFieldStyle(.plain).hint("Find a project", query.isEmpty, .body)
                    .focused($typing)
                    .onSubmit { if let w = shown.first { pick(w) } }
            }
            .padding(.horizontal, 8).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
            .padding(.bottom, 4)
            if q.isEmpty {
                line(id: nil, selected: focus == nil, action: { close(); model.projectFocus = nil; model.railPage = .chats }) {
                    Image(systemName: slim ? NavItem.chats.sign : "square.stack").font(.system(size: slim ? 13 : 11)).foregroundStyle(slim ? Theme.text2 : Theme.text1).frame(width: tile, height: 18)
                    Text("All chats")
                    if slim { Spacer(minLength: 6) }
                }
            }
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(shown) { w in
                        let c = counts[w.id]
                        line(id: w.id, selected: focus?.id == w.id, action: { pick(w) }) {
                            if slim { ProjectGlyph(workspace: w, size: 18, ink: hovered == w.id || focus?.id == w.id, tile: tile) } else { ProjectIconTile(workspace: w, side: tile) }
                            Text(w.name).lineLimit(1)
                            Spacer(minLength: 6)
                            // One that waits for you is not at work, whatever its other chats do: orange, as on its logo.
                            if asks.contains(w.id) { RailDot(color: Theme.needsYou, size: 6).accessibilityLabel("Needs you") }
                            else if let c, c.working > 0 { WorkingDot() }
                            if let c, c.unread > 0 {
                                Text("\(c.unread)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                Circle().fill(Theme.accent).frame(width: 6, height: 6)
                            }
                        }
                    }
                    if shown.isEmpty {
                        Text("No project called “\(q)”").font(.callout).foregroundStyle(Theme.text3).padding(8)
                    }
                }
            }
            .frame(maxHeight: 362)      // twelve rows and a half: the cut one says that more follow
            if slim, q.isEmpty { SlimSort() }
        }
        .padding(8)
        .frame(width: slim ? Self.slimWidth : 270)
        .onAppear { typing = true }
    }

    @ViewBuilder func line<Content: View>(id: UUID?, selected: Bool, action: @escaping () -> Void, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) {
            content()
            if selected { Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary) }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 6).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovered == id && id != nil ? Theme.hover : Color.clear))
        .contentShape(Rectangle())
        .onHover { hovered = $0 ? id : (hovered == id ? nil : hovered) }
        .onTapGesture(perform: action)
    }

    func pick(_ w: Workspace) {
        close()
        if model.projectFocus != w.id || model.railPage != .chats { RailProjects.pick(w, model: model) }
    }
}
