import SwiftUI
import AppKit

// The roadmap's page (Roadmap.swift): one line per item, in the order Now, Needs you, Next, Later, Done. A click opens an item in place; its circle
// marks it done; Start opens a chat that works on it. In the sidebar it is a line over the project's chats: a click opens it in the side panel, beside
// the chat, and its Full page button in the page.
// With versions it opens on the one that is worked on, with its goal; every other one is a line, and what is in none is under Ideas.

struct RoadmapView: View {
    let project: UUID
    /// In the side panel: narrower, and Start leaves you where you are.
    var inPanel = false
    @ObservedObject private var store = RoadmapStore.shared
    @EnvironmentObject var workspaces: WorkspaceStore
    @EnvironmentObject var model: AppModel
    /// Redrawn when a chat starts or stops working.
    @ObservedObject private var order = SidebarOrder.shared
    @ObservedObject private var look = Look.shared
    @State private var part: String?
    @State private var opened: Int?
    @State private var folded: Set<Roadmap.Group> = [.later, .done]
    /// The version you opened (0: none); nil follows the one that is worked on.
    @State private var version: Int?
    /// Finished, Done and Ideas, once opened.
    @State private var opens: Set<String> = []
    @State private var kept = false
    /// An idea half typed, for each project: another tab takes this view away.
    private static var drafts: [UUID: String] = [:]
    @State private var adding = ""
    /// Pictures: the item that is open.
    static var showOpen: Int?, showVersion: Int?, showFolds: Set<String> = []

    var body: some View {
        if let w = workspaces.workspaces.first(where: { $0.id == project }) {
            let m = store.maps[project] ?? Roadmap(id: project)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if inPanel { panelHead(m, w) } else {
                    PageHead(title: "Roadmap", note: m.counted > 0 ? "\(w.name) · \(m.finished) of \(m.counted) done" : w.name,
                             help: "The work ahead in \(w.name). Each item gets a chat of its own; it is done when that chat has reached its goal. Any chat here can read and change it.") {
                        if !m.items.isEmpty { RoadmapRuns(map: m) }
                        QuietIcon(symbol: FileActions.besideSign, size: 12, help: "Beside the chat (Esc)") { Self.beside(project) }
                            .keyboardShortcut(adding.isEmpty ? .cancelAction : nil)
                    }
                    }
                    // With versions the open one's goal is what counts: this one is a line on the page, and in the panel the count's help.
                    if !m.goal.isEmpty, m.versions.isEmpty || !inPanel { Text(m.goal).font(.system(size: 13)).foregroundStyle(Theme.text2).textSelection(.enabled).lineLimit(m.versions.isEmpty ? nil : 1).help(m.goal) }
                    if m.items.isEmpty { empty(w) } else {
                        if m.parts.count > 1, m.versions.isEmpty { parts(m) }
                        if let h = store.held[project] { Text(h).font(.system(size: 12)).foregroundStyle(Theme.needsYou) }
                        if m.versions.isEmpty { list(m, w); add(m) } else { versions(m, w) }
                    }
                }
                .modifier(RoadmapRoom(inPanel: inPanel))
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { if !m.versions.isEmpty { ideaField.modifier(RoadmapRoom(inPanel: inPanel, field: true)).background(inPanel && look.divide == .tint ? Theme.side : Theme.canvas) } }
            .onAppear { if let o = Self.showOpen { opened = o }; if let v = Self.showVersion { version = v }; opens = Self.showFolds; if adding.isEmpty, let d = Self.drafts[project] { adding = d } }
            .onChange(of: adding) { _, t in Self.drafts[project] = t.isEmpty ? nil : t }
        } else {
            EmptyHint(symbol: "map", title: "Project not found", detail: "It may have been removed from the sidebar.")
        }
    }

    /// How far it is, whether it runs by itself and the way to the whole page, on one line: the tab has its name.
    private func panelHead(_ m: Roadmap, _ w: Workspace) -> some View {
        HStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                Text(m.counted > 0 ? "\(m.finished) of \(m.counted) done" : w.name).fixedSize()
                Text(m.counted > 0 ? "\(m.finished)/\(m.counted)" : "").fixedSize()
            }
            .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text1).help(m.versions.isEmpty ? "" : m.goal)
            Spacer(minLength: 8)
            if !m.items.isEmpty { RoadmapRuns(map: m) }
            QuietIcon(symbol: FileActions.fullSign, size: 12, help: "Full page (Esc brings it back here)") { Self.full(project) }.padding(.trailing, -6)
        }
    }

    // MARK: where it is

    /// What was open when it took the page.
    private static var from: SidebarItem?

    /// Beside what is open; on its own page it stays there.
    static func show(_ id: UUID) {
        let m = AppModel.shared
        guard m.selection != .roadmap(id) else { return }
        withAnimation(.snappy(duration: 0.2)) { m.openDock(.roadmap(id)) }
    }

    static func full(_ id: UUID) {
        let m = AppModel.shared
        from = m.selection
        m.closeDockTab(.roadmap(id))
        m.selection = .roadmap(id)
    }

    /// Back in the panel: beside the chat it came from, else the project's last one, else a new one.
    static func beside(_ id: UUID) {
        let m = AppModel.shared
        func there(_ s: SidebarItem?) -> SidebarItem? {
            if case .session(let c) = s { return m.sessions.session(c) == nil ? nil : s }
            if case .roadmap = s { return nil }
            return s
        }
        if let to = there(from) ?? there(m.lastChat[id.uuidString].flatMap(UUID.init(uuidString:)).map { .session($0) }) { m.selection = to }
        else if let w = m.workspaces.workspaces.first(where: { $0.id == id }) { m.newSession(workspace: w) }
        from = nil
        m.openDock(.roadmap(id))
    }

    /// One pill per part, with how far it is. A click shows only that part.
    private func parts(_ m: Roadmap) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                RoadPill(text: "All", on: part == nil) { part = nil }
                ForEach(m.parts, id: \.self) { p in
                    let all = m.items.filter { $0.part == p && $0.state != .dropped }
                    RoadPill(text: p, count: "\(all.filter { $0.state == .done }.count)/\(all.count)", on: part == p) { part = part == p ? nil : p }
                }
            }
        }
    }

    private func list(_ m: Roadmap, _ w: Workspace) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(m.groups(part: part), id: \.0) { g, items in
                let folds = g == .later || g == .done, shut = folds && folded.contains(g)
                TaskHead(title: g.rawValue, count: items.count, open: folds ? !shut : nil) {
                    withAnimation(.snappy(duration: 0.18)) { if folded.remove(g) == nil { folded.insert(g) } }
                }
                if !shut {
                    ForEach(items) { i in
                        RoadRow(item: i, map: m, project: w, open: opened == i.id, showPart: part == nil && !inPanel, inPanel: inPanel) { withAnimation(.snappy(duration: 0.18)) { opened = opened == i.id ? nil : i.id } }
                    }
                }
            }
        }
        // The rows' own inset, so their circles stand under the page's name.
        .padding(.horizontal, -PanelInset.inner)
    }

    // MARK: versions

    /// The current one, the parallel ones, the ones that wait, then what is finished, done outside of them, and the ideas.
    private func versions(_ m: Roadmap, _ w: Workspace) -> some View {
        // One that is gone, or finished and out of sight, gives its place back to the one worked on.
        let shown = version.flatMap { v in v == 0 || m.left.contains { $0.id == v } || opens.contains("Finished") && m.version(v) != nil ? v : nil } ?? m.current?.id, now = m.atWork.map(\.id), over = m.versions.filter { $0.finished != nil }
        let line = m.left.filter { now.contains($0.id) } + m.left.filter { !now.contains($0.id) }
        let loose = m.items.filter { $0.version == nil && $0.state == .done }.sorted { ($0.finished ?? .distantPast) > ($1.finished ?? .distantPast) }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(line) { v in one(v, m, w, open: shown == v.id) }
            if !over.isEmpty { fold("Finished", over.count); if opens.contains("Finished") { ForEach(over) { v in one(v, m, w, open: shown == v.id) } } }
            if !loose.isEmpty { fold("Done", loose.count); if opens.contains("Done") { rows(loose, m, w) } }
            if !m.ideas.isEmpty { fold("Ideas", m.ideas.count); if opens.contains("Ideas") { rows(m.ideas.reversed(), m, w) } }
        }
        .padding(.horizontal, -PanelInset.inner)
    }

    private func fold(_ name: String, _ count: Int) -> some View {
        TaskHead(title: name, count: count, open: opens.contains(name)) { withAnimation(.snappy(duration: 0.18)) { if opens.remove(name) == nil { opens.insert(name) } } }
    }

    private func rows(_ items: [RoadItem], _ m: Roadmap, _ w: Workspace) -> some View {
        ForEach(items) { i in
            RoadRow(item: i, map: m, project: w, open: opened == i.id, showPart: !inPanel, inPanel: inPanel) { withAnimation(.snappy(duration: 0.18)) { opened = opened == i.id ? nil : i.id } }
        }
    }

    @ViewBuilder private func one(_ v: RoadVersion, _ m: Roadmap, _ w: Workspace, open: Bool) -> some View {
        RoadVersionRow(version: v, map: m, open: open, inPanel: inPanel) { withAnimation(.snappy(duration: 0.18)) { version = open ? 0 : v.id == m.current?.id ? nil : v.id } }
        if open {
            let words = v.finished == nil ? v.goal : m.sentence(v).nilIfEmpty ?? v.goal, waits = !m.atWork.contains { $0.id == v.id }, groups = m.groups(version: v.id)
            let bare = !groups.contains { $0.0 == .now || $0.0 == .you }
            Text(words).font(.system(size: 12.5)).foregroundStyle(Theme.text2).lineLimit(2).help(words).textSelection(.enabled)
                .padding(.leading, PanelInset.inner + 24).padding(.trailing, PanelInset.inner).padding(.bottom, 4)
            ForEach(groups, id: \.0) { g, items in
                // In one that waits, what is planned stands as it is: none of it is later than the rest.
                if waits, bare, g == .later || v.finished != nil { rows(items, m, w) } else {
                    let folds = g == .later || g == .done, shut = folds && folded.contains(g)
                    TaskHead(title: g.rawValue, count: items.count, open: folds ? !shut : nil) { withAnimation(.snappy(duration: 0.18)) { if folded.remove(g) == nil { folded.insert(g) } } }
                    if !shut { rows(items, m, w) }
                }
            }
            Color.clear.frame(height: 10)
        }
    }

    /// A thought goes to the ideas and out of the way.
    private var ideaField: some View {
        TextField("Add an idea", text: $adding, prompt: Text(""))
            .textFieldStyle(.plain).font(.system(size: 13)).hint(kept ? "Kept in Ideas" : "Add an idea", adding.isEmpty)
            .onSubmit {
                guard !adding.trimmed.isEmpty else { return }
                store.idea(adding, in: project)
                adding = ""
                kept = true
                Task { try? await Task.sleep(for: .seconds(2)); kept = false }
            }
            .help("Nothing starts an idea. Move it to a version when it is its turn")
            .padding(.horizontal, 10).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.soft))
    }

    private func add(_ m: Roadmap) -> some View {
        TextField("Add an item", text: $adding, prompt: Text(""))
            .textFieldStyle(.plain).font(.system(size: 13)).hint("Add an item", adding.isEmpty)
            .onSubmit {
                let t = adding.trimmed
                guard !t.isEmpty else { return }
                adding = ""
                store.change(project) { m in var i = RoadItem(id: m.next, title: t.clipped(120)); i.part = part ?? ""; m.items.append(i); m.next += 1 }
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.soft))
    }

    private func empty(_ w: Workspace) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("No roadmap yet. A chat can read the project and write one.").font(.system(size: 13)).foregroundStyle(Theme.text2)
            HStack(spacing: 6) {
                InkButton(title: "Write it", help: "Starts a chat that reads \(w.name) and puts the work ahead here") { Self.write(w) }
                QuietWord(title: "Start with an item") { store.change(w.id) { m in m.items.append(RoadItem(id: m.next, title: "First item")); m.next += 1 } }
            }
        }
        .padding(.top, 6)
    }

    static func write(_ w: Workspace) {
        let s = AppModel.shared.sessions.create(provider: .claude, cwd: w.path, title: "Roadmap")
        if !w.instructions.trimmed.isEmpty { s.config.appendSystemPrompt = [s.config.appendSystemPrompt, w.instructions].filter { !$0.trimmed.isEmpty }.joined(separator: "\n\n") }
        AppModel.shared.selection = .session(s.id)
        Task { await AppModel.shared.sessions.send(s, RoadmapStore.plan) }
    }
}

/// A page's margins, or the side panel's.
private struct RoadmapRoom: ViewModifier {
    let inPanel: Bool
    /// The field at the bottom edge.
    var field = false
    func body(content: Content) -> some View {
        if field { content.padding(.horizontal, inPanel ? PanelInset.edge + PanelInset.inner : PageBody.margin).padding(.top, 8).padding(.bottom, inPanel ? 12 : 16).frame(maxWidth: inPanel ? .infinity : PageBody.most).frame(maxWidth: .infinity) } else if inPanel { content.padding(.horizontal, PanelInset.edge + PanelInset.inner).padding(.top, 4).padding(.bottom, 16).frame(maxWidth: .infinity, alignment: .leading) } else { content.pageBody() }
    }
}

/// A short pill in small type.
struct RoadPill: View {
    let text: String
    var count: String? = nil
    var on = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(text)
                if let count { Text(count).monospacedDigit().foregroundStyle(on ? Theme.onInk.opacity(0.7) : Theme.text3) }
            }
            .font(.system(size: 11, weight: .medium)).lineLimit(1).fixedSize()
            .foregroundStyle(on ? Theme.onInk : Theme.text2)
            .padding(.horizontal, 9).frame(height: 22)
            .background(Capsule().fill(on ? Theme.ink : hovering ? Theme.hover : Theme.soft))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A version on one line: its number, name and how far it is, on the page also its goal. A click opens it.
struct RoadVersionRow: View {
    let version: RoadVersion
    let map: Roadmap
    let open: Bool
    let inPanel: Bool
    let toggle: () -> Void
    @State private var over = false
    private var store: RoadmapStore { .shared }

    var body: some View {
        let n = map.count(version), first = map.current?.id == version.id, now = map.atWork.contains { $0.id == version.id }, done = version.finished != nil
        let mine = map.items.filter { $0.version == version.id }
        HStack(spacing: 0) {
            Text("V\(version.id)").font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(Theme.text3).fixedSize().frame(width: 14, alignment: .leading)
            HStack(spacing: 7) {
                Text(version.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(now ? Theme.text1 : Theme.text2).lineLimit(1).layoutPriority(1)
                if !open {
                    if mine.contains(where: { $0.state == .needsYou || now && map.group($0) == .you }) { Circle().fill(Theme.needsYou).frame(width: 6, height: 6).help("Something in it needs you").accessibilityElement().accessibilityLabel("Needs you") }
                    else if mine.contains(where: { $0.state == .working }) { WorkingDot() }
                    if !inPanel { Text(done ? map.sentence(version).nilIfEmpty ?? version.goal : version.goal).font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1) }
                }
                Spacer(minLength: 6)
            }
            .padding(.leading, 10).frame(height: 30).contentShape(Rectangle())
            .onTapGesture(perform: toggle)
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityValue(open ? "Open" : "Folded").accessibilityAction(.default, toggle)
            if !first, !done {
                if over, turns {
                    QuietWord(title: version.parallel ? "Wait its turn" : "Run in parallel", size: 12, help: version.parallel ? "It starts when the ones before it are finished" : "At the same time as the first version, like a branch", action: turn)
                } else if version.parallel, now {
                    Text("In parallel").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.text2).lineLimit(1).fixedSize()
                        .padding(.horizontal, 7).frame(height: 18).background(Capsule().fill(Theme.soft))
                }
            }
            HStack(spacing: 6) {
                Text("\(n.done)/\(n.all)").font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.text3).fixedSize()
                Image(systemName: "chevron.right").font(.system(size: 7.5, weight: .bold)).foregroundStyle(Theme.text3).rotationEffect(.degrees(open ? 90 : 0))
            }
            .padding(.leading, 8).frame(height: 30).contentShape(Rectangle()).onTapGesture(perform: toggle)
        }
        .padding(.horizontal, PanelInset.inner)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(over ? Theme.hover : .clear))
        .contentShape(Rectangle())
        .onHover { over = $0 }
        .help(inPanel ? version.short + (open ? "" : ": " + version.goal) : "")
        .contextMenu {
            if !first, !done {
                Button(version.parallel ? "Wait Its Turn" : "Run in Parallel", action: turn).disabled(!turns)
                if !now { Button("Move Up") { store.moveUp(version.id, in: map.id) }.disabled(map.waiting.first?.id == version.id || map.loses { $0.moveUp(version.id) }) }
            }
            if !done { Button("Move to Ideas") { store.toIdeas(version.id, in: map.id) }.disabled(map.keeps(version.id) != nil).help(map.keeps(version.id) ?? "The version goes, its open items become ideas. Nothing is lost") }
        }
    }

    private var beside: Int { map.left.dropFirst().filter(\.parallel).count }
    /// It can change between the two: at most two beside the first, and never so that a version is left with nothing.
    private var turns: Bool { (version.parallel || beside < Roadmap.mostParallel) && !map.loses { $0.turnParallel(version.id) } }
    private func turn() { store.turnParallel(version.id, in: map.id) }
}

/// Whether the next ones start by themselves, and how many at once.
struct RoadmapRuns: View {
    let map: Roadmap

    var body: some View {
        HStack(spacing: 8) {
            if map.runs {
                Menu {
                    ForEach(1...Roadmap.most, id: \.self) { n in Button((n == map.atOnce ? "✓ " : "") + "\(n) at once") { RoadmapStore.shared.change(map.id) { $0.atOnce = n } } }
                } label: { Text("\(map.atOnce) at once").font(.system(size: 12)).foregroundStyle(Theme.text2) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
            Text("Runs by itself").font(.system(size: 12)).foregroundStyle(map.runs ? Theme.text1 : Theme.text2).lineLimit(1).fixedSize()
            Toggle("Runs by itself", isOn: Binding(get: { map.runs }, set: { on in RoadmapStore.shared.change(map.id) { $0.runs = on }; if on { RoadmapStore.shared.tick() } }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
        }
        .help("The next items start by themselves as room comes free: those whose earlier ones are done and that need nothing from you. Only one at a time of those that change what is live.")
    }
}

struct RoadRow: View {
    let item: RoadItem
    let map: Roadmap
    let project: Workspace
    let open: Bool
    var showPart = true
    var inPanel = false
    let toggle: () -> Void
    @State private var over = false
    @State private var onRing = false
    private var store: RoadmapStore { .shared }
    private var chat: AgentSession? { item.chat.flatMap { AppModel.shared.sessions.session($0) } }
    private var waits: [Int] { map.waitsFor(item) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            line
            if open { more.padding(.leading, 24).padding(.trailing, 4).padding(.bottom, 10) }
        }
        .padding(.horizontal, PanelInset.inner)
        .background(RoundedRectangle(cornerRadius: open ? 9 : 7, style: .continuous).fill(open ? Theme.soft : over ? Theme.hover : .clear))
        .padding(.vertical, open ? 3 : 0)
        .contentShape(Rectangle())
        .onHover { over = $0 }
        .contextMenu { menu }
    }

    private var line: some View {
        HStack(spacing: 0) {
            circle.frame(width: 14)
            HStack(spacing: 7) {
                let title = Text(item.title).font(.system(size: 13, weight: open ? .medium : .regular)).foregroundStyle(item.closed ? Theme.text3 : Theme.text1).strikethrough(item.state == .dropped)
                if !open, let n = note {
                    // The note only where a few words of it fit: of less there was a sliver.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 7) {
                            title.lineLimit(1).fixedSize()
                            Text(n).font(.system(size: 12)).foregroundStyle(map.group(item) == .you ? Theme.needsYou : Theme.text3).lineLimit(1).frame(minWidth: 48, idealWidth: 48, maxWidth: .infinity, alignment: .leading)
                        }
                        title.lineLimit(1)
                    }
                } else { title.lineLimit(open ? nil : 1).layoutPriority(1) }
                Spacer(minLength: 6)
            }
            .padding(.leading, 10).padding(.vertical, 7).contentShape(Rectangle())
            .onTapGesture(perform: toggle)
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityAction(.default, toggle)
            if over, !open, map.isIdea(item) { QuietWord(title: "Move to", size: 12, strong: true, help: "The version it belongs to") { FloatingMenu.shared.showAtPointer(moves) } }
            else if over, !open, !item.closed { QuietWord(title: chat == nil ? "Start" : "Open chat", size: 12, strong: true, help: chat == nil ? "A chat that works on it" : "The chat that works on it", action: go) }
            else {
                HStack(spacing: 5) {
                    if item.live { tag("Live", "Changes what is live: one of these at a time") }
                    if showPart, !item.part.isEmpty { tag(item.part) }
                    Text(item.size).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.text3).frame(width: 12).help(["S": "Small", "M": "Medium", "L": "Large"][item.size] ?? "")
                }
            }
        }
        .frame(minHeight: 30)
    }

    /// One short word on where it is.
    private var note: String? {
        if item.state == .working || item.state == .needsYou { return item.state == .working ? chat?.goal?.word.nilIfEmpty : item.word.nilIfEmpty }
        if item.state == .done { return item.word.nilIfEmpty }
        if let a = item.ask { return a }
        return waits.isEmpty ? nil : "after " + waits.map { "#\($0)" }.joined(separator: ", ")
    }

    private func tag(_ t: String, _ help: String = "") -> some View {
        Text(t).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.text2).lineLimit(1).fixedSize()
            .padding(.horizontal, 7).frame(height: 18).background(Capsule().fill(Theme.soft)).help(help)
    }

    @ViewBuilder private var circle: some View {
        switch map.group(item) {
        case .now: SpinRing().frame(width: 14, height: 14).help("A chat is working on it").accessibilityLabel("A chat is working on it")
        case .done, nil:
            Circle().fill(item.state == .done ? Theme.done : Theme.text3.opacity(0.4)).frame(width: 14, height: 14)
                .overlay { Image(systemName: item.state == .done ? "checkmark" : "minus").font(.system(size: 7.5, weight: .heavy)).foregroundStyle(.white) }
        default:
            Button { store.set(item.id, .done, in: map.id) } label: {
                Circle().strokeBorder(map.group(item) == .you ? Theme.needsYou : onRing ? Theme.text2 : Theme.text3.opacity(0.85), lineWidth: 1.2).frame(width: 14, height: 14)
                    .overlay { if onRing { Image(systemName: "checkmark").font(.system(size: 7.5, weight: .bold)).foregroundStyle(Theme.text2) } }
                    .frame(width: 26, height: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { onRing = $0 }.help("Mark done").accessibilityLabel("Mark done: \(item.title)")
        }
    }

    private var more: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let a = item.ask, !item.closed { row("Needs you", a, Theme.needsYou) }
            if !item.word.isEmpty { row(item.state == .done ? "Result" : "Now", item.word, item.state == .needsYou ? Theme.needsYou : Theme.text1) }
            else if let g = chat?.goal?.word, !g.isEmpty { row("Now", g) }
            if !item.why.isEmpty { row("Why", item.why) }
            if !item.doneWhen.isEmpty { row("Done when", item.doneWhen) }
            if !item.place.isEmpty { row("Where", item.place) }
            if !item.after.isEmpty { row("After", item.after.compactMap { map[$0] }.map { "#\($0.id) \($0.title)" + ($0.closed ? " ✓" : "") }.joined(separator: "\n")) }
            HStack(spacing: 2) {
                if map.isIdea(item) { InkButton(title: "Move to", help: "The version it belongs to") { FloatingMenu.shared.showAtPointer(moves) }.padding(.trailing, 4) }
                else if !item.closed { InkButton(title: chat == nil ? (waits.isEmpty ? "Start" : "Start anyway") : "Open chat", help: "A chat that works on it", action: go).padding(.trailing, 4) }
                else if chat != nil { QuietWord(title: "Open chat", action: go) }
                if item.closed { QuietWord(title: "Plan again") { store.set(item.id, .planned, in: map.id) } } else {
                    QuietWord(title: "Done") { store.set(item.id, .done, in: map.id) }
                    QuietWord(title: "Drop", help: "Not needed any more") { store.set(item.id, .dropped, in: map.id) }
                }
                Spacer(minLength: 0)
                Text("#\(item.id)").font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.text3)
            }
            .padding(.top, 3)
        }
    }

    private func row(_ name: String, _ text: String, _ color: Color = Theme.text1) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(name).font(.system(size: 11.5)).foregroundStyle(Theme.text3).frame(width: 66, alignment: .leading)
            Text(text).font(.system(size: 12.5)).foregroundStyle(color).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func go() {
        // From the panel several can be started one after the other, and the roadmap stays beside the chat it opens.
        guard let c = chat else { store.start(item.id, in: project, open: !inPanel); return }
        AppModel.shared.selection = .session(c.id)
        if inPanel { AppModel.shared.openDock(.roadmap(map.id)) }
    }

    /// The versions it can go to, and one of its own.
    private var moves: [MenuEntry] {
        map.left.filter { $0.id != item.version }.map { v in .item(v.short, "arrow.right") { store.move(item.id, to: v.id, in: map.id) } }
            + [.item("New version", "plus") { store.newVersion(from: item.id, in: map.id) }]
    }

    @ViewBuilder private var menu: some View {
        if !map.versions.isEmpty, !item.closed, !map.isCheck(item) {
            Menu("Move To") {
                ForEach(map.left.filter { $0.id != item.version }) { v in Button(v.short) { store.move(item.id, to: v.id, in: map.id) } }
                Button("New Version") { store.newVersion(from: item.id, in: map.id) }
                if item.version != nil { Button("Ideas") { store.move(item.id, to: nil, in: map.id) }.disabled(item.state != .planned) }
            }
        }
        if map.isIdea(item) {} else if !item.closed { Button(chat == nil ? "Start" : "Open Chat", action: go) } else if chat != nil { Button("Open Chat", action: go) }
        if item.closed { Button("Plan Again") { store.set(item.id, .planned, in: map.id) } } else {
            Button("Mark Done") { store.set(item.id, .done, in: map.id) }
            Button("Drop") { store.set(item.id, .dropped, in: map.id) }
        }
        Divider()
        Button("Move to the Top") { store.change(map.id) { m in if let k = m.items.firstIndex(where: { $0.id == item.id }) { let i = m.items.remove(at: k); if m.isIdea(i) { m.items.append(i) } else { m.items.insert(i, at: 0) } } } }
        Button("Delete", role: .destructive) { store.change(map.id) { m in m.items.removeAll { $0.id == item.id } } }
    }
}

/// Over a project's chats, once it has a roadmap: how far it is, and an orange dot when an item needs you.
struct SlimRoadmap: View {
    let project: Workspace
    @ObservedObject private var store = RoadmapStore.shared
    @EnvironmentObject private var model: AppModel
    static let sign = "map"

    var body: some View {
        let m = store.maps[project.id] ?? Roadmap(id: project.id)
        let stuck = m.versions.isEmpty ? m.items.filter { $0.state == .needsYou }.count : m.needsYou, line = m.line
        SlimRow(title: line.title, icon: Look.column ? Self.sign : nil, on: model.selection == .roadmap(project.id), time: line.count,
                tip: { (m.current.map { v in "\(v.short): \(m.count(v).done) of \(m.count(v).all) done. In all, " } ?? "") + "\(m.finished) of \(m.counted) done, \(m.working.count) at work" + (stuck > 0 ? ", \(stuck) need you" : "") },
                action: { RoadmapView.show(project.id) }) {
            if stuck > 0 { Circle().fill(Theme.needsYou).frame(width: 6, height: 6) } else if !m.working.isEmpty { WorkingDot() }
        }
    }
}
