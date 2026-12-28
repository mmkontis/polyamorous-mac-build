import AppKit
import SwiftUI

/// `--move-drag-test accounts`: a row of the Accounts page dragged onto another, as macOS delivers it (MoveDragTest), then the Auto
/// button pressed with the mouse. Nine made-up accounts (AccountShots); no account is asked anything.
@MainActor
enum AccountDragTest {
    static func run() {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task { @MainActor in
            var failed = 0
            @MainActor func check(_ what: String, _ ok: Bool, _ detail: String = "") { print((ok ? "PASS  " : "FAIL  ") + "accounts: " + what + (ok || detail.isEmpty ? "" : "  (" + detail + ")")); if !ok { failed += 1 } }
            @MainActor func rest(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
            LookShots.offline = true
            await rest(2)
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width > 600 }) else { print("FAIL  no window"); exit(1) }
            w.setContentSize(NSSize(width: 1240, height: 860))
            LookDemo.make(); Look.shared.reset()
            let drag = AccountDrag.shared
            AccountShots.pages().first { $0.name == "auto" }?.show()
            await rest(1.6)
            let height = w.contentView?.bounds.height ?? 0
            @MainActor func shown() -> [String] { AccountOrder.shown(Router.outlooks(provider: .claude), .claude).map(\.id) }
            @MainActor func short(_ l: [String]) -> String { l.map { $0.replacingOccurrences(of: "demo-claude-", with: "") }.joined(separator: " ") }
            let info = MoveDragTest.Info(w, "account")
            @MainActor func over(_ x: CGFloat, _ y: CGFloat) async -> (NSView?, NSDragOperation) {
                info.at = NSPoint(x: x, y: height - y)
                guard let t = w.contentView.flatMap({ MoveDragTest.taker($0.superview ?? $0, info.at) }) else { return (nil, []) }
                _ = t.draggingEntered(info); await rest(0.05)
                return (t, t.draggingUpdated(info))
            }
            let start = shown(), last = start[start.count - 1], x: CGFloat = 520
            check("on Auto, what expires first stands first", AccountOrder.ids(.claude) == nil && start.count == 9 && start.first == "demo-claude-events", short(start))

            // Where each row is: the last one pulled down the page takes the place of the one under it.
            var rows: [(id: String, y: CGFloat)] = []
            for y in stride(from: CGFloat(150), to: 600, by: 9) {
                _ = drag.begin(last, in: start)
                let (t, op) = await over(x, y)
                if t != nil, !op.isEmpty, let to = drag.order.firstIndex(of: last), to != start.count - 1, !rows.contains(where: { $0.id == start[to] }) { rows.append((start[to], y + 5)) }
                t?.draggingExited(info)
                drag.end()
                await rest(0.02)
            }
            check("every row takes another one", rows.map(\.id) == Array(start.dropLast()), short(rows.map(\.id)))
            check("a pull that ends nowhere changes nothing", AccountOrder.ids(.claude) == nil && shown() == start, short(shown()))
            guard let first = rows.first, let third = rows.dropFirst(2).first else { print("\(failed) FAILED"); exit(1) }

            // Let go on the third row, then on the first: the order is yours, and the next chat goes by it.
            @MainActor func letGo(_ id: String, _ y: CGFloat) async {
                _ = drag.begin(id, in: shown())
                let (t, op) = await over(x, y)
                if let t, !op.isEmpty { _ = t.prepareForDragOperation(info) && t.performDragOperation(info); t.concludeDragOperation(info) }
                await rest(0.5)
            }
            let can = Router.outlooks(provider: .claude).filter(\.usable).map(\.id), pulled = can[can.count - 1]
            await letGo(pulled, third.y)
            check("let go on the third row, it is third", AccountOrder.ids(.claude)?.firstIndex(of: pulled) == 2 && shown().firstIndex(of: pulled) == 2, short(shown()))
            await letGo(pulled, first.y)
            check("let go on the first, it is first and the next chat goes there", shown().first == pulled && Router.pick(.claude)?.account.id == pulled, short(shown()) + " next " + short([Router.pick(.claude)?.account.id ?? "-"]))
            await letGo(last, first.y)
            check("one that is used up may stand first, and the next chat goes to the one after it", shown().first == last && Router.pick(.claude)?.account.id == pulled, short(shown()))

            // The Auto button, at the right end of the line over the rows.
            @MainActor func press(_ x: CGFloat, _ y: CGFloat) async {
                for (t, p) in [(NSEvent.EventType.leftMouseDown, Float(1)), (.leftMouseUp, 0)] {
                    if let e = NSEvent.mouseEvent(with: t, location: NSPoint(x: x, y: height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: p) { w.sendEvent(e) }
                    await rest(0.05)
                }
                await rest(0.4)
            }
            let bar = first.y - 68
            var at: CGFloat?
            for x in stride(from: CGFloat(1195), through: 1165, by: -10) where at == nil { await press(x, bar); if AccountOrder.ids(.claude) == nil { at = x } }
            check("a press on Auto, and the app makes the order again", at != nil && shown() == start, short(shown()))
            if let at { await press(at, bar) }
            check("another press keeps this order as yours", AccountOrder.ids(.claude) != nil && shown() == start, short(shown()))

            // A press and a pull on a row starts it. AppKit's own loop may hold on from there, so somebody else looks.
            AccountOrder.set(.claude, nil)
            drag.end()
            nonisolated(unsafe) var began = false
            let watch = drag.$id.sink { if $0 != nil { began = true } }
            let before = failed
            DispatchQueue.global().asyncAfter(deadline: .now() + 6) {
                print((began ? "PASS  " : "FAIL  ") + "accounts: a press and a pull on a row starts it")
                print(began && before == 0 ? "ALL PASS" : "\(before + (began ? 0 : 1)) FAILED")
                exit(began && before == 0 ? 0 : 1)
            }
            @MainActor func ev(_ t: NSEvent.EventType, _ y: CGFloat) { if let e = NSEvent.mouseEvent(with: t, location: NSPoint(x: x, y: height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) } }
            w.makeKeyAndOrderFront(nil); await rest(0.3)
            ev(.leftMouseDown, third.y)
            for k in 1...8 { await rest(0.05); ev(.leftMouseDragged, third.y + CGFloat(k) * 8) }
            _ = watch
        }
    }
}
