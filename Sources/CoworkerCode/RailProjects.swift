import AppKit
import SwiftUI
import UniformTypeIdentifiers

// The projects on the icon rail, as in Discord (Minas, 10 Dec 2026): one icon each (its site's favicon, else the
// favicon in its folder, else its initials), a dot while a chat in it is unread, and a pill at the rail's edge on
// the project the Chats list shows. A click shows that project alone and opens its last chat; a second click, or the
// Chats icon, shows every project again.

/// Unread: a chat whose turn ended after you last had it open (NeedsYouIndex's seen times). Chats an agent started for
/// itself (sub-sessions it reads back), side chats and fan-out runs never count; neither does anything that ended
/// before unread dots existed.
@MainActor
enum Unread {
    static let sinceKey = "unreadSince"

    /// When the dots began: earlier ends are read.
    static let since: Date = {
        let d = UserDefaults.standard
        if let t = d.object(forKey: sinceKey) as? Double { return Date(timeIntervalSince1970: t) }
        let now = Date()
        d.set(now.timeIntervalSince1970, forKey: sinceKey)
        return now
    }()

    static func isUnread(_ s: AgentSession, open: UUID?, seen: Date?) -> Bool {
        // Sub-sessions an agent started count too (11 Dec 2026: "a blue dot on finished sessions"); side chats and
        // fan-out runs don't.
        guard !s.state.busy, s.background == 0, !s.side, !s.quiet, s.kind != .fan, !s.isDraft, s.id != open, !ChatWindows.shared.open.contains(s.id) else { return false }
        return endedUnseen(lastWorked: s.lastWorked, seen: seen, since: since)
    }

    /// The rule on its own (units): it ended after both the last look and the start of the dots.
    nonisolated static func endedUnseen(lastWorked: Date, seen: Date?, since: Date) -> Bool {
        lastWorked > max(seen ?? .distantPast, since).addingTimeInterval(1)
    }

    static func isUnread(_ s: AgentSession) -> Bool {
        isUnread(s, open: openId, seen: NeedsYouIndex.shared.seenDate(s.id))
    }

    static var openId: UUID? {
        if case .session(let id)? = AppModel.shared.selection { return id }
        return nil
    }

    /// Opened in spirit: every chat of a project counts as seen now.
    static func markRead(_ w: Workspace) {
        let m = AppModel.shared
        for s in m.sessions.sessions where m.workspaces.sidebarProject(of: s)?.id == w.id { NeedsYouIndex.shared.markSeen(s.id) }
        SidebarOrder.shared.noteActivity()
    }
}

/// The project icons, in the projects' own order, under the rail's tools; they scroll when there are many.
struct RailProjects: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var workspaces: WorkspaceStore
    @EnvironmentObject var sessions: SessionStore
    /// Redrawn when a chat starts or stops working (its dot).
    @ObservedObject private var order = SidebarOrder.shared
    /// Projects hidden from the rail with its menu (their ids, comma separated); still in the Chats list.
    @AppStorage(RailProjects.hiddenKey) private var hiddenRaw = ""
    /// Tiles or gray marks (Look › Project icons).
    @ObservedObject private var look = Look.shared
    /// Which projects wait for you (the slim rail's orange dot).
    @ObservedObject private var needs = NeedsYouIndex.shared
    /// The slim rail: the pointer is over it, which shows +.
    var over = false
    /// The slim rail: the projects folded away for now are shown too.
    @State private var all = false
    /// The project being dragged to a new place (its index when the drag began) and how far it has moved.
    @State private var dragging: (id: UUID, from: Int)?
    @State private var dragY: CGFloat = 0

    /// One icon and the gap under it: what a drag moves past.
    static var slot: CGFloat { side + gap }
    /// The prototype's Slide (docs/rail-drag; Minas picked it, 11 Dec 2026): the others slide aside in 140 ms, and the
    /// dragged one snaps into its place in 120 ms.
    static let slide = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.14)
    static let snap = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.12)

    /// Where the dragged project would land now.
    func target(_ count: Int) -> Int? {
        guard let d = dragging else { return nil }
        return Self.landing(from: d.from, dy: dragY, count: count, slot: Self.slot)
    }

    nonisolated static func landing(from: Int, dy: CGFloat, count: Int, slot: CGFloat, first: Int = 0) -> Int {
        max(first, min(count - 1, from + Int((dy / slot).rounded())))
    }

    /// The dragged icon follows the pointer; the ones it passes move a slot the other way.
    func offset(_ i: Int, _ id: UUID, count: Int) -> CGFloat {
        guard let d = dragging, let t = target(count) else { return 0 }
        if id == d.id {
            // It follows the pointer, at most a little past the first and last places.
            let lo = -CGFloat(d.from) * Self.slot - 8, hi = CGFloat(count - 1 - d.from) * Self.slot + 8
            return min(max(dragY, lo), hi)
        }
        if d.from < t, i > d.from, i <= t { return -Self.slot }
        if d.from > t, i >= t, i < d.from { return Self.slot }
        return 0
    }

    /// Big tiles in their own colors on the slim rail; without it, small gray marks.
    static var tiles: Bool { Look.shared.projectIcons == .color }
    static let tile: CGFloat = 34
    /// A project's row. The slim rail's touch each other, so a click between two tiles still opens one.
    static var side: CGFloat { Look.slim ? (tiles ? tile + 8 : 36) : tile }
    static var gap: CGFloat { Look.slim ? 0 : 8 }
    static let hiddenKey = "railHiddenProjects"
    /// Where each project icon is in the window, for --rail-project-drag-test only.
    static let recordFrames = ProcessInfo.processInfo.arguments.contains("--rail-project-drag-test")
    static var frames: [UUID: CGRect] = [:]

    static func hidden(_ store: WorkspaceStore) -> [Workspace] {
        let ids = Set((UserDefaults.standard.string(forKey: hiddenKey) ?? "").split(separator: ",").map(String.init))
        return ids.isEmpty ? [] : store.workspaces.filter { ids.contains($0.id.uuidString) && !$0.isAssistant && !$0.isArchived }
    }

    static func setHidden(_ id: UUID, _ on: Bool) {
        let d = UserDefaults.standard
        var ids = Set((d.string(forKey: hiddenKey) ?? "").split(separator: ",").map(String.init))
        if on { ids.insert(id.uuidString) } else { ids.remove(id.uuidString) }
        d.set(ids.sorted().joined(separator: ","), forKey: hiddenKey)
    }

    var body: some View { if Look.slim { slim } else { full } }

    @ViewBuilder private var full: some View {
        let hiddenIds = Set(hiddenRaw.split(separator: ",").map(String.init))
        let live = workspaces.workspaces.filter { !$0.isAssistant && !$0.isArchived }
        let projects = live.filter { !hiddenIds.contains($0.id.uuidString) }
        let hidden = live.filter { hiddenIds.contains($0.id.uuidString) }
        if !live.isEmpty {
            let counts = Self.counts(projects, sessions: sessions.sessions, workspaces: workspaces)
            let focus = model.railPage == .chats ? model.projectFocus : nil
            Rectangle().fill(Theme.line).frame(width: 22, height: 1).padding(.vertical, 4)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: Self.gap) {
                    ForEach(Array(projects.enumerated()), id: \.element.id) { i, w in
                        let lifted = dragging?.id == w.id
                        RailProjectButton(workspace: w, place: i, unread: counts[w.id]?.unread ?? 0, working: counts[w.id]?.working ?? 0,
                                          on: focus == w.id, lifted: lifted,
                                          action: { Self.pick(w, model: model) },
                                          dragChanged: { dy in
                                              if dragging == nil { withAnimation(.easeOut(duration: 0.12)) { dragging = (w.id, i) } }
                                              dragY = dy
                                          },
                                          dragEnded: { dy in drop(projects, dy) })
                            .equatable()
                            .offset(y: offset(i, w.id, count: projects.count))
                            .zIndex(lifted ? 1 : 0)
                            // The others spring aside when the landing slot changes; the dragged one stays under the pointer.
                            .animation(lifted ? nil : Self.slide, value: target(projects.count))
                    }
                    if !hidden.isEmpty { RailHiddenProjects(hidden: hidden) }
                    // + adds a workspace (11 Dec 2026), as at the end of the Chats list.
                    RailAddProject()
                }
                .background(alignment: .top) {
                    // Where the dragged project lands: a faint tile in the gap the others leave.
                    if let t = target(projects.count) {
                        RoundedRectangle(cornerRadius: Self.side * 0.29, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                            .frame(width: Self.side, height: Self.side)
                            .offset(y: CGFloat(t) * Self.slot)
                            .animation(Self.slide, value: t)
                    }
                }
                .padding(.vertical, 4)
            }
            // As tall as its icons, less when the rail is short (then it scrolls).
            .frame(maxHeight: CGFloat(projects.count + (hidden.isEmpty ? 1 : 2)) * (Self.side + Self.gap) + 8)
            .layoutPriority(1)
        }
    }

    // MARK: the slim rail's

    /// The projects used lately and any that is open, works, is unread or needs you, in their own order; the rest fold
    /// into a faint "+6" after them, which shows them there and folds them again. A project is dragged among the ones it
    /// stands with: the lately used, or the rest.
    @ViewBuilder private var slim: some View {
        let hiddenIds = Set(hiddenRaw.split(separator: ",").map(String.init))
        let live = workspaces.workspaces.filter { !$0.isAssistant && !$0.isArchived }
        let hidden = live.filter { hiddenIds.contains($0.id.uuidString) }
        let counts = Self.counts(live, sessions: sessions.sessions, workspaces: workspaces)
        let asks = Self.asking(needs.items, workspaces)
        let focus = model.railPage == .chats && !model.isAssistantOpen ? model.projectFocus : nil
        let parts = Self.split(live.filter { !hiddenIds.contains($0.id.uuidString) }, counts, asks: asks, open: model.projectFocus)
        let projects = parts.shown + (all ? parts.rest : []), near = parts.shown.count
        // Where the dragged one may land: among its own.
        let spot = dragging.map { d in
            Self.landing(from: d.from, dy: dragY, count: d.from < near ? near : projects.count, slot: Self.slot, first: d.from < near ? 0 : near)
        }
        let tail: CGFloat = (parts.rest.isEmpty ? 0 : SlimMoreProjects.height) + (all && !hidden.isEmpty ? 36 : 0) + SlimAddProject.height
        RailRoom(projects: CGFloat(projects.count) * Self.slot, tail: tail, slot: Self.slot) { ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                ForEach(Array(projects.enumerated()), id: \.element.id) { i, w in
                    let lifted = dragging?.id == w.id, c = counts[w.id]
                    RailProjectButton(workspace: w, place: i, unread: c?.unread ?? 0, working: c?.working ?? 0, asks: asks.contains(w.id), tiles: Self.tiles,
                                      on: focus == w.id, lifted: lifted,
                                      action: { Self.pick(w, model: model) },
                                      dragChanged: { dy in
                                          if dragging == nil { withAnimation(.easeOut(duration: 0.12)) { dragging = (w.id, i) } }
                                          dragY = dy
                                      },
                                      dragEnded: { dy in drop(projects, near, dy) })
                        .equatable()
                        .offset(y: shift(i, w.id, to: spot, among: i < near ? 0..<near : near..<projects.count))
                        .zIndex(lifted ? 1 : 0)
                        .animation(lifted ? nil : Self.slide, value: spot)
                }
                if !parts.rest.isEmpty { SlimMoreProjects(count: parts.rest.count, open: $all) }
                if all, !hidden.isEmpty { RailHiddenProjects(hidden: hidden) }
                // + is always there (25 Dec 2026, Minas: it showed only under the pointer).
                SlimAddProject()
            }
            .background(alignment: .top) {
                if let t = spot {
                    let s = Self.tiles ? Self.tile : 32
                    RoundedRectangle(cornerRadius: Self.tiles ? s * 0.29 : 9, style: .continuous).fill(Theme.hover)
                        .frame(width: s, height: s).frame(height: Self.side)
                        .offset(y: CGFloat(t) * Self.slot)
                        .animation(Self.slide, value: t)
                }
            }
        } }
        // As far from All's tile as they are from each other.
        .padding(.top, Self.tiles ? 3 : 0)
        // Where more go on under the edge, they fade out into it.
        .mask { VStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 16) } }
        .layoutPriority(1)
    }

    /// As tall as what is in it. In a window too low for its projects it ends in the middle of one, so you see that more follow.
    struct RailRoom: Layout {
        let projects: CGFloat, tail: CGFloat, slot: CGFloat

        nonisolated static func height(_ room: CGFloat?, projects: CGFloat, tail: CGFloat, slot: CGFloat) -> CGFloat {
            guard let room, room < projects + tail else { return projects + tail }
            if room >= projects { return room }
            return min(room, max(0, ((room - slot / 2) / slot).rounded(.down) * slot + slot / 2))
        }
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            CGSize(width: proposal.replacingUnspecifiedDimensions().width, height: Self.height(proposal.height, projects: projects, tail: tail, slot: slot))
        }
        func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: b.origin, proposal: ProposedViewSize(b.size))
        }
    }

    /// How long a project stays on the slim rail after its last use.
    nonisolated static let lately: TimeInterval = 14 * 86_400

    /// What the slim rail shows and what it folds, each in the projects' own order. `about`: a project's last use, and
    /// whether it must be seen now. Never fewer than three, and one alone isn't worth folding.
    nonisolated static func split(_ projects: [Workspace], now: Date = Date(), about: (Workspace) -> (last: Date, must: Bool)) -> (shown: [Workspace], rest: [Workspace]) {
        let all = projects.map { (w: $0, a: about($0)) }
        var keep = Set(all.filter { $0.a.must || now.timeIntervalSince($0.a.last) < lately }.map(\.w.id))
        for p in all.sorted(by: { $0.a.last > $1.a.last }) where keep.count < 3 { keep.insert(p.w.id) }
        if projects.count - keep.count == 1 { return (projects, []) }
        return (projects.filter { keep.contains($0.id) }, projects.filter { !keep.contains($0.id) })
    }

    static func split(_ projects: [Workspace], _ counts: [UUID: Count], asks: Set<UUID>, open: UUID?) -> (shown: [Workspace], rest: [Workspace]) {
        split(projects) { w in
            let c = counts[w.id] ?? (0, 0, .distantPast)
            return (max(c.last, w.added), w.id == open || asks.contains(w.id) || c.unread > 0 || c.working > 0)
        }
    }

    /// The projects something waits for you in. Next steps at the end of a reply are an offer, not a wait.
    static func asking(_ items: [NeedsYouItem], _ workspaces: WorkspaceStore) -> Set<UUID> {
        Set(items.compactMap { $0.kind == .suggestions ? nil : workspaces.workspace(asked: $0.session, in: $0.cwd)?.id })
    }

    /// The dragged icon follows the pointer within its own group; the ones it passes make room.
    private func shift(_ i: Int, _ id: UUID, to t: Int?, among group: Range<Int>) -> CGFloat {
        guard let d = dragging, let t, group.contains(d.from) else { return 0 }
        if id == d.id { return min(max(dragY, CGFloat(group.lowerBound - d.from) * Self.slot - 8), CGFloat(group.upperBound - 1 - d.from) * Self.slot + 8) }
        if d.from < t, i > d.from, i <= t { return -Self.slot }
        if d.from > t, i >= t, i < d.from { return Self.slot }
        return 0
    }

    /// Worked out from the drag itself: the icon's own closures are the ones from when it was drawn last.
    private func drop(_ projects: [Workspace], _ near: Int, _ dy: CGFloat) {
        guard let d = dragging else { return }
        let t = Self.landing(from: d.from, dy: dy, count: d.from < near ? near : projects.count, slot: Self.slot, first: d.from < near ? 0 : near)
        withAnimation(Self.snap) {
            if t != d.from, projects.indices.contains(t) { workspaces.move(d.id, onto: projects[t].id) }
            dragging = nil
            dragY = 0
        }
    }

    /// The projects as the slim rail shows them now, top to bottom (for --rail-project-drag-test).
    static func shownNow(_ m: AppModel) -> [UUID] {
        let hidden = Set((UserDefaults.standard.string(forKey: hiddenKey) ?? "").split(separator: ",").map(String.init))
        let live = m.workspaces.workspaces.filter { !$0.isAssistant && !$0.isArchived && !hidden.contains($0.id.uuidString) }
        guard Look.slim else { return live.map(\.id) }
        return split(live, counts(live, sessions: m.sessions.sessions, workspaces: m.workspaces), asks: asking(NeedsYouIndex.shared.items, m.workspaces), open: m.projectFocus)
            .shown.map(\.id)
    }

    /// The drag ended: the project snaps into its new place (a click that barely moved is a click).
    func drop(_ projects: [Workspace], _ dy: CGFloat) {
        guard let d = dragging else { return }
        let t = Self.landing(from: d.from, dy: dy, count: projects.count, slot: Self.slot)
        withAnimation(Self.snap) {
            if t != d.from { workspaces.move(d.id, onto: projects[t].id) }
            dragging = nil
            dragY = 0
        }
    }

    /// Unread and working chats per project, and when a chat of it worked last.
    typealias Count = (unread: Int, working: Int, last: Date)
    static func counts(_ projects: [Workspace], sessions: [AgentSession], workspaces: WorkspaceStore, jobs: JobStore? = nil) -> [UUID: Count] {
        // The same answer until a chat starts, stops, is read or opened, or the list changes.
        let ids = Set(projects.map(\.id))
        let open = Unread.openId
        let key = "\(SidebarOrder.shared.tick)|\(NeedsYouIndex.shared.seenSerial)|\(sessions.count)|\(open?.uuidString ?? "")|\(projects.map(\.path).joined(separator: ","))"
        if let c = counted, c.key == key { return c.map }
        var out: [UUID: Count] = [:]
        for s in sessions where !s.isDraft && !s.side && s.archivedAt == nil {
            guard let w = workspaces.sidebarProject(of: s), ids.contains(w.id) else { continue }
            var c = out[w.id] ?? (0, 0, .distantPast)
            c.last = max(c.last, s.lastWorked)
            if s.state.busy { c.working += 1 }
            // A job's run is not in the project's list, so its mark would lead nowhere: Jobs has it.
            if Unread.isUnread(s, open: open, seen: NeedsYouIndex.shared.seenDate(s.id)), !(jobs ?? AppModel.shared.jobs).owns(s) { c.unread += 1 }
            out[w.id] = c
        }
        counted = (key, out)
        return out
    }
    private static var counted: (key: String, map: [UUID: Count])?

    /// Shows the project alone in the Chats list and opens the chat it had open last (else its newest). Its icon again,
    /// while it shows alone, shows every project.
    /// No animation (Minas, 11 Dec 2026: the list folding and unfolding on every switch was tiring), and the
    /// project's own folded state is left as it is (shown alone, it is never folded anyway).
    static func pick(_ w: Workspace, model: AppModel) {
        if model.projectFocus == w.id, model.railPage == .chats, model.showSidebar {
            model.projectFocus = nil
            return
        }
        model.projectFocus = w.id
        model.railPage = .chats
        if !model.showSidebar { model.showSidebar = true }
        let store = model.sessions
        if case .session(let id)? = model.selection, let s = store.session(id), model.workspaces.sidebarProject(of: s)?.id == w.id { return }
        let last = model.lastChat[w.id.uuidString].flatMap(UUID.init(uuidString:)).flatMap { store.session($0) }
            .flatMap { model.workspaces.sidebarProject(of: $0)?.id == w.id ? $0 : nil }      // not one that was moved away
        let newest = store.roots.first { model.project(of: $0)?.id == w.id && !$0.side && !$0.isDraft }
        if let s = last ?? newest { model.pickChat(s.id) }
    }
}

/// One project on the rail.
struct RailProjectButton: View, Equatable {
    /// Drawn again when it looks different; its actions are new closures each time the rail is.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.workspace == b.workspace && a.unread == b.unread && a.working == b.working && a.on == b.on && a.lifted == b.lifted && a.place == b.place && a.asks == b.asks && a.tiles == b.tiles
    }
    let workspace: Workspace
    /// Its place among the icons: what a drag of it starts from.
    var place = 0
    let unread: Int
    let working: Int
    /// Something in it waits for you: the slim rail's orange dot.
    var asks = false
    /// The slim rail's big colored tile, not the small gray mark.
    var tiles = false
    let on: Bool
    var lifted = false
    let action: () -> Void
    var dragChanged: (CGFloat) -> Void = { _ in }
    var dragEnded: (CGFloat) -> Void = { _ in }
    private var model: AppModel { AppModel.shared }
    @ObservedObject private var icons = ProjectIcons.shared
    @State private var hovering = false
    @State private var dropping = false

    var body: some View {
        // Its tile (ProjectStyle.swift): your image, a library icon on its color, the favicon, or its initials,
        // filling the tile with no margin inside. Not a Button: on macOS a Button keeps the mouse for its click, so the
        // icon could never be dragged to a new place (11 Dec 2026).
        face
            .overlay {
                // A project or an image dragged over it: where it lands.
                if dropping {
                    RoundedRectangle(cornerRadius: tiles ? 12 : 10, style: .continuous).strokeBorder(Look.slim ? Theme.text1 : Theme.accent, lineWidth: 2)
                        .frame(width: tiles ? RailProjects.tile + 6 : nil, height: tiles ? RailProjects.tile + 6 : nil)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            // Moved more than 3 pt up or down, it drags the project live to a new place, the others springing aside
            // (11 Dec 2026: "more fluid and snappy" than the system drag, which only moved a picture of it); released
            // without moving, it is a click.
            .overlay(RailPress(click: action, changed: dragChanged, ended: dragEnded))
            // A shadow while it is dragged (the prototype's Slide: no lift). The slim rail has room for 7 points of it beside a tile.
            .shadow(color: .black.opacity(lifted && (tiles || !Look.slim) ? 0.35 : 0), radius: lifted ? (tiles ? 3 : 10) : 0, y: lifted ? (tiles ? 1 : 4) : 0)
            .animation(.easeOut(duration: 0.12), value: lifted)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
            .background {
                // --rail-project-drag-test finds the icons here.
                if RailProjects.recordFrames {
                    GeometryReader { g in Color.clear.onAppear { RailProjects.frames[workspace.id] = g.frame(in: .global) } }
                }
            }
        // A project header dragged from the Chats list moves here, a chat moves in; an image file dropped here becomes its icon.
        .onDrop(of: [.fileURL, .text], delegate: RailProjectDrop(workspace: workspace, dropping: $dropping))
        // Unread: the dot at the icon's corner.
        .overlay(alignment: .topTrailing) {
            if Look.slim {
                // A tile has it in its corner (face).
                if !tiles, let mark { RailDot(color: mark).padding(.top, 5.5).padding(.trailing, 10) }
            } else if unread > 0 {
                Circle().fill(Theme.accent).frame(width: 9, height: 9)
                    .shadow(color: .black.opacity(0.35), radius: 1)
                    .offset(x: 3, y: -3)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: RailView.width)
        .overlay(alignment: .leading) { if tiles || !Look.slim { RailPill(on: on, hovering: hovering) } }
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(on ? .isSelected : [])
        // The app's own menu, with an icon on every entry (11 Dec 2026), as on chats.
        .rightClickMenu { menu }
    }

    /// The slim rail's one mark at most: it needs you, else something finished in it.
    private var mark: Color? { asks ? Theme.needsYou : unread > 0 ? Theme.accent : nil }

    /// Its tile; on the slim rail with gray icons a small mark, the open one in ink on a soft tile.
    @ViewBuilder private var face: some View {
        if tiles {
            ProjectIconTile(workspace: workspace, side: RailProjects.tile)
                // Dragged over the others, a logo with see-through parts hides them.
                .background { if lifted { RoundedRectangle(cornerRadius: RailProjects.tile * 0.29, style: .continuous).fill(Theme.behind) } }
                .clipShape(TileBite(open: mark != nil), style: FillStyle(eoFill: true))
                .overlay { if let mark { RailDot(color: mark, size: 9).position(TileBite.dot) } }
                .frame(width: RailView.width, height: RailProjects.side)
        } else if Look.slim {
            let tile = RoundedRectangle(cornerRadius: 9, style: .continuous)
            ProjectGlyph(workspace: workspace, ink: on || hovering || lifted)
                .frame(width: 32, height: 32)
                .background { if on || lifted { tile.fill(Theme.rowSelected) } }
                // Dragged over the others, it hides what is under it.
                .background { if lifted { tile.fill(Theme.behind) } }
                .frame(width: RailView.width, height: RailProjects.side)
        } else {
            ProjectIconTile(workspace: workspace, side: RailProjects.tile)
        }
    }

    var menu: [MenuEntry] { Self.entries(workspace, model) }

    /// Its right-click menu.
    static func entries(_ w: Workspace, _ m: AppModel) -> [MenuEntry] {
        // No Show Only / Show All, New Chat or Mark All as Read (Minas, 25 Dec 2026): a click on the icon shows the project
        // alone, its list has New chat, and opening a chat reads it.
        let e: [MenuEntry] = [
            ProjectStyle.submenu(w),
            .item("Show in Finder", "folder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: w.path) },
            .divider,
            .item("Hide This Project", "eye.slash") {
                if m.projectFocus == w.id { m.projectFocus = nil }
                RailProjects.setHidden(w.id, true)
            },
            .item("Archive Project", "archivebox") { m.workspaces.setArchived(w.id, true) },
        ]
        return ProjectRuns.entries(w) + CloudHandoff.shared.menu(w) + [CloudMachine.shared.menu()] + e
    }

    var help: String {
        var parts = [workspace.name]
        if unread > 0 { parts.append("\(unread) unread") }
        if working > 0 { parts.append("\(working) working") }
        if asks { parts.append("needs you") }
        return parts.joined(separator: " · ")
    }

    /// "HumanlikeAI" → "Hu", "club-penguin" → "CP", "ai greece" → "AG".
    nonisolated static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" || $0 == "." }).filter { !$0.isEmpty }
        if words.count >= 2 { return words.prefix(2).compactMap { $0.first.map { String($0).uppercased() } }.joined() }
        let w = words.first.map(String.init) ?? name
        return String(w.prefix(2)).capitalized
    }
}

/// A press, drag and click taken in AppKit (11 Dec 2026): a Button keeps the mouse for its click, a SwiftUI drag inside
/// the rail's scroll view didn't always get it, and at the window's top edge macOS keeps one for moving the window. A
/// project on the rail drags up and down (down is positive, as in SwiftUI), a tab of the side panel `across`. Released
/// without moving, over the icon, it clicks. Hover, right-click and Control-click (the menu over it), and drops all go
/// through to the views under it.
struct RailPress: NSViewRepresentable {
    /// Sideways, with the row scrolling along while the pointer is at one of its ends (DockTabs.swift).
    var across = false
    var click: () -> Void
    var changed: (CGFloat) -> Void
    var ended: (CGFloat) -> Void

    final class V: NSView {
        var across = false
        var click: () -> Void = {}
        var changed: (CGFloat) -> Void = { _ in }
        var ended: (CGFloat) -> Void = { _ in }
        private var start: CGFloat?
        private var pointer = NSPoint.zero
        private var moving = false
        private var scroller: Timer?
        private var scrolledAt: TimeInterval = 0
        /// Where it was pressed. And that the pull has gone towards an end of the row, or away from both.
        private var pressed: CGFloat = 0, roams = false

        /// A check gives its press to the window itself, not through the app's queue (WindowTests.give).
        static var pretend = false
        override func hitTest(_ point: NSPoint) -> NSView? {
            if Self.pretend { return super.hitTest(point) }
            guard let e = NSApp.currentEvent, e.type == .leftMouseDown, !e.modifierFlags.contains(.control) else { return nil }
            return super.hitTest(point)
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        /// How far along its way the pointer is: a tab's in the row itself, which may scroll under the pointer.
        private var along: CGFloat {
            across ? (enclosingScrollView?.documentView?.convert(pointer, from: nil) ?? pointer).x : -pointer.y
        }

        override func mouseDown(with e: NSEvent) {
            RailProjectDragTest.seen += 1
            pointer = e.locationInWindow
            if across { RowGlide.V.going?.stop() }
            start = along
            (moving, pressed, roams) = (false, pointer.x, false)
        }
        override func mouseDragged(with e: NSEvent) {
            RailProjectDragTest.seen += 1
            guard let s = start else { return }
            pointer = e.locationInWindow
            if !moving, abs(along - s) > (across ? 4 : 3) {
                moving = true
                if across, enclosingScrollView != nil {
                    scrolledAt = ProcessInfo.processInfo.systemUptime
                    let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.scroll() } }
                    RunLoop.main.add(t, forMode: .common)
                    scroller = t
                }
            }
            guard moving else { return }
            NSCursor.closedHand.set()
            changed(along - s)
        }
        override func mouseUp(with e: NSEvent) {
            guard let s = start else { return }
            pointer = e.locationInWindow
            let far = along - s
            start = nil
            scroller?.invalidate()
            scroller = nil
            if moving {
                moving = false
                NSCursor.arrow.set()
                ended(far)
            } else if bounds.contains(convert(e.locationInWindow, from: nil)) {
                click()
            }
        }

        override func viewWillMove(toWindow w: NSWindow?) {
            if w == nil { scroller?.invalidate(); scroller = nil }
        }

        /// Pulled towards an end of a row that goes on there, and near it: the row comes along, faster the further out the pointer
        /// is, up to 480 points a second, however busy the Mac.
        private func scroll() {
            guard moving, let s = start, let sv = enclosingScrollView, let row = sv.documentView else { return }
            let now = ProcessInfo.processInfo.systemUptime, time = CGFloat(min(0.1, now - scrolledAt))
            scrolledAt = now
            let clip = sv.contentView, x = clip.convert(pointer, from: nil).x - clip.bounds.minX, w = clip.bounds.width, edge: CGFloat = 30
            // One taken near an end and pulled away from it leaves the row alone.
            let first = x < edge, last = x > w - edge, way = pointer.x - pressed
            if first ? way < 0 : last ? way > 0 : true { roams = true }
            let out = !roams ? 0 : first ? x - edge : last ? x - w + edge : 0
            let to = min(max(clip.bounds.minX + min(max(out * 12, -480), 480) * time, 0), max(0, row.frame.width - w))
            guard to != clip.bounds.minX else { return }
            clip.scroll(to: NSPoint(x: to, y: clip.bounds.minY))
            sv.reflectScrolledClipView(clip)
            changed(along - s)
        }
    }

    func makeNSView(context: Context) -> V { let v = V(); set(v); return v }
    func updateNSView(_ v: V, context: Context) { set(v) }
    func set(_ v: V) { v.across = across; v.click = click; v.changed = changed; v.ended = ended }
}

/// Drops on a project's rail icon: another project (dragged from the rail or the Chats list) moves to its place, a chat moves
/// into the project; an image file becomes its icon.
@MainActor
struct RailProjectDrop: DropDelegate {
    let workspace: Workspace
    @Binding var dropping: Bool

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.fileURL]) || (AppModel.shared.workspaces.dragging.map { $0 != workspace.id } ?? SessionDrag.shared.fits(workspace))
    }
    func dropEntered(info: DropInfo) { dropping = true }
    func dropExited(info: DropInfo) { dropping = false }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: info.hasItemsConforming(to: [.fileURL]) ? .copy : .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        dropping = false
        let store = AppModel.shared.workspaces
        if let moving = store.dragging, moving != workspace.id { return store.move(moving, onto: workspace.id) }
        if SessionDrag.shared.fits(workspace) { return SessionDrag.shared.drop(on: workspace) }
        guard let p = info.itemProviders(for: [.fileURL]).first else { return false }
        let w = workspace
        _ = p.loadObject(ofClass: NSURL.self) { obj, _ in
            guard let url = obj as? URL else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { _ = ProjectIcons.shared.setCustom(w, from: url) } }
        }
        return true
    }
}

/// Projects hidden from the rail: one small item at its end, whose menu shows them again.
struct RailHiddenProjects: View {
    let hidden: [Workspace]
    @State private var hovering = false

    var body: some View {
        Menu {
            ForEach(hidden) { w in Button("Show \(w.name)") { RailProjects.setHidden(w.id, false) } }
            if hidden.count > 1 {
                Divider()
                Button("Show All") { for w in hidden { RailProjects.setHidden(w.id, false) } }
            }
        } label: {
            VStack(spacing: Look.slim ? 0 : 1) {
                Image(systemName: "eye.slash").font(.system(size: 11))
                Text("\(hidden.count)").font(.system(size: 9.5, weight: .medium).monospacedDigit())
            }
            .frame(width: 34, height: Look.slim ? 36 : 34)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hovering ? Theme.hover : .clear))
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .foregroundStyle(Theme.text3)
        .frame(width: RailView.width)
        .onHover { hovering = $0 }
        .help(hidden.count == 1 ? "1 project hidden from the rail" : "\(hidden.count) projects hidden from the rail")
    }
}

extension ProjectIcons {
    /// Choose Icon…: any image on this Mac becomes the project's icon.
    @MainActor static func choose(for w: Workspace) {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.prompt = "Use as Icon"
        p.message = "A picture for \(w.name): it shows on the icon rail and beside the project's name."
        if p.runModal() == .OK, let u = p.url { shared.setCustom(w, from: u) }
    }
}
