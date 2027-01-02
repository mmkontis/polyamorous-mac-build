import SwiftUI
import AppKit

// The side panel: one rounded panel at the right of the window, beside any page, with tabs. A tab is a side chat
// (asked on the side of a session, or an MCP test), the built-in browser, the open session's settings, the skills on
// this Mac, or the files of the open session's folder. Each session keeps its own panel (AppModel.DockLayout).

enum DockTab: Hashable {
    case chat(UUID), browser, info, skills, files, tasks
    case terminal                       // the open chat's shell (Terminal.swift, Ctrl+`)
    case activity                       // every agent CLI's CPU, memory and work (ActivityMonitor.swift)
    case machines                       // the GPUs you reach over SSH (MachinesView.swift)
    case roadmap(UUID)                  // a project's roadmap (RoadmapView.swift)
    case artifact                       // a widget or file from a reply, moved out of the chat (AppModel.dockArtifact)
    case agent(UUID, String)            // an agent, a workflow or a command a chat started: the chat and the call (AgentPage.swift)
    case empty                          // a new tab (the + button): the shortcuts to pick what it becomes

    /// How a tab is kept in each session's saved panel layout.
    var key: String {
        switch self {
        case .chat(let id): return "chat:" + id.uuidString
        case .browser: return "browser"
        case .info: return "info"
        case .skills: return "skills"
        case .files: return "files"
        case .tasks: return "tasks"
        case .terminal: return "terminal"
        case .activity: return "activity"
        case .machines: return "machines"
        case .roadmap(let id): return "roadmap:" + id.uuidString
        case .artifact: return "artifact"
        case .agent(let id, let call): return "agent:" + id.uuidString + ":" + call
        case .empty: return "empty"
        }
    }

    init?(key: String) {
        switch key {
        case "browser": self = .browser
        case "info": self = .info
        case "skills": self = .skills
        case "files": self = .files
        case "tasks": self = .tasks
        case "terminal": self = .terminal
        case "activity": self = .activity
        case "machines": self = .machines
        case _ where key.hasPrefix("roadmap:"):
            guard let id = UUID(uuidString: String(key.dropFirst(8))) else { return nil }
            self = .roadmap(id)
        case _ where key.hasPrefix("agent:"):
            let p = key.split(separator: ":", maxSplits: 2).map(String.init)
            guard p.count == 3, let id = UUID(uuidString: p[1]) else { return nil }
            self = .agent(id, p[2])
        default:
            guard key.hasPrefix("chat:"), let id = UUID(uuidString: String(key.dropFirst(5))) else { return nil }
            self = .chat(id)
        }
    }

    var symbol: String {
        switch self {
        case .chat: return "bubble.left.and.bubble.right"
        case .browser: return "globe"
        case .info: return "slider.horizontal.3"
        case .skills: return "sparkles"
        case .files: return "folder"
        case .tasks: return "checklist"
        case .terminal: return "terminal"
        case .activity: return "gauge.with.dots.needle.33percent"
        case .machines: return "cpu"
        case .roadmap: return SlimRoadmap.sign
        case .artifact: return "rectangle.on.rectangle"
        case .agent: return "person.2"
        case .empty: return "plus.square.dashed"
        }
    }
}

struct SideDock: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var sessions: SessionStore
    @EnvironmentObject var workspaces: WorkspaceStore

    var body: some View {
        VStack(spacing: 0) {
            DockTabStrip()
            if edged { Hairline() }
            Group {
                switch model.dockTab {
                case .chat(let id):
                    if let s = sessions.session(id) {
                        DockChat(session: s).id(id)
                    } else {
                        EmptyHint(symbol: "bubble.left.and.bubble.right", title: "Chat not found", detail: "It may have been deleted.")
                    }
                case .browser:
                    BrowserPane(browsers: model.browsers).id(model.selectedSession?.id)
                case .info:
                    if let s = model.selectedSession {
                        InspectorView(session: s).id(s.id)
                    } else {
                        EmptyHint(symbol: "slider.horizontal.3", title: "No chat open", detail: "Open a chat to see its tools, prompt and settings.")
                    }
                case .skills:
                    DockSkills()
                case .files:
                    DockFiles()
                case .tasks:
                    DockTasks(workspace: workspace)
                case .terminal:
                    DockTerminal()
                case .activity:
                    ActivityPanel()
                case .machines:
                    MachinesPanel()
                case .roadmap(let id):
                    RoadmapView(project: id, inPanel: true).id(id)
                case .artifact:
                    if let ref = model.dockArtifact {
                        ArtifactFullView(ref: ref, inPanel: true).id(ref.id).transition(.identity)
                    } else {
                        EmptyHint(symbol: "rectangle.on.rectangle", title: "Nothing here", detail: "Use Show in Side Panel on a widget in a reply.")
                    }
                case .agent(let id, let call):
                    if let s = sessions.session(id) {
                        AgentPage(session: s, call: call).id(call)
                    } else {
                        EmptyHint(symbol: "person.2", title: "Chat not found", detail: "It may have been deleted.")
                    }
                case .empty, .none:
                    DockHome(workspace: workspace)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: sessions.sessions.count) {
            // A chat deleted elsewhere closes its tab.
            for t in model.dockTabs { if case .chat(let id) = t, sessions.session(id) == nil { model.closeDockTab(t) } }
            for t in model.dockTabs { if case .agent(let id, _) = t, sessions.session(id) == nil { model.closeDockTab(t) } }
        }
    }

    /// The project whose tasks show: the open chat's, else the current one.
    private var workspace: Workspace? {
        if let s = model.selectedSession { return workspaces.workspace(of: s) }
        return workspaces.current
    }

    /// What fills the panel in a color of its own, a web page, the terminal, a file, gets an edge under the tabs.
    private var edged: Bool { [.browser, .terminal, .artifact].contains(model.dockTab) }
}

extension DockTabStrip {
    /// The + drop-down (FloatingMenu): the tabs to open, each with its icon; past side chats under More.
    func plusEntries() -> [MenuEntry] {
        let m = model, store = sessions
        var e: [MenuEntry] = []
        if let s = m.selectedSession {
            e.append(.item("Ask on the Side", "bubble.left.and.bubble.right", disabled: s.engineId == nil) { _ = m.askOnSide(s) })
        }
        e.append(.item("Home", "house") { m.dockTab = nil })
        e.append(.divider)
        e.append(.item("Browser", "globe") { m.openDock(.browser) })
        e.append(.item("Files", "folder") { m.openDock(.files) })
        e.append(.item("Terminal  ⌃`", "terminal") { TerminalStore.toggle() })
        e.append(.item("Tasks", "checklist") { m.openDock(.tasks) })
        if let w = m.selectedSession.map({ m.workspaces.workspace(of: $0) }) ?? m.workspaces.current, RoadmapStore.shared.maps[w.id] != nil { e.append(.item("Roadmap", SlimRoadmap.sign) { m.openDock(.roadmap(w.id)) }) }
        e.append(.item("Activity", DockTab.activity.symbol) { m.openDock(.activity) })
        e.append(.item("Machines", DockTab.machines.symbol) { m.openDock(.machines) })
        e.append(.item("Skills", "sparkles") { m.openDock(.skills) })
        e.append(.item("Chat Settings", "slider.horizontal.3") { m.openDock(.info) })
        if let s = m.selectedSession {
            let past = Self.pastChats(s, store)
            if !past.isEmpty { e.append(.section("Side Chats", Self.entries(past, m))) }
        }
        return e
    }

    /// The side chats of a chat you have asked something in, newest first.
    @MainActor static func pastChats(_ s: AgentSession, _ store: SessionStore) -> [AgentSession] { store.sideChats(of: s).filter { $0.outline.ownAsks > 0 } }

    @MainActor static func entries(_ past: [AgentSession], _ m: AppModel) -> [MenuEntry] {
        past.prefix(10).map { c in
            .item(c.asked + " · " + Dates.ago(c.updated), "bubble.left") { m.openDock(.chat(c.id)); ComposerBus.shared.putCursor(in: c.id) }
        }
    }
}

// MARK: - A chat in the panel

struct DockChat: View {
    @ObservedObject var session: AgentSession
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var sessions: SessionStore

    var body: some View {
        let parent = sessions.session(session.parentId)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(parent.map { "On “\($0.title)”" + ($0.state.busy ? ", which keeps working" : "") } ?? subtitle)
                    .font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1)
                Spacer()
                QuietWord(title: "Open as a chat", size: 12, help: "Move it out of the panel, into the page") {
                    model.makeChat(session)
                }
            }
            .padding(.leading, 16).padding(.trailing, 9).padding(.bottom, 6)
            // The same transcript as the page (only its own rows): it follows the end while you are there and stays
            // put while you read further up (the old one jumped to the end on every word).
            TranscriptView(session: session, compact: true)
            BannerArea(session: session)
            HStack { Spacer(); ReadAloudPill(session: session) }.padding(.horizontal, 14)
            SideComposer(session: session)
        }
    }

    var subtitle: String {
        session.title.hasPrefix("Test: ") ? "MCP test · \(session.provider.name)" : session.provider.name
    }
}

// MARK: - Skills

struct DockSkills: View {
    @EnvironmentObject var skills: SkillStore
    @EnvironmentObject var model: AppModel
    @State private var query = ""

    var body: some View {
        VStack(spacing: 0) {
            if let name = model.dockSkill, let skill = skills.skills.first(where: { $0.name == name }) {
                SkillReader(skill: skill) { model.dockSkill = nil }
            } else {
                SearchField(text: $query, prompt: "Search skills").padding(.horizontal, PanelInset.edge).padding(.bottom, 8)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(skills.skills.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.description.localizedCaseInsensitiveContains(query) }) { s in
                            HoverRow { model.dockSkill = s.name } content: {
                                Text(s.name).font(.system(size: 13)).lineLimit(1).layoutPriority(1)
                                Text(s.description).font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1)
                            }
                            .help(s.description)
                        }
                    }
                    .padding(.horizontal, PanelInset.edge).padding(.bottom, 10)
                }
            }
        }
        .task { if skills.skills.isEmpty { await skills.refresh() } }
    }
}

/// One skill's SKILL.md, as text.
struct SkillReader: View {
    let skill: SkillInfo
    var back: () -> Void
    @State private var text = ""
    @State private var source = false

    /// SKILL.md without its front matter (the --- block at the top).
    static func body(of md: String) -> String {
        let t = md.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("---") else { return t }
        let rest = t.dropFirst(3)
        guard let end = rest.range(of: "\n---") else { return t }
        return String(rest[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                QuietIcon(symbol: "chevron.left", size: 12, help: "All skills", action: back)
                Text(skill.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer()
                if let p = skill.places.first {
                    QuietIcon(symbol: "folder", size: 13, help: Paths.tilde(p.path)) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p.path)]) }
                }
            }
            .padding(.leading, 8).padding(.trailing, 10).padding(.bottom, 6)
            Hairline()
            // The skill as it reads: its description, then the markdown; the front matter only under Show Source.
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if text.isEmpty {
                        Text("Reading…").foregroundStyle(Theme.text3)
                    } else {
                        if !skill.description.isEmpty {
                            Text(skill.description).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Text(PlaceSummary.text(skill.places.map { ($0.kind, $0.label) })).font(.caption).foregroundStyle(Theme.text3)
                        if source {
                            Text(text).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                        } else {
                            MarkdownText(text: MarkdownText.unwrapped(Self.body(of: text)))
                        }
                        QuietWord(title: source ? "Hide source" : "Show source", size: 12) { source.toggle() }.padding(.leading, -7)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
        }
        .task(id: skill.name) {
            let path = skill.places.first?.path ?? ""
            text = await Task.detached { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "Could not read \(Paths.tilde(path))." }.value
        }
    }
}

/// A list row with a light gray on hover; the whole row is the button.
struct HoverRow<Content: View>: View {
    var action: () -> Void
    @ViewBuilder var content: Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) { content; Spacer(minLength: 0) }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Theme.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Files

/// The open session's folder (or the current project's) as a tree; a file shows below it.
struct DockFiles: View {
    @EnvironmentObject var model: AppModel
    @State private var open: Set<String> = []
    @State private var picked: String?
    @State private var preview = ""

    var root: String { model.selectedSession?.cwd ?? model.workspaces.current?.path ?? Paths.home }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(Paths.tilde(root)).font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.head)
                Spacer()
                QuietIcon(symbol: "arrow.up.forward.square", size: 13, help: "Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: root) }
            }
            .padding(.leading, 16).padding(.trailing, 10).padding(.bottom, 4)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    FileLevel(path: root, depth: 0, open: $open, picked: $picked)
                }
                .padding(.horizontal, 10).padding(.bottom, 8)
            }
            .frame(maxHeight: picked == nil ? .infinity : 260)
            if let picked {
                Hairline()
                HStack(spacing: 2) {
                    Text((picked as NSString).lastPathComponent).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Spacer()
                    QuietWord(title: "Open", size: 12, help: "Open it in its app") { NSWorkspace.shared.open(URL(fileURLWithPath: picked)) }
                    QuietIcon(symbol: "xmark", size: 10, help: "Close") { self.picked = nil }
                }
                .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 5)
                ScrollView {
                    Text(preview).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
                .frame(maxHeight: .infinity)
            }
        }
        .onChange(of: root) { open = []; picked = nil }
        .task(id: picked) {
            guard let p = picked else { return }
            preview = await Task.detached { FilePreview.text(p) }.value
        }
    }
}

enum FilePreview {
    static let skip: Set<String> = [".git", "node_modules", ".build", ".DS_Store", "DerivedData", ".next", "__pycache__", ".venv"]

    static func children(_ path: String) -> [(name: String, path: String, dir: Bool)] {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: path)) ?? []).filter { !skip.contains($0) }
        return names.map { n -> (String, String, Bool) in
            var d: ObjCBool = false
            let p = path + "/" + n
            fm.fileExists(atPath: p, isDirectory: &d)
            return (n, p, d.boolValue)
        }
        .sorted { a, b in a.2 != b.2 ? a.2 : a.0.localizedStandardCompare(b.0) == .orderedAscending }
        .map { (name: $0.0, path: $0.1, dir: $0.2) }
    }

    /// The first 200 KB of a text file; a note for anything else.
    static func text(_ path: String) -> String {
        guard let h = FileHandle(forReadingAtPath: path) else { return "Could not open it." }
        defer { try? h.close() }
        let data = (try? h.read(upToCount: 200_000)) ?? Data()
        if data.contains(0) { return "Not a text file. Open it to see it." }
        return String(decoding: data, as: UTF8.self)
    }
}

struct FileLevel: View {
    let path: String
    let depth: Int
    @Binding var open: Set<String>
    @Binding var picked: String?

    var body: some View {
        let items = FilePreview.children(path)
        if items.isEmpty && depth == 0 {
            Text("This folder is empty.").font(.system(size: 13)).foregroundStyle(Theme.text3).padding(.horizontal, 6).padding(.vertical, 8)
        }
        ForEach(items, id: \.path) { it in
            FileRow(name: it.name, isDir: it.dir, depth: depth, expanded: open.contains(it.path), selected: picked == it.path) {
                if it.dir {
                    if open.contains(it.path) { open.remove(it.path) } else { open.insert(it.path) }
                } else {
                    picked = it.path
                }
            }
            if it.dir && open.contains(it.path) {
                FileLevel(path: it.path, depth: depth + 1, open: $open, picked: $picked)
            }
        }
    }
}

struct FileRow: View {
    let name: String
    let isDir: Bool
    let depth: Int
    let expanded: Bool
    let selected: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
                    .rotationEffect(.degrees(expanded ? 90 : 0)).frame(width: 10).opacity(isDir ? 0.6 : 0)
                Image(systemName: isDir ? "folder" : "doc").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 14)
                Text(name).font(.callout).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(depth) * 14 + 4).padding(.trailing, 6).padding(.vertical, 3.5)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(selected ? Theme.rowSelected : hovering ? Theme.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Two-finger swipes on the trackpad, only from a panel's edge (within `edge` points of it), so a swipe anywhere else
/// scrolls as usual. From the window's left edge (sidebar hidden) or the sidebar's right edge (shown), the sidebar
/// follows the fingers and springs open or closed when they lift. From the window's right edge or the side panel's
/// left edge, the side panel opens or closes. A swipe over something that scrolls sideways is left to it.
@MainActor
final class DockSwipe {
    static let shared = DockSwipe()
    private var monitor: Any?
    private var dx: CGFloat = 0
    private var dy: CGFloat = 0
    private var lastDx: CGFloat = 0
    private var mode: Mode?
    private var tracking = false
    private var done = false
    static let distance: CGFloat = 90
    static let edge: CGFloat = 24

    enum Mode { case sidebarOpen, sidebarClose, dockOpen, dockClose }

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in
            MainActor.assumeIsolated { DockSwipe.shared.handle(e) ? nil : e }
        }
        // Any click settles a sidebar left half-dragged.
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { e in
            MainActor.assumeIsolated { if AppModel.shared.sidebarDrag != nil { DockSwipe.shared.settle() } }
            return e
        }
    }
    private var clickMonitor: Any?

    /// As wide as it is drawn: a narrow one is wider while the projects are hidden (RootView).
    private var sidebarWidth: CGFloat { max(WindowTopBar.listLeast, CGFloat(UserDefaults.standard.object(forKey: "sidebarWidth") as? Double ?? RailView.panelWidth)) }
    private var dockWidth: CGFloat { CGFloat(UserDefaults.standard.object(forKey: "dockWidth") as? Double ?? 400) }

    /// Which edge the pointer is on when the fingers start, if any.
    private func edgeMode(_ e: NSEvent) -> Mode? {
        guard let w = e.window, !(w is NSPanel), let content = w.contentView else { return nil }
        let x = e.locationInWindow.x, width = content.bounds.width
        let model = AppModel.shared
        // The list panel sits right of the rail, which never moves: its edge is the rail's width further in, and
        // with the panel hidden two fingers anywhere on the rail (or just past it) bring it out.
        let rail = RailView.shownWidth
        if model.showSidebar {
            if abs(x - (rail + sidebarWidth)) <= Self.edge { return .sidebarClose }
        } else if x <= rail + Self.edge {
            return .sidebarOpen
        }
        if model.showDock {
            let joined = Look.shared.divide.joined
            let panel = joined ? MainPanels.panel(Double(dockWidth), in: width - rail - (model.showSidebar ? sidebarWidth : 0)) : MainPanels.margin + dockWidth
            if abs(x - (width - panel)) <= Self.edge { return .dockClose }
        } else if x >= width - Self.edge {
            return .dockOpen
        }
        return nil
    }

    /// A half-dragged sidebar goes fully open or closed. A drag whose end never arrived (the fingers lifted over
    /// another view, the system cancelled it, the next swipe started elsewhere) used to leave the sidebar stuck
    /// half-open, its content cut at the window's edge (4 Dec 2026).
    func settle() {
        let model = AppModel.shared
        settleWork?.cancel(); settleWork = nil
        guard let w = model.sidebarDrag else { return }
        let open = lastDx > 6 ? true : lastDx < -6 ? false : w > sidebarWidth * 0.4
        withAnimation(.snappy(duration: 0.22)) {
            model.showSidebar = open
            model.sidebarDrag = nil
        }
        tracking = false
    }
    private var settleWork: DispatchWorkItem?
    /// When something was last scrolled sideways, by fingers or a wheel.
    private(set) var lastAcross = 0.0

    /// Settles the drag when the fingers have been still for a moment (no end event needed).
    private func settleSoon() {
        settleWork?.cancel()
        let w = DispatchWorkItem { MainActor.assumeIsolated { DockSwipe.shared.settle() } }
        settleWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
    }

    /// Returns true when the event was used to move a panel (so nothing under it scrolls as well).
    private func handle(_ e: NSEvent) -> Bool {
        if e.scrollingDeltaX != 0 { lastAcross = ProcessInfo.processInfo.systemUptime }
        guard e.hasPreciseScrollingDeltas, e.momentumPhase.isEmpty else { return false }
        let model = AppModel.shared
        if e.phase.contains(.began) {
            if model.sidebarDrag != nil { settle() }
            dx = 0; dy = 0; lastDx = 0; done = false; tracking = false
            mode = Self.scrollsSideways(e) ? nil : edgeMode(e)
        }
        guard let mode else { return false }
        if e.phase.contains(.ended) || e.phase.contains(.cancelled) {
            defer { self.mode = nil; tracking = false }
            // Open past 40% of the width, or on a quick flick either way; settled whatever the tracking said.
            let had = model.sidebarDrag != nil
            settle()
            return had
        }
        guard e.phase.contains(.changed) || e.phase.contains(.began), !done else { return tracking }
        // Which way the fingers moved, whatever the natural-scrolling setting.
        let step = e.isDirectionInvertedFromDevice ? e.scrollingDeltaX : -e.scrollingDeltaX
        dx += step
        dy += abs(e.scrollingDeltaY)
        if !tracking {
            // A mostly vertical swipe is a scroll: let it be.
            if dy > 8 && dy > abs(dx) { self.mode = nil; return false }
            guard abs(dx) > 6, abs(dx) > dy * 1.5 else { return false }
            tracking = true
        }
        lastDx = step
        switch mode {
        case .sidebarOpen:
            model.sidebarDrag = min(sidebarWidth, max(0, dx))
            settleSoon()
        case .sidebarClose:
            model.sidebarDrag = min(sidebarWidth, max(0, sidebarWidth + dx))
            settleSoon()
        case .dockOpen, .dockClose:
            guard abs(dx) > Self.distance else { return true }
            done = true
            if mode == .dockOpen, dx < 0, !model.showDock { withAnimation(.snappy) { model.toggleDock() } }
            else if mode == .dockClose, dx > 0, model.showDock { withAnimation(.snappy) { model.showDock = false } }
        }
        return true
    }

    /// True when the view under the fingers sits in something that can scroll sideways itself.
    private static func scrollsSideways(_ e: NSEvent) -> Bool {
        guard let content = e.window?.contentView else { return false }
        var v = content.hitTest(content.convert(e.locationInWindow, from: nil))
        while let view = v {
            if NSStringFromClass(type(of: view)).contains("WKWebView") { return true }
            // One of several pictures: across it goes the next one.
            if (view as? ZoomableImage.Scroll)?.swiped != nil { return true }
            if let s = view as? NSScrollView, let doc = s.documentView,
               doc.frame.width > s.contentView.bounds.width + 1 { return true }
            v = view.superview
        }
        return false
    }
}

/// The empty tab, and the panel with no tab open: what it can become, one line each, then what is next in the project's
/// tasks, and at the foot a box to ask on the side.
struct DockHome: View {
    let workspace: Workspace?
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var sessions: SessionStore
    @ObservedObject private var hub = LinearHub.shared
    @State private var more = WindowShots.on("more")

    static let row: CGFloat = 34

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { g in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        rows
                        if hub.connected != false, let scope = hub.scope(for: workspace) { HomeTasks(scope: scope, workspace: workspace).padding(.top, 18) }
                    }
                    .frame(maxWidth: 380).frame(maxWidth: .infinity)
                    .padding(.horizontal, PanelInset.edge)
                    .padding(.top, Self.top(g.size.height)).padding(.bottom, 12)
                }
            }
            TaskUndo()
            // Always there: no need to pick Side chat first (Minas, 12 Dec 2026).
            DockHomeAsk()
        }
    }

    /// The six lines stand in the middle of the panel's upper half; what follows them goes on down from there.
    static func top(_ height: CGFloat) -> CGFloat { max(8, (height / 2 - 6 * row) / 2) }

    @ViewBuilder private var rows: some View {
        let chat = model.selectedSession, ready = chat?.engineId != nil
        DockHomeRow(symbol: DockTab.chat(UUID()).symbol, title: "Side chat", keys: "⇧⌘K",
                    help: ready ? "Ask about this chat without interrupting it" : chat == nil ? "Open a chat first" : "Send this chat its first message first") {
            if let chat { model.askOnSide(chat) }
        }
        .disabled(!ready)
        DockHomeRow(symbol: DockTab.browser.symbol, title: "Browser", keys: "⇧⌘B") { model.openDock(.browser) }
        DockHomeRow(symbol: DockTab.files.symbol, title: "Files", keys: "⇧⌘E") { model.openDock(.files) }
        DockHomeRow(symbol: DockTab.terminal.symbol, title: "Terminal", keys: "⌃`") { TerminalStore.toggle() }
        DockHomeRow(symbol: DockTab.tasks.symbol, title: "Tasks", keys: "⇧⌘T") { model.openDock(.tasks) }
        if more {
            DockHomeRow(symbol: DockTab.skills.symbol, title: "Skills") { model.openDock(.skills) }
            DockHomeRow(symbol: DockTab.activity.symbol, title: "Activity", help: "What every agent is running") { model.openDock(.activity) }
            DockHomeRow(symbol: DockTab.machines.symbol, title: "Machines", help: "Your GPUs over SSH, live") { model.openDock(.machines) }
            DockHomeRow(symbol: DockTab.info.symbol, title: "Chat settings", help: "This chat's tools, servers and instructions") { model.openDock(.info) }
            let past = chat.map { DockTabStrip.pastChats($0, sessions) } ?? []
            if !past.isEmpty {
                DockHomeRow(symbol: "clock", title: "Past side chats", keys: "\(past.count)") { FloatingMenu.shared.showAtPointer(DockTabStrip.entries(past, model)) }
            }
        } else {
            DockHomeRow(symbol: "ellipsis", title: "More", help: "Skills, activity, machines, chat settings") { withAnimation(.snappy(duration: 0.15)) { more = true } }
        }
    }
}

/// One line of the panel's home: an icon, a name, its shortcut at the end.
struct DockHomeRow: View {
    let symbol: String
    let title: String
    var keys = ""
    var help = ""
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(hovering && enabled ? Theme.text1 : Theme.text2).frame(width: 22)
                Text(title).font(.system(size: 13)).foregroundStyle(Theme.text1)
                Spacer(minLength: 8)
                Text(keys).font(.system(size: 12)).foregroundStyle(Theme.text3)
            }
            .padding(.horizontal, PanelInset.inner).frame(height: DockHome.row)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering && enabled ? Theme.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(title)
    }
}

/// The side panel home's chat box (Minas, 12 Dec 2026: "must have a floating chat on bottom no matter if user hasn't
/// clicked chat"): the box a side chat has, pictures and all, with the model under it (26 Dec 2026: it took words only).
/// Sending opens a side chat on the open chat with the message in it, as Side chat and its first message would. Side
/// chats need a chat that has started; before that the box says so.
struct DockHomeAsk: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var sessions: SessionStore
    @State private var text = ""
    /// The model picked for what is asked here; nil: the chat's own.
    @State private var pick: StartPick?
    @StateObject private var tray = ImageTray()
    @FocusState private var focused: Bool

    struct Kept: Equatable {
        var text = "", images: [String] = [], pick: StartPick?
    }
    /// What was typed, pasted and picked for each chat and not sent: a click on a picture puts another tab here, and it was gone.
    static var kept: [UUID: Kept] = [:]

    var body: some View {
        let s = model.selectedSession, ready = s?.engineId != nil
        VStack(alignment: .leading, spacing: 4) {
            MessageBox(text: $text, hint: ready ? "Ask on the side" : s == nil ? "Open a chat to ask on the side" : "Send this chat its first message first", most: 140, tray: tray, focused: $focused,
                       busy: false, canSend: canSend, sendHelp: "Ask (Return): a side chat opens with your message", send: { _ in submit() }, stop: {}) {
                TrayStrip(tray: tray, size: 44).padding(.leading, 4)
            } beside: {}
                .disabled(!ready)
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                if let s, ready { SideModelWord(session: model.unusedSide(of: s) ?? s, pick: $pick) }
            }
            .padding(.horizontal, UnderLine.edge).frame(height: UnderLine.height)
        }
        .padding(.horizontal, PanelInset.edge).padding(.top, 8).padding(.bottom, 6)
        .onAppear { tray.install() }
        .onDisappear { tray.uninstall() }
        .onChange(of: focused) { _, f in tray.active = f }
        .onChange(of: s?.id, initial: true) { _, id in
            let k = id.flatMap { Self.kept[$0] } ?? Kept()
            (text, pick) = (k.text, k.pick)
            tray.paths = k.images.filter { FileManager.default.fileExists(atPath: $0) }
        }
        .onChange(of: Kept(text: text, images: tray.paths, pick: pick)) { _, k in if let id = model.selectedSession?.id { Self.kept[id] = k == Kept() ? nil : k } }
    }

    var canSend: Bool { model.selectedSession?.engineId != nil && (!text.trimmed.isEmpty || !tray.paths.isEmpty) }

    func submit() {
        guard canSend, let s = model.selectedSession else { return }
        let t = text.trimmed, to = pick
        text = ""
        let images = tray.drain()
        // By hand: the side chat takes this view's place before it could say that it is empty. The model stays for the next question.
        Self.kept[s.id] = to.map { Kept(pick: $0) }
        guard let id = model.askOnSide(s), let c = sessions.session(id) else { return }
        if let to { sessions.put(c, on: to) }
        Task { await sessions.ask(c, t, images: images) }
    }
}

/// Under that box: the model and effort the question goes to. The chat's own until you pick another, and the chat keeps its own.
struct SideModelWord: View {
    @ObservedObject var session: AgentSession
    @Binding var pick: StartPick?
    @State private var open = false

    var body: some View {
        let now = pick ?? StartPick(of: session), step = now.step
        let words = (now.model.isEmpty ? "Default" : now.name) + (step.isEmpty ? "" : " · " + step)
        FootWord(logo: now.provider, text: words, open: open, help: "The model and effort this question goes to. The chat itself keeps its own.", label: "Model: " + words) { open.toggle() }
            .shiftOpens($open, page: false) {
                let was = pick
                change { $0.effort = Persistent.after($0.effort, ModelCatalog.efforts($0.provider)) }
                return { pick = was }
            } move: { a in
                change {
                    if a.level { $0.effort = Persistent.step($0.effort, ModelCatalog.efforts($0.provider), by: a.by); return }
                    let list = ModelRows.shown(account: session.provider == .codex ? session.accountId : "", clis: session.config.outside == nil ? StartOn.clis() : [.claude])
                    if let m = ModelRows.step(list, from: $0.provider, $0.model, by: a.by) { $0 = $0.with(m) }
                }
            }
            .popover(isPresented: $open, arrowEdge: .top) { SideModelPanel(session: session, pick: $pick) { open = false } }
    }

    private func change(_ f: (inout StartPick) -> Void) {
        let own = StartPick(of: session)
        var new = pick ?? own
        f(&new)
        pick = new == own ? nil : new
    }
}

/// Its popover: the effort and the models, as under every message box.
struct SideModelPanel: View {
    @ObservedObject var session: AgentSession
    @Binding var pick: StartPick?
    var done: () -> Void = {}

    var body: some View {
        let own = StartPick(of: session), now = pick ?? own
        /// Back on the chat's own is no pick: it follows the chat again.
        let take = { (new: StartPick) in pick = new == own ? nil : new }
        VStack(alignment: .leading, spacing: 10) {
            EffortRow(provider: now.provider, effort: Binding(get: { now.effort }, set: { e in var new = now; new.effort = e; take(new) }))
            Divider()
            // What something outside started stays in Claude Code (SessionStore.switchProvider).
            ModelRows(provider: now.provider, model: now.model, account: session.provider == .codex ? session.accountId : "", extra: session.info?.models ?? [],
                      clis: session.config.outside == nil ? StartOn.clis() : [.claude]) { take(now.with($0)); done() }
        }
        .padding(14)
        .frame(width: 300)
    }
}
