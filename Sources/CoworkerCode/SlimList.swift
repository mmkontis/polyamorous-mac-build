import SwiftUI
import AppKit
import Combine

// The list beside the slim rail (docs/quiet/SPEC.md, Sidebar): its head is the project shown, or Chats, with search and
// a new chat at its right; under it rows of 28, each a title and at most one mark. The time and ⋯ come under the
// pointer, everything else is in the row's tooltip. Needs you, Jobs, Library and Activity have the same head and rows.

/// The measures every part of the slim list shares, so titles, marks and buttons stand in the same two columns.
enum Slim {
    @MainActor static var row: CGFloat { Look.column ? 31 : 28 }
    /// The gap beside a row's fill, and where its text starts.
    static let side: CGFloat = 8, text: CGFloat = 16
    /// The column of the marks, ⋯, + and the head's last button: 26 wide, its middle 21 from the list's edge.
    static let end: CGFloat = 26
    /// One level of sub-sessions.
    static let level: CGFloat = 12
}

extension NSEvent {
    /// The click at work is the second of two. Only a mouse event has a count: any other one throws when asked, and the app,
    /// thrown out of the middle of its work, crashed a moment later (28 Dec 2026).
    @MainActor static var isDoubleClick: Bool {
        guard let e = NSApp.currentEvent, [.leftMouseDown, .leftMouseUp].contains(e.type) else { return false }
        return e.clickCount >= 2
    }
}

// MARK: - The head

/// The list's first line, on every page of it: the name in 17 semibold and the page's buttons at its right.
struct SlimHead<Trailing: View>: View {
    var title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 0) {
            Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text1).lineLimit(1)
            Spacer(minLength: 6)
            HStack(spacing: 2) { trailing }
        }
        .slimHeadLine()
        .accessibilityAddTraits(.isHeader)
    }
}

extension View {
    func slimHeadLine() -> some View {
        frame(height: 30).padding(.leading, Slim.text).padding(.trailing, Slim.side).padding(.bottom, 6)
    }
}

/// The Chats list's head: ⌄ switches project and holds the sort, a right-click has the project's own menu.
struct SlimChatsHead: View {
    let focus: Workspace?
    /// The projects are hidden: the logo of the one shown stands before its name.
    var logo = false
    @ObservedObject private var order = SidebarOrder.shared
    @EnvironmentObject var workspaces: WorkspaceStore
    @State private var hovering = false
    @State private var editing = false
    @State private var switching = false
    @State private var starting = false
    private var model: AppModel { AppModel.shared }

    var body: some View {
        HStack(spacing: 0) {
            // A button, not a tap: this near the window's top edge macOS kept a plain tap for moving the window.
            Button { switching = true } label: {
                HStack(spacing: 5) {
                    if logo, focus != nil || !Look.column {
                        Group {
                            if let focus { ProjectGlyph(workspace: focus, size: 18, ink: true, tile: Self.logo) }
                            else { Image(systemName: NavItem.chats.sign).font(.system(size: 15)).foregroundStyle(hovering || switching ? Theme.text1 : Theme.text2) }
                        }
                        .frame(width: Self.logo, height: Self.logo).padding(.trailing, 3)
                    }
                    Text(focus?.name ?? "All chats").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text1).lineLimit(1).minimumScaleFactor(0.8)
                    Image(systemName: "chevron.down").font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(hovering || switching ? Theme.text1 : Theme.text2).padding(.top, 2)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $switching, arrowEdge: .bottom) { ProjectSwitcher(focus: focus, slim: true) { switching = false }.modifier(AsWindow()) }
            .onHover { hovering = $0 }
            .help(focus.map { $0.name + ". Switch project, sort the list. Right-click for its menu" } ?? "Show one project, sort the list")
            .rightClickMenu { menu }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .onReceive(NotificationCenter.default.publisher(for: SidebarShots.open)) {
                switching = $0.object as? String == "switcher"
                starting = $0.object as? String == "start" && !Look.column
            }
            // Before the cloud beside it.
            .layoutPriority(1)
            if let focus { ProjectCloudPill(project: focus).padding(.leading, 8) }
            Spacer(minLength: 6)
            HStack(spacing: 2) {
                // In the column a new chat is the list's first row, and the sort has a sign of its own.
                if Look.column { ColumnSort() }
                QuietIcon(symbol: "magnifyingglass", help: "Search (⌘K)") { model.showSearch = true }
                if !Look.column {
                    // No room for the model beside it: the way to it is in its right-click.
                    QuietIcon(symbol: "square.and.pencil", help: "New chat (⌘N). Right-click for its model") { model.newSession(workspace: focus) }
                        .rightClickMenu { NewChatMenu.entries(focus) { starting = true } }
                        .popover(isPresented: $starting, arrowEdge: .bottom) { StartPanel { starting = false }.modifier(AsWindow()) }
                }
            }
        }
        .slimHeadLine()
        .sheet(isPresented: $editing) { if let focus { WorkspaceEditor(workspace: focus).modifier(AsWindow()) } }
    }

    private static let logo: CGFloat = 22

    private var menu: [MenuEntry] {
        guard let focus else { return SlimName.projects(workspaces, model) }
        return SlimName.menu(focus, workspaces, model) { editing = true }
    }
}

// MARK: - Its rows

/// The list as one flat run of rows: names, chats and what else it holds. A list with sections gave each name the
/// system's own height and margins.
enum SlimEntry: Identifiable, Equatable {
    /// The first row, always there: the list keeps its first row where it is when others come in, so a chat that moved up
    /// over the old first one went out of sight.
    case top
    case name(String)
    /// `logo`: before its name, while the projects are hidden.
    case project(Workspace, logo: Bool)
    case archived(Int, open: Bool)
    /// Over the chats of the project shown that don't work: a click hides them. `hidden`: how many are; `unread`: one of those is.
    case recent(Workspace, open: Bool, hidden: Int, unread: Bool)
    case chat(SidebarLine)
    case archivedProject(Workspace)
    case starter(Int, Workspace)
    /// Over a project's chats, once it has a roadmap.
    case roadmap(Workspace)
    case page(NavItem, on: Bool)
    case drop(NavItem)
    case add
    /// The column's: a new chat, and the rest of a project's chats (none left: fewer again).
    case new(Workspace?)
    case more(Workspace, hidden: Int)
    /// Over a project's chats, until it has an employee.
    case hire(Workspace)
    /// Over the chats that are done, of every project (Finished.swift), and the ones that don't fit there (none left: fewer again).
    /// `only`: whether it keeps to the project shown; nil with all of them shown.
    case finished(open: Bool, unread: Int, read: Int, only: Bool?)
    case finishedMore(Int, own: Bool)
    /// Between them and what has no name over it: it read as one of them.
    case gap

    var id: String {
        switch self {
        case .top: return "top"
        case .name(let n): return "n:" + n
        case .project(let w, _): return "w:" + w.id.uuidString
        case .archived: return "archived"
        case .recent: return "recent"
        case .chat(let l): return l.id.uuidString
        case .archivedProject(let w): return "a:" + w.id.uuidString
        case .starter(let i, _): return "s:\(i)"
        case .roadmap(let w): return "r:" + w.id.uuidString
        case .page(let p, _): return "p:" + p.rawValue
        case .drop: return "drop"
        case .add: return "add"
        case .new: return "new"
        case .more(let w, _): return "m:" + w.id.uuidString
        case .hire(let w): return "h:" + w.id.uuidString
        case .finished: return "finished"
        case .finishedMore: return "finishedMore"
        case .gap: return "gap"
        }
    }
}

struct SlimEntryRow: View, Equatable {
    let entry: SlimEntry
    nonisolated static func == (a: Self, b: Self) -> Bool { a.entry == b.entry }

    var body: some View {
        // One view whatever it holds, so the list can count its rows without making them.
        VStack(spacing: 0) {
            switch entry {
            case .top: Color.clear.frame(height: 2)
            case .name(let n): SlimName(title: n)
            case .project(let w, let logo): SlimName(title: w.name, project: w, logo: logo)
            case .archived(let n, let open): SlimArchived(count: n, open: open)
            case .recent(let w, let open, let n, let unread): RecentName(project: w, open: open, hidden: n, unread: unread)
            case .chat(let line):
                if let s = line.session { ChatLine(session: s, line: line, slim: true) }
                else if let g = line.fan { SlimFanLine(group: g, line: line) }
            case .archivedProject(let w): SlimArchivedProject(workspace: w)
            case .starter(let i, let w): SlimStarter(index: i, workspace: w)
            case .roadmap(let w): SlimRoadmap(project: w).onDrop(of: [.text], delegate: ChatToProject(project: w))
            case .page(let p, let on): SlimPage(item: p, on: on)
            case .drop(let p): SlimPageDrop(item: p)
            case .add: SlimAddLine()
            case .new(let w): ColumnNewChat(focus: w)
            case .more(let w, let n): ColumnMore(project: w, hidden: n).onDrop(of: [.text], delegate: ChatToProject(project: w))
            case .hire(let w): SlimHire(project: w).onDrop(of: [.text], delegate: ChatToProject(project: w))
            case .finished(let open, let n, let read, let only): FinishedName(open: open, unread: n, read: read, only: only)
            case .finishedMore(let n, let own): FinishedMore(hidden: n, own: own)
            case .gap: Color.clear.frame(height: Slim.over)
            }
        }
    }
}

/// What the slim list shows of the chats and projects there are.
@MainActor
struct SlimListing {
    let sessions: SessionStore
    let workspaces: WorkspaceStore
    let order: SidebarOrder
    /// The project shown alone; nil shows them all.
    var focus: Workspace?
    var places = SlimPlaces()
    var assistantOpen = false
    /// The rail stands beside the list, and has the + for a project.
    var rail = true
    var showArchived = false

    /// Top to bottom. `roots`: a project's chats, sorted; `other`: the ones in no project; `moving`: a rail icon being dragged.
    func rows(roots: (Workspace) -> [AgentSession], other: [AgentSession], under: SidebarLines, moving: NavItem? = nil) -> [SlimEntry] {
        let column = Look.column
        // The roadmap of the project shown is the first thing in it: under Finished it was out of sight.
        func road(_ w: Workspace) -> [SlimEntry] { RoadmapStore.shared.maps[w.id]?.items.isEmpty == false ? [.roadmap(w)] : [] }
        var out: [SlimEntry] = [.top] + (column ? [.new(focus)] : []) + (focus.map(road) ?? []) + places.list.map { .page($0, on: $0 == .assistant && assistantOpen) }
        if let moving { out.append(.drop(moving)) }
        /// `sign`: no folder stands over them, so in the column each has a sign of its own.
        func add(_ lines: [SidebarLine], sign: Bool = true) {
            out += lines.map { l in var l = l; l.sign = column && sign && l.depth == 0; return .chat(l) }
        }
        /// Who keeps an eye on the project, over its chats, each with what it found under it.
        func staff(_ w: Workspace, folded: Bool = false) {
            if !folded, focus == nil { out += road(w) }
            let all = AppModel.shared.jobs.employees(in: w).compactMap(AppModel.shared.jobs.thread).filter { !$0.pinned && $0.archivedAt == nil }
            if all.isEmpty { if !folded { out.append(.hire(w)) }; return }
            let some = folded ? all.filter { Working.isWorking($0) || order.workingBelow($0.id) > 0 } : all
            out += under.lines(some, onlyWorking: folded).map { l in var l = l; l.employee = l.depth == 0; return .chat(l) }
        }
        // What is done, of every project or only of the one shown: in place of under its project. Folded, it is there as before.
        let done = FinishedChats.shared, ended = done.list(sessions.roots, in: focus), here = done.folded ? [] : Set(ended.chats.map(\.id))
        let over = !ended.chats.isEmpty || ended.elsewhere, own = focus != nil && done.here
        if over {
            out.append(.finished(open: !done.folded, unread: ended.chats.count(where: FinishedChats.isNew), read: ended.chats.count(where: FinishedChats.isRead), only: focus == nil ? nil : own))
            if !done.folded {
                out += under.lines(ended.chats).map { l in var l = l; l.done = true; l.own = own; l.sign = column && own && l.depth == 0; return .chat(l) }
                if ended.more > 0 || done.all && ended.chats.count > FinishedChats.most { out.append(.finishedMore(ended.more, own: own)) }
            }
        }
        func left(_ list: [AgentSession]) -> [AgentSession] { here.isEmpty ? list : list.filter { !here.contains($0.id) } }
        let pinned = focus.map { f in sessions.pinned.filter { workspaces.workspace(of: $0)?.id == f.id } } ?? sessions.pinned
        if !pinned.isEmpty { out.append(.name("Pinned")); add(under.lines(pinned)) }
        if let focus {
            let key = "w:" + focus.id.uuidString, every = roots(focus), list = left(every), busy = order.working(list, key: key)
            let working = list.filter { busy.contains($0.id) }, rest = list.filter { !busy.contains($0.id) }
            if over, pinned.isEmpty { out.append(.gap) }
            staff(focus)
            let fresh = order.unread(rest, key: key)
            if !fresh.isEmpty { out.append(.name("Unread")); add(under.lines(rest.filter { fresh.contains($0.id) }, key: key)) }
            // The ones at work stand first in Recent, also while it is hidden: their dot says it. A part of their own for them, Now, made
            // every chat go from one part to another and back (until 30 Dec 2026).
            let old = rest.filter { !fresh.contains($0.id) }
            let open = !ColumnFold.shared.recentHidden.contains(focus.id), shown = open ? old : old.filter(ColumnFold.stays)
            // A name only where it tells two parts apart, where a click on it leaves the ones at work, or while it hides some.
            if !working.isEmpty || !old.isEmpty, !open || !working.isEmpty && !old.isEmpty || !pinned.isEmpty || !fresh.isEmpty || over {
                out.append(.recent(focus, open: open, hidden: old.count - shown.count, unread: !open && RecentName.unread(old, order)))
            }
            add(under.lines(working + shown, key: key))
            if every.isEmpty { out.append(.name("Start with")); out += StarterRows.starters.indices.map { .starter($0, focus) } }
        } else {
            if column, workspaces.workspaces.contains(where: { !$0.isAssistant && !$0.isArchived }) { out.append(.name("Projects")) }
            for w in workspaces.workspaces where !w.isAssistant && !w.isArchived {
                out.append(.project(w, logo: !rail))
                // While a project is dragged to a new place only that one folds; the others keep their chats.
                guard workspaces.dragging != w.id else { continue }
                let list = left(roots(w)), key = "w:" + w.id.uuidString
                staff(w, folded: w.collapsed)
                if !w.collapsed {
                    let all = !column || ColumnFold.shared.open.contains(w.id)
                    // The chat that is open, and those at work or waiting for you, never hide.
                    let few = all ? list : ColumnFold.first(list) { s in
                        Working.isWorking(s) || s.state == .waiting || s.hasOpenQuestion || order.workingBelow(s.id) > 0 || RowMarks.shared.isOnPath(s.id)
                    }
                    add(under.lines(few, key: key), sign: false)
                    if column, list.count > ColumnFold.few + 1, all || few.count < list.count { out.append(.more(w, hidden: list.count - few.count)) }
                    continue
                }
                // Folded: its working chats still show, under the chats that started them.
                add(under.lines(list.filter { Working.isWorking($0) || order.workingBelow($0.id) > 0 }, key: key, onlyWorking: true), sign: false)
            }
            let loose = left(other)
            if !loose.isEmpty { out.append(.name("Other folders")); add(under.lines(loose, key: "other")) }
        }
        let gone = focus == nil ? workspaces.workspaces.filter { $0.isArchived && !$0.isAssistant } : []
        let past = sessions.archived.filter { s in focus == nil || workspaces.workspace(of: s)?.id == focus?.id }
        if !gone.isEmpty || !past.isEmpty {
            out.append(.archived(gone.count + past.count, open: showArchived))
            if showArchived { out += gone.map(SlimEntry.archivedProject); add(under.lines(past)) }
        }
        // + stands on the rail, after the projects; with the rail hidden it is here.
        if focus == nil, !rail { out.append(.add) }
        return out
    }
}

/// What every row of the slim list stands on: 28 high, a soft fill when it is open or under the pointer.
struct SlimFill: ViewModifier {
    var on = false
    var over = false
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, minHeight: Slim.row, maxHeight: Slim.row, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Look.column ? 9 : 7, style: .continuous).fill(on ? Theme.rowSelected : over ? Theme.hover : Color.clear).padding(.horizontal, Slim.side))
            .contentShape(Rectangle())
    }
}

/// Only one row is under the pointer. A row that never heard that the pointer left it (the list moved under it, a menu opened)
/// kept its fill and its buttons beside the next one's until the pointer came back to it (26 Dec 2026): the row the pointer
/// enters says so to the others, and the list says it when the pointer leaves (nil).
@MainActor enum SlimPointer {
    static let entered = PassthroughSubject<UUID?, Never>()
}

struct SlimHover: ViewModifier {
    @Binding var on: Bool
    var enter: () -> Void = {}
    @State private var me = UUID()

    func body(content: Content) -> some View {
        content
            .onHover {
                on = $0
                if $0 { SlimPointer.entered.send(me); enter() }
            }
            .onReceive(SlimPointer.entered) { if on, $0 != me { on = false } }
    }
}

/// A row: its title, the one mark at its end, and under the pointer the time and ⋯ in its place.
struct SlimRow<Mark: View>: View {
    var title: String
    /// The column's sign before the title, and the room left for one (`inset`) on a row without.
    var icon: String? = nil
    var strong = false                              // unread
    var faint = false
    var on = false
    var level = 0
    var inset: CGFloat = 0
    /// Where its agent works: a small cloud or laptop right before the title (ProjectCloud.swift).
    var place: CloudSign.At? = nil
    var time: String? = nil
    /// The mark is a button (a pull request): it stays where it is, and the time and ⋯ come before it.
    var keepsMark = false
    /// In place of the mark: what the chat needs from you, or that its goal is reached.
    var need: Needs? = nil
    var tip: () -> String = { "" }
    var menu: (() -> [MenuEntry])? = nil
    /// The row under the pointer is the one about to be opened.
    var warm: () -> Void = {}
    /// Drawn as if the pointer were on it (pictures).
    var pretend = false
    /// Under the pointer, before ⋮ and in place of the time: a chat's Pin and Archive.
    var buttons: [SlimRowButton] = []
    /// A double-click on the row edits its title in place; Return keeps the new one, Esc doesn't.
    var retitle: ((String) -> Void)? = nil
    let action: () -> Void
    @ViewBuilder var mark: Mark
    @State private var pointed = false
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var typing: Bool

    var body: some View {
        let over = (pointed || pretend) && !editing
        HStack(spacing: 0) {
            let ink = faint ? Theme.text2 : Look.column && !on && !strong ? Theme.row : Theme.text1
            if let icon { Image(systemName: icon).font(.system(size: 13.5)).foregroundStyle(ink).frame(width: 18).padding(.trailing, 8) }
            else if inset > 0 { Color.clear.frame(width: inset, height: 1) }
            if let place { CloudSign(at: place).padding(.trailing, 6) }
            let words = Text(title).font(.system(size: Slim.font, weight: strong ? .semibold : .regular)).foregroundStyle(ink)
            if editing {
                TextField("Title", text: $draft)
                    .textFieldStyle(.plain).font(.system(size: Slim.font)).foregroundStyle(Theme.text1)
                    .focused($typing)
                    .onSubmit { finish(keep: true) }
                    .onExitCommand { finish(keep: false) }
                    // A click elsewhere keeps what was typed, as in Finder.
                    .onChange(of: typing) { if !$0 { finish(keep: true) } }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            // In the column a long title fades out at its end.
            else if Look.column { ColumnTitle(words: words) } else { words.lineLimit(1); Spacer(minLength: 6) }
            if over, let time, buttons.isEmpty {
                Text(time).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.text2).fixedSize().padding(.trailing, menu == nil ? 8 : 0)
            }
            if over { ForEach(buttons) { b in SlimQuickButton(button: b) } }
            if over, let menu { SlimMore { FloatingMenu.shared.showAtPointer(menu()) } }
            if let need { if !over { NeedsPill(need: need).padding(.leading, 6).padding(.trailing, 5) } }
            else if keepsMark || !over || (menu == nil && time == nil && buttons.isEmpty) { mark.frame(width: Slim.end) }
        }
        .padding(.leading, Slim.text + CGFloat(level) * Slim.level).padding(.trailing, Slim.side)
        .modifier(SlimFill(on: on, over: over))
        .onTapGesture {
            // The second click of a double-click renames; the first one already opened the chat.
            if retitle != nil, !editing, NSEvent.isDoubleClick { startEditing() } else if !editing { action() }
        }
        .modifier(SlimHover(on: $pointed, enter: warm))
        // Worked out for the row under the pointer only.
        .help(over ? tip() : "")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { action() }
    }

    private func startEditing() {
        draft = title
        editing = true
        DispatchQueue.main.async { typing = true }
    }

    private func finish(keep: Bool) {
        guard editing else { return }
        editing = false
        let t = draft.trimmed
        if keep, !t.isEmpty, t != title { retitle?(t) }
    }
}

/// One of the small buttons a row shows under the pointer (a chat's Pin and Archive).
struct SlimRowButton: Identifiable {
    let symbol: String
    let help: String
    let action: () -> Void
    var id: String { symbol }
}

struct SlimQuickButton: View {
    let button: SlimRowButton
    @State private var hovering = false
    var body: some View {
        Button(action: button.action) {
            Image(systemName: button.symbol).font(.system(size: 11.5, weight: .medium))
                .frame(width: 22, height: Slim.row).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(hovering ? Theme.text1 : Theme.text2)
        .onHover { hovering = $0 }
        .help(button.help).accessibilityLabel(button.help)
    }
}

/// ⋮ in the column of the marks.
struct SlimMore: View {
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).rotationEffect(.degrees(90))
                .frame(width: Slim.end, height: Slim.row).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(hovering ? Theme.text1 : Theme.text2)
        .onHover { hovering = $0 }
        .help("More").accessibilityLabel("More")
    }
}

// MARK: - The one mark

/// What a chat's row says at its end: one thing, the one that matters most.
enum RowSign: Equatable {
    case asks           // it waits for you
    case failed
    case stopped        // it stands still and isn't done: a limit, the network, a paused queue, an error (Stopped, DoneToasts.swift)
    case working
    case below          // only chats under it work
    case unread         // it finished since you last looked
    case later          // it goes on by itself at a set time
    case pull(PRInfo)   // its branch has an open pull request

    /// The first that holds.
    static func pick(asks: Bool, failed: Bool, stopped: Bool = false, working: Bool, below: Bool, unread: Bool, later: Bool, pr: PRInfo?) -> RowSign? {
        if asks { return .asks }
        if failed { return .failed }
        if stopped { return .stopped }
        if working { return .working }
        if below { return .below }
        if later { return .later }
        if unread { return .unread }
        if let pr, pr.look == .open || pr.look == .draft { return .pull(pr) }
        return nil
    }

    @MainActor static func of(_ s: AgentSession, below: Int, unread: Bool, unreadBelow: Int) -> RowSign? {
        var asks = s.state == .waiting || s.hasOpenQuestion, failed = false, working = false
        switch s.state {
        case .failed: failed = true
        case .starting, .running: working = true
        case .idle:
            // In the cloud it works too, though nothing runs here.
            working = s.background > 0 || s.goesOnSoon || CloudHandoff.shared.inCloud(s)
            // Cut off when the app closed: a message of yours moves it on.
            if !working, s.wasInterrupted || Goals.on(s) && s.goal?.state == .blocked || jobFound(s) { asks = true }
            // Its answer ends with a question to you, until you have looked.
            if !working, !asks, unread, PlainQuestion.of(s) != nil { asks = true }
        case .waiting: break
        }
        // A quiet one works for a program, which reads how it ended: nothing about it asks for you.
        return pick(asks: asks && !s.quiet, failed: failed && !s.quiet, stopped: !working && Stopped.why(s, unread: unread) != nil, working: working, below: below > 0, unread: unread || unreadBelow > 0,
                    later: s.goal?.state == .waiting && Goals.on(s), pr: PRStore.shared.info(s))
    }

    /// Only whether they work, for lists that say nothing else: orange when one waits for you, whatever the others do.
    @MainActor static func busy(_ chats: [AgentSession], or more: Bool = false) -> RowSign? {
        if chats.contains(where: { $0.state == .waiting && !$0.quiet }) { return .asks }
        return more || chats.contains { $0.state.busy || $0.goesOnSoon } ? .working : nil
    }

    /// A job's thread whose last run didn't come back "All clear".
    @MainActor private static func jobFound(_ s: AgentSession) -> Bool {
        // What an employee found waits in a thread of its own, until you take it on or it is over.
        let jobs = AppModel.shared.jobs
        if let j = jobs.job(thread: s) { return j.employee == nil && s.outline.ended && !JobStore.allClear(s) }
        return jobs.waitsForYou(s)
    }

    /// The same in words, for the row's tooltip.
    @MainActor func words(_ s: AgentSession, below: Int, unreadBelow: Int) -> String {
        func some(_ n: Int, _ what: String) -> String { n == 1 ? "1 sub-chat \(what)" : "\(n) sub-chats \(what)" }
        switch self {
        case .asks:
            if let q = s.pendingCard().flatMap(AskForm.read)?.line, !q.isEmpty { return "Asks you: " + q.clipped(200) }
            if s.wasInterrupted, s.state == .idle { return "\(AppInfo.name) closed while it worked. Send a message to go on" }
            if s.goal?.state == .blocked, let w = s.goal?.word, !w.isEmpty { return "Needs you: " + w }
            if s.state == .idle, !s.hasOpenQuestion, !AppModel.shared.jobs.waitsForYou(s), let q = PlainQuestion.of(s) { return "Asks you: " + q.clipped(200) }
            return AppModel.shared.jobs.waitsForYou(s) ? "Found out what is wrong. Fix it, or open it as a chat" : "Waits for you"
        case .failed: return "Failed"
        case .stopped: return Stopped.why(s, unread: true) ?? "Stopped"
        case .working:
            let own = CloudHandoff.shared.inCloud(s) ? "Working in the cloud" : s.goesOnSoon ? "Goes on by itself in a moment" : s.state == .idle ? (s.background == 1 ? "1 task runs in the background" : "\(s.background) tasks run in the background") : "Working"
            return own + (below > 0 ? ", " + some(below, "working") : "")
        case .below: return some(below, "working")
        case .unread: return unreadBelow > 0 ? some(unreadBelow, "finished") : Goals.reached(s) ? "Goal done since you last looked" : "Finished since you last looked"
        case .later: return s.goal.flatMap(GoalLine.side) ?? "Goes on by itself"
        case .pull(let pr): return "Pull request #\(pr.number), \(pr.stateWord): \(pr.title)"
        }
    }
}

/// Three colors (Minas, 26 Dec 2026): orange when it stopped or waits, a slow white pulse while it works, steady blue when unread.
struct RowSignView: View {
    let sign: RowSign?

    var body: some View {
        switch sign {
        case .asks: dot(Theme.needsYou, "Waits for you")
        case .failed: dot(Theme.needsYou, "Failed")
        case .stopped: dot(Theme.needsYou, "Stopped")
        case .unread: dot(Theme.accent, "Unread")
        case .working: WorkingDot()
        case .below: WorkingDot(faint: true)
        case .later: Image(systemName: "hourglass").font(.system(size: 9.5)).foregroundStyle(Theme.text2).accessibilityLabel("Goes on by itself")
        case .pull(let pr): PullMark(pr: pr)
        case nil: Color.clear.frame(height: 1)
        }
    }

    private func dot(_ c: Color, _ label: String) -> some View {
        Circle().fill(c).frame(width: 7, height: 7).accessibilityElement().accessibilityLabel(label)
    }
}

/// Whether a chat works or waits for you, for a list that isn't drawn again when only the chat changes: this listens to the
/// chat itself. Always as wide as the eye, so nothing beside it moves.
struct BusySign<Rest: View>: View {
    @ObservedObject var session: AgentSession
    var more = false
    @ViewBuilder var rest: () -> Rest
    var body: some View {
        if let sign = RowSign.busy([session], or: more) { RowSignView(sign: sign).frame(width: 12, height: 12) } else { rest() }
    }
}

/// An open pull request, in gray. A click opens it.
struct PullMark: View {
    let pr: PRInfo
    @State private var hovering = false
    var body: some View {
        Button { if let u = URL(string: pr.url) { Browsers.open(u) } } label: {
            PRGlyph(merged: false).stroke(hovering ? Theme.text1 : Theme.text2, style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
                .frame(width: 12, height: 12).frame(width: Slim.end, height: Slim.row).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .help("Pull request #\(pr.number), \(pr.stateWord): \(pr.title)").accessibilityLabel("Open pull request \(pr.number)")
    }
}

// MARK: - A chat

/// A chat's row. It listens to its chat and to the pull requests, never to the app or to the store of all chats.
struct SlimChatRow: View {
    @ObservedObject var session: AgentSession
    let line: SidebarLine
    var on = false
    let rename: () -> Void
    @ObservedObject private var prs = PRStore.shared
    @State private var pointed = false

    var body: some View {
        let id = session.id, below = SidebarOrder.shared.workingBelow(id), unreadBelow = SidebarOrder.shared.unreadBelow(id)
        let unread = Unread.isUnread(session)
        let done = line.done && line.depth == 0
        let asks = done ? FinishedChats.needs(session, folded: line.folded) : Needs.of(session, unread: unread)
        let sign = asks != nil ? .asks : RowSign.of(session, below: below, unread: unread, unreadBelow: unreadBelow)
        let need = asks ?? Needs.reached(session, sign: sign, unread: unread, finished: done)
        // No sign before a chat's title (Minas, 25 Dec 2026): it starts where the name over it starts. An employee has one.
        SlimRow(title: session.title, icon: person ? (pointed ? (line.folded ? "chevron.right" : "chevron.down") : "person.crop.circle") : nil, strong: unread, on: on, level: line.depth, inset: line.inset, place: CloudHandoff.shared.sign(session), time: SessionRow.shortAgo(session.lastWorked),
                keepsMark: sign.map { if case .pull = $0 { return true }; return false } ?? false, need: need,
                tip: { tip(sign, below, unreadBelow) }, menu: { SessionMenu.entries(session, rename: nil) }, warm: { session.warm() },
                pretend: SidebarShots.pointer == id, buttons: buttons,
                retitle: { t in session.title = t; session.titleBy = "user"; AppModel.shared.sessions.save() },
                action: { AppModel.shared.pickChat(id) }) { RowSignView(sign: sign) }
            .background { if line.depth > 0 { SlimGuide(depth: line.depth, runs: line.runs, inset: line.done ? line.inset : Slim.inset).equatable() } }
            .background { if line.done, line.depth == 0 { FinishedWash(id: id) } }
            .overlay(alignment: .leading) { if line.done, line.depth == 0, !line.own { FinishedSign(session: session).padding(.leading, Slim.text) } }
            // A chat with sub-sessions folds them with the small triangle in the margin.
            .overlay(alignment: .leading) {
                if line.under > 0 {
                    Button { withAnimation(.snappy(duration: 0.18)) { AppModel.shared.toggleFold(id) } } label: {
                        // An employee's own sign turns into the triangle under the pointer: both don't fit there.
                        Image(systemName: "chevron.right").font(.system(size: 7, weight: .bold))
                            .rotationEffect(.degrees(line.folded ? 0 : 90)).opacity(person ? 0 : 1)
                            .frame(width: person ? 26 : 14, height: Slim.row).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(pointed ? Theme.text1 : Theme.text3)
                    .onHover { pointed = $0 }
                    .help(line.folded ? "Show its \(line.under) sub-chat\(line.under == 1 ? "" : "s")" : "Hide its sub-chats")
                    .accessibilityLabel(line.folded ? "Show sub-chats" : "Hide sub-chats")
                    .padding(.leading, person ? 12 : (line.done && line.depth == 0 ? 0 : line.inset) + CGFloat(line.depth) * Slim.level + 2)
                }
            }
    }

    /// Somebody who keeps an eye on the project: a person before the name, in the column.
    private var person: Bool { line.employee && Look.column }

    /// Under the pointer, before ⋮: Pin (Unpin once pinned) and Archive (Unarchive in the Archived part).
    private var buttons: [SlimRowButton] {
        let s = session, sessions = AppModel.shared.sessions, archived = s.archivedAt != nil, jobs = AppModel.shared.jobs
        if line.employee, let j = jobs.employee(s) { return [SlimRowButton(symbol: "arrow.clockwise", help: "Check now") { jobs.checkNow(j) }] }
        if !archived, jobs.finding(s) != nil {
            return [SlimRowButton(symbol: "bubble.left.and.text.bubble.right", help: "Open as a chat of yours") { jobs.takeOn(s, fix: false) }]
                + (s.state.busy ? [] : [SlimRowButton(symbol: "wrench.and.screwdriver", help: "Fix it, in a chat of yours") { jobs.takeOn(s, fix: true) }])
        }
        if line.done, line.depth == 0 {
            return [SlimRowButton(symbol: "archivebox", help: "Archive") { sessions.setArchived(s, true) },
                    SlimRowButton(symbol: "xmark", help: "Put away: back under its project") { FinishedChats.shared.putAway(s) }]
        }
        return [SlimRowButton(symbol: s.pinned ? "pin.slash" : "pin", help: s.pinned ? "Unpin" : "Pin to Top") { sessions.togglePin(s) },
                SlimRowButton(symbol: archived ? "tray.and.arrow.up" : "archivebox", help: archived ? "Unarchive" : "Archive") { sessions.setArchived(s, !archived) }]
    }

    /// What the row leaves out: how it is, its model and account, where it works, and when.
    private func tip(_ sign: RowSign?, _ below: Int, _ unreadBelow: Int) -> String {
        let s = session, git = GitPlace.info(s.cwd)
        var lines = [s.title]
        if line.done, line.depth == 0, let w = AppModel.shared.project(of: s) { lines.append("In " + w.name) }
        if let sign { lines.append(sign.words(s, below: below, unreadBelow: unreadBelow)) }
        lines.append("\(s.provider.name) · \(s.modelLabel) · " + (AppModel.shared.accounts.account(s.accountId).map { AccountLabel.short($0) } ?? "Auto picks the account"))
        if let on = AppModel.shared.accounts.account(s.accountId)?.hostLabel { lines.append("In the cloud: " + on) }
        if let git { lines.append(git.line) }
        if git?.worktree != true { lines.append("Folder: \(Paths.tilde(s.cwd))") }
        if line.depth > 0 { lines.append(s.kind.title + (s.startedByAgent ? ", started by its parent's agent" : "")) }
        if let pr = prs.info(s) { if case .pull? = sign {} else { lines.append("Pull request #\(pr.number), \(pr.stateWord)") } }
        let n = s.outline.asks
        lines.append("Started \(Dates.ago(s.created)), last active \(Dates.ago(s.updated)), \(n) message\(n == 1 ? "" : "s") from you")
        return lines.joined(separator: "\n")
    }
}

/// The thin lines down the left of a chat's sub-sessions; at the last one the line bends into it.
struct SlimGuide: View, Equatable {
    let depth: Int
    let runs: [Bool]
    var inset: CGFloat = 0

    var body: some View {
        Canvas { g, size in
            for level in 1...max(1, depth) {
                let own = level == depth, on = runs[safe: level - 1] == true
                let x = Slim.text + inset + CGFloat(level - 1) * Slim.level + 3.5
                var p = Path()
                if own && !on {
                    p.move(to: CGPoint(x: x, y: 0))
                    p.addArc(tangent1End: CGPoint(x: x, y: size.height / 2), tangent2End: CGPoint(x: x + 6, y: size.height / 2), radius: 5)
                    p.addLine(to: CGPoint(x: x + 5.5, y: size.height / 2))
                } else if own || on {
                    p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height))
                }
                g.stroke(p, with: .color(Theme.guide), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
    }
}

/// A fan-out: its title and how many runs it has; the accounts are in the tooltip.
struct SlimFanLine: View {
    let group: FanGroup
    let line: SidebarLine
    /// Its runs tell it when they change; the list hands it the group again when that does.
    @StateObject private var watcher = RunsWatcher()
    @ObservedObject private var mark: RowMark

    init(group: FanGroup, line: SidebarLine) {
        self.group = group
        self.line = line
        _mark = ObservedObject(wrappedValue: RowMarks.shared.mark(line.item))
    }

    var body: some View {
        let runs = AppModel.shared.sessions.runs(group)
        let _ = watcher.watch(runs)
        SlimRow(title: group.title, on: mark.on, level: line.depth, inset: line.inset,
                tip: { "\(runs.count) runs of “\(group.prompt.clipped(200))” on " + runs.map { AppModel.shared.accounts.account($0.accountId)?.label ?? $0.provider.short }.joined(separator: ", ") },
                action: { AppModel.shared.selection = .fan(group.id) }) {
            if let sign = RowSign.busy(runs, or: group.preparing) { RowSignView(sign: sign) }
            else { Text("×\(runs.count)").font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.text2) }
        }
        .background { if line.depth > 0 { SlimGuide(depth: line.depth, runs: line.runs, inset: line.done ? line.inset : Slim.inset).equatable() } }
        .contextMenu { FanMenu(group: group) }
    }
}

// MARK: - Names

/// The name over a part of the list, in 11 gray. A project's folds its chats with a click, moves with a drag, has the
/// project's menu under a right-click, and + for a new chat under the pointer.
struct SlimName: View {
    let title: String
    var project: Workspace? = nil
    var logo = false
    @EnvironmentObject var workspaces: WorkspaceStore
    @ObservedObject private var drag = SessionDrag.shared
    @State private var hovering = false
    @State private var targeted = false
    @State private var editing = false

    var body: some View {
        let folder = Look.column && project != nil
        let line = HStack(spacing: 4) {
            if folder, let p = project { ColumnSign(project: p).padding(.trailing, 4) }
            else if logo, let p = project { ProjectGlyph(workspace: p, size: 14, ink: hovering, tile: 16).padding(.trailing, 3) }
            Text(title).font(Slim.name).foregroundStyle(hovering && project != nil ? Theme.text1 : folder ? Theme.row : Theme.text2).lineLimit(1)
            if let p = project, p.collapsed || hovering {
                Image(systemName: "chevron.right").font(.system(size: 7, weight: .bold)).foregroundStyle(Theme.text2)
                    .rotationEffect(.degrees(p.collapsed ? 0 : 90))
            }
            if let p = project { ProjectCloudPill(project: p, plain: true).padding(.leading, 3) }
            Spacer(minLength: 4)
            if let p = project, hovering {
                if !p.isArchived { HireButton(project: p) }
                Button { AppModel.shared.newSession(workspace: p) } label: {
                    Image(systemName: "plus").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.text2)
                        .frame(width: Slim.end, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("New chat in \(p.name)").accessibilityLabel("New chat in \(p.name)")
            }
        }
        .padding(.leading, Slim.text).padding(.trailing, Slim.side)
        .frame(height: folder ? Slim.row : 22)
        .padding(.top, folder ? 0 : Slim.over)
        .background { if folder, hovering { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.hover).padding(.horizontal, Slim.side) } }
        .contentShape(Rectangle())
        .accessibilityAddTraits(.isHeader)

        if let p = project {
            line
                .modifier(SlimHover(on: $hovering))
                .onTapGesture { withAnimation(.snappy(duration: 0.2)) { workspaces.update(p.id) { $0.collapsed.toggle() } } }
                .overlay(alignment: .bottom) { if targeted && (drag.chat == nil || drag.fits(p)) || drag.over == p.id { Capsule().fill(Theme.text1).frame(height: 2).padding(.horizontal, Slim.side) } }
                .rightClickMenu { Self.menu(p, workspaces, AppModel.shared) { editing = true } }
                .sheet(isPresented: $editing) { WorkspaceEditor(workspace: p).modifier(AsWindow()) }
                .help(Paths.tilde(p.path))
                .onDrag {
                    workspaces.beginDrag(p.id)
                    return NSItemProvider(object: (WorkspaceStore.dragPrefix + p.id.uuidString) as NSString)
                } preview: { Text(p.name).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary).padding(.vertical, 2) }
                .dropDestination(for: String.self) { items, _ in
                    if drag.chat != nil { return drag.drop(on: p) }
                    guard let item = items.first, item.hasPrefix(WorkspaceStore.dragPrefix),
                          let id = UUID(uuidString: String(item.dropFirst(WorkspaceStore.dragPrefix.count))) else { return false }
                    return workspaces.move(id, onto: p.id)
                } isTargeted: { targeted = $0 }
                .accessibilityAddTraits(.isButton)
        } else { line }
    }

    /// The project's menu, with its jobs first when it has some (the clock beside its name in the full list).
    static func menu(_ w: Workspace, _ store: WorkspaceStore, _ m: AppModel, edit: @escaping () -> Void) -> [MenuEntry] {
        var e = WorkspaceHeader.entries(for: w, store: store, model: m, edit: edit)
        let jobs = m.jobs.jobs(in: w).count
        if jobs > 0 { e.insert(.item(jobs == 1 ? "1 Job" : "\(jobs) Jobs", "clock.arrow.circlepath") { m.jobsFilter = w.id; m.selection = .jobs }, at: (e.firstIndex { $0.id == "i:New Chat" } ?? -1) + 1) }
        return e
    }

    /// Every project to switch to.
    static func projects(_ store: WorkspaceStore, _ m: AppModel) -> [MenuEntry] {
        store.workspaces.filter { !$0.isAssistant && !$0.isArchived }.map { w in .item(w.name, w.symbol ?? "folder") { RailProjects.pick(w, model: m) } }
    }
}

struct SlimArchived: View {
    let count: Int
    let open: Bool
    @AppStorage("showArchived") private var showArchived = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Text("Archived").font(Slim.name)
            Image(systemName: "chevron.right").font(.system(size: 7, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0))
            Spacer(minLength: 4)
            if hovering { Text("\(count)").font(.system(size: 11).monospacedDigit()).frame(width: Slim.end) }
        }
        .foregroundStyle(hovering ? Theme.text1 : Theme.text2)
        .padding(.leading, Slim.text).padding(.trailing, Slim.side)
        .frame(height: 22).padding(.top, Slim.over)
        .contentShape(Rectangle())
        .modifier(SlimHover(on: $hovering))
        .onTapGesture { showArchived.toggle() }
        .help(open ? "Hide archived projects and chats" : "Show \(count) archived")
        .accessibilityElement(children: .combine).accessibilityAddTraits([.isHeader, .isButton])
        .accessibilityAction { showArchived.toggle() }
    }
}

/// Recent, over the chats of the project shown, the ones at work first: a click hides those that don't work, and shows them again.
/// Each project keeps its own. While they are hidden a dot says that one of them is unread.
struct RecentName: View {
    let project: Workspace
    let open: Bool
    var hidden = 0
    var unread = false
    /// In the full bar, which has margins of its own.
    var full = false
    @State private var hovering = false

    /// Whether one of the chats it hides, or one under them, is unread.
    @MainActor static func unread(_ rest: [AgentSession], _ order: SidebarOrder) -> Bool {
        rest.contains { !ColumnFold.stays($0) && (Unread.isUnread($0) || order.unreadBelow($0.id) > 0) }
    }

    private func toggle() { withAnimation(.snappy(duration: 0.2)) { ColumnFold.shared.hideRecent(project.id, open) } }

    var body: some View {
        let line = HStack(spacing: 4) {
            if full { Text("Recents") } else { Text("Recent").font(Slim.name) }
            Image(systemName: "chevron.right").font(.system(size: 7, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0))
            Spacer(minLength: 4)
            if hovering, hidden > 0 { Text("\(hidden)").font(.system(size: 11).monospacedDigit()).frame(width: Slim.end) }
            else if unread { RowSignView(sign: .unread).frame(width: Slim.end) }
        }
        .foregroundStyle(hovering ? Theme.text1 : full ? Theme.text3 : Theme.text2)

        Group {
            if full { line } else { line.padding(.leading, Slim.text).padding(.trailing, Slim.side).frame(height: 22).padding(.top, Slim.over) }
        }
        .contentShape(Rectangle())
        .modifier(SlimHover(on: $hovering))
        .onTapGesture { toggle() }
        .help(open ? "Hide the chats that don't work now" : hidden == 0 ? "Show recent chats" : hidden == 1 ? "Show 1 recent chat" : "Show \(hidden) recent chats")
        .accessibilityElement(children: .combine).accessibilityAddTraits([.isHeader, .isButton])
        .accessibilityValue(open ? "Shown" : "Hidden")
        .accessibilityAction { toggle() }
    }
}

struct SlimArchivedProject: View {
    let workspace: Workspace
    @EnvironmentObject var workspaces: WorkspaceStore

    var body: some View {
        SlimRow(title: workspace.name, icon: Look.column ? "folder" : nil, faint: true, tip: { "An archived project. A click shows its chats\n" + Paths.tilde(workspace.path) }, menu: { menu }, action: show) { EmptyView() }
            .rightClickMenu { menu }
    }

    private func show() { AppModel.shared.projectFocus = workspace.id; AppModel.shared.railPage = .chats }
    private var menu: [MenuEntry] {
        [.item("Show Its Chats", "eye") { show() },
         .item("Unarchive Project", "tray.and.arrow.up") { workspaces.setArchived(workspace.id, false) },
         .divider,
         .item("Remove from Sidebar", "minus.circle", destructive: true) { workspaces.remove(workspace.id) }]
    }
}

/// A project with no chats yet, shown alone: three ways to start, each a chat that begins at once.
struct SlimStarter: View {
    let index: Int
    let workspace: Workspace
    var body: some View {
        let s = StarterRows.starters[index]
        SlimRow(title: s.title, icon: Look.column ? "plus.bubble" : nil, tip: { s.prompt }, action: { StarterRows.start(s.title, s.prompt, in: workspace) }) { EmptyView() }
    }
}

/// + Add a project, at the list's foot while the rail (which has it) is hidden.
struct SlimAddLine: View {
    @EnvironmentObject var workspaces: WorkspaceStore
    @State private var open = false
    var body: some View {
        SlimRow(title: "Add a project", icon: Look.column ? "plus" : nil, faint: true, action: { open = true }) {
            if !Look.column { Image(systemName: "plus").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.text2) }
        }
            .padding(.top, 10)
            .task { await workspaces.loadRecent() }
            .popover(isPresented: $open, arrowEdge: .trailing) { AddWorkspacePanel { open = false }.modifier(AsWindow()) }
    }
}

// MARK: - Pages kept in the list

/// A page moved here from the rail. It goes back the same way, or with a right-click.
struct SlimPage: View {
    let item: NavItem
    let on: Bool
    @ObservedObject private var drag = NavDragState.shared
    @ObservedObject private var needs = NeedsYouIndex.shared
    @State private var editing = false

    var body: some View {
        SlimRow(title: item.name, icon: Look.column ? item.sign : nil, on: on, tip: { item.hint }, action: { RailView.pick(item, model: AppModel.shared) }) {
            if item == .needsYou, needs.count > 0 { RowSignView(sign: .asks) }
        }
        .opacity(drag.dragging == item ? 0.45 : 1)
        .overlay(alignment: drag.spot?.after == true ? .bottom : .top) {
            if drag.spot?.target == item { Capsule().fill(Theme.text1).frame(height: 2).padding(.horizontal, Slim.side).allowsHitTesting(false) }
        }
        .onDrag {
            drag.begin(item)
            return NSItemProvider(object: (NavDrop.prefix + item.rawValue) as NSString)
        } preview: { NavDragLabel(item: item) }
        .onDrop(of: [.text], delegate: NavDrop(target: item, height: Slim.row, dragging: $drag.dragging, spot: $drag.spot) { moved, at in
            SlimPlaces.now.toList(moved, by: at.target, after: at.after).save()
        })
        .contextMenu {
            Button("Open") { RailView.pick(item, model: AppModel.shared) }
            if item == .assistant { AssistantMenu { editing = true } }
            Divider()
            Button(Look.column ? "Move to the Foot" : "Show as an Icon") { SlimPlaces.now.toRail(item).save() }
            if Look.column { Button("Remove from Here") { SlimPlaces.now.unpin(item).save() } }
        }
        .sheet(isPresented: $editing) { if let w = AppModel.shared.workspaces.assistant { WorkspaceEditor(workspace: w).modifier(AsWindow()) } }
    }
}

/// While a rail icon is dragged: a row to drop it on, also when the list holds no page yet.
struct SlimPageDrop: View {
    let item: NavItem
    @ObservedObject private var drag = NavDragState.shared
    var body: some View {
        Text("Drop to keep \(item.name) here").font(.system(size: 12)).foregroundStyle(Theme.text2)
            .frame(maxWidth: .infinity, alignment: .leading).frame(height: Slim.row - 4)
            .padding(.leading, Slim.text - Slim.side)
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.text2.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .padding(.horizontal, Slim.side).padding(.vertical, 2)
            .contentShape(Rectangle())
            .onDrop(of: [.text], delegate: NavEndDrop(dragging: $drag.dragging) { SlimPlaces.now.toList($0).save() })
    }
}

extension SlimPlaces {
    @MainActor func save() { withAnimation(.snappy(duration: 0.2)) { UserDefaults.standard.set(raw, forKey: Self.key) } }
}
