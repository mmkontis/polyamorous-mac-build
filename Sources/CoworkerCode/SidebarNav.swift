import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The pages on the rail (RailView.swift), in the order you dragged them into. Each one picks what the list panel
/// beside the rail shows. More, Search, Workspaces and Settings are not pages and stay where they are.
enum NavItem: String, CaseIterable, Codable {
    case chats, needsYou, jobs, library, activity
    /// The Assistant, when dragged from the Chats list onto the rail (not a page: a click opens its thread). Its saved
    /// name is its own, so the old sidebar rows' "assistant" doesn't put it there.
    case assistant = "assistantOnRail"

    var title: String {
        switch self {
        case .chats: return "Chats"
        case .needsYou: return "Needs you"
        case .jobs: return "Jobs"
        case .library: return "Library"
        case .activity: return "Activity"
        case .assistant: return "Assistant"
        }
    }

    var symbol: String {
        switch self {
        case .chats: return "bubble.left.and.bubble.right"
        case .needsYou: return "tray"
        case .jobs: return "clock.arrow.circlepath"
        case .library: return "sparkles"
        case .activity: return "waveform.path.ecg"
        case .assistant: return "bubble.left"
        }
    }

    /// The rail's tooltip: the page and its shortcut.
    var help: String {
        switch self {
        case .chats: return "Chats"
        case .needsYou: return "Needs you (⇧⌘Y)"
        case .jobs: return "Jobs (⌘4)"
        case .library: return "Library: skills, MCPs and plugins (⌘2)"
        case .activity: return "Activity: what every agent is running"
        case .assistant: return "Assistant (⌘0). Drag it back to the Chats list to put it there."
        }
    }
}

/// The saved order of the rail's pages ("chats,needsYou,jobs,library,activity" under `sidebarNavOrder`, the key the
/// sidebar's top rows used before the rail). Nothing is saved while it is the default, so a page added later shows in
/// its place, and names from the old rows that are no pages now are dropped.
enum NavOrder {
    static let key = "sidebarNavOrder"
    static let standard: [NavItem] = [.chats, .needsYou, .jobs, .library, .activity]

    /// A saved order made whole: unknown names and repeats dropped, pages it doesn't name put back after the page that
    /// comes before them by default.
    static func parse(_ raw: String) -> [NavItem] {
        var out: [NavItem] = []
        for name in raw.split(separator: ",") {
            if let i = NavItem(rawValue: name.trimmingCharacters(in: .whitespaces)), !out.contains(i) { out.append(i) }
        }
        for (k, item) in standard.enumerated() where !out.contains(item) {
            let before = standard[..<k].last { out.contains($0) }
            let at = before.flatMap { out.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            out.insert(item, at: at)
        }
        return out
    }

    /// What to save: empty for the default order.
    static func raw(_ order: [NavItem]) -> String { order == standard ? "" : order.map(\.rawValue).joined(separator: ",") }

    /// `item` dropped before or after `target`; one not on the rail yet (the Assistant from the Chats list) comes in there.
    static func move(_ order: [NavItem], _ item: NavItem, to target: NavItem, after: Bool) -> [NavItem] {
        guard item != target, order.contains(target) else { return order }
        var o = order
        o.removeAll { $0 == item }
        guard let t = o.firstIndex(of: target) else { return order }
        o.insert(item, at: after ? t + 1 : t)
        return o
    }

    /// The Assistant onto the rail at its end (dropped below the last icon), or off it (dropped on the Chats list).
    static func adding(_ order: [NavItem], _ item: NavItem) -> [NavItem] { order.contains(item) ? order : order + [item] }
    static func removing(_ order: [NavItem], _ item: NavItem) -> [NavItem] { standard.contains(item) ? order : order.filter { $0 != item } }

    /// One step up (-1) or down (+1).
    static func step(_ order: [NavItem], _ item: NavItem, by delta: Int) -> [NavItem] {
        guard let i = order.firstIndex(of: item), order.indices.contains(i + delta) else { return order }
        var o = order
        o.swapAt(i, i + delta)
        return o
    }

    static func load(_ d: UserDefaults = .standard) -> [NavItem] { parse(d.string(forKey: key) ?? "") }

    static func save(_ order: [NavItem], _ d: UserDefaults = .standard) {
        let r = raw(order)
        if r.isEmpty { d.removeObject(forKey: key) } else { d.set(r, forKey: key) }
    }
}

/// Where each page lives: on the rail, or as a row at the top of the Chats list (with the Assistant), each in its own
/// saved order. Any page but Chats (which is the list itself) can be dragged from one to the other and placed above
/// or below another (Minas, 9 Dec 2026). The rail keeps its order under `sidebarNavOrder` (a page moved to the list
/// keeps its rail place there, hidden); the list's rows are under `sidebarListTop`. The Assistant is a list row
/// unless it was moved to the rail.
struct NavPlaces: Equatable {
    static let listKey = "sidebarListTop"
    var rail: [NavItem]          // the rail's pages, as shown
    var list: [NavItem]          // the list's top rows, as shown

    init(navRaw: String, listRaw: String) {
        let order = NavOrder.parse(navRaw)
        var list: [NavItem] = []
        for name in listRaw.split(separator: ",") {
            if let i = NavItem(rawValue: name.trimmingCharacters(in: .whitespaces)), i != .chats, !list.contains(i) { list.append(i) }
        }
        if order.contains(.assistant) { list.removeAll { $0 == .assistant } }
        else if !list.contains(.assistant) { list.insert(.assistant, at: 0) }
        self.list = list
        self.rail = order.filter { !list.contains($0) }
    }

    /// What to save for the list: nothing while it holds just the Assistant.
    static func rawList(_ list: [NavItem]) -> String { list == [.assistant] ? "" : list.map(\.rawValue).joined(separator: ",") }

    /// `item` into the list, above or below `target` (at the end without one). Returns the two saved strings.
    static func toList(_ item: NavItem, before target: NavItem?, after: Bool, navRaw: String, listRaw: String) -> (nav: String, list: String) {
        guard item != .chats else { return (navRaw, listRaw) }
        var order = NavOrder.parse(navRaw)
        if item == .assistant { order.removeAll { $0 == .assistant } }
        var list = NavPlaces(navRaw: NavOrder.raw(order), listRaw: listRaw).list
        list.removeAll { $0 == item }
        if let t = target, t != item, let i = list.firstIndex(of: t) { list.insert(item, at: after ? i + 1 : i) } else { list.append(item) }
        return (NavOrder.raw(order), rawList(list))
    }

    /// `item` onto the rail, above or below `target` (at the end without one).
    static func toRail(_ item: NavItem, before target: NavItem?, after: Bool, navRaw: String, listRaw: String) -> (nav: String, list: String) {
        var list = NavPlaces(navRaw: navRaw, listRaw: listRaw).list
        list.removeAll { $0 == item }
        var order = NavOrder.parse(navRaw)
        if let t = target, t != item, order.contains(t) { order = NavOrder.move(order, item, to: t, after: after) }
        else { order.removeAll { $0 == item }; order.append(item) }
        return (NavOrder.raw(order), rawList(list))
    }
}

/// The rail icon (or the Assistant row) being dragged, shared by the rail and the Chats list so one can take what the
/// other started. It clears itself once the mouse button is up (a drag let go anywhere else never tells).
@MainActor
final class NavDragState: ObservableObject {
    static let shared = NavDragState()
    @Published var dragging: NavItem?
    @Published var spot: NavDropSpot?
    private var timer: Timer?

    func begin(_ item: NavItem) {
        dragging = item
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard NSEvent.pressedMouseButtons == 0 else { return }
                t.invalidate()
                // A moment for the drop to be performed first.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.dragging = nil; self?.spot = nil }
            }
        }
    }
}

/// Where a dragged rail page would land: above or below `target` (the accent line shows it).
struct NavDropSpot: Equatable {
    var target: NavItem
    var after: Bool
}

/// Drops on a rail page: the line follows the pointer (upper half: above the icon, lower half: below it), and letting
/// go moves the page there. Only our own pages are taken ("nav:" + name), never a session dragged over them.
struct NavDrop: DropDelegate {
    static let prefix = "nav:"
    let target: NavItem
    /// Its height, or its width where the pages stand side by side (`across`): past the middle is after it.
    let height: CGFloat
    var across = false
    @Binding var dragging: NavItem?
    @Binding var spot: NavDropSpot?
    let commit: (NavItem, NavDropSpot) -> Void

    func validateDrop(info: DropInfo) -> Bool { dragging != nil && info.hasItemsConforming(to: [.text]) }

    func dropEntered(info: DropInfo) { update(info) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        update(info)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if spot?.target == target { spot = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        let at = place(info)
        spot = nil
        dragging = nil
        guard let p = info.itemProviders(for: [.text]).first else { return false }
        _ = p.loadObject(ofClass: NSString.self) { obj, _ in
            guard let s = obj as? String, s.hasPrefix(Self.prefix), let item = NavItem(rawValue: String(s.dropFirst(Self.prefix.count))) else { return }
            DispatchQueue.main.async { commit(item, at) }
        }
        return true
    }

    private func place(_ info: DropInfo) -> NavDropSpot { NavDropSpot(target: target, after: (across ? info.location.x : info.location.y) > height / 2) }

    private func update(_ info: DropInfo) {
        guard let d = dragging else { return }
        let s = place(info)
        // Dropping a page next to itself changes nothing: no line there.
        if d == target { if spot != nil { spot = nil }; return }
        if spot != s { spot = s }
    }
}

/// Drops on the rail below its last page: the dragged page moves to the end (the Assistant comes onto the rail there).
struct NavEndDrop: DropDelegate {
    @Binding var dragging: NavItem?
    let commit: (NavItem) -> Void
    func validateDrop(info: DropInfo) -> Bool { dragging != nil }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool {
        guard let d = dragging else { return false }
        dragging = nil
        commit(d)
        return true
    }
}

/// Drops on the Chats list: only the Assistant's rail icon, which goes back to its row at the top of the list.
struct NavOffRailDrop: DropDelegate {
    @Binding var dragging: NavItem?
    @Binding var targeted: Bool
    let commit: () -> Void
    func validateDrop(info: DropInfo) -> Bool { dragging == .assistant }
    func dropEntered(info: DropInfo) { targeted = true }
    func dropExited(info: DropInfo) { targeted = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { dragging == .assistant ? DropProposal(operation: .move) : nil }
    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        guard dragging == .assistant else { return false }
        dragging = nil
        commit()
        return true
    }
}

/// The magnifier in the Chats header: opens Search (⌘K).
struct SearchIconButton: View {
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .regular))
                .frame(width: 26, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(hovering ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(hovering ? Color.primary : Color.secondary)
        .onHover { hovering = $0 }
        .help("Search chats, projects and pages (⌘K)")
        .accessibilityLabel("Search")
    }
}

/// In full screen the menu bar brings the window's title bar down with it. Ours has nothing in it but the three
/// window buttons, so it shows only those, over the app's own background: no gray band, no title, no line under it.
/// AppKit draws that band with its own views (NSTitlebarBackgroundView and _NSTitlebarDecorationView) in the
/// full-screen title bar's window (NSToolbarFullScreenWindow); they are hidden while in full screen. Their windowed
/// state (the background hidden, the decoration shown) is noted before full screen and put back after it, so the
/// window looks as it did.
@MainActor
enum FullScreenChrome {
    private struct Noted { weak var view: NSView?; let hidden: Bool }
    /// Each window's title bar views as they were before full screen.
    private static var windowed: [Int: [Noted]] = [:]

    static func apply(_ w: NSWindow, fullScreen: Bool) {
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.titlebarSeparatorStyle = .none
        if fullScreen {
            if windowed[w.windowNumber] == nil { windowed[w.windowNumber] = bandViews(w).map { Noted(view: $0, hidden: $0.isHidden) } }
            for v in bandViews(w) where !v.isHidden { v.isHidden = true }
            clearBarWindow(w)
        } else {
            restore(w)
            // AppKit settles the title bar back into the window a moment later: once more then.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { MainActor.assumeIsolated { restore(w); windowed[w.windowNumber] = nil } }
        }
    }

    private static func restore(_ w: NSWindow) {
        for n in windowed[w.windowNumber] ?? [] { if let v = n.view, v.isHidden != n.hidden { v.isHidden = n.hidden } }
    }

    /// The window the full-screen title bar slides down in (it holds the window buttons then): no shadow under it and
    /// no fill, so only the three buttons show over the app (8 Dec 2026: a dark band with a shadow came down).
    static func clearBarWindow(_ w: NSWindow) {
        guard let bar = w.standardWindowButton(.closeButton)?.window, bar !== w else { return }
        if bar.hasShadow { bar.hasShadow = false }
        if bar.isOpaque { bar.isOpaque = false }
        if bar.backgroundColor != .clear { bar.backgroundColor = .clear }
        if let layer = bar.contentView?.superview?.layer, layer.shadowOpacity != 0 { layer.shadowOpacity = 0 }
    }

    /// The views that paint the title bar's background: everything in the title bar's container that is a visual
    /// effect view or one of AppKit's background, decoration or shadow views, and not a window button or its row.
    static func bandViews(_ w: NSWindow) -> [NSView] {
        guard let close = w.standardWindowButton(.closeButton), let titlebar = close.superview else { return [] }
        let root = titlebar.superview ?? titlebar
        var out: [NSView] = []
        var stack = [root]
        while let v = stack.popLast() {
            let name = String(describing: type(of: v))
            if v is NSButton { continue }
            if v !== root, v !== titlebar, v is NSVisualEffectView || name.contains("Background") || name.contains("Decoration") || name.contains("Shadow") {
                out.append(v)
                continue
            }
            stack += v.subviews
        }
        return out
    }

    /// Follows the windows in and out of full screen. AppKit rebuilds the full-screen title bar now and then, so it
    /// is applied again whenever that window shows or changes.
    static func install() {
        let nc = NotificationCenter.default
        for (name, on) in [(NSWindow.willEnterFullScreenNotification, true), (NSWindow.didEnterFullScreenNotification, true),
                           (NSWindow.didExitFullScreenNotification, false)] {
            nc.addObserver(forName: name, object: nil, queue: .main) { n in
                guard let w = n.object as? NSWindow else { return }
                MainActor.assumeIsolated { apply(w, fullScreen: on) }
            }
        }
        // The title bar's window coming into view (the menu bar sliding down) or moving: at once.
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification, NSWindow.didResizeNotification,
                     NSWindow.didMoveNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { reapply(force: true) }
            }
        }
        // Anything else AppKit redoes, at most 4 times a second (didUpdate comes after every event).
        nc.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { reapply(force: false) }
        }
    }

    private static var lastCheck = 0.0
    /// The band hidden again in every full-screen window.
    static func reapply(force: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - lastCheck > 0.25 else { return }
        lastCheck = now
        for w in NSApp.windows where w.styleMask.contains(.fullScreen) {
            for v in bandViews(w) where !v.isHidden { v.isHidden = true }
            clearBarWindow(w)
        }
    }
}
