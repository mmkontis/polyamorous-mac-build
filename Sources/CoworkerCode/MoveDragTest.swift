import AppKit
import SwiftUI

/// `--move-drag-test`: a chat dragged onto another project, as macOS delivers it: what is dragged goes to the view that takes it
/// there, with the point it is at. On one of the other project's chats, on its name, and on its icon on the rail; on its own
/// project nothing happens. Then a press and a pull on a chat's row must start such a drag. The pointer on the screen doesn't move.
@MainActor
enum MoveDragTest {
    /// What macOS hands over while something is dragged.
    final class Info: NSObject, NSDraggingInfo {
        let window: NSWindow, board: NSPasteboard
        var at: NSPoint
        init(_ w: NSWindow, _ words: String) {
            (window, at, board) = (w, .zero, NSPasteboard(name: .init("move-drag-test")))
            super.init()
            board.clearContents(); board.writeObjects([words as NSString])
        }
        var draggingDestinationWindow: NSWindow? { window }
        var draggingSourceOperationMask: NSDragOperation { [.copy, .move, .generic] }
        var draggingLocation: NSPoint { at }
        var draggedImageLocation: NSPoint { at }
        var draggedImage: NSImage? { nil }
        var draggingPasteboard: NSPasteboard { board }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 7 }
        func slideDraggedImage(to screenPoint: NSPoint) {}
        override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
        var draggingFormation: NSDraggingFormation = .default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
            var stop = ObjCBool(false)
            block(NSDraggingItem(pasteboardWriter: (board.string(forType: .string) ?? "") as NSString), 0, &stop)
        }
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        func resetSpringLoading() {}
    }

    /// The frontmost view at a point that takes drops, as macOS looks for it.
    static func taker(_ v: NSView, _ p: NSPoint) -> NSView? {
        // A view that doesn't clip calls more than itself visible, so its own bounds count too.
        guard !v.isHidden else { return nil }
        let seen = v.convert(v.visibleRect.intersection(v.bounds), to: nil).contains(p)
        if v.clipsToBounds || v is NSClipView, !seen { return nil }
        for s in v.subviews.reversed() { if let t = taker(s, p) { return t } }
        return seen && !v.registeredDraggedTypes.isEmpty ? v : nil
    }

    static func run() {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task { @MainActor in
            var failed = 0
            @MainActor func check(_ what: String, _ ok: Bool, _ detail: String = "") { print((ok ? "PASS  " : "FAIL  ") + what + (ok || detail.isEmpty ? "" : "  (" + detail + ")")); if !ok { failed += 1 } }
            @MainActor func rest(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
            LookShots.offline = true
            await rest(2)
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width > 600 }) else { print("no window"); exit(1) }
            w.setContentSize(NSSize(width: 1240, height: 800))
            LookDemo.make(); _ = SidebarShots.pages(); Look.shared.reset(); RailWay.edge.set()
            let m = AppModel.shared, drag = SessionDrag.shared
            m.showRail = true; m.railPage = .chats; m.projectFocus = nil
            // Folded, every chat stands under its project.
            let done = FinishedChats.shared, folded = done.folded
            if !folded { done.toggle() }
            await rest(1.5)
            let height = w.contentView?.bounds.height ?? 0, projects = m.workspaces.workspaces.filter { !$0.isAssistant }
            print("projects: \(projects.map(\.name)), chats: \(m.sessions.sessions.map { $0.title + " in " + (m.project(of: $0)?.name ?? "-") })")
            guard let harbor = projects.first(where: { $0.name == "Harbor" }), let atlas = projects.first(where: { $0.name == "Atlas" }),
                  let s = m.sessions.sessions.first(where: { $0.title == "Release notes" }) else { print("FAIL  the made-up projects"); exit(1) }
            @MainActor func at() -> String { m.project(of: s)?.name ?? "-" }
            let info = Info(w, s.id.uuidString)

            /// Pulled to a point (from the top left), and there: is it taken, which project is marked, by which view.
            @MainActor func over(_ x: CGFloat, _ y: CGFloat) async -> (NSView?, NSDragOperation) {
                info.at = NSPoint(x: x, y: height - y)
                guard let t = w.contentView.flatMap({ taker($0.superview ?? $0, info.at) }) else { return (nil, []) }
                _ = t.draggingEntered(info); await rest(0.03)
                return (t, t.draggingUpdated(info))
            }
            @MainActor func drop(_ t: NSView) -> Bool { let ok = t.prepareForDragOperation(info) && t.performDragOperation(info); t.concludeDragOperation(info); return ok }

            // Down the list with the chat on the pointer: what each place says.
            let x = RailView.width + 120
            var taken: [(y: CGFloat, over: UUID?)] = []
            for y in stride(from: CGFloat(80), to: 640, by: 8) {
                drag.begin(s.id, key: "w:" + harbor.id.uuidString); drag.over = nil
                let (t, op) = await over(x, y)
                if t != nil, !op.isEmpty { taken.append((y, drag.over)) }
                t?.draggingExited(info)
            }
            print("taken at: " + taken.map { "\(Int($0.y))\($0.over.flatMap { o in projects.first { $0.id == o }?.name.prefix(1).description } ?? "")" }.joined(separator: " "))

            /// Let go at a point; back in Harbor after it.
            @MainActor func letGo(_ what: String, _ x: CGFloat, _ y: CGFloat, to name: String) async {
                let windows = NSApp.windows.filter(\.isVisible).count
                drag.begin(s.id, key: "w:" + harbor.id.uuidString); drag.over = nil
                let (t, op) = await over(x, y)
                let ok = t.map(drop) ?? false
                await rest(0.5)
                check(what, at() == name && NSApp.windows.filter(\.isVisible).count == windows, "in \(at()), taken \(ok), \(op.rawValue), by \(t.map { "\(type(of: $0))" } ?? "nothing") at \(Int(x)),\(Int(y))")
                if at() != "Harbor" { m.move(s, to: harbor); await rest(0.5) }
            }
            if let y = taken.first(where: { $0.over == atlas.id })?.y { await letGo("drag: let go on a chat of another project, it is listed there", x, y + 4, to: "Atlas") }
            else { check("drag: let go on a chat of another project, it is listed there", false, "no chat of Atlas takes it") }
            // The name stands over its chats and New employee's row: the first place below Harbor's that takes it without a mark of its own.
            let first = taken.first { $0.over == atlas.id }?.y ?? 0
            if let y = taken.last(where: { $0.over == nil && $0.y < first - 8 })?.y { await letGo("drag: on its name too", x, y, to: "Atlas") }
            else { check("drag: on its name too", false, "the name takes nothing") }
            // Between its name and its first chat: New employee's row. No strip of the project may do nothing.
            let part = stride(from: (taken.first { $0.over == atlas.id }?.y ?? 0), through: taken.last { $0.over == atlas.id }?.y ?? 0, by: 8).map { $0 }
            check("drag: no place between its name and its last chat takes nothing", part.count >= 6 && part.allSatisfy { y in taken.contains { $0.y == y && $0.over == atlas.id } }, "\(part)")
            if let y = part.first { await letGo("drag: on New employee's row too", x, y + 4, to: "Atlas") }
            if let i = RailProjects.shownNow(m).firstIndex(of: atlas.id) {
                var hit = false
                for y in stride(from: CGFloat(70), to: 260, by: 14) where !hit {
                    drag.begin(s.id, key: "w:" + harbor.id.uuidString)
                    let (t, op) = await over(RailView.width / 2, y)
                    if !op.isEmpty, let t { _ = drop(t); await rest(0.2); hit = at() == "Atlas"; if at() != "Harbor" && !hit { m.move(s, to: harbor) } } else { t?.draggingExited(info) }
                }
                check("drag: and on its icon on the rail", hit, "in \(at()), icon \(i)")
                if at() != "Harbor" { m.move(s, to: harbor); await rest(0.4) }
            }
            // Harbor begins under the last marked row of the project over it, and marks nothing itself: the chat is one of its own.
            let above = taken.first { $0.over != nil && $0.over != atlas.id }?.y ?? 0
            // With no project over it (the list begins with the made-up ones, or with one of this Mac's) it begins at the first place.
            if above > 0 || projects.first?.id == harbor.id, let y = taken.first(where: { $0.over == nil && $0.y > above })?.y { await letGo("drag: on its own project's chats it stays in the project", x, y, to: "Harbor") }
            else { check("drag: on its own project's chats it stays in the project", false, "no place for it") }

            // From Finished, where a chat of any project stands: onto another project's rows.
            done.toggle(); await rest(0.8)
            if let f = done.list(m.sessions.roots).chats.first(where: { m.project(of: $0)?.id == harbor.id }) {
                var hit: Int?
                for y in stride(from: CGFloat(200), to: 740, by: 8) where hit == nil {
                    drag.begin(f.id, key: nil); drag.over = nil
                    let (t, op) = await over(x, y)
                    if let t, !op.isEmpty, drag.over == atlas.id { if drop(t) { hit = Int(y) } } else { t?.draggingExited(info) }
                }
                await rest(0.5)
                check("drag: from Finished onto another project, it is listed there, and still in Finished", hit != nil && m.project(of: f)?.id == atlas.id && done.holds(f), "at \(hit ?? 0), in \(m.project(of: f)?.name ?? "-"), \(done.holds(f))")
                m.move(f, to: harbor)
            } else { check("drag: a chat of Harbor stands in Finished", false) }
            done.toggle(); await rest(0.6)

            // A press and a pull on the chat's own row starts it. AppKit's own loop may hold on from there, so somebody else looks.
            drag.chat = nil; drag.dragging = nil
            nonisolated(unsafe) var began = false
            let watch = drag.$dragging.sink { if $0 != nil { began = true } }
            let before = failed
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                UserDefaults.standard.set(folded, forKey: FinishedChats.foldKey)
                print(began ? "PASS  drag: a press and a pull on a chat's row starts it" : "FAIL  drag: a press and a pull on a chat's row starts it")
                print(began && before == 0 ? "ALL PASS" : "\(before + (began ? 0 : 1)) FAILED")
                exit(began && before == 0 ? 0 : 1)
            }
            @MainActor func ev(_ t: NSEvent.EventType, _ y: CGFloat) { if let e = NSEvent.mouseEvent(with: t, location: NSPoint(x: x, y: height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) } }
            let y: CGFloat = 334
            w.makeKeyAndOrderFront(nil); await rest(0.2)
            ev(.leftMouseDown, y)
            for k in 1...8 { await rest(0.05); ev(.leftMouseDragged, y + CGFloat(k) * 8) }
            _ = watch
        }
    }
}
