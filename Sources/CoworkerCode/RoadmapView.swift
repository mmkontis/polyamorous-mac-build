import SwiftUI
import AppKit

// The roadmap's page (Roadmap.swift): one line per item, in the order Now, Needs you, Next, Later, Done. A click opens an item in place; its circle
// marks it done; Start opens a chat that works on it. In the sidebar it is a line over the project's chats.

struct RoadmapView: View {
    let project: UUID
    @ObservedObject private var store = RoadmapStore.shared
    @EnvironmentObject var workspaces: WorkspaceStore
    @EnvironmentObject var model: AppModel
    /// Redrawn when a chat starts or stops working.
    @ObservedObject private var order = SidebarOrder.shared
    @State private var part: String?
    @State private var opened: Int?
    @State private var folded: Set<Roadmap.Group> = [.later, .done]
    @State private var adding = ""
    /// Pictures: the item that is open.
    static var showOpen: Int?

    var body: some View {
        if let w = workspaces.workspaces.first(where: { $0.id == project }) {
            let m = store.maps[project] ?? Roadmap(id: project)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    PageHead(title: "Roadmap", note: m.counted > 0 ? "\(w.name) · \(m.finished) of \(m.counted) done" : w.name,
                             help: "The work ahead in \(w.name). Each item gets a chat of its own; it is done when that chat has reached its goal. Any chat here can read and change it.") {
                        if !m.items.isEmpty { RoadmapRuns(map: m) }
                    }
                    if !m.goal.isEmpty { Text(m.goal).font(.system(size: 13)).foregroundStyle(Theme.text2).textSelection(.enabled) }
                    if m.items.isEmpty { empty(w) } else {
                        if m.parts.count > 1 { parts(m) }
                        if let h = store.held[project] { Text(h).font(.system(size: 12)).foregroundStyle(Theme.needsYou) }
                        list(m, w)
                        add(m)
                    }
                }
                .pageBody()
            }
            .onAppear { if let o = Self.showOpen { opened = o } }
        } else {
            EmptyHint(symbol: "map", title: "Project not found", detail: "It may have been removed from the sidebar.")
        }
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
                        RoadRow(item: i, map: m, project: w, open: opened == i.id, showPart: part == nil) { withAnimation(.snappy(duration: 0.18)) { opened = opened == i.id ? nil : i.id } }
                    }
                }
            }
        }
        // The rows' own inset, so their circles stand under the page's name.
        .padding(.horizontal, -PanelInset.inner)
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
            Text("Runs by itself").font(.system(size: 12)).foregroundStyle(map.runs ? Theme.text1 : Theme.text2)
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
                Text(item.title).font(.system(size: 13, weight: open ? .medium : .regular)).foregroundStyle(item.closed ? Theme.text3 : Theme.text1)
                    .strikethrough(item.state == .dropped).lineLimit(open ? nil : 1).layoutPriority(1)
                if !open, let n = note { Text(n).font(.system(size: 12)).foregroundStyle(map.group(item) == .you ? Theme.needsYou : Theme.text3).lineLimit(1) }
                Spacer(minLength: 6)
            }
            .padding(.leading, 10).padding(.vertical, 7).contentShape(Rectangle())
            .onTapGesture(perform: toggle)
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityAction(.default, toggle)
            if over, !open, !item.closed { QuietWord(title: chat == nil ? "Start" : "Open chat", size: 12, strong: true, help: chat == nil ? "A chat that works on it" : "The chat that works on it", action: go) }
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
                if !item.closed { InkButton(title: chat == nil ? (waits.isEmpty ? "Start" : "Start anyway") : "Open chat", help: "A chat that works on it", action: go).padding(.trailing, 4) }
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
        if let c = chat { AppModel.shared.selection = .session(c.id) } else { store.start(item.id, in: project, open: true) }
    }

    @ViewBuilder private var menu: some View {
        if !item.closed { Button(chat == nil ? "Start" : "Open Chat", action: go) } else if chat != nil { Button("Open Chat", action: go) }
        if item.closed { Button("Plan Again") { store.set(item.id, .planned, in: map.id) } } else {
            Button("Mark Done") { store.set(item.id, .done, in: map.id) }
            Button("Drop") { store.set(item.id, .dropped, in: map.id) }
        }
        Divider()
        Button("Move to the Top") { store.change(map.id) { m in if let k = m.items.firstIndex(where: { $0.id == item.id }) { m.items.insert(m.items.remove(at: k), at: 0) } } }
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
        let stuck = m.items.filter { $0.state == .needsYou }.count
        SlimRow(title: "Roadmap", icon: Look.column ? Self.sign : nil, on: model.selection == .roadmap(project.id), time: "\(m.finished)/\(m.counted)",
                tip: { "\(m.finished) of \(m.counted) done, \(m.working.count) at work" + (stuck > 0 ? ", \(stuck) need you" : "") },
                action: { model.selection = .roadmap(project.id) }) {
            if stuck > 0 { Circle().fill(Theme.needsYou).frame(width: 6, height: 6) } else if !m.working.isEmpty { WorkingDot() }
        }
    }
}
