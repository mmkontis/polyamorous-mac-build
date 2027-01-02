import SwiftUI
import AppKit

// The slim rail (docs/quiet/SPEC.md, Sidebar A): All and the projects at the top, the other pages small and faint at the
// foot over your icon, and nothing but room between (Minas, 24 Dec 2026: the projects are what gets used). What the full rail had besides (⋯, search, workspaces, activity, hide and the
// gear) is in your icon's menu (You.swift), and search is in the list's head. The full rail stays in RailView.swift.

/// Where each page is in the slim bar: on the rail, as a row at the top of the list, or in neither, which leaves it in
/// your icon's menu. Until something is moved here it follows the full bar's places, so pages you dragged or unpinned
/// there keep their order; from then on it has its own, and the full bar stays as it was.
struct SlimPlaces: Equatable {
    static let key = "slimRailPages"
    static let standard: [NavItem] = [.chats, .assistant, .needsYou, .jobs, .library]

    var rail = standard
    var list: [NavItem] = []

    init(rail: [NavItem] = standard, list: [NavItem] = []) { self.rail = rail; self.list = list }

    /// `raw`: what was saved here ("chats,needsYou|jobs": the rail, then the list). The rest: the full bar's.
    init(_ raw: String, nav: String = "", list old: String = "", unpinned: String = "") {
        if !raw.isEmpty {
            let parts = raw.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            rail = Self.pages(parts[0])
            list = Self.pages(parts.count > 1 ? parts[1] : "").filter { $0 != .chats && !rail.contains($0) }
            first()
            return
        }
        // Activity is in your icon's menu now, and the Assistant on the rail, after Chats unless you put it elsewhere.
        list = NavPlaces(navRaw: nav, listRaw: old).list.filter { $0 != .assistant && $0 != .activity }
        let off = RailUnpinned.parse(unpinned)
        var order = NavOrder.parse(nav)
        if !order.contains(.assistant) { order.insert(.assistant, at: (order.firstIndex(of: .chats) ?? -1) + 1) }
        rail = order.filter { $0 != .activity && !off.contains($0) && !list.contains($0) }
        first()
    }

    /// Chats is the list itself: it never leaves the rail, and stands over the projects as All. The rest are the pages
    /// at the foot.
    private mutating func first() { rail = [.chats] + rail.filter { $0 != .chats } }
    var foot: [NavItem] { rail.filter { $0 != .chats } }

    private static func pages(_ s: String) -> [NavItem] {
        s.split(separator: ",").compactMap { NavItem(rawValue: $0.trimmingCharacters(in: .whitespaces)) }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    var raw: String { rail.map(\.rawValue).joined(separator: ",") + "|" + list.map(\.rawValue).joined(separator: ",") }

    /// Neither on the rail nor in the list.
    var off: [NavItem] { NavItem.allCases.filter { !rail.contains($0) && !list.contains($0) } }

    /// Onto the rail, above or below `target`; at its end without one.
    func toRail(_ item: NavItem, by target: NavItem? = nil, after: Bool = true) -> Self {
        guard item != .chats, target != item else { return self }
        var p = self
        p.list.removeAll { $0 == item }
        p.rail.removeAll { $0 == item }
        p.rail.insert(item, at: target.flatMap { p.rail.firstIndex(of: $0) }.map { after ? $0 + 1 : $0 } ?? p.rail.count)
        return p
    }

    /// Into the list's top rows, the same way.
    func toList(_ item: NavItem, by target: NavItem? = nil, after: Bool = true) -> Self {
        guard item != .chats, target != item else { return self }
        var p = self
        p.rail.removeAll { $0 == item }
        p.list.removeAll { $0 == item }
        p.list.insert(item, at: target.flatMap { p.list.firstIndex(of: $0) }.map { after ? $0 + 1 : $0 } ?? p.list.count)
        return p
    }

    /// Off both: it opens from your icon's menu, and any rail icon's menu pins it back.
    func unpin(_ item: NavItem) -> Self {
        guard item != .chats else { return self }
        var p = self
        p.rail.removeAll { $0 == item }
        p.list.removeAll { $0 == item }
        return p
    }

    /// Up (-1) or down (+1) at the rail's foot.
    func step(_ item: NavItem, _ delta: Int) -> Self {
        var p = self
        p.rail = [.chats] + NavOrder.step(foot, item, by: delta)
        return p
    }
}

extension NavItem {
    /// Its name in the slim bar.
    var name: String { self == .library ? "Library" : self == .chats ? "All chats" : title }
    /// Its tooltip there: the name and the shortcut.
    var hint: String {
        switch self {
        case .chats: return "Every project's chats"
        case .assistant: return "Assistant (⌘0)"
        case .needsYou: return "Needs you (⇧⌘Y)"
        case .jobs: return "Jobs (⌘4)"
        case .library: return "Library (⌘2)"
        case .activity: return "Activity"
        }
    }
    /// Its sign there.
    var sign: String {
        switch self {
        case .assistant: return "sparkle"
        case .library: return "books.vertical"
        case .chats: return "square.grid.2x2"
        default: return symbol
        }
    }
}

struct SlimRail: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var drag = NavDragState.shared
    /// All is marked as the projects are (Look › Project icons).
    @ObservedObject private var look = Look.shared
    @SavedPlaces private var places
    @State private var over = false

    var body: some View {
        VStack(spacing: 0) {
            SlimAll(on: model.railPage == .chats && model.projectFocus == nil && !model.isAssistantOpen, tiles: RailProjects.tiles) { RailView.pick(.chats, model: model) }
                .equatable()
                .rightClickMenu { allMenu }
                .zIndex(1)
            RailProjects(over: over)
            // The room between takes a dragged page at the foot's end, and has the rail's own menu.
            Color.clear.frame(maxWidth: .infinity, minHeight: 14, maxHeight: .infinity).contentShape(Rectangle())
                .onDrop(of: [.text], delegate: NavEndDrop(dragging: $drag.dragging) { places = places.toRail($0) })
                .contextMenu {
                    SlimPins(); hiddenProjects
                    if model.showRail { Button("Hide Projects") { model.toggleRail() } } else { Button("Keep Projects Here") { RailWay.kept.set() } }
                }
            if Look.column {
                // The pages right over the gear. You and a new version are at the list's foot, unless the list is hidden.
                RailKeep()
                SlimPageButtons()
                if !model.showSidebar { RailUpdateButton() }
                YouButton(gear: true, on: SettingsTab(model.selection) != nil)
            } else {
                SlimPageButtons()
                // A new version downloading or ready.
                RailUpdateButton().padding(.top, 6)
                YouButton().padding(.top, 8)
            }
        }
        .onHover { over = $0 }
        // All stands under the window buttons, level with the list's head.
        .padding(.top, -1)
        .padding(.bottom, 10)
        .frame(width: RailView.width)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var allMenu: [MenuEntry] {
        let hidden = RailProjects.hidden(model.workspaces)
        return [.item("New Chat", "plus") { model.newSession() }] + (hidden.isEmpty ? [] : [.divider])
            + hidden.map { w in .item("Show \(w.name)", "eye") { RailProjects.setHidden(w.id, false) } }
    }

    /// Projects you hid from the rail, to bring back.
    @ViewBuilder private var hiddenProjects: some View {
        let hidden = RailProjects.hidden(model.workspaces)
        if !hidden.isEmpty {
            ForEach(hidden) { w in Button("Show \(w.name)") { RailProjects.setHidden(w.id, false) } }
            Divider()
        }
    }
}

/// The slim bar's places as they are saved, for a view that shows or moves them.
@MainActor @propertyWrapper
struct SavedPlaces: DynamicProperty {
    @AppStorage(SlimPlaces.key) private var raw = ""
    @AppStorage(NavOrder.key) private var nav = ""
    @AppStorage(NavPlaces.listKey) private var list = ""
    @AppStorage(RailUnpinned.key) private var unpinned = ""
    var wrappedValue: SlimPlaces {
        get { SlimPlaces.read(raw, nav: nav, list: list, unpinned: unpinned) }
        nonmutating set { withAnimation(.snappy(duration: 0.2)) { raw = newValue.raw } }
    }
}

/// The pages besides the chats, small and faint: over your icon at the rail's foot, or beside it in one line at the list's
/// foot while the projects are hidden (`across`).
struct SlimPageButtons: View {
    var across = false
    @EnvironmentObject var model: AppModel
    @ObservedObject private var needs = NeedsYouIndex.shared
    @ObservedObject private var drag = NavDragState.shared
    /// Redrawn when a chat starts or stops working (the dots).
    @ObservedObject private var order = SidebarOrder.shared
    @SavedPlaces private var places
    @State private var instructing = false

    var body: some View {
        Group {
            if across {
                HStack(spacing: 0) {
                    // No project's icon leads back to the chats here.
                    if model.railPage != .chats { button(.chats).contextMenu { menu(.chats) } }
                    ForEach(places.foot, id: \.self) { page($0) }
                }
            } else {
                VStack(spacing: 0) { ForEach(places.foot, id: \.self) { page($0) } }
            }
        }
        .sheet(isPresented: $instructing) { if let w = model.workspaces.assistant { WorkspaceEditor(workspace: w).modifier(AsWindow()) } }
    }

    /// One lit icon at a time.
    private func isOn(_ item: NavItem) -> Bool {
        item == .assistant ? model.isAssistantOpen : model.railPage == item && !model.isAssistantOpen
    }

    /// What its dot says: orange when something waits for you there, ink when it finished since you last looked.
    private func dot(_ item: NavItem) -> Color? {
        switch item {
        case .needsYou: return needs.count > 0 ? Theme.needsYou : nil
        case .assistant:
            guard let s = model.assistantThread, !model.isAssistantOpen else { return nil }
            return s.state == .waiting || s.hasOpenQuestion ? Theme.needsYou : Unread.isUnread(s) ? Theme.text1 : nil
        default: return nil
        }
    }

    private func open(_ item: NavItem) {
        // Back to the chats as they were, one project's or all of them.
        if item == .chats { withAnimation(.snappy(duration: 0.2)) { model.railPage = .chats } } else { RailView.pick(item, model: model) }
    }

    private func button(_ item: NavItem) -> some View {
        let dot = dot(item), back = item == .chats
        return RailButton(symbol: back ? item.symbol : item.sign, size: 14, on: isOn(item), faint: true, room: across ? 30 : nil,
                          help: back ? "Back to the chats" : item == .needsYou && needs.count > 0 ? "\(needs.count) need you (⇧⌘Y)" : item.hint) { open(item) }
            .equatable()
            .overlay(alignment: .topTrailing) { if let dot { RailDot(color: dot).padding(.trailing, across ? 4 : 13).padding(.top, 5) } }
            .accessibilityLabel(back ? "Chats" : item.name)
            .accessibilityValue(item == .needsYou ? (needs.count > 0 ? "\(needs.count) waiting" : "") : dot == nil ? "" : "Unread")
    }

    /// It can be dragged: to another place beside the others, or into the list.
    private func page(_ item: NavItem) -> some View {
        let after = drag.spot?.after == true, off: CGFloat = after ? 1 : -1
        return button(item)
            .opacity(drag.dragging == item ? 0.45 : 1)
            // The drop line: before or after the icon the pointer is over.
            .overlay(alignment: across ? (after ? .trailing : .leading) : after ? .bottom : .top) {
                if drag.spot?.target == item {
                    Capsule().fill(Theme.text1).frame(width: across ? 2 : 26, height: across ? 20 : 2).offset(x: across ? off : 0, y: across ? 0 : off).allowsHitTesting(false)
                }
            }
            .onDrag {
                drag.begin(item)
                return NSItemProvider(object: (NavDrop.prefix + item.rawValue) as NSString)
            } preview: { NavDragLabel(item: item) }
            .onDrop(of: [.text], delegate: NavDrop(target: item, height: across ? 30 : RailButton.side, across: across, dragging: $drag.dragging, spot: $drag.spot) { moved, at in
                places = places.toRail(moved, by: at.target, after: at.after)
            })
            .contextMenu { menu(item) }
    }

    @ViewBuilder private func menu(_ item: NavItem) -> some View {
        Button("Open") { open(item) }
        if item == .assistant { AssistantMenu { instructing = true }; Divider() }
        if item != .chats {
            Button("Move to the Chats List") { places = places.toList(item) }
            Button(Look.column ? "Remove from Here" : "Unpin") { places = places.unpin(item) }
        }
        SlimPins()
        if item != .chats {
            Divider()
            Button(across ? "Move Left" : "Move Up") { places = places.step(item, -1) }.disabled(places.foot.first == item)
            Button(across ? "Move Right" : "Move Down") { places = places.step(item, 1) }.disabled(places.foot.last == item)
            Button("Reset Order") { places = SlimPlaces.start }.disabled(places == SlimPlaces.start)
        }
    }
}

/// The pages that are in neither place, to pin back.
struct SlimPins: View {
    @SavedPlaces private var places
    var body: some View {
        let off = places.off
        if !off.isEmpty {
            Divider()
            ForEach(off, id: \.self) { p in Button(Look.column ? "Add \(p.name)" : "Pin \(p.name)") { places = places.toRail(p) } }
            Divider()
        }
    }
}

/// The list's foot while the projects are hidden: your icon, where it was, a new version if there is one, and the pages in one line.
struct SlimFoot: View {
    @ObservedObject private var drag = NavDragState.shared
    @SavedPlaces private var places

    var body: some View {
        HStack(spacing: 0) {
            YouButton()
            RailUpdateButton(side: 26)
            // The room between takes a page dragged here from the list.
            Color.clear.frame(maxWidth: .infinity).frame(height: 28).contentShape(Rectangle())
                .onDrop(of: [.text], delegate: NavEndDrop(dragging: $drag.dragging) { places = places.toRail($0, by: places.foot.first, after: false) })
            // What the others leave is for the icons first: they give way only when there are many.
            SlimPageButtons(across: true).layoutPriority(1)
        }
        .padding(.trailing, Slim.side - 2)
        .padding(.top, 6).padding(.bottom, 10)
    }
}

/// What the Assistant's icon and its row in the list offer besides opening it.
struct AssistantMenu: View {
    let instructions: () -> Void
    var body: some View {
        Button("Start Over in a New Thread") { AppModel.shared.newAssistantThread() }
        Button("Instructions…", action: instructions)
        if let w = AppModel.shared.workspaces.assistant {
            Button("Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: w.path) }
        }
    }
}

/// What goes along under the pointer while a page is dragged.
struct NavDragLabel: View {
    let item: NavItem
    var body: some View {
        Label(item.name, systemImage: item.sign).padding(.horizontal, 10).padding(.vertical, 5).background(.regularMaterial, in: Capsule())
    }
}

/// The small dot at a rail icon's corner.
struct RailDot: View {
    var color: Color = Theme.text1
    var size: CGFloat = 5
    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
            .allowsHitTesting(false)
    }
}

/// A round bite out of a project tile's corner, where its dot sits: what is behind the rail shows around the dot, whatever
/// that is, so it is seen on a logo of any color.
struct TileBite: Shape {
    /// The dot's middle, in a tile of 34.
    static let dot = CGPoint(x: 31, y: 3)
    let open: Bool
    func path(in r: CGRect) -> Path {
        var p = Path(r.insetBy(dx: -12, dy: -12))
        if open { p.addEllipse(in: CGRect(x: r.minX + Self.dot.x - 6.5, y: r.minY + Self.dot.y - 6.5, width: 13, height: 13)) }
        return p
    }
}

/// As in Discord: a pill at the window's edge, tall on what the list shows, short under the pointer.
struct RailPill: View {
    let on: Bool
    let hovering: Bool
    var body: some View {
        if on || hovering {
            Capsule().fill(Theme.text1).frame(width: 4, height: on ? 20 : 8).offset(x: Look.slim ? -1 : -2)
                .allowsHitTesting(false)
        }
    }
}

/// Every project's chats, over the projects.
struct SlimAll: View, Equatable {
    nonisolated static func == (a: Self, b: Self) -> Bool { a.on == b.on && a.tiles == b.tiles }
    let on: Bool
    /// Over colored tiles it has their pill: a gray tile there is a logo with see-through parts.
    let tiles: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Image(systemName: NavItem.chats.sign).font(.system(size: 15))
            .frame(width: 32, height: 32)
            .background { if on, !tiles { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.rowSelected) } }
            .foregroundStyle(on || hovering ? Theme.text1 : Theme.text2)
            .frame(width: RailView.width, height: 36)
            .overlay(alignment: .leading) { if tiles { RailPill(on: on, hovering: hovering) } }
            .contentShape(Rectangle())
            // The same press as a project's icon under it: a plain tap this near the window's top edge never came.
            .overlay(RailPress(click: action, changed: { _ in }, ended: { _ in }))
            .onHover { hovering = $0 }
            .help(NavItem.chats.hint)
            .accessibilityElement()
            .accessibilityLabel("All projects")
            .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { action() }
    }
}

/// "+6" after the projects: the ones not used for two weeks, shown in place by a click and folded by another.
struct SlimMoreProjects: View {
    static let height: CGFloat = 28
    let count: Int
    @Binding var open: Bool
    @State private var hovering = false

    var body: some View {
        Group {
            if open { Image(systemName: "chevron.up").font(.system(size: 10, weight: .semibold)) }
            else { Text("+\(count)").font(.system(size: 11.5, weight: .medium).monospacedDigit()) }
        }
        .foregroundStyle(hovering ? Theme.text1 : Theme.text3)
        .frame(width: RailView.width, height: Self.height)
        .contentShape(Rectangle())
        .overlay(RailPress(click: { withAnimation(.snappy(duration: 0.2)) { open.toggle() } }, changed: { _ in }, ended: { _ in }))
        .onHover { hovering = $0 }
        .onReceive(NotificationCenter.default.publisher(for: SidebarShots.open)) { open = $0.object as? String == "more" }
        .help(open ? "Show fewer projects" : "\(count) more projects, not used for two weeks")
        .accessibilityElement()
        .accessibilityLabel(open ? "Show fewer projects" : "Show \(count) more projects")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open.toggle() }
    }
}

/// + at the end of the projects: a new project, or a folder already on this Mac.
struct SlimAddProject: View {
    static let height: CGFloat = 28
    @EnvironmentObject var workspaces: WorkspaceStore
    @State private var open = false

    var body: some View {
        QuietIcon(symbol: "plus", size: 12, on: open, help: "Add a project") { open.toggle() }
            .task { await workspaces.loadRecent() }
            .popover(isPresented: $open, arrowEdge: .trailing) { AddWorkspacePanel { open = false }.modifier(AsWindow()) }
            .frame(width: RailView.width, height: Self.height)
    }
}
