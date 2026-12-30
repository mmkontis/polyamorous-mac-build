import SwiftUI
import AppKit

// The rail: a 52 pt column of icons at the window's far left, always on screen (docs/sidebar-rail, option A in the
// A3 colors). Its pages (Chats, Needs you, Jobs, Skills & MCPs, Activity) pick what the list panel beside it shows;
// More, Search, Workspaces and Settings act at once. Hiding the sidebar (⌃B) hides only the list panel, so the rail
// and its Needs you count stay in view.

struct RailView: View {
    /// 48 in the slim bar (SlimRail.swift), 52 in the full one, which is the rest of this view.
    @MainActor static var width: CGFloat { Look.slim ? 48 : 52 }
    /// The rail's width as shown: none while it is hidden.
    @MainActor static var shownWidth: CGFloat { AppModel.shared.showRail ? width : 0 }
    /// The list panel's width before anyone resizes it.
    static let panelWidth: CGFloat = 236

    @EnvironmentObject var model: AppModel
    @ObservedObject private var needs = NeedsYouIndex.shared

    @AppStorage(NavOrder.key) private var navRaw = ""
    @AppStorage(NavPlaces.listKey) private var listRaw = ""
    @AppStorage(RailUnpinned.key) private var unpinnedRaw = ""
    @ObservedObject private var drag = NavDragState.shared
    /// Redrawn when a chat starts or stops working: the dot on Chats.
    @ObservedObject private var order = SidebarOrder.shared
    @ObservedObject private var look = Look.shared

    var body: some View {
        if look.bar != .full { SlimRail() } else { full }
    }

    private var full: some View {
        VStack(spacing: 5) {
            let unpinned = RailUnpinned.parse(unpinnedRaw)
            ForEach(NavPlaces(navRaw: navRaw, listRaw: listRaw).rail.filter { !unpinned.contains($0) }, id: \.self) { item in page(item) }
            RailButton(symbol: "ellipsis", help: "More pages") { FloatingMenu.shared.showAtPointer(Self.moreEntries(model)) }.equatable()
            Rectangle().fill(Theme.line).frame(width: 22, height: 1).padding(.vertical, 4)
            RailButton(symbol: "magnifyingglass", size: 15, help: "Search (⌘K)") { model.showSearch = true }.equatable()
            RailButton(symbol: "folder", size: 15, open: model.selection == .workspaces, help: "Projects") { model.selection = .workspaces }.equatable()
            // The projects, as in Discord (RailProjects.swift).
            RailProjects()
            // The empty part of the rail takes a dragged icon (or the Assistant from the Chats list) at the end.
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                .onDrop(of: [.text], delegate: NavEndDrop(dragging: $drag.dragging) { item in
                    setPlaces(NavPlaces.toRail(item, before: nil, after: false, navRaw: navRaw, listRaw: listRaw))
                })
            // A new version downloading or ready: it stays here when its card in the list is closed.
            RailUpdateButton()
            RailKeep()
            RailButton(symbol: "gearshape", size: 15, open: SettingsTab(model.selection) != nil, help: "Settings (⌘,)\nRight-click for more") { SettingsTab.open() }
                .equatable()
                .rightClickMenu { settingsEntries() }
        }
        // The first icon about 40 pt down, under the window buttons' line (WindowTopBar).
        .padding(.top, 2)
        .padding(.bottom, 10)
        .frame(width: Self.width)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    // MARK: the pages, in their saved order

    /// A chat in the Chats list finished since you last looked (Unread), in any project.
    var anyUnread: Bool { Self.anyUnread(model.sessions, model.jobs, tick: order.tick) }

    static func anyUnread(_ sessions: SessionStore, _ jobs: JobStore, tick: Int) -> Bool {
        let open = Unread.openId, seen = NeedsYouIndex.shared
        // The same until a chat starts, stops, is read or opened, or the list changes.
        let key = "\(tick)|\(seen.seenSerial)|\(sessions.sessions.count)|\(open?.uuidString ?? "")"
        if let c = Self.unread, c.key == key { return c.any }
        let any = sessions.sessions.contains { s in
            s.archivedAt == nil && Unread.isUnread(s, open: open, seen: seen.seenDate(s.id)) && !jobs.owns(s)
        }
        Self.unread = (key, any)
        return any
    }

    private static var unread: (key: String, any: Bool)?

    @ViewBuilder func page(_ item: NavItem) -> some View {
        RailPageSign(item: item, waiting: needs.count, unread: anyUnread, help: item.help + (item == .assistant ? "" : ". Drag to move it."))
            .opacity(drag.dragging == item ? 0.45 : 1)
            // The drop line: above or below the icon the pointer is over.
            .overlay(alignment: drag.spot?.after == true ? .bottom : .top) {
                if drag.spot?.target == item {
                    Capsule().fill(Theme.accent).frame(width: 30, height: 2)
                        .offset(y: drag.spot?.after == true ? 3.5 : -3.5)
                        .allowsHitTesting(false)
                }
            }
            .onDrag {
                drag.begin(item)
                return NSItemProvider(object: (NavDrop.prefix + item.rawValue) as NSString)
            } preview: {
                Label(item.title, systemImage: item.symbol).padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.regularMaterial, in: Capsule())
            }
            // A page from the rail (a new place) or from the Chats list (onto the rail, above or below this one).
            .onDrop(of: [.text], delegate: NavDrop(target: item, height: RailButton.side, dragging: $drag.dragging, spot: $drag.spot) { moved, at in
                setPlaces(NavPlaces.toRail(moved, before: at.target, after: at.after, navRaw: navRaw, listRaw: listRaw))
            })
            .contextMenu {
                let order = NavOrder.parse(navRaw)
                Button("Open") { pick(item) }
                if item != .chats {
                    Button("Move to the Chats List") { setPlaces(NavPlaces.toList(item, before: nil, after: false, navRaw: navRaw, listRaw: listRaw)) }
                    // Off the rail, into ⋯, which pins it back (A/B vote note, 12 Dec 2026).
                    Button("Unpin") { withAnimation(.snappy(duration: 0.2)) { RailUnpinned.set(item, true) } }
                }
                Divider()
                Button("Move Up") { setOrder(NavOrder.step(order, item, by: -1)) }.disabled(order.first == item)
                Button("Move Down") { setOrder(NavOrder.step(order, item, by: 1)) }.disabled(order.last == item)
                Button("Reset Order") { setOrder(NavOrder.standard) }.disabled(order == NavOrder.standard)
            }
            .accessibilityLabel(item.title)
    }

    /// A page shows in the list panel, which comes back if it was hidden. Skills & MCPs also opens the Library page,
    /// where they are managed.
    func pick(_ item: NavItem) { Self.pick(item, model: model) }

    /// The same from a row in the Chats list (a page moved there).
    static func pick(_ item: NavItem, model: AppModel) {
        if item == .assistant { model.openAssistant(); return }
        // Chats shows every project again (one shown alone was picked with its rail icon), at once: no folding.
        if item == .chats { model.projectFocus = nil }
        withAnimation(.snappy(duration: 0.2)) {
            model.railPage = item
            if !model.showSidebar { model.showSidebar = true }
        }
        if item == .library, model.selection != .apps, model.selection != .skills, model.selection != .mcps, model.selection != .plugins { model.selection = LibraryTab.last.item }
    }

    func setOrder(_ order: [NavItem]) {
        withAnimation(.snappy(duration: 0.2)) { navRaw = NavOrder.raw(order) }
    }

    func setPlaces(_ p: (nav: String, list: String)) {
        withAnimation(.snappy(duration: 0.2)) { navRaw = p.nav; listRaw = p.list }
    }

    // MARK: menus

    /// The pages used less often: full pages in the main area, and the side panel's tabs.
    static func moreEntries(_ m: AppModel) -> [MenuEntry] {
        // Pages unpinned from the rail open from here first (the ones not listed below anyway), and pin back at the end.
        let unpinned = NavItem.allCases.filter { RailUnpinned.current.contains($0) }
        let extra: [MenuEntry] = unpinned.filter { ![.assistant, .needsYou, .jobs].contains($0) }
            .map { item in .item(item.title, item.symbol) { RailView.pick(item, model: m) } }
        let pin: [MenuEntry] = unpinned.isEmpty ? [] : [.divider, .section("Pin", unpinned.map { item in
            .item(item.title, "pin") { withAnimation(.snappy(duration: 0.2)) { RailUnpinned.set(item, false) } }
        })]
        return extra + (extra.isEmpty ? [] : [.divider]) + base(m) + pin
    }

    private static func base(_ m: AppModel) -> [MenuEntry] {
        [
            .item("Assistant", "bubble.left") { m.openAssistant() },
            .item("Accounts", "person.2") { m.selection = .accounts },
            .item("Analytics", "chart.bar") { m.selection = .analytics },
            .item("Needs You", "tray") { m.railPage = .needsYou; m.selection = .needsYou },
            .item("Jobs", "clock.arrow.circlepath") { m.jobsFilter = nil; m.selection = .jobs },
            .divider,
            .item("Activity Monitor", "waveform.path.ecg") { RailView.openActivityWindow() },
            .item("Browser", "globe") { m.toggleDockTab(.browser) },
            .item("Files", "doc.text.magnifyingglass") { m.toggleDockTab(.files) },
            .item("Tasks", "checklist") { m.toggleDockTab(.tasks) },
            .divider,
            .item("Report a Bug…", "ladybug") { BugReporter.shared.open() },
        ]
    }

    func settingsEntries() -> [MenuEntry] {
        let m = model
        return [
            .item("Accounts", "person.2") { m.selection = .accounts },
            .item("Analytics", "chart.bar") { m.selection = .analytics },
            .item("Settings…", "gearshape") { SettingsTab.open() },
            .item("Check for Updates", "arrow.down.circle") { AppUpdater.shared.checkNow() },
        ]
    }

    /// The Activity Monitor window (⌥⌘M), opened through its menu item: SwiftUI's openWindow needs a view.
    static func openActivityWindow() {
        for top in NSApp.mainMenu?.items ?? [] {
            if let item = top.submenu?.items.first(where: { $0.title == "Activity Monitor" }), let action = item.action {
                NSApp.sendAction(action, to: item.target, from: item)
                return
            }
        }
    }
}

/// A page of the full rail: its icon, how many need you, and a dot on Chats while any chat is unread (as in Codex, 11 Dec 2026,
/// docs/sidebar-codex A).
struct RailPageSign: View {
    let item: NavItem
    let waiting: Int
    let unread: Bool
    var room: CGFloat?
    let help: String
    @EnvironmentObject private var model: AppModel

    var body: some View {
        // Chats is on while it shows every project; one project shown alone lights that project's icon instead.
        let on = item == .assistant ? model.isAssistantOpen : model.railPage == item && (item != .chats || model.projectFocus == nil)
        RailButton(symbol: item.symbol, on: on, room: room, help: help) { RailView.pick(item, model: model) }
            .equatable()
            .overlay(alignment: .topTrailing) {
                if item == .needsYou && waiting > 0 { RailBadge(count: waiting).offset(x: room == nil ? 5 : 1, y: -3).allowsHitTesting(false) }
                if item == .chats && unread {
                    Circle().fill(Theme.accent).frame(width: 7, height: 7)
                        .padding(5)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// The same pages in one line at the list's foot, while the projects are hidden and this column with them. Chats is one of them, so
/// there is a way back from the others.
struct RailPagesAcross: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var needs = NeedsYouIndex.shared
    @ObservedObject private var order = SidebarOrder.shared
    @AppStorage(NavOrder.key) private var navRaw = ""
    @AppStorage(NavPlaces.listKey) private var listRaw = ""
    @AppStorage(RailUnpinned.key) private var unpinnedRaw = ""

    var body: some View {
        let off = RailUnpinned.parse(unpinnedRaw), unread = RailView.anyUnread(model.sessions, model.jobs, tick: order.tick)
        HStack(spacing: 0) {
            ForEach(NavPlaces(navRaw: navRaw, listRaw: listRaw).rail.filter { !off.contains($0) }, id: \.self) { item in
                RailPageSign(item: item, waiting: needs.count, unread: unread, room: 38, help: item.help).accessibilityLabel(item.title)
            }
        }
    }
}

/// One rail icon: 34 pt square, 10 pt corners. The open page (and Workspaces, Settings while theirs shows) sits on a
/// soft tile; no ring around it (a blue ring was too loud, 8 Dec 2026). A tap, not a Button: a Button kept the mouse,
/// so a drag never started and the icons couldn't be moved.
struct RailButton: View, Equatable {
    /// Drawn again when it looks different; its action is a new closure each time the rail is.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.symbol == b.symbol && a.size == b.size && a.on == b.on && a.open == b.open && a.faint == b.faint && a.room == b.room && a.help == b.help
    }
    static var side: CGFloat { Look.slim ? 28 : 34 }
    var symbol: String
    var size: CGFloat = 16
    var on = false
    var open = false
    /// The slim rail's pages: quieter than the projects over them.
    var faint = false
    /// How wide a click counts, when it doesn't stand on the rail.
    var room: CGFloat?
    var help: String
    var action: () -> Void
    @State private var hovering = false
    @ObservedObject private var look = Look.shared

    var body: some View {
        let whole = Look.slim ? RailView.width : nil
        Image(systemName: symbol)
            .font(.system(size: size, weight: .regular))
            .frame(minWidth: room == nil ? Self.side : 20, maxWidth: Self.side).frame(height: Self.side)
            .background(RoundedRectangle(cornerRadius: Look.slim ? 8 : 10, style: .continuous)
                .fill(on || open ? (Look.slim || look.behind == .page ? Theme.rowSelected : Theme.railSelected) : hovering ? Theme.hover : Color.clear))
            // On the slim rail a click counts across its whole width. In a line (`room`) many icons stand closer.
            .frame(minWidth: room == nil ? whole : 20, maxWidth: room ?? whole)
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .foregroundStyle(on || open || hovering ? Theme.text1 : faint ? Theme.text3 : Theme.text2)
            .onHover { hovering = $0 }
            .help(help)
            .accessibilityElement()
            .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { action() }
    }
}

/// The count on Needs you: white on the accent, with a faint shadow so it stands off the icon.
struct RailBadge: View {
    var count: Int
    var body: some View {
        Text(count > 99 ? "99+" : "\(count)")
            .font(.system(size: 10, weight: .bold).monospacedDigit())
            .foregroundStyle(RailUpdateButton.onSolid)
            .padding(.horizontal, 4)
            .frame(minWidth: 16, minHeight: 16)
            // White in dark mode, black in light (A/B vote, 12 Dec 2026).
            .background(Capsule().fill(Theme.text1))
            .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
    }
}

// MARK: - The list panel's parts

/// The panel's header line: the page's name, a faint shortcut after it, small icon buttons at its right.
struct PanelHeader<Trailing: View>: View {
    var title: String
    var note: String? = nil
    @ViewBuilder var trailing: Trailing
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 2) {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text1).lineLimit(1)
            if let note { Text(note).font(.system(size: 11)).foregroundStyle(Theme.text3).padding(.leading, 6).lineLimit(1) }
            Spacer(minLength: 4)
            trailing
            // Hides this list (the rail stays); the sidebar button at the top, or a rail icon, brings it back.
            if model.showSidebar {
                PanelIconButton(symbol: "sidebar.left", help: "Hide the left sidebar (⌃B)") {
                    withAnimation(.snappy(duration: 0.2)) { model.showSidebar = false }
                }
            }
        }
        .frame(height: 30)
        .padding(.leading, 18).padding(.trailing, 12)
        .padding(.bottom, 4)
    }
}

/// A 24 pt icon button in the panel's header.
struct PanelIconButton: View {
    var symbol: String
    var size: CGFloat = 13
    var help: String
    var on = false          // a switch that is on: in the accent color
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .regular))
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Theme.hover : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(on ? Theme.accent : hovering ? Theme.text1 : Theme.text2)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A panel header's icon that opens a menu (the Chats list's sort), drawn like PanelIconButton.
struct PanelIconMenu<Content: View>: View {
    var symbol: String
    var size: CGFloat = 13
    var help: String
    @ViewBuilder var content: Content
    @State private var hovering = false

    var body: some View {
        Menu { content } label: {
            Image(systemName: symbol).font(.system(size: size, weight: .regular))
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Theme.hover : Color.clear))
                .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .foregroundStyle(hovering ? Theme.text1 : Theme.text2)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A two-line entry (Needs you, Jobs, Activity): a small status mark, the name and a time on the first line, what it
/// is about on the second. A click opens it in the main area.
struct PanelEntry<Mark: View>: View {
    var title: String
    var meta: String = ""
    var line: String
    var workspace: Workspace? = nil
    var selected = false
    var action: () -> Void
    @ViewBuilder var mark: Mark
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            mark.frame(width: 12, height: 12).padding(.top, 3)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text1).lineLimit(1)
                    Spacer(minLength: 2)
                    if !meta.isEmpty { Text(meta).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.text3).lineLimit(1).layoutPriority(1) }
                }
                HStack(spacing: 5) {
                    if let workspace, !workspace.isAssistant { ProjectTile(workspace: workspace) }
                    Text(line).font(.system(size: 11.5)).foregroundStyle(Theme.text2).lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? Theme.rowSelected : hovering ? Theme.hover : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// A one-line entry (the Library page, an idle total): icon or mark, name, a faint number at the end.
struct PanelLine<Lead: View>: View {
    var title: String
    var meta: String = ""
    var selected = false
    var dim = false
    var height: CGFloat = 30
    var action: (() -> Void)? = nil
    @ViewBuilder var lead: Lead
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            lead
            Text(title).font(.system(size: 13)).foregroundStyle(dim ? Theme.text2 : Theme.text1).lineLimit(1)
            Spacer(minLength: 4)
            if !meta.isEmpty { Text(meta).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.text3) }
        }
        .padding(.horizontal, 8)
        .frame(height: height)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(selected ? Theme.rowSelected : hovering && action != nil ? Theme.hover : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture { action?() }
        .onHover { hovering = $0 }
    }
}

/// A small section label in the panel ("Installed", "Idle").
struct PanelSection: View {
    var title: String
    var body: some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text3)
            .padding(.horizontal, 8).padding(.top, 12).padding(.bottom, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A project's 14 pt mark: its site's icon, else its first letter on its color.
struct ProjectTile: View {
    let workspace: Workspace
    var size: CGFloat = 14
    @ObservedObject private var meta = LinkMeta.shared

    var body: some View {
        let _ = meta.version
        if let host = ProjectSite.host(workspace.site), let icon = meta.icon(for: host) {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        } else {
            let c = ProjectColor(rawValue: workspace.color ?? "").map(\.color) ?? Color.gray
            Text(workspace.name.prefix(1).uppercased())
                .font(.system(size: size * 0.64, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(c))
        }
    }
}

/// The accent dot of an entry that is ready for you, and the paused mark of one waiting on your approval.
struct PanelDot: View {
    var paused = false
    var body: some View {
        if paused {
            ZStack {
                Circle().fill(Theme.accent)
                HStack(spacing: 2) {
                    Capsule().fill(.white).frame(width: 1.6, height: 5)
                    Capsule().fill(.white).frame(width: 1.6, height: 5)
                }
            }
            .frame(width: 12, height: 12)
        } else {
            Circle().fill(Theme.accent).frame(width: 7, height: 7)
        }
    }
}

/// A short time for the panel's entries: "now", "4 min", "2 h", "3 d".
enum PanelTime {
    static func ago(_ d: Date, now: Date = Date()) -> String {
        let s = now.timeIntervalSince(d)
        if s < 60 { return "now" }
        let m = Int(s / 60)
        if m < 60 { return "\(m) min" }
        let h = m / 60
        if h < 24 { return "\(h) h" }
        return "\(h / 24) d"
    }

    /// When a job runs next: "08:00" today, "Mon" this week, "12 Dec" later.
    static func next(_ d: Date, now: Date = Date()) -> String {
        let f = DateFormatter()
        let cal = Calendar.current
        if cal.isDate(d, inSameDayAs: now) { f.dateFormat = "HH:mm" }
        else if d.timeIntervalSince(now) < 6 * 86_400 { f.dateFormat = "EEE" }
        else { f.dateFormat = "d MMM" }
        return f.string(from: d)
    }
}

// MARK: - The pages

/// Needs you: everything waiting on you, newest first, from the same index as the Needs you page (⇧⌘Y).
struct NeedsYouList: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var workspaces: WorkspaceStore
    @ObservedObject private var index = NeedsYouIndex.shared

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Needs you", note: "⇧⌘Y") {
                PanelIconButton(symbol: "arrow.up.left.and.arrow.down.right", size: 12, help: "Open the Needs you page, where you can answer in place") {
                    model.selection = .needsYou
                }
            }
            let items = index.items.sorted { $0.at > $1.at }
            if items.isEmpty {
                PanelEmpty(symbol: "checkmark.circle", text: "Nothing needs you")
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(items) { e in
                            // What it needs in a few words; a permission says which command it asks for.
                            let line = e.kind == .permission ? e.detail.map { e.need + " " + $0 } ?? e.need : e.need
                            PanelEntry(title: e.title, meta: PanelTime.ago(e.at), line: line,
                                       workspace: workspaces.workspace(asked: e.session, in: e.cwd), selected: e.isOpen(model.selection),
                                       action: { if e.kind == .outside { index.pick(e) } else { model.selection = .session(e.session) } }) {
                                switch e.kind {
                                case .permission, .queuePaused, .netPaused: PanelDot(paused: true)
                                case .failed, .limit: Image(systemName: "exclamationmark.circle.fill").font(.system(size: 11)).foregroundStyle(.red)
                                default: PanelDot()
                                }
                            }
                            .help(e.detail ?? e.need)
                        }
                    }
                    .padding(.horizontal, 8)
                }
            }
        }
    }
}

/// Jobs: each job with when it runs next and where; a click opens its thread (or the Jobs page before its first run).
struct JobsList: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var jobs: JobStore
    @EnvironmentObject var workspaces: WorkspaceStore

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Jobs") {
                PanelIconButton(symbol: "arrow.up.left.and.arrow.down.right", size: 12, help: "Open the Jobs page (⌘4)") { model.jobsFilter = nil; model.selection = .jobs }
                PanelIconButton(symbol: "plus", size: 14, help: "New job") { model.jobsFilter = nil; model.selection = .jobs; model.newJobRequested = true }
            }
            if jobs.jobs.isEmpty {
                PanelEmpty(symbol: "clock.arrow.circlepath", text: "No jobs yet")
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(sorted) { j in
                            let thread = jobs.thread(j)
                            let off = !j.enabled || j.isFinished
                            PanelEntry(title: j.title.isEmpty ? "Untitled job" : j.title, meta: meta(j), line: (off ? (j.isFinished ? "Done" : "Paused") : j.summary) + " · " + jobs.placeName(j),
                                       selected: thread.map { model.selection == .session($0.id) } ?? false,
                                       action: { open(j) }) {
                                let clock = Image(systemName: off ? "pause" : "clock.arrow.circlepath").font(.system(size: 11)).foregroundStyle(Theme.text2)
                                if let thread { BusySign(session: thread, more: j.inFlight != nil) { clock } } else if j.inFlight != nil { WorkingDot() } else { clock }
                            }
                            .opacity(off ? 0.55 : 1)
                            .help(j.prompt)
                            .contextMenu {
                                Button("Open Thread") { open(j) }.disabled(thread == nil)
                                Button("Show in Jobs") { model.jobsFilter = nil; model.selection = .jobs }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                }
            }
        }
    }

    /// Running ones first, then by their next run; paused and finished ones last.
    var sorted: [Job] { Self.sorted(jobs.jobs) }

    static func sorted(_ all: [Job]) -> [Job] {
        all.sorted { a, b in
            let ra = a.inFlight != nil, rb = b.inFlight != nil
            if ra != rb { return ra }
            let oa = !a.enabled || a.isFinished, ob = !b.enabled || b.isFinished
            if oa != ob { return !oa }
            return (a.nextRun ?? .distantFuture) < (b.nextRun ?? .distantFuture)
        }
    }

    func meta(_ j: Job) -> String { Self.meta(j) }

    static func meta(_ j: Job) -> String {
        if j.inFlight != nil { return "now" }
        if j.isFinished { return "done" }
        if !j.enabled { return "off" }
        return j.nextRun.map { PanelTime.next($0) } ?? ""
    }

    func open(_ j: Job) {
        if let t = jobs.thread(j) { model.selection = .session(t.id) } else { model.jobsFilter = nil; model.selection = .jobs }
    }
}

/// Activity: the agents running now with their CPU and memory, then the idle ones that keep a process.
struct ActivityList: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var workspaces: WorkspaceStore
    @ObservedObject private var mon = ActivityMonitor.shared

    var body: some View {
        let list = mon.sessions
        let running = list.filter(\.state.busy)
        let idle = list.filter { !$0.state.busy }
        VStack(spacing: 0) {
            PanelHeader(title: "Activity", note: running.isEmpty ? nil : "\(running.count) running") {
                PanelIconButton(symbol: "arrow.up.left.and.arrow.down.right", size: 12, help: "Open the Activity Monitor window (⌥⌘M)") { RailView.openActivityWindow() }
            }
            if list.isEmpty {
                PanelEmpty(symbol: "waveform.path.ecg", text: "No agent is running")
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(running, id: \.id) { s in entry(s) }
                        if !idle.isEmpty {
                            PanelSection(title: "Idle")
                            ForEach(idle, id: \.id) { s in entry(s) }
                        }
                    }
                    .padding(.horizontal, 8)
                }
            }
        }
        .onAppear { mon.watch() }
        .onDisappear { mon.unwatch() }
    }

    func entry(_ s: AgentSession) -> some View {
        let t = mon.tree(s)
        var parts = [s.provider.name]
        if let t { parts.append(ActivityFormat.mem(t.mem)) }
        if s.state.busy { parts.append(PanelTime.ago(s.turnStart ?? s.updated).replacingOccurrences(of: "now", with: "just started")) }
        return PanelEntry(title: s.title, meta: t.map { ActivityFormat.cpu($0.cpu) } ?? "", line: parts.joined(separator: " · "),
                          workspace: workspaces.workspace(of: s), selected: model.selection == .session(s.id),
                          action: { mon.open(s, keepPanel: false) }) {
            BusySign(session: s) { Circle().fill(Theme.text3.opacity(0.6)).frame(width: 6, height: 6) }
        }
    }
}

/// Skills & MCPs: the four Library tabs with their counts, then the MCP servers set up on this Mac.
struct LibraryList: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var skills: SkillStore
    @EnvironmentObject var mcps: MCPStore
    @EnvironmentObject var plugins: PluginStore
    @ObservedObject private var apps = Integrations.shared

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Library") {}
            ScrollView {
                LazyVStack(spacing: 1) {
                    PanelLine(title: "Apps", meta: apps.catalog == nil ? "" : "\(apps.added.count)", selected: model.selection == .apps, action: { model.selection = .apps }) {
                        Image(systemName: "square.grid.2x2").font(.system(size: 13)).foregroundStyle(Theme.text2).frame(width: 18)
                    }
                    PanelLine(title: "Skills", meta: "\(skills.skills.count)", selected: model.selection == .skills, action: { model.selection = .skills }) {
                        Image(systemName: "sparkles").font(.system(size: 13)).foregroundStyle(Theme.text2).frame(width: 18)
                    }
                    PanelLine(title: "MCPs", meta: "\(mcps.servers.count)", selected: model.selection == .mcps, action: { model.selection = .mcps }) {
                        Image(systemName: "powerplug").font(.system(size: 13)).foregroundStyle(Theme.text2).frame(width: 18)
                    }
                    PanelLine(title: "Plugins", meta: plugins.loaded ? "\(plugins.pluginCount)" : "", selected: model.selection == .plugins, action: { model.selection = .plugins }) {
                        Image(systemName: "puzzlepiece.extension").font(.system(size: 13)).foregroundStyle(Theme.text2).frame(width: 18)
                    }
                    if !mcps.servers.isEmpty {
                        PanelSection(title: "Installed")
                        ForEach(mcps.servers) { s in
                            PanelLine(title: s.name, action: { model.selection = .mcps }) {
                                Text(s.name.prefix(1).uppercased()).font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.text2)
                                    .frame(width: 18, height: 18)
                                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.soft))
                            }
                            .help(s.summary)
                        }
                    }
                }
                .padding(.horizontal, 8)
            }
        }
    }

    /// A steady color per server name, from the project colors.
    static func tint(_ name: String) -> Color {
        let colors: [ProjectColor] = [.blue, .green, .orange, .purple, .red, .gray]
        let n = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return colors[n % colors.count].color
    }
}

/// A page with nothing on it: one faint line in the middle.
struct PanelEmpty: View {
    var symbol: String
    var text: String
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 20, weight: .light))
            Text(text).font(.callout)
        }
        .foregroundStyle(Theme.text3)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Screenshots (--rail-shots DIR, on a copy of the data)

extension Shots {
    /// Every rail page, the list hidden and full screen, light and dark, at 1320 × 860.
    @MainActor static func rail(dir: String) {
        if AppModel.shared.plugins.useTestHomes() { PluginTests.shots(dir: dir); return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let model = AppModel.shared
        func chat() -> SidebarItem? {
            let s = model.sessions.roots.filter { !$0.side && !$0.isDraft && model.workspaces.workspace(for: $0.cwd)?.isAssistant == false }
                .max { $0.updated < $1.updated }
            return s.map { .session($0.id) }
        }
        func window() -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.contentView != nil && $0.frame.width > 600 } }
        func fullScreen(_ on: Bool) {
            model.fullScreen = on
            for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { NSApp.windows.forEach { $0.standardWindowButton(b)?.isHidden = on } }
        }
        var steps: [() -> Void] = []
        for (mode, name) in [("dark", NSAppearance.Name.darkAqua), ("light", NSAppearance.Name.aqua)] {
            let cases: [(String, () -> Void, () -> Void)] = [
                ("chats", { model.showSidebar = true; model.railPage = .chats; model.projectFocus = nil; model.selection = chat() }, {}),
                // One project alone, picked with its icon (RailProjects.swift): its pill on the rail, its chats only.
                ("project", {
                    if let w = model.workspaces.workspaces.first(where: { !$0.isAssistant }) { RailProjects.pick(w, model: model) }
                }, { model.projectFocus = nil }),
                // A chat with sub-sessions open in its project shown alone: the line bends, rounded, into the last one
                // (11 Dec 2026, docs/sidebar-codex A).
                ("tree", {
                    let store = model.sessions
                    if model.hideSubSessions { model.foldAll(false) }
                    let root = store.roots.filter { r in
                        !r.pinned && r.archivedAt == nil && !r.side && model.workspaces.workspace(for: r.cwd)?.isAssistant == false
                            && store.treeChildren(of: r).filter { !$0.side && !$0.isDraft && !$0.pinned && $0.archivedAt == nil }.count >= 2
                    }.max { $0.lastWorked < $1.lastWorked }
                    if let root, let w = model.workspaces.workspace(for: root.cwd) {
                        RailProjects.pick(w, model: model)
                        model.foldedSessions.remove(root.id)
                        model.selection = .session(root.id)
                    }
                }, { model.projectFocus = nil }),
                // Sub-sessions working: their parent folded shows a spinner and their number; then its project folded
                // still shows them, under it (RootView's SessionTree, onlyWorking).
                ("working", {
                    model.projectFocus = nil; model.railPage = .chats; model.showSidebar = true
                    let store = model.sessions
                    @MainActor func kids(_ r: AgentSession) -> [AgentSession] { store.treeChildren(of: r).filter { !$0.side && !$0.isDraft && !$0.pinned } }
                    // In the first project, so its rows are on screen.
                    let first = model.workspaces.workspaces.first { !$0.isAssistant }?.id
                    if let root = store.roots.first(where: { r in
                        first != nil && model.workspaces.workspace(for: r.cwd)?.id == first && !r.pinned && kids(r).count >= 3 }) {
                        ShotWork.sessions = Array(kids(root).prefix(3))
                        for k in ShotWork.sessions { k.state = .running }
                        ShotWork.root = root.id
                        model.foldedSessions.insert(root.id)
                        model.selection = .session(root.id)
                    }
                }, {}),
                ("working-folded-project", {
                    if let id = ShotWork.root, let s = model.sessions.session(id), let w = model.workspaces.workspace(for: s.cwd) {
                        model.foldedSessions.remove(id)
                        model.workspaces.update(w.id) { $0.collapsed = true }
                        ShotWork.collapsed = w.id
                    }
                }, {
                    for k in ShotWork.sessions { k.state = .idle }
                    if let w = ShotWork.collapsed { model.workspaces.update(w) { $0.collapsed = false } }
                }),
                // Compact chat in the chat with the most turns: each folded turn small, no card, Show more.
                ("compact", {
                    model.projectFocus = nil; model.railPage = .chats
                    UserDefaults.standard.set(true, forKey: CompactChat.key)
                    let many = model.sessions.roots.filter { !$0.side && !$0.isDraft }
                        .max { $0.items.filter { $0.kind == .user }.count < $1.items.filter { $0.kind == .user }.count }
                    if let many { model.selection = .session(many.id) }
                }, { UserDefaults.standard.set(false, forKey: CompactChat.key) }),
                // Archive and hide (11 Dec 2026): a chat and a project archived, one project hidden from the rail, the
                // Archived section open. On a copy of the data; put back after.
                ("archive", {
                    model.projectFocus = nil; model.railPage = .chats; model.showSidebar = true
                    let ws = model.workspaces.workspaces.filter { !$0.isAssistant }
                    if ws.count > 2 { model.workspaces.setArchived(ws[ws.count - 1].id, true); RailProjects.setHidden(ws[ws.count - 2].id, true) }
                    if let s = model.sessions.roots.first(where: { !$0.side && !$0.isDraft && !$0.pinned }) {
                        model.sessions.setArchived(s, true); ShotWork.archived = s
                        // Its project alone, so the Archived section (and New session at its foot) are on screen.
                        model.projectFocus = model.workspaces.workspace(for: s.cwd)?.id
                    }
                    UserDefaults.standard.set(true, forKey: "showArchived")
                }, {
                    let ws = model.workspaces.workspaces.filter { !$0.isAssistant }
                    for w in ws { model.workspaces.setArchived(w.id, false); RailProjects.setHidden(w.id, false) }
                    if let s = ShotWork.archived { model.sessions.setArchived(s, false) }
                    model.projectFocus = nil
                    UserDefaults.standard.set(false, forKey: "showArchived")
                }),
                // Icon and Color…: a library icon and a color on the first project, the picker open over it.
                ("icon-picker", {
                    model.projectFocus = nil; model.railPage = .chats
                    if let w = model.workspaces.workspaces.first(where: { !$0.isAssistant }) {
                        ShotWork.styled = (w.id, w.icon, w.color)
                        ProjectStyle.setSymbol(w, "bolt.fill")
                        if let fresh = model.workspaces.workspaces.first(where: { $0.id == w.id }) { ProjectStyle.setColor(fresh, .purple) }
                        model.iconPickerFor = w.id
                    }
                }, {
                    model.iconPickerFor = nil
                    if let (id, icon, color) = ShotWork.styled { model.workspaces.update(id) { $0.icon = icon; $0.color = color } }
                }),
                // The side panel's home with its chat box at the foot (12 Dec 2026).
                ("dock-home", { model.projectFocus = nil; model.railPage = .chats; model.selection = chat(); model.showDock = true; model.dockTab = nil },
                 { model.showDock = false }),
                ("needs-you", { model.railPage = .needsYou }, {}),
                ("jobs", { demoJobs(); model.railPage = .jobs }, {}),
                ("library", { model.railPage = .library; model.selection = .skills }, {}),
                ("plugins", { model.railPage = .library; model.selection = .plugins }, {}),
                ("activity", {
                    ActivityMonitorTests.demo()
                    model.railPage = .activity
                    if let s = ActivityMonitor.shared.demoPids.keys.compactMap({ model.sessions.session($0) }).first(where: { $0.state.busy }) { model.selection = .session(s.id) }
                }, {}),
                ("hidden", { model.railPage = .chats; model.selection = chat(); model.showSidebar = false }, {}),
                ("fullscreen", { model.showSidebar = true; fullScreen(true) }, { fullScreen(false) }),
            ]
            let only = Set((ProcessInfo.processInfo.environment["RAIL_SHOTS_ONLY"] ?? "").split(separator: ",").map(String.init))
            for (label, setup, after) in cases where only.isEmpty || only.contains(label) {
                steps.append { NSApp.appearance = NSAppearance(named: name); model.showDock = false; setup() }
                steps.append {}
                steps.append {
                    if let w = window() {
                        w.setContentSize(NSSize(width: 1320, height: 860))
                        capture(w, "\(dir)/\(mode)-rail-\(label).png")
                        // A sheet over it (Icon and Color…) is a window of its own.
                        if let sheet = w.attachedSheet { capture(sheet, "\(dir)/\(mode)-rail-\(label)-sheet.png") }
                    }
                    after()
                }
            }
        }
        steps.append { ActivityMonitorTests.endDemo() }
        func next() {
            guard !steps.isEmpty else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(0) }; return }
            steps.removeFirst()()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { next() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) { next() }
    }
}


/// The chats the rail screenshots set working for a moment (in memory, on a copy of the data).
@MainActor
enum ShotWork {
    static var sessions: [AgentSession] = []
    static var root: UUID?
    static var collapsed: UUID?
    static var archived: AgentSession?
    static var styled: (UUID, String?, String?)?
}

/// Pages unpinned from the rail (Minas, 12 Dec 2026, on the A/B page: "pinned, and can move some into ⋯ to unpin"):
/// they leave the rail, open from its ⋯, and its ⋯ pins them back. Chats can't be unpinned.
enum RailUnpinned {
    static let key = "railUnpinnedPages"
    static func parse(_ raw: String) -> Set<NavItem> {
        Set(raw.split(separator: ",").compactMap { NavItem(rawValue: String($0)) }).subtracting([.chats])
    }
    static var current: Set<NavItem> { parse(UserDefaults.standard.string(forKey: key) ?? "") }
    static func set(_ item: NavItem, _ unpinned: Bool) {
        var s = current
        if unpinned { s.insert(item) } else { s.remove(item) }
        UserDefaults.standard.set(s.map(\.rawValue).sorted().joined(separator: ","), forKey: key)
    }
}
