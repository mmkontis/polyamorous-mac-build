import AppKit
import WebKit

/// Exercise the Mac events with a chat behind the page. A tool filling in the form would bypass focus and the Edit menu.
@MainActor
enum BrowserEditingTests {
    private static let form = """
    <!doctype html><meta charset="utf-8"><title>Editing</title>
    <input id="entry" style="position:absolute;left:8px;top:8px;width:210px;height:40px">
    <p style="position:absolute;left:12px;top:76px;width:200px;margin:0;font:20px/32px monospace">Sample</p>
    <input id="secret" type="password" value="hidden" style="position:absolute;top:130px">
    """

    static func window(_ w: NSWindow, _ check: (String, Bool, String) -> Void) async {
        let frame = NSRect(x: 350, y: 120, width: 420, height: 300)
        let was = w.firstResponder
        defer { w.makeFirstResponder(was) }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = PageWKWebView(frame: frame, configuration: config)
        web.inReply = false
        w.contentView?.addSubview(web)
        web.loadHTMLString(form, baseURL: nil)
        let env = ProcessInfo.processInfo.environment
        // WebKit's native clipboard cannot be redirected. Only the disposable runner may use it.
        let hosted = env["GITHUB_ACTIONS"] == "true" && env["RUNNER_ENVIRONMENT"] == "github-hosted"
        await exercise("WebKit", w, web, hosted ? NSPasteboard.general : nil, check) { js in
            (try? await web.evaluateJavaScript(js)) as? String
        }
        web.removeFromSuperview()

        guard BrowserController.chromeBinary != nil else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = folder.appendingPathComponent("edit.html")
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try form.write(to: file, atomically: true, encoding: .utf8)
        } catch { check("editing: local form", false, error.localizedDescription); return }
        for mode in BrowserMode.allCases {
            let b = BrowserController(mode: mode), canvas = BrowserCanvas.CanvasView(frame: frame)
            let board = NSPasteboard(name: NSPasteboard.Name("edit-" + UUID().uuidString))
            defer { canvas.removeFromSuperview(); b.stop(); board.releaseGlobally() }
            b.profileDir = folder.appendingPathComponent(mode.folder).path
            b.backend = .own
            b.cast(true)
            canvas.pasteboard = board
            canvas.browser = b
            w.contentView?.addSubview(canvas)
            await b.open(file)
            for _ in 0..<100 where b.frame == nil { try? await Task.sleep(for: .milliseconds(50)) }
            await exercise(mode.title, w, canvas, board, check) { js in await b.evaluate(js) as? String }
            await keys(mode.title, w, canvas, check) { js in await b.evaluate(js) as? String }
        }
    }

    /// A game listens for keys going down and up, and nothing in it has the cursor.
    private static func keys(_ name: String, _ w: NSWindow, _ page: BrowserCanvas.CanvasView, _ check: (String, Bool, String) -> Void, read: (String) async -> String?) async {
        _ = await read("""
        document.activeElement.blur(); window.log = [];
        for (const t of ['keydown', 'keyup']) addEventListener(t, e => log.push((t == 'keydown' ? '+' : '-') + e.code + (e.repeat ? '*' : '') + ':' + e.key)); 'ok'
        """)
        func send(_ type: NSEvent.EventType, _ c: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], again: Bool = false) {
            guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                           context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: again, keyCode: code) else { return }
            NSApp.sendEvent(e)
        }
        func heard(_ what: String, _ want: String) async {
            var got = ""
            for _ in 0..<60 {
                got = await read("log.join(' ')") ?? "missing"
                if got == want { break }
                try? await Task.sleep(for: .milliseconds(40))
            }
            // Nothing more may follow: a key let go at once was the fault.
            try? await Task.sleep(for: .milliseconds(150))
            got = await read("log.join(' ')") ?? "missing"
            check("keys: " + name + " " + what, got == want, got)
            _ = await read("log.length = 0; 'ok'")
        }
        w.makeFirstResponder(page)
        send(.keyDown, "w", 13)
        send(.keyDown, "w", 13, again: true)
        await heard("a letter stays down while it is held", "+KeyW:w +KeyW*:w")
        send(.keyUp, "w", 13)
        await heard("and comes up when it is let go", "-KeyW:w")
        send(.keyDown, "\u{F700}", 126, [.numericPad, .function])
        await heard("an arrow stays down too", "+ArrowUp:ArrowUp")
        send(.keyUp, "\u{F700}", 126, [.numericPad, .function])
        send(.keyDown, " ", 49)
        send(.keyUp, " ", 49)
        send(.keyDown, "\u{1B}", 53)
        send(.keyUp, "\u{1B}", 53)
        await heard("Space and Esc reach the page", "-ArrowUp:ArrowUp +Space:  -Space:  +Escape:Escape -Escape:Escape")
        send(.flagsChanged, "", 56, .shift)
        send(.flagsChanged, "", 56)
        await heard("Shift alone goes down and up", "+ShiftLeft:Shift -ShiftLeft:Shift")
        send(.keyDown, "d", 2)
        w.makeFirstResponder(nil)
        await heard("a held key is let go when the keyboard goes elsewhere", "+KeyD:d -KeyD:d")
        w.makeFirstResponder(page)
    }

    private static func exercise(_ name: String, _ w: NSWindow, _ page: NSView, _ board: NSPasteboard?,
                                 _ check: (String, Bool, String) -> Void, read: (String) async -> String?) async {
        func wait(_ yes: () async -> Bool) async -> Bool {
            for _ in 0..<60 {
                if await yes() { return true }
                try? await Task.sleep(for: .milliseconds(40))
            }
            return false
        }
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
            let p = page.convert(NSPoint(x: x, y: page.isFlipped ? y : page.bounds.height - y), to: nil)
            if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                // This page sits over a SwiftUI chat for the duration of the test. The hosting
                // view's hit test only knows about the chat. Deliver to the page as WindowClicks does.
                switch type {
                case .leftMouseDown: page.mouseDown(with: e)
                case .leftMouseDragged: page.mouseDragged(with: e)
                case .leftMouseUp: page.mouseUp(with: e)
                default: break
                }
            }
        }
        func key(_ c: String, _ code: UInt16, command: Bool = false) {
            // Let go again, as a finger does; with Command held macOS doesn't say so.
            for type in command ? [NSEvent.EventType.keyDown] : [.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: command ? .command : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: w.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code) {
                    NSApp.sendEvent(e)
                }
            }
        }
        let label = "editing: " + name
        let value = "document.getElementById('entry').value"
        guard await wait({ await read(value) == "" }) else { check(label + " loads", false, ""); return }
        mouse(.leftMouseDown, 34, 26)
        mouse(.leftMouseUp, 34, 26)
        try? await Task.sleep(for: .milliseconds(350))
        let focused = FocusOnClick.page(containing: w.firstResponder) === page
        check(label + " keeps the keyboard after mouse-up", focused && FocusOnClick.skips(page), String(describing: w.firstResponder))
        guard focused else { return }
        key("h", 4)
        key("i", 34)
        let typed = await wait { await read(value) == "hi" }
        check(label + " types in the clicked field", typed, await read(value) ?? "missing")
        key("a", 0, command: true)
        let selection = "String(entry.selectionEnd - entry.selectionStart)"
        let selected = await wait { await read(selection) == "2" }
        check(label + " selects the field contents", selected, await read(selection) ?? "missing")
        guard let board else { return }
        board.clearContents()
        board.setString("Γεια 🙂", forType: .string)
        key("ω", 9, command: true)
        let pasted = await wait { await read(value) == "Γεια 🙂" }
        check(label + " pastes once over a selection with a Greek keyboard", pasted, await read(value) ?? "missing")
        board.clearContents()
        key("a", 0, command: true)
        key("ψ", 8, command: true)
        let copied = await wait { board.string(forType: .string) == "Γεια 🙂" }
        check(label + " copies selected input text", copied, "")
        if page is BrowserCanvas.CanvasView {
            mouse(.leftMouseDown, 13, 92)
            mouse(.leftMouseDragged, 108, 92)
            mouse(.leftMouseUp, 108, 92)
            let dragged = await wait { await read("getSelection().toString().trim()") == "Sample" }
            key("c", 8, command: true)
            let words = await wait { board.string(forType: .string)?.trimmed == "Sample" }
            check(label + " copies text dragged across the page", dragged && words, "selected: \(dragged), copied: \(words)")
            _ = await read("secret.focus();secret.select();'ok'")
            let before = board.changeCount
            key("c", 8, command: true)
            try? await Task.sleep(for: .milliseconds(200))
            check(label + " leaves passwords off the clipboard", board.changeCount == before, "")
        }
    }
}
