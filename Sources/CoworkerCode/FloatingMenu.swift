import SwiftUI
import AppKit

/// Coworker Code's own drop-down (the ⋯ buttons and right-clicks on sessions and projects): a solid gray panel, an
/// icon on each main option, few options, and the rarely used ones folded under "More". The system menus listed
/// everything in plain text.
enum MenuEntry: Identifiable {
    case item(String, String, destructive: Bool = false, disabled: Bool = false, action: () -> Void)
    case more([MenuEntry])        // the rare options: shown flat under a faint "Advanced" label (A/B vote, 12 Dec 2026)
    case section(String, [MenuEntry]) // options under a faint label of their own (a chat's past side chats)
    case submenu(String, String, [MenuEntry]) // a row with › whose options open in a second menu beside it (a chat's Advanced)
    case divider
    case view(AnyView)            // a row of its own (the project color dots)

    var id: String {
        switch self {
        case .item(let t, _, _, _, _): return "i:" + t
        case .more: return "more"
        case .section(let t, _): return "s:" + t
        case .submenu(let t, _, _): return "m:" + t
        case .divider: return "d:" + UUID().uuidString
        case .view: return "v:" + UUID().uuidString
        }
    }
}

@MainActor
final class FloatingMenu {
    static let shared = FloatingMenu()
    private var panel: NSPanel?
    private var monitor: Any?
    private var openedAt = Date.distantPast
    /// The second menu a submenu row opens beside the first, and that row's title.
    private var sub: NSPanel?
    private var subTitle: String?
    /// Its row in the first menu, on screen: the pointer still on it keeps the submenu.
    private var subRow: NSRect = .zero

    /// Shows `entries` with the top-left corner at `point` (screen coordinates), kept on screen.
    func show(_ entries: [MenuEntry], at point: NSPoint, in window: NSWindow?) {
        hide()
        let host = NSHostingView(rootView: FloatingMenuView(entries: entries, close: { [weak self] in self?.hide() }))
        let size = host.fittingSize
        let screen = (window?.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        var origin = NSPoint(x: point.x, y: point.y - size.height)
        origin.x = min(max(origin.x, screen.minX + 6), screen.maxX - size.width - 6)
        if origin.y < screen.minY + 6 { origin.y = min(point.y + 4, screen.maxY - size.height - 6) }
        let p = NSPanel(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .popUpMenu
        p.contentView = host
        window?.addChildWindow(p, ordered: .above)
        p.orderFront(nil)
        panel = p
        // A click anywhere else, Esc or a scroll closes it.
        openedAt = Date()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel]) { [weak self] e in
            MainActor.assumeIsolated {
                guard let self, let p = self.panel else { return e }
                if e.window === p || (self.sub != nil && e.window === self.sub), e.type != .keyDown { return e }
                // A scroll that goes nowhere keeps it: two fingers on a trackpad send one as they touch it ("may begin"), and
                // a two-finger click is a right-click there, so the menu it opened shut at once (Minas, 25 Dec 2026). Under the
                // pointer is the menu's see-through corner, so that scroll went to the window. Nor any in its first moment.
                if e.type == .scrollWheel, Self.stays(phase: e.phase, dx: e.scrollingDeltaX, dy: e.scrollingDeltaY,
                                                       age: Date().timeIntervalSince(self.openedAt)) { return e }
                if e.type == .keyDown && e.keyCode != 53 { return e }
                self.hide()
                return e.type == .keyDown ? nil : e
            }
        }
    }

    /// Whether a scroll leaves the menu open: one that hasn't moved anything yet, or that comes in its first 0.4 s. Pure.
    nonisolated static func stays(phase: NSEvent.Phase, dx: CGFloat, dy: CGFloat, age: TimeInterval) -> Bool {
        if age < 0.4 { return true }
        if phase.contains(.mayBegin) || phase.contains(.cancelled) { return true }
        return dx == 0 && dy == 0
    }

    /// A submenu as wide as its longest option, each on one line (Advanced's "Duplicate on <an email>" broke in two at
    /// 230). From 230 to 380; a longer one still wraps. Paddings 10 + 16, icon 18, two gaps of 9, the spacer 8, and 6 to spare.
    static func fit(_ entries: [MenuEntry]) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 13)
        let widest = entries.map { e -> CGFloat in
            guard case .item(let t, _, _, _, _) = e else { return 0 }
            return (t as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0
        return min(380, max(230, ceil(widest) + 76))
    }

    /// Below the pointer (a ⋯ button's click).
    func showAtPointer(_ entries: [MenuEntry]) {
        let p = NSEvent.mouseLocation
        show(entries, at: NSPoint(x: p.x - 8, y: p.y - 10), in: NSApp.keyWindow)
    }

    /// A submenu row's options in a second menu at its right (at its left when there is no room), its first option level
    /// with the row. `row` is the row's frame in the first menu, top-left origin.
    func showSub(_ entries: [MenuEntry], title: String, row: CGRect) {
        guard let p = panel else { return }
        if subTitle == title, sub != nil { return }
        hideSub()
        // One that holds a view of its own (Icon and Color's icons and colors) is as wide as that view.
        let inline = entries.contains { if case .view = $0 { return true } else { return false } }
        let host = NSHostingView(rootView: FloatingMenuView(entries: entries, close: { [weak self] in self?.hide() }, level: 1,
                                                            width: inline ? ProjectStyleInline.width + 26 : Self.fit(entries)))
        let size = host.fittingSize
        let screen = (p.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        let rowTop = p.frame.maxY - row.minY
        subRow = NSRect(x: p.frame.minX + row.minX, y: rowTop - row.height, width: row.width, height: row.height)
        var origin = NSPoint(x: p.frame.maxX - 3, y: rowTop + 5 - size.height)
        if origin.x + size.width > screen.maxX - 6 { origin.x = p.frame.minX - size.width + 3 }
        origin.y = min(max(origin.y, screen.minY + 6), screen.maxY - size.height - 6)
        let s = NSPanel(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        s.isOpaque = false
        s.backgroundColor = .clear
        s.hasShadow = true
        s.level = .popUpMenu
        s.contentView = host
        p.addChildWindow(s, ordered: .above)
        s.orderFront(nil)
        sub = s
        subTitle = title
    }

    /// The pointer went on to another row of the first menu: the submenu goes a moment later, unless the pointer is on its
    /// way into it (on it by then, or back on its row). A straight line from the row down into the submenu crosses others.
    func hideSubSoon() {
        guard sub != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, let s = self.sub else { return }
            let at = NSEvent.mouseLocation
            if s.frame.contains(at) || self.subRow.contains(at) { return }
            self.hideSub()
        }
    }

    func hideSub() {
        guard let s = sub else { return }
        s.parent?.removeChildWindow(s)
        s.orderOut(nil)
        sub = nil
        subTitle = nil
    }

    func hide() {
        hideSub()
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        guard let p = panel else { return }
        p.parent?.removeChildWindow(p)
        p.orderOut(nil)
        panel = nil
    }

    var visible: Bool { panel?.isVisible == true }
    var window: NSWindow? { panel }
}

struct FloatingMenuView: View {
    let entries: [MenuEntry]
    var close: () -> Void
    /// 1 in a submenu's own menu: the pointer on one of its rows leaves it open.
    var level = 0
    var width: CGFloat = 230
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            rows(entries)
        }
        .padding(5)
        .frame(width: width)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(scheme == .dark ? Color(white: 0.19) : Color(white: 0.95)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        .fixedSize()
    }

    /// A faint label, then its options at full size: nothing folded away.
    @ViewBuilder func section(_ title: String, _ inner: [MenuEntry]) -> some View {
        Text(title).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.text3)
            .padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 1)
        ForEach(Array(inner.enumerated()), id: \.offset) { _, m in
            if case .item(let t, let s, let d, let dis, let a) = m {
                FloatingMenuRow(title: t, symbol: s, destructive: d, disabled: dis) { close(); a() }
            } else if case .divider = m {
                Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 6)
            }
        }
    }

    @ViewBuilder func rows(_ list: [MenuEntry]) -> some View {
        ForEach(Array(list.enumerated()), id: \.offset) { _, e in
            switch e {
            case .item(let title, let symbol, let destructive, let disabled, let action):
                FloatingMenuRow(title: title, symbol: symbol, destructive: destructive, disabled: disabled) { close(); action() }
                    // Another row of the first menu closes the open submenu.
                    .onHover { if $0, level == 0 { FloatingMenu.shared.hideSubSoon() } }
            case .submenu(let title, let symbol, let inner):
                FloatingSubmenuRow(title: title, symbol: symbol, entries: inner)
            case .divider:
                Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 6)
            case .view(let v):
                v.padding(.horizontal, 8).padding(.vertical, 5)
            case .more(let inner):
                section("Advanced", inner)
            case .section(let title, let inner):
                section(title, inner)
            }
        }
    }
}

struct FloatingMenuRow: View {
    let title: String
    let symbol: String
    var destructive = false
    var disabled = false
    var trailing: String? = nil
    var keepOpen = false
    var small = false
    let action: () -> Void
    @State private var hovering = false
    /// In place of a symbol: a small spinner, for what runs.
    static let spins = "spins"

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                if symbol == Self.spins {
                    TurningArc().frame(width: 14, height: 14).frame(width: 18).accessibilityHidden(true)
                } else {
                    Image(systemName: symbol).font(.system(size: small ? 11.5 : 12.5, weight: .medium)).frame(width: 18)
                        .foregroundStyle(destructive ? Color.red : (hovering ? Color.primary : Color.secondary))
                }
                Text(title).font(.system(size: small ? 12.5 : 13)).foregroundStyle(destructive ? Color.red : Color.primary)
                Spacer(minLength: 8)
                if let trailing { Image(systemName: trailing).font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary) }
            }
            .padding(.horizontal, 8).padding(.vertical, small ? 5 : 6)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(hovering && !disabled ? 0.09 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        .onHover { hovering = $0 }
    }
}

/// A row whose options open in a second menu beside it: under the pointer for a moment, or at a click.
struct FloatingSubmenuRow: View {
    let title: String
    let symbol: String
    let entries: [MenuEntry]
    @State private var frame: CGRect = .zero
    @State private var hovering = false

    var body: some View {
        FloatingMenuRow(title: title, symbol: symbol, trailing: "chevron.right", action: open)
            .background(GeometryReader { g in Color.clear.onAppear { frame = g.frame(in: .global) } })
            .onHover { over in
                hovering = over
                guard over else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { if hovering { open() } }
            }
    }

    private func open() { FloatingMenu.shared.showSub(entries, title: title, row: frame) }
}

/// Right-click (or Control-click) shows our drop-down instead of the system menu. Every other mouse event goes
/// through to the view under it.
struct RightClickMenu: NSViewRepresentable {
    let entries: () -> [MenuEntry]

    final class V: NSView {
        var entries: () -> [MenuEntry] = { [] }
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let e = NSApp.currentEvent else { return nil }
            let right = e.type == .rightMouseDown || e.type == .rightMouseUp
                || (e.type == .leftMouseDown && e.modifierFlags.contains(.control))
            return right ? super.hitTest(point) : nil
        }
        override func rightMouseDown(with event: NSEvent) { open(event) }
        override func mouseDown(with event: NSEvent) { open(event) }        // Control-click
        override func menu(for event: NSEvent) -> NSMenu? { nil }
        func open(_ event: NSEvent) {
            guard let w = window else { return }
            FloatingMenu.shared.show(entries(), at: w.convertPoint(toScreen: event.locationInWindow), in: w)
        }
    }

    func makeNSView(context: Context) -> V { let v = V(); v.entries = entries; return v }
    func updateNSView(_ v: V, context: Context) { v.entries = entries }
}

extension View {
    func rightClickMenu(_ entries: @escaping () -> [MenuEntry]) -> some View { overlay(RightClickMenu(entries: entries)) }
}
