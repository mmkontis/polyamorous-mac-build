import SwiftUI
import AppKit

// A chat in a window of its own (Minas, 25 Dec 2026: "if I drag a session out of this window, should open as a standalone window. So
// it can open in extend screen"). Drag its row out of the window and let go, on any screen: it opens under the pointer. Or
// Advanced › Open in Its Own Window in its menu. The main window says where it went; closing the window brings it back there.
// The windows that were open come back with the app.

@MainActor
final class ChatWindows: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = ChatWindows()
    private static let key = "chatWindows", sizeKey = "chatWindowSize"
    /// The chats that have one now.
    @Published private(set) var open: Set<UUID> = []
    private var windows: [UUID: NSWindow] = [:]
    private var watch: Timer?
    private var calledOff = false
    private var restored = false

    // MARK: dragged out

    /// A chat's row is on the pointer. Let go outside the app's windows, it opens there; Escape calls it off.
    func drag(_ id: UUID) {
        watch?.invalidate()
        calledOff = false
        let t = Timer(timeInterval: 0.04, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { t.invalidate(); return }
                if CGEventSource.keyState(.combinedSessionState, key: 53) { self.calledOff = true }
                guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
                t.invalidate()
                self.dropped(id, at: NSEvent.mouseLocation)
            }
        }
        // The pointer's own loop runs while something is dragged.
        RunLoop.main.add(t, forMode: .common)
        watch = t
    }

    func dropped(_ id: UUID, at p: NSPoint) {
        let mine = NSApp.windows.filter { $0.isVisible && !$0.isMiniaturized && !($0 is NSPanel) && $0.styleMask.contains(.titled) }.map(\.frame)
        if !calledOff, Self.outside(p, mine) { show(id, at: p) }
    }

    /// A little beside a window's edge is still that window: a row let go there was meant for the list.
    nonisolated static func outside(_ p: NSPoint, _ windows: [NSRect]) -> Bool { !windows.contains { $0.insetBy(dx: -10, dy: -10).contains(p) } }

    /// With its top line under the pointer, whole on that screen.
    nonisolated static func place(_ size: NSSize, at p: NSPoint, in room: NSRect) -> NSRect {
        let w = min(size.width, room.width), h = min(size.height, room.height)
        return NSRect(x: min(max(p.x - min(180, w / 2), room.minX), room.maxX - w), y: min(max(p.y + 16 - h, room.minY), room.maxY - h), width: w, height: h)
    }

    // MARK: open and closed

    func show(_ id: UUID, at p: NSPoint? = nil, frame: NSRect? = nil) {
        if let w = windows[id] {
            if let p { w.setFrame(Self.place(w.frame.size, at: p, in: Self.room(p)), display: true) }
            w.makeKeyAndOrderFront(nil)
            return
        }
        let m = AppModel.shared
        guard let s = m.sessions.session(id) else { return }
        if m.dockTabs.contains(.chat(id)) { m.closeDockTab(.chat(id)) }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 820), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden; w.title = s.title
        w.tabbingMode = .disallowed
        w.collectionBehavior.insert(.fullScreenPrimary)
        w.minSize = NSSize(width: 420, height: 380)
        w.contentView = NSHostingView(rootView: ChatWindowPage(id: id)
            .environmentObject(m).environmentObject(m.accounts).environmentObject(m.usage).environmentObject(m.sessions).environmentObject(m.vps)
            .environmentObject(m.skills).environmentObject(m.mcps).environmentObject(m.plugins).environmentObject(m.jobs).environmentObject(m.browser).environmentObject(m.workspaces))
        w.delegate = self
        if let frame { w.setFrame(frame, display: false) } else {
            let size = UserDefaults.standard.string(forKey: Self.sizeKey).map(NSSizeFromString).flatMap { $0.width >= 420 && $0.height >= 380 ? $0 : nil } ?? NSSize(width: 760, height: 820)
            // From the menu: a step beside the window it was in.
            let at = p ?? NSApp.windows.first { $0.isVisible && $0.frame.width > 900 }.map { NSPoint(x: $0.frame.midX, y: $0.frame.maxY - 60) } ?? NSEvent.mouseLocation
            w.setFrame(Self.place(size, at: at, in: Self.room(at)), display: false)
        }
        windows[id] = w; open.insert(id); keep()
        w.makeKeyAndOrderFront(nil)
        // Into the message box: the window gave the cursor to the first field it found, the title.
        ComposerBus.shared.putCursor(in: id)
    }

    func close(_ id: UUID) { windows[id]?.close() }
    func retitle(_ id: UUID, _ title: String) { windows[id]?.title = title }
    func window(_ id: UUID) -> NSWindow? { windows[id] }
    /// The chat this window belongs to, if it is one of these.
    func chat(of w: NSWindow?) -> UUID? { w.flatMap { w in windows.first { $0.value === w }?.key } }
    /// One of them has the keyboard.
    var haveKeyboard: Bool { windows.values.contains(where: \.isKeyWindow) }

    private static func room(_ p: NSPoint) -> NSRect { (NSScreen.screens.first { $0.frame.contains(p) } ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900) }

    // MARK: kept

    /// Which chats have a window, and where, for the next start.
    func keep() { UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: windows.map { ($0.key.uuidString, NSStringFromRect($0.value.frame)) }), forKey: Self.key) }

    /// Once, when the main window is there.
    func restore() {
        guard !restored else { return }
        restored = true
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { ChatWindows.shared.keep() } }
        let front = NSApp.keyWindow
        for (raw, at) in UserDefaults.standard.dictionary(forKey: Self.key) as? [String: String] ?? [:] {
            guard let id = UUID(uuidString: raw), let s = AppModel.shared.sessions.session(id), s.archivedAt == nil else { continue }
            // A screen that is gone: where a new one goes.
            let r = NSRectFromString(at)
            show(id, frame: NSScreen.screens.contains { $0.visibleFrame.intersection(r).width > 100 } ? r : nil)
        }
        front?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ n: Notification) {
        guard let id = windows.first(where: { $0.value === n.object as? NSWindow })?.key, let w = windows[id] else { return }
        UserDefaults.standard.set(NSStringFromSize(w.frame.size), forKey: Self.sizeKey)
        windows[id] = nil; open.remove(id); keep()
        // Its views go with it, not when the next one opens.
        DispatchQueue.main.async { w.contentView = nil }
    }
    func windowDidBecomeKey(_ n: Notification) {
        if let id = windows.first(where: { $0.value === n.object as? NSWindow })?.key { NeedsYouIndex.shared.markSeen(id) }
    }
}

/// What stands in it: the chat's page, its title beside the window's buttons.
struct ChatWindowPage: View {
    let id: UUID
    private static let links = OpenURLAction { url in FileLinks.open(url) ? .handled : .systemAction }
    @EnvironmentObject var sessions: SessionStore

    var body: some View {
        Group {
            if let s = sessions.session(id) { SessionView(session: s).id(id).background { ChatWindowTitle(session: s) } }
            else { EmptyHint(symbol: "bubble.left.and.text.bubble.right", title: "Chat not found", detail: "It may have been deleted.") }
        }
        // What the app says about something you did in this window (DoneToasts.swift).
        .overlay(alignment: .topTrailing) { DoneToastStack(window: id) }
        .overlay { ScreenMiddleHost(window: id) }
        .environment(\.topLineRoom, TopLineRoom(left: 84, right: 14))
        .environment(\.openURL, Self.links)
        .background(Theme.canvas)
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 420, minHeight: 380)
    }
}

/// The window's name in the Window menu and Mission Control follows the chat's.
private struct ChatWindowTitle: View {
    @ObservedObject var session: AgentSession
    var body: some View { Color.clear.onChange(of: session.title) { _, t in ChatWindows.shared.retitle(session.id, t) } }
}

/// In the main window, in the place of a chat that has its own.
struct ChatElsewhere: View {
    let id: UUID
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "macwindow.on.rectangle").font(.system(size: 26, weight: .light)).foregroundStyle(Theme.text3)
            Text("This chat is in its own window").font(.system(size: 14)).foregroundStyle(Theme.text2)
            HStack(spacing: 8) {
                Button("Show It") { ChatWindows.shared.show(id) }
                Button("Bring It Back Here") { ChatWindows.shared.close(id) }
            }
            .controlSize(.regular)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Checks

@MainActor
enum ChatWindowTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let main = NSRect(x: 100, y: 100, width: 1200, height: 800), screen = NSRect(x: 0, y: 0, width: 1728, height: 1079), second = NSRect(x: 1728, y: -200, width: 1920, height: 1055)
        check("chat window: let go over the app nothing opens, a little beside its edge neither", !ChatWindows.outside(NSPoint(x: 300, y: 300), [main]) && !ChatWindows.outside(NSPoint(x: 95, y: 300), [main]), "")
        check("chat window: outside it does, on another screen too", ChatWindows.outside(NSPoint(x: 1500, y: 300), [main]) && ChatWindows.outside(NSPoint(x: 2500, y: 300), [main]), "")
        let size = NSSize(width: 760, height: 820)
        let a = ChatWindows.place(size, at: NSPoint(x: 2600, y: 700), in: second)
        check("chat window: it opens under the pointer, by its top line", a.contains(NSPoint(x: 2600, y: 700)) && a.maxY - 700 <= 16 && second.contains(a), "\(a)")
        let corners = [NSPoint(x: 2, y: 2), NSPoint(x: 1726, y: 1077), NSPoint(x: 2, y: 1077), NSPoint(x: 1726, y: 2)].map { ChatWindows.place(size, at: $0, in: screen) }
        check("chat window: whole on the screen from every corner", corners.allSatisfy { screen.contains($0) && $0.size == size }, "\(corners)")
        check("chat window: no larger than a small screen", ChatWindows.place(size, at: .zero, in: NSRect(x: 0, y: 0, width: 640, height: 480)).size == NSSize(width: 640, height: 480), "")

        // A real one, unseen: the chat leaves the main window, and comes back when it is closed.
        let m = AppModel.shared, c = ChatWindows.shared, was = m.selection, kept = UserDefaults.standard.object(forKey: "chatWindows")
        let s = m.sessions.create(provider: .claude, cwd: "/tmp", title: "Dragged out")
        m.selection = .session(s.id)
        c.dropped(s.id, at: NSPoint(x: -30000, y: -30000))
        check("chat window: dropped outside, the chat has a window with its title", c.open == [s.id] && c.window(s.id)?.title == "Dragged out" && c.window(s.id)?.isVisible == true, "\(c.open)")
        check("chat window: it is kept for the next start", (UserDefaults.standard.dictionary(forKey: "chatWindows") ?? [:]).keys.contains(s.id.uuidString), "")
        let first = c.window(s.id)
        c.show(s.id)
        check("chat window: a second time brings the same one", c.window(s.id) === first && c.open.count == 1, "")
        c.close(s.id)
        check("chat window: closed, the chat is back in the main window", c.open.isEmpty && c.window(s.id) == nil && (UserDefaults.standard.dictionary(forKey: "chatWindows") ?? [:]).isEmpty, "")
        m.selection = was
        m.sessions.delete(s)
        UserDefaults.standard.set(kept, forKey: "chatWindows")
    }
}
