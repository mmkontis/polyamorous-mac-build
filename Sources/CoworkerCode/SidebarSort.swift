import AppKit
import SwiftUI

/// How the Chats list orders a project's chats and a chat's sub-sessions (the sort button in the Chats header, and
/// View › Sort Chats By). Minas asked for it on 10 Dec 2026: chats working on their own never moved up, because the
/// list followed only his own last message and sub-sessions only their start.
///   Unread First     the ones you haven't read on top, then as Recent Activity (Minas, 26 Dec 2026)
///   Recent Activity  working chats first (the last to start on top), then the ones that stopped most recently
///   Date Created     newest first
///   Custom           where you drag them; new ones come in at the top
/// Pinned chats keep the order they were pinned in.
enum SidebarSort: String, CaseIterable, Identifiable {
    case activity, unread, created, custom

    static let key = "sidebarSort"
    var id: String { rawValue }

    @MainActor static var current: SidebarSort { SidebarSort(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .activity }

    var title: String {
        switch self {
        case .activity: return "Recent Activity"
        case .unread: return "Unread First"
        case .created: return "Date Created"
        case .custom: return "Custom"
        }
    }

    var help: String {
        switch self {
        case .activity: return "Chats working now on top, then the ones that worked last"
        case .unread: return "Chats you haven't read on top, then the ones that worked last"
        case .created: return "Newest chats first"
        case .custom: return "Drag chats and sub-chats to order them; new ones come in at the top"
        }
    }

    /// What the order needs to know about a chat.
    struct Row: Equatable {
        var id: UUID
        var busy: Bool
        var lastWorked: Date
        var created: Date
        /// It, or a chat under it, is done and you haven't looked.
        var unread = false
    }

    /// The order a list shows in. `saved`: the custom order (ids it doesn't know are new and go first, newest first).
    static func arrange(_ rows: [Row], _ mode: SidebarSort, saved: [UUID] = []) -> [UUID] {
        switch mode {
        case .created:
            return rows.sorted { $0.created > $1.created }.map(\.id)
        case .activity, .unread:
            return rows.sorted {
                if mode == .unread, $0.unread != $1.unread { return $0.unread }
                if $0.busy != $1.busy { return $0.busy }
                if $0.lastWorked != $1.lastWorked { return $0.lastWorked > $1.lastWorked }
                return $0.created > $1.created
            }.map(\.id)
        case .custom:
            let pos = Dictionary(saved.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            let fresh = rows.filter { pos[$0.id] == nil }.sorted { $0.created > $1.created }
            let placed = rows.filter { pos[$0.id] != nil }.sorted { pos[$0.id]! < pos[$1.id]! }
            return (fresh + placed).map(\.id)
        }
    }

    /// `live` as it was in `held`: rows the held order knows keep their places, new rows come first.
    static func hold(_ live: [UUID], _ held: [UUID]) -> [UUID] {
        let pos = Dictionary(held.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return live.filter { pos[$0] == nil } + live.filter { pos[$0] != nil }.sorted { pos[$0]! < pos[$1]! }
    }

    /// Which chats stand first in Recent, as working, in a project shown alone (until 30 Dec 2026 under a name of their own): the ones working
    /// now, or, while the pointer is over the list, the ones that were (a chat that finishes doesn't jump away under the
    /// pointer, one that starts waits); a chat the held list never saw goes by what it is doing now.
    static func holdWorking(_ live: Set<UUID>, all: [UUID], held: (working: Set<UUID>, seen: Set<UUID>)?) -> Set<UUID> {
        guard let held else { return live }
        var out = held.working.intersection(all)
        for id in all where !held.seen.contains(id) && live.contains(id) { out.insert(id) }
        return out
    }

    /// For each chat, how many chats under it are working, every level down: one pass, each working chat counted
    /// once for each chat above it.
    static func workingBelow(_ nodes: [(id: UUID, parent: UUID?, working: Bool)]) -> [UUID: Int] {
        var parent: [UUID: UUID] = [:]
        for n in nodes { if let p = n.parent { parent[n.id] = p } }
        var out: [UUID: Int] = [:]
        for n in nodes where n.working {
            var p = n.parent, hops = 0
            while let id = p, hops < 64 { out[id, default: 0] += 1; p = parent[id]; hops += 1 }
        }
        return out
    }

    /// `order` with `moved` taken out and put back just above `target` (just below it with `after`).
    static func move(_ moved: UUID, to target: UUID, after: Bool, in order: [UUID]) -> [UUID] {
        guard moved != target, order.contains(moved), order.contains(target) else { return order }
        var o = order.filter { $0 != moved }
        guard let i = o.firstIndex(of: target) else { return order }
        o.insert(moved, at: after ? i + 1 : i)
        return o
    }
}

/// The Chats list's order: arranges each list (a project's chats "w:<id>", a chat's sub-sessions "p:<id>", Other
/// folders "other"), keeps the custom orders, and redraws the list when a chat starts or stops working.
@MainActor
final class SidebarOrder: ObservableObject {
    static let shared = SidebarOrder()
    private static let savedKey = "sidebarCustomOrder"

    /// Bumped when a chat starts or stops working or the sort changes: the list arranges itself again.
    @Published private(set) var tick = 0
    /// Custom: each list's order.
    private(set) var saved: [String: [UUID]] = [:]
    /// The order each list showed last; while the pointer is over the list, the order Recent Activity keeps.
    private var shown: [String: [UUID]] = [:]
    private(set) var hovering = false
    private var movedWhileHovering = false
    private var tickQueued = false

    init() {
        if let raw = UserDefaults.standard.dictionary(forKey: Self.savedKey) as? [String: [String]] {
            saved = raw.mapValues { $0.compactMap(UUID.init(uuidString:)) }
        }
    }

    func arrange(_ list: [AgentSession], key: String) -> [AgentSession] {
        guard list.count > 1 else { shown[key] = list.map(\.id); return list }
        let mode = SidebarSort.current
        let rows = list.map { SidebarSort.Row(id: $0.id, busy: $0.state.busy, lastWorked: $0.lastWorked, created: $0.created, unread: mode == .unread && isNew($0)) }
        var ids = SidebarSort.arrange(rows, mode, saved: saved[key] ?? [])
        // Recent Activity holds still while the pointer is over the list (a row moving under it takes the wrong
        // click); a new chat still comes in at the top, and the list sorts itself when the pointer leaves.
        if mode == .activity || mode == .unread, hovering, let held = shown[key] { ids = SidebarSort.hold(ids, held) }
        shown[key] = ids
        let byId = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return ids.compactMap { byId[$0] }
    }

    /// Which chats of each project stood first as working when the pointer came over the list.
    private var heldWorking: [String: (working: Set<UUID>, seen: Set<UUID>)] = [:]

    /// The chats of `list` that stand first as working (SidebarSort.holdWorking).
    func working(_ list: [AgentSession], key: String) -> Set<UUID> {
        let live = Set(list.filter { Working.isWorking($0) || workingBelow($0.id) > 0 }.map(\.id))
        let ids = list.map(\.id)
        let out = SidebarSort.holdWorking(live, all: ids, held: hovering ? heldWorking[key] : nil)
        if !hovering || heldWorking[key] == nil { heldWorking[key] = (out, Set(ids)) }
        return out
    }

    private func isNew(_ s: AgentSession) -> Bool { Unread.isUnread(s) || unreadBelow(s.id) > 0 }
    private var heldUnread: [String: (working: Set<UUID>, seen: Set<UUID>)] = [:]

    /// The chats of `list` that stand under Unread, over the others: none but with Unread First. Under the pointer one you just opened
    /// stays there until the pointer leaves.
    func unread(_ list: [AgentSession], key: String) -> Set<UUID> {
        guard SidebarSort.current == .unread else { return [] }
        let ids = list.map(\.id)
        let out = SidebarSort.holdWorking(Set(list.filter(isNew).map(\.id)), all: ids, held: hovering ? heldUnread[key] : nil)
        if !hovering || heldUnread[key] == nil { heldUnread[key] = (out, Set(ids)) }
        return out
    }

    /// Working chats under each chat: the spinner and number on its row (worked out again after each change).
    private var belowCache: (tick: Int, count: Int, map: [UUID: Int])?

    func workingBelow(_ id: UUID) -> Int {
        let list = AppModel.shared.sessions.sessions
        if belowCache?.tick != tick || belowCache?.count != list.count {
            let nodes = list.filter { !$0.side && !$0.isDraft && $0.archivedAt == nil }.map { (id: $0.id, parent: $0.parentId, working: Working.isWorking($0)) }
            belowCache = (tick, list.count, SidebarSort.workingBelow(nodes))
        }
        return belowCache?.map[id] ?? 0
    }

    /// Unread chats under each chat, every level down: a folded parent shows their blue dot (worked out again after
    /// any start or stop, a chat opened, or something marked read).
    private var unreadCache: (key: String, map: [UUID: Int])?

    /// The self-tests change when a chat worked without it starting or stopping, and look before the next turn of the run loop.
    func forgetUnread() { (unreadCache, belowCache) = (nil, nil) }

    func unreadBelow(_ id: UUID) -> Int {
        let list = AppModel.shared.sessions.sessions
        let open = Unread.openId
        let key = "\(tick)|\(list.count)|\(open?.uuidString ?? "")|\(NeedsYouIndex.shared.seenSerial)"
        if unreadCache?.key != key {
            let nodes = list.filter { !$0.side && !$0.isDraft && $0.archivedAt == nil }.map { s in
                (id: s.id, parent: s.parentId, working: Unread.isUnread(s, open: open, seen: NeedsYouIndex.shared.seenDate(s.id)))
            }
            unreadCache = (key, SidebarSort.workingBelow(nodes))
        }
        return unreadCache?.map[id] ?? 0
    }

    /// A chat started or stopped working: arrange again (once per turn of the run loop, never inside a view update).
    func noteActivity() {
        AppModel.shared.subs.wake()
        if hovering { movedWhileHovering = true }
        guard !tickQueued else { return }
        tickQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.tickQueued = false
            self.tick &+= 1
        }
    }

    func setHovering(_ on: Bool) {
        guard on != hovering else { return }
        hovering = on
        if !on, movedWhileHovering {
            movedWhileHovering = false
            noteActivity()
        }
    }

    func setMode(_ mode: SidebarSort) {
        UserDefaults.standard.set(mode.rawValue, forKey: SidebarSort.key)
        noteActivity()
    }

    /// Another chat takes this one's place in every list (WorkAside.swift).
    func swap(_ a: UUID, for b: UUID) {
        func put(_ l: [UUID]) -> [UUID] { l.contains(a) ? l.filter { $0 != b }.map { $0 == a ? b : $0 } : l }
        shown = shown.mapValues(put)
        if saved.values.contains(where: { $0.contains(a) }) { saved = saved.mapValues(put); persist() }
    }

    /// A chat dragged above or below another in its list. From another sort, Custom starts from the order every list
    /// shows now, so nothing else moves.
    func move(_ moved: UUID, to target: UUID, after: Bool, key: String) {
        if SidebarSort.current != .custom {
            for (k, ids) in shown { saved[k] = ids }
            UserDefaults.standard.set(SidebarSort.custom.rawValue, forKey: SidebarSort.key)
        }
        saved[key] = SidebarSort.move(moved, to: target, after: after, in: shown[key] ?? saved[key] ?? [])
        persist()
        noteActivity()
    }

    private func persist() {
        // Only lists that still exist are kept (a deleted chat's sub-sessions, a removed project).
        let alive = Set(AppModel.shared.sessions.sessions.map(\.id))
        let projects = Set(AppModel.shared.workspaces.workspaces.map(\.id))
        saved = saved.filter { k, _ in
            if k.hasPrefix("p:"), let id = UUID(uuidString: String(k.dropFirst(2))) { return alive.contains(id) }
            if k.hasPrefix("w:"), let id = UUID(uuidString: String(k.dropFirst(2))) { return projects.contains(id) }
            return true
        }.mapValues { $0.filter(alive.contains) }
        UserDefaults.standard.set(saved.mapValues { $0.map(\.uuidString) }, forKey: Self.savedKey)
    }
}

/// Working: a turn running, here or in the cloud, or work a finished turn left running in the background (agents, builds, sleeps).
@MainActor
enum Working {
    static func isWorking(_ s: AgentSession) -> Bool { s.state.busy || s.background > 0 || CloudHandoff.shared.inCloud(s) }
}

/// The chat being dragged in the Chats list, and where it would land (the accent line).
@MainActor
final class SessionDrag: ObservableObject {
    static let shared = SessionDrag()
    struct Dragged: Equatable { var id: UUID; var key: String }
    struct Spot: Equatable { var target: UUID; var after: Bool }
    @Published var dragging: Dragged?
    @Published var spot: Spot?
    /// Whichever chat it is, also a pinned one, which has no list to be moved about in; and the project it would go to.
    var chat: UUID?
    @Published var over: UUID?
    private var timer: Timer?

    func begin(_ id: UUID, key: String?) {
        dragging = key.map { Dragged(id: id, key: $0) }
        chat = id
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard NSEvent.pressedMouseButtons == 0 else { return }
                t.invalidate()
                // A moment for the drop to be performed first.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.dragging = nil; self?.spot = nil; self?.chat = nil; self?.over = nil }
            }
        }
    }
}

/// Drops on a chat row: a chat from the same list lands above it (upper half) or below it (lower half); one of another project
/// moves into this one (MoveChat.swift).
@MainActor
struct SessionDrop: DropDelegate {
    let target: UUID
    let key: String

    func validateDrop(info: DropInfo) -> Bool { SessionDrag.shared.dragging?.key == key || other != nil }

    /// This row's project, when the chat comes from another one.
    private var other: Workspace? { SessionDrag.shared.dragging?.key == key ? nil : SessionDrag.shared.project(key).flatMap { SessionDrag.shared.fits($0) ? $0 : nil } }

    func dropEntered(info: DropInfo) { update(info) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        update(info)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if SessionDrag.shared.spot?.target == target { SessionDrag.shared.spot = nil }
        if SessionDrag.shared.over != nil { SessionDrag.shared.over = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        let drag = SessionDrag.shared
        if let w = other { return drag.drop(on: w) }
        defer { drag.spot = nil; drag.dragging = nil }
        guard let d = drag.dragging, d.key == key, d.id != target else { return false }
        SidebarOrder.shared.move(d.id, to: target, after: info.location.y > SidebarPick.rowHeight / 2, key: key)
        return true
    }

    private func update(_ info: DropInfo) {
        let drag = SessionDrag.shared
        if let w = other { if drag.over != w.id { drag.over = w.id }; return }
        guard let d = drag.dragging, d.key == key else { return }
        // Dropping a chat on itself changes nothing: no line there.
        if d.id == target { if drag.spot != nil { drag.spot = nil }; return }
        let s = SessionDrag.Spot(target: target, after: info.location.y > SidebarPick.rowHeight / 2)
        if drag.spot != s { drag.spot = s }
    }
}

/// The accent line above or below a chat row while a dragged chat would land there.
struct SessionDropLine: View {
    let target: UUID
    @ObservedObject private var drag = SessionDrag.shared

    var body: some View {
        if let s = drag.spot, s.target == target {
            Capsule().fill(Theme.accent).frame(height: 2)
                .frame(maxHeight: .infinity, alignment: s.after ? .bottom : .top)
                .padding(.horizontal, 10)
                .allowsHitTesting(false)
        }
    }
}

extension View {
    /// A chat row other chats of its list can be dropped on (nil: a list that keeps its own order, Pinned).
    @ViewBuilder func sessionDropTarget(_ id: UUID, key: String?) -> some View {
        if let key {
            onDrop(of: [.text], delegate: SessionDrop(target: id, key: key))
                .overlay { SessionDropLine(target: id) }
        } else {
            self
        }
    }
}
