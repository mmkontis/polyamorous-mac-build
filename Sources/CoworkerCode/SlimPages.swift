import SwiftUI
import AppKit

// The slim list on its other pages (Needs you, Jobs, Library, Activity), and what the ⌄ in the Chats head holds besides
// the projects. The full bar's pages are in RailView.swift.

/// The Chats list itself: the head and one flat run of rows.
struct SlimRows: View {
    let focus: Workspace?
    let entries: [SlimEntry]
    /// The projects are hidden: their logos are in the head.
    var logo = false

    var body: some View {
        VStack(spacing: 0) {
            SlimChatsHead(focus: focus, logo: logo)
            ScrollViewReader { proxy in
                List {
                    ForEach(entries) { e in
                        SlimEntryRow(entry: e).equatable()
                            // The list keeps 8 and 9 points free at its sides; a row's own margins count from its edge.
                            .listRowInsets(EdgeInsets(top: 0, leading: -8, bottom: 0, trailing: -9))
                            .listRowSeparator(.hidden).listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .environment(\.defaultMinListRowHeight, 1)
                .scrollContentBackground(.hidden)
                // Another project begins at its top.
                .onChange(of: focus?.id) { _, _ in proxy.scrollTo(SlimEntry.top.id, anchor: .top) }
            }
            .overlay(alignment: .bottom) { ColumnFade() }
            // Recent Activity holds still while the pointer is over the list (SidebarOrder).
            .onHover { SidebarOrder.shared.setHovering($0); if !$0 { SlimPointer.entered.send(nil) } }
        }
    }
}

/// How the list is sorted, in one line of words, and whether it shows sub-sessions.
struct SlimSort: View {
    @AppStorage(SidebarSort.key) private var raw = SidebarSort.activity.rawValue
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Hairline().padding(.vertical, 6).padding(.horizontal, 6)
        HStack(spacing: 12) {
            Text("Sort").foregroundStyle(Theme.text2)
            Spacer(minLength: 0)
            ForEach(SidebarSort.allCases) { m in
                let on = m.rawValue == raw
                Button { withAnimation(.snappy(duration: 0.2)) { SidebarOrder.shared.setMode(m) } } label: {
                    Text(m.word).lineLimit(1).fontWeight(on ? .medium : .regular).foregroundStyle(on ? Theme.text1 : Theme.text2).frame(height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(m.help).accessibilityLabel("Sort by \(m.title)").accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .font(.system(size: 13)).padding(.horizontal, 6)
        Button { withAnimation(.snappy(duration: 0.2)) { model.foldAll(!model.hideSubSessions) } } label: {
            HStack(spacing: 8) {
                Text("Main chats only").foregroundStyle(model.hideSubSessions ? Theme.text1 : Theme.text2)
                Spacer(minLength: 0)
                if model.hideSubSessions { Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.text1) }
            }
            .font(.system(size: 13)).padding(.horizontal, 6).frame(height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Fold every chat's sub-chats away (⌥⌘U)")
        .accessibilityAddTraits(model.hideSubSessions ? .isSelected : [])
    }
}

private extension SidebarSort {
    /// Short enough for all of them on one line.
    var word: String { switch self { case .activity: return "Recent"; case .unread: return "Unread"; case .created: return "Created"; case .custom: return "Custom" } }
}

/// The rows of a page under its head, or a few faint words when there are none.
struct SlimPageBody<Rows: View>: View {
    var empty: String?
    @ViewBuilder var rows: Rows
    var body: some View {
        if let empty {
            Text(empty).font(.system(size: 13)).foregroundStyle(Theme.text2)
                .padding(.leading, Slim.text).frame(maxWidth: .infinity, alignment: .leading).frame(height: Slim.row)
        } else {
            ScrollView { LazyVStack(spacing: 0) { rows }.padding(.bottom, 10) }
                .onHover { if !$0 { SlimPointer.entered.send(nil) } }
        }
    }
}

struct SlimNeedsYou: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var workspaces: WorkspaceStore
    @ObservedObject private var index = NeedsYouIndex.shared

    var body: some View {
        VStack(spacing: 0) {
            SlimHead(title: "Needs you") {
                QuietIcon(symbol: "arrow.up.left.and.arrow.down.right", size: 12, help: "Answer them on one page") { model.selection = .needsYou }
            }
            SlimPageBody(empty: index.items.isEmpty ? "Nothing needs you" : nil) {
                ForEach(index.items.sorted { $0.at > $1.at }) { e in
                    SlimRow(title: e.title, on: e.isOpen(model.selection), time: SessionRow.shortAgo(e.at),
                            tip: { ([e.listed, e.need, e.detail] as [String?]).compactMap { $0 }.joined(separator: "\n") + (workspaces.workspace(asked: e.session, in: e.cwd).map { "\nIn " + $0.name } ?? "") },
                            menu: model.sessions.session(e.session).map { s in { SessionMenu.entries(s, rename: nil) } },
                            action: { if e.kind == .outside { index.pick(e) } else { index.open(e) } }) {
                        RowSignView(sign: e.kind == .failed ? .failed : .asks)
                    }
                }
            }
        }
    }
}

struct SlimJobs: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var jobs: JobStore

    var body: some View {
        VStack(spacing: 0) {
            SlimHead(title: "Jobs") {
                QuietIcon(symbol: "arrow.up.left.and.arrow.down.right", size: 12, help: "All jobs on one page (⌘4)") { page() }
                QuietIcon(symbol: "plus", help: "New job") { page(); model.newJobRequested = true }
            }
            SlimPageBody(empty: jobs.jobs.isEmpty ? "No jobs yet" : nil) {
                ForEach(JobsList.sorted(jobs.jobs)) { j in
                    let thread = jobs.thread(j), off = !j.enabled || j.isFinished
                    SlimRow(title: j.title.isEmpty ? "Untitled job" : j.title, faint: off, on: thread.map { model.selection == .session($0.id) } ?? false,
                            time: JobsList.meta(j), tip: { [(off ? (j.isFinished ? "Done" : "Paused") : j.summary) + ", in " + jobs.placeName(j), j.prompt.clipped(300)].joined(separator: "\n") },
                            action: { if let thread { model.selection = .session(thread.id) } else { page() } }) {
                        if let t = thread { BusySign(session: t, more: j.inFlight != nil) { RowSignView(sign: RowSign.of(t, below: 0, unread: false, unreadBelow: 0)) } }
                        else if j.inFlight != nil { WorkingDot() }
                    }
                    .contextMenu {
                        Button("Open Thread") { if let thread { model.selection = .session(thread.id) } }.disabled(thread == nil)
                        Button("Show in Jobs") { page() }
                    }
                }
            }
        }
    }

    private func page() { model.jobsFilter = nil; model.selection = .jobs }
}

struct SlimLibrary: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var skills: SkillStore
    @EnvironmentObject var mcps: MCPStore
    @EnvironmentObject var plugins: PluginStore
    @ObservedObject private var apps = Integrations.shared

    var body: some View {
        VStack(spacing: 0) {
            SlimHead(title: "Library") {}
            SlimPageBody {
                SlimRow(title: "Apps", on: model.selection == .apps, time: apps.catalog == nil ? nil : "\(apps.added.count)", action: { model.selection = .apps }) { EmptyView() }
                SlimRow(title: "Skills", on: model.selection == .skills, time: "\(skills.skills.count)", action: { model.selection = .skills }) { EmptyView() }
                SlimRow(title: "MCPs", on: model.selection == .mcps, time: "\(mcps.servers.count)", action: { model.selection = .mcps }) { EmptyView() }
                SlimRow(title: "Plugins", on: model.selection == .plugins, time: plugins.loaded ? "\(plugins.pluginCount)" : nil, action: { model.selection = .plugins }) { EmptyView() }
                if !mcps.servers.isEmpty {
                    SlimName(title: "Installed servers")
                    ForEach(mcps.servers) { s in SlimRow(title: s.name, tip: { s.summary }, action: { model.selection = .mcps }) { EmptyView() } }
                }
            }
        }
    }
}

struct SlimActivity: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var mon = ActivityMonitor.shared

    var body: some View {
        let list = mon.sessions, running = list.filter(\.state.busy), idle = list.filter { !$0.state.busy }
        VStack(spacing: 0) {
            SlimHead(title: "Activity") {
                QuietIcon(symbol: "arrow.up.left.and.arrow.down.right", size: 12, help: "The Activity Monitor window (⌥⌘M)") { RailView.openActivityWindow() }
            }
            SlimPageBody(empty: list.isEmpty ? "No agent is running" : nil) {
                ForEach(running, id: \.id) { row($0) }
                if !idle.isEmpty { SlimName(title: "Idle"); ForEach(idle, id: \.id) { row($0) } }
            }
        }
        .onAppear { mon.watch() }
        .onDisappear { mon.unwatch() }
    }

    /// Here the number is the point: what it takes of the processor is its mark.
    private func row(_ s: AgentSession) -> some View {
        let t = mon.tree(s), cpu = t.map { ActivityFormat.cpu($0.cpu) }
        return SlimRow(title: s.title, on: model.selection == .session(s.id),
                       tip: { [s.title, s.provider.name, t.map { ActivityFormat.cpu($0.cpu) + ", " + ActivityFormat.mem($0.mem) }, s.state.busy ? "Working since \(Dates.ago(s.turnStart ?? s.updated))" : nil].compactMap { $0 }.joined(separator: "\n") },
                       action: { mon.open(s, keepPanel: false) }) {
            if let cpu { Text(cpu).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.text2).fixedSize().padding(.trailing, 8) }
        }
    }
}
