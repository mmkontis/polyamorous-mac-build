import SwiftUI

/// One row of the Chats list, already placed: a chat or a fan-out, how deep it sits, the guide lines beside it, and
/// what it folds. The list used to nest a list in every row for the chats under it; SwiftUI can't know how many rows
/// such a row makes, and walked the whole tree for each row it needed (40% of a switch, 23 Dec 2026).
struct SidebarLine: Identifiable, Equatable {
    var session: AgentSession? = nil
    var fan: FanGroup? = nil
    var depth = 0
    /// For each level down to its own, whether more rows of that level follow it (SidebarGuide).
    var runs: [Bool] = []
    /// The list it can be dragged about in ("w:<project>", "p:<parent>", "other"); nil in Pinned, which keeps its order.
    var listKey: String? = nil
    /// The column draws a sign before it: no project's folder is over it.
    var sign = false
    /// Someone who keeps an eye on the project (Employees.swift): over its chats.
    var employee = false
    /// In Finished (Finished.swift): its project's sign is before it, and it can be put away.
    var done = false
    /// Finished shows only the project that is shown: none of its chats needs the project's sign.
    var own = false
    /// How many rows it folds away, and whether it does.
    var under = 0
    var folded = false
    /// Here so the row redraws when they change; the row reads them itself.
    var working = 0
    var unread = 0

    var id: UUID { session?.id ?? fan?.id ?? UUID() }
    var item: SidebarItem { session.map { .session($0.id) } ?? .fan(id) }

    static func == (a: Self, b: Self) -> Bool {
        a.session === b.session && a.fan == b.fan && a.depth == b.depth && a.runs == b.runs && a.listKey == b.listKey && a.sign == b.sign && a.employee == b.employee && a.done == b.done && a.own == b.own
            && a.under == b.under && a.folded == b.folded && a.working == b.working && a.unread == b.unread
    }
}

/// Lays chats and what is under them out as rows, in the Chats list's order.
@MainActor
struct SidebarLines {
    let store: SessionStore
    let order: SidebarOrder
    /// Fan-out runs and judges sit inside their fan-out's row.
    private let inFans: Set<UUID>
    private let fans: [UUID: [FanGroup]]

    init(_ store: SessionStore, _ order: SidebarOrder) {
        self.store = store
        self.order = order
        inFans = Set(store.fans.flatMap { $0.runIds + ($0.judgeSessionId.map { [$0] } ?? []) })
        fans = Dictionary(grouping: store.fans.sorted { $0.created < $1.created }, by: \.parentId)
    }

    /// `onlyWorking`: in a folded project, only the chats at work and the ones they sit under.
    func lines(_ list: [AgentSession], key: String? = nil, onlyWorking: Bool = false) -> [SidebarLine] {
        var out: [SidebarLine] = []
        for s in list { add(s, depth: 0, runs: [], key: key, onlyWorking: onlyWorking, to: &out) }
        return out
    }

    private func add(_ s: AgentSession, depth: Int, runs: [Bool], key: String?, onlyWorking: Bool, to out: inout [SidebarLine]) {
        // In the list's sort (SidebarSort): a sub-session just started sits right under its parent in every sort, not
        // at the end of a long list where it couldn't be found (8 Dec 2026, "API to Node" under 25 others). Side
        // chats live in the side panel (+ › Side Chats).
        let kidsKey = "p:" + s.id.uuidString
        let below = store.children(of: s)
        var kids = below.isEmpty ? [] : order.arrange(below.filter {
            !inFans.contains($0.id) && !$0.pinned && !$0.isDraft && !$0.side && $0.archivedAt == nil
        }, key: kidsKey)
        if onlyWorking { kids = kids.filter { Working.isWorking($0) || order.workingBelow($0.id) > 0 } }
        var groups = onlyWorking ? [] : fans[s.id] ?? []
        let under = onlyWorking ? 0 : kids.count + groups.count
        let folded = under > 0 && AppModel.shared.isFolded(s.id)
        out.append(SidebarLine(session: s, depth: depth, runs: runs, listKey: key, under: under, folded: folded,
                               working: order.workingBelow(s.id), unread: order.unreadBelow(s.id)))
        // Folded, the one you have open still shows under its parent, so you see where you are.
        if folded { kids = kids.filter { RowMarks.shared.isOnPath($0.id) }; groups = [] }
        let count = kids.count + groups.count
        for (i, k) in kids.enumerated() {
            add(k, depth: depth + 1, runs: runs + [i < count - 1], key: kidsKey, onlyWorking: onlyWorking, to: &out)
        }
        for (i, g) in groups.enumerated() {
            out.append(SidebarLine(fan: g, depth: depth + 1, runs: runs + [kids.count + i < count - 1]))
        }
    }
}

/// A row of the Chats list. Always one view, whatever it holds, and drawn again only when its line changed: SwiftUI
/// compares the arrays in it by where they are in memory, and drew all the rows again each time the list was worked out.
struct SidebarLineRow: View, Equatable {
    let line: SidebarLine
    nonisolated static func == (a: Self, b: Self) -> Bool { a.line == b.line }

    var body: some View {
        VStack(spacing: 0) {
            if let s = line.session {
                ChatLine(session: s, line: line)
            } else if let g = line.fan {
                FanRow(group: g, depth: line.depth)
                    .modifier(SidebarPick(item: line.item))
                    .contextMenu { FanMenu(group: g) }
            }
        }
    }
}

struct ChatLine: View {
    @ObservedObject var session: AgentSession
    let line: SidebarLine
    var slim = false
    @ObservedObject private var mark: RowMark
    @State private var renaming = false
    @State private var newTitle = ""

    init(session: AgentSession, line: SidebarLine, slim: Bool = false) {
        self.session = session
        self.line = line
        self.slim = slim
        _mark = ObservedObject(wrappedValue: RowMarks.shared.mark(.session(session.id)))
    }

    @ViewBuilder private var row: some View {
        let id = session.id
        if slim { SlimChatRow(session: session, line: line, on: mark.on, rename: startRename) } else {
        let fold = line.under > 0
            ? SessionRow.Fold(count: line.under, folded: line.folded) { withAnimation(.snappy(duration: 0.18)) { AppModel.shared.toggleFold(id) } }
            : nil
        SessionRow(session: session, depth: line.depth, selected: mark.on, rename: startRename, fold: fold,
                   unread: Unread.isUnread(session), workingBelow: SidebarOrder.shared.workingBelow(id),
                   unreadBelow: SidebarOrder.shared.unreadBelow(id), done: line.done && line.depth == 0, own: line.own)
            .modifier(SidebarPick(item: line.item, rename: startRename))
        }
    }

    var body: some View {
        let id = session.id
        row
            .rightClickMenu { SessionMenu.entries(session, rename: nil) }
            // Dragged onto another row of its list: moves there (SidebarOrder); onto an account: moves to it; out of the window: gets its own.
            .onDrag {
                SessionDrag.shared.begin(id, key: line.listKey)
                ChatWindows.shared.drag(id)
                return NSItemProvider(object: id.uuidString as NSString)
            } preview: {
                Label(session.title, systemImage: "bubble.left").padding(6).background(.regularMaterial, in: Capsule())
            }
            .sessionDropTarget(id, key: line.listKey)
            .alert("Rename chat", isPresented: $renaming) {
                TextField("Title", text: $newTitle)
                Button("Save") {
                    let t = newTitle.trimmed
                    if !t.isEmpty { session.title = t; session.titleBy = "user"; AppModel.shared.sessions.save() }
                }
                Button("Cancel", role: .cancel) {}
            }
    }

    func startRename() {
        newTitle = session.title
        renaming = true
    }
}
