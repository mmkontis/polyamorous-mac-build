import SwiftUI
import AppKit

// Text marked in a transcript gets a small popup above it, as in the Claude app: "Add to chat" puts the text, quoted,
// into this session's composer; "Add to side chat" opens a side chat on the session with the quote in its composer.
// Read from the selection after each mouse-up in a session window; the composer's own text never gets the popup.

/// Text to put into a composer that may not be on screen yet: each composer takes what is meant for its session when
/// it appears or when `serial` changes.
@MainActor
final class ComposerBus: ObservableObject {
    static let shared = ComposerBus()
    @Published private(set) var serial = 0
    private var pending: [UUID: String] = [:]

    func insert(_ text: String, into id: UUID) {
        pending[id] = pending[id].map { $0 + "\n\n" + text } ?? text
        serial += 1
    }

    func take(for id: UUID) -> String? { pending.removeValue(forKey: id) }

    /// When each session's text box last sent something typed: only then does the transcript jump to the end. A message
    /// the app sends by itself (a queued one, a job's run, a resume) left the reader where they were.
    private(set) var typedAt: [UUID: Date] = [:]
    func markTyped(_ id: UUID) { typedAt[id] = Date() }
    func typedRecently(_ id: UUID) -> Bool { typedAt[id].map { Date().timeIntervalSince($0) < 3 } ?? false }

    /// A plain click on the page (FocusOnClick): the open session's text box takes the cursor.
    @Published private(set) var focusSerial = 0
    private(set) var focusTarget: UUID?
    func focus(_ id: UUID) { focusTarget = id; focusSerial += 1 }

    /// You asked for this chat's box (Add to chat, Ask on the Side): it takes the cursor for sure (BoxCursor), also when
    /// it is still on its way into the window. One that doesn't come soon gets none later, out of the blue.
    @Published private(set) var cursorSerial = 0
    private var cursor: (id: UUID, at: Date)?
    func putCursor(in id: UUID) { cursor = (id, Date()); cursorSerial += 1 }
    func takeCursor(for id: UUID) -> Bool {
        guard let c = cursor, c.id == id else { return false }
        cursor = nil
        return Date().timeIntervalSince(c.at) < 5
    }

    /// Pictures going back into a text box (a message taken back): added to its tray.
    private var pendingImages: [UUID: [String]] = [:]

    func insertImages(_ paths: [String], into id: UUID) {
        guard !paths.isEmpty else { return }
        pendingImages[id, default: []] += paths
        serial += 1
    }

    func takeImages(for id: UUID) -> [String] { pendingImages.removeValue(forKey: id) ?? [] }

    /// Quoted text ("Add to Chat", a selection's quote): shown as a card above the text box, not editable, sent
    /// ahead of the message as a markdown quote.
    private var pendingQuotes: [UUID: [String]] = [:]

    func addQuote(_ text: String, into id: UUID) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        pendingQuotes[id, default: []].append(t)
        serial += 1
    }

    func takeQuotes(for id: UUID) -> [String] { pendingQuotes.removeValue(forKey: id) ?? [] }

    /// The message as sent: each quote as a markdown quote, then what was typed.
    static func withQuotes(_ quotes: [String], _ text: String) -> String {
        (quotes.map(quote) + [text]).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n\n")
    }

    /// The message boxes with something in them. ⌘Return and Esc are theirs then: a permission or a question that waited took
    /// both from anywhere in the window, so ⌘Return on "no, not that one" allowed the command (26 Dec 2026).
    @Published private var written: [ObjectIdentifier: ImageTray] = [:]
    private var emptied: Set<ObjectIdentifier> = []

    func wrote(_ on: Bool, in box: ImageTray) {
        let id = ObjectIdentifier(box)
        if on {
            emptied.remove(id)
            if written[id] == nil { written[id] = box }
            return
        }
        guard written[id] != nil, emptied.insert(id).inserted else { return }
        // A moment longer: the ⌘Return that sent the message, still held down, would answer the card next.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, self.emptied.remove(id) != nil else { return }
            self.written[id] = nil
        }
    }

    /// Whether one in the window this chat is shown in has something in it. A box in no window counts for none: left from a chat's
    /// own window that was closed, it would be taken for one in the main window, and the keys there would be gone for good.
    func typing(beside chat: UUID) -> Bool {
        let own = ChatWindows.shared.open.contains(chat) ? chat : nil
        return written.values.compactMap { $0.anchor?.window }.contains { ChatWindows.shared.chat(of: $0) == own }
    }

    /// What the next message in a composer does, set from a session's ⋯ menu (Start Sub-session, Fan Out).
    enum Mode { case spinOff, fan([SessionStore.FanSlot]) }
    private var pendingModes: [UUID: Mode] = [:]

    func setMode(_ mode: Mode, for id: UUID) {
        pendingModes[id] = mode
        serial += 1
    }

    func takeMode(for id: UUID) -> Mode? { pendingModes.removeValue(forKey: id) }

    /// Each line of a selection, quoted.
    static func quote(_ s: String) -> String {
        s.trimmed.components(separatedBy: "\n").map { $0.trimmed.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
    }

    /// `add` after what is already typed, with a blank line between, and a blank line after it to type under.
    static func join(_ old: String, _ add: String) -> String {
        let o = old.trimmingCharacters(in: .whitespacesAndNewlines)
        return (o.isEmpty ? "" : o + "\n\n") + add + "\n\n"
    }
}

@MainActor
final class SelectionPopup {
    static let shared = SelectionPopup()
    private var monitor: Any?
    private var panel: NSPanel?
    private var shownFor = ""
    /// The text view the popup is for: where it sits (the page or the side panel) says which chat gets the quote.
    private weak var shownView: NSTextView?
    /// It stands over words marked in a page: no text of the chat has them selected.
    private var overPage = false
    /// Shows without a session selected (the self-test's window has none), and over windows at any level (a hidden run's lie under the
    /// desktop).
    var force = false
    var visible: Bool { panel?.isVisible == true }
    var shownText: String { shownFor }
    var panelWindow: NSWindow? { panel }

    private var observer: Any?
    private weak var lastView: NSTextView?
    private var pendingCheck = false

    /// The text views report each selection change (a drag's mouse-up never reaches an event monitor: the text view
    /// tracks the mouse itself). Once the button is up, the popup shows above the first line of the selection.
    /// Clicks elsewhere, typing and scrolling hide it.
    func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: NSTextView.didChangeSelectionNotification, object: nil, queue: .main) { [weak self] n in
            let tv = n.object as? NSTextView
            MainActor.assumeIsolated {
                guard let self, let tv, !tv.isEditable, self.force || tv.window?.level == .normal else { return }
                self.lastView = tv
                self.schedule()
            }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown, .scrollWheel]) { [weak self] e in
            MainActor.assumeIsolated {
                guard let self else { return e }
                if e.type == .keyDown, self.quoteOnSide(e) { return nil }
                guard self.panel != nil else { return e }
                if let p = self.panel, e.window === p { return e }
                if e.type == .keyDown, e.modifierFlags.contains(.command) { return e }   // ⌘C keeps it
                // After this event is handled: closing a window in the middle of a click would cut its drag short.
                DispatchQueue.main.async { self.hide() }
                return e
            }
        }
    }

    /// Take the live selection even if the shortcut beats the popup. An editor, including a chat's
    /// message box, owns its own Option-Return even when a selection elsewhere is still highlighted.
    private func quoteOnSide(_ event: NSEvent) -> Bool {
        guard event.keyCode == 36 || event.keyCode == 76,
              event.modifierFlags.intersection([.command, .control, .option, .shift]) == .option,
              let w = event.window, w.attachedSheet == nil,
              AppModel.shared.selectedSession != nil || ChatWindows.shared.chat(of: w) != nil else { return false }
        let here = visible && panel?.parent === w
        let words: String
        // A selectable SwiftUI cell can leave the keyboard with its containing view. Use
        // the text view that showed the bar in that window, just as its button does.
        let responder = w.firstResponder as? NSTextView
        if let tv = responder ?? (here && !overPage ? shownView : nil) {
            guard !tv.isEditable, tv.window === w,
                  (here && shownView === tv) || ScrollFollow.contains(tv),
                  let quote = CrossSelect.shared.quote(from: tv) ?? Self.quotable(tv) ?? Self.selection(of: tv) else { return false }
            words = quote
        } else if here, overPage, FocusOnClick.page(containing: w.firstResponder) != nil {
            words = shownFor
        } else { return false }
        guard !words.trimmed.isEmpty else { return false }
        if event.isARepeat { return true }
        lastView = nil
        add(words, side: true, from: w)
        return true
    }

    private func schedule(after: TimeInterval = 0.12) {
        guard !pendingCheck else { return }
        pendingCheck = true
        DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in
            guard let self else { return }
            self.pendingCheck = false
            // Still dragging: look again once the button is up.
            if NSEvent.pressedMouseButtons & 1 != 0 { self.schedule(after: 0.1); return }
            self.check()
        }
    }

    func check() {
        guard UserDefaults.standard.object(forKey: Prefs.selectionPopup) as? Bool ?? true,
              force || AppModel.shared.selectedSession != nil || ChatWindows.shared.chat(of: lastView?.window) != nil else { hide(); return }
        // The text view the user is in, else the one that changed last (each paragraph is its own text view).
        let views = [lastView?.window?.firstResponder as? NSTextView, lastView].compactMap { $0 }.filter { !$0.isEditable }
        for tv in views {
            guard let text = Self.selection(of: tv)?.trimmingCharacters(in: .whitespacesAndNewlines), text.count >= 2, let w = tv.window else { continue }
            if visible, shownView === tv, text == shownFor { return }
            let r = tv.firstRect(forCharacterRange: tv.selectedRange(), actualRange: nil)
            let at = r.isEmpty && r.origin == .zero ? NSEvent.mouseLocation : NSPoint(x: r.minX + min(r.width, 240) / 2, y: r.maxY)
            // While this text is read aloud, the popup can also go on reading from the selection.
            let from = ReadAloud.shared.key == nil ? nil : (tv as? FittingTextView)?.readIndex(at: tv.selectedRange().location)
            show(text, in: w, at: at, readFrom: from, quote: CrossSelect.shared.quote(from: tv) ?? Self.quotable(tv))
            (shownView, overPage) = (tv, false)
            return
        }
        // Over a page it stays: an answer that went on in the chat changed its text, nothing was selected there, and "Add to chat" was
        // gone before you could press it (26 Dec 2026). A click, a key or the wheel still puts it away.
        if !overPage { hide() }
    }

    static func selection(of tv: NSTextView) -> String? {
        let range = tv.selectedRange()
        guard range.length > 0, let sub = Range(range, in: tv.string) else { return nil }
        return String(tv.string[sub]).withoutMarks
    }

    /// The same as a quote needs it: a link with its address behind its words, a file with its path. The words alone didn't tell
    /// the agent which page was meant.
    static func quotable(_ tv: NSTextView) -> String? {
        let range = tv.selectedRange()
        guard range.length > 0, let ts = tv.textStorage, NSMaxRange(range) <= ts.length else { return nil }
        var out = ""
        ts.enumerateAttribute(.link, in: range) { v, r, _ in
            let words = (ts.string as NSString).substring(with: r).withoutMarks
            guard let u = (v as? URL) ?? (v as? String).flatMap({ URL(string: $0) }) else { out += words; return }
            out += linked(words, u)
        }
        return out
    }

    /// `words` as a markdown link. An address that is its own words stays as it is, and so does a mail address (a click on it
    /// opens an inbox, which says nothing).
    static func linked(_ words: String, _ url: URL) -> String {
        // A chat keeps its name, and which one it is (ChatTags.swift).
        if ChatTags.names(url) {
            if let c = ChatTags.chat(url), words.trimmed.hasPrefix("@") { ChatTags.remember(String(words.trimmed.dropFirst()), c.id) }
            return words
        }
        let to = url.isFileURL ? url.path : url.absoluteString
        func bare(_ s: String) -> String {
            var s = s
            for p in ["https://", "http://", "www."] where s.hasPrefix(p) { s.removeFirst(p.count) }
            return s.hasSuffix("/") ? String(s.dropLast()) : s
        }
        guard !words.trimmed.isEmpty, !words.contains("@"), url.scheme != "mailto", bare(words) != bare(to) else { return words }
        return "[\(words)](" + (to.contains { " ()<>".contains($0) } ? "<\(to)>" : to) + ")"
    }

    /// The selected text of the window's first responder, if it is a read-only text view (what SwiftUI's selectable
    /// text is drawn with); never the composer's own text.
    func selectedText(in w: NSWindow) -> String? {
        guard let tv = w.firstResponder as? NSTextView, !tv.isEditable else { return nil }
        return Self.selection(of: tv)
    }

    /// `quote`: what goes to the message box, when that is more than the words shown.
    func show(_ text: String, in w: NSWindow, at point: NSPoint, readFrom: Int? = nil, quote: String? = nil) {
        hide()
        // From a page, unless `check` says which text it is. Kept from the time before, the words went to that side chat.
        (shownFor, shownView, overPage) = (text, nil, true)
        let host = NSHostingView(rootView: SelectionBar(add: { [weak self] in self?.add(quote ?? text, side: false) },
                                                        side: { [weak self] in self?.add(quote ?? text, side: true) },
                                                        read: { [weak self] in
                                                            self?.hide()
                                                            // While an answer is read: go on from here. Otherwise read the marked text itself.
                                                            if let n = readFrom { ReadAloud.shared.seek(to: n) }
                                                            else { ReadAloud.shared.start(text, key: "selection:\(text.hashValue)", offsets: [:], sessionId: AppModel.shared.selectedSession?.id ?? UUID()) }
                                                        },
                                                        readTitle: readFrom == nil ? "Read aloud" : "Read from here"))
        let size = host.fittingSize
        let screen = (w.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        var origin = NSPoint(x: point.x - size.width / 2, y: point.y + 2)
        origin.x = min(max(origin.x, screen.minX + 6), screen.maxX - size.width - 6)
        if origin.y + size.height > screen.maxY { origin.y = point.y - size.height - 22 }
        let p = NSPanel(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.becomesKeyOnlyIfNeeded = true
        p.contentView = host
        w.addChildWindow(p, ordered: .above)
        panel = p
    }

    /// The side chat a text view is in: outside the page's transcript, while the side panel shows a chat.
    func sideChat(of tv: NSTextView?) -> AgentSession? {
        let model = AppModel.shared
        guard let tv, let content = tv.window?.contentView, model.showDock, case .chat(let id)? = model.dockTab,
              let chat = model.sessions.session(id) else { return nil }
        let r = tv.convert(tv.bounds, to: nil)
        let p = NSPoint(x: r.midX, y: content.bounds.height - r.midY)       // the page's frame is measured from the top
        if let page = ScrollFollow.current?.frame, page.width > 0, page.contains(p) { return nil }
        return chat
    }

    /// Who put it away last, for a check that finds it gone (debug builds only: elsewhere it stays empty).
    private(set) var goneBy = ""

    func hide() {
        guard let p = panel else { return }
        #if DEBUG
        goneBy = Thread.callStackSymbols.dropFirst().prefix(5).map { $0.split(separator: " ").dropFirst(3).first.map { String($0.prefix(70)) } ?? "" }.joined(separator: " < ")
        #endif
        p.parent?.removeChildWindow(p)
        p.orderOut(nil)
        panel = nil
        shownFor = ""
        overPage = false
    }

    func add(_ text: String, side: Bool, from window: NSWindow? = nil) {
        let from = window ?? panel?.parent
        hide()
        let model = AppModel.shared
        // Marked in a chat's own window: it is for that chat, whichever the main window shows.
        let own = ChatWindows.shared.chat(of: from).flatMap { model.sessions.session($0) }
        guard let s = own ?? model.selectedSession else { return }
        let main = s.side ? (s.parentId.flatMap { model.sessions.session($0) } ?? s) : s
        if side {
            if let id = model.askOnSide(main) { ComposerBus.shared.addQuote(text, into: id) }
        } else {
            // Marked in the side panel's chat: the quote goes to that side chat's box, not the page's.
            let id = (own ?? sideChat(of: shownView) ?? main).id
            if let w = ChatWindows.shared.window(id) { if !w.isKeyWindow { w.makeKeyAndOrderFront(nil) } }
            // A file over the whole page covers the box: it goes beside the chat, so you see what you type.
            else if id == main.id, let file = model.fullArtifact { ArtifactWidgets.showInPanel(file) }
            ComposerBus.shared.addQuote(text, into: id)
            ComposerBus.shared.putCursor(in: id)
        }
    }
}

/// The popup: the main action filled in blue, the side chat beside it.
struct SelectionBar: View {
    var add: () -> Void
    var side: () -> Void
    var read: (() -> Void)? = nil
    var readTitle = "Read aloud"

    var body: some View {
        HStack(spacing: 2) {
            SelectionButton(title: "Add to chat", symbol: "text.bubble", primary: true, action: add)
            SelectionButton(title: "Add to side chat", symbol: "sidebar.right", primary: false, action: side)
                .help("Quote in a side chat (⌥Return)")
            if let read { SelectionButton(title: readTitle, symbol: "speaker.wave.2", primary: false, action: read) }
        }
        .fixedSize()
        .padding(3)
        .background(Capsule().fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
        .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
        .padding(10)
    }
}

struct SelectionButton: View {
    var title: String
    var symbol: String
    var primary: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(primary ? Theme.onInk : Theme.text1)
            .padding(.horizontal, 11).frame(height: 26)
            .background(Capsule().fill(primary ? Theme.ink.opacity(hovering ? 0.85 : 1) : hovering ? Theme.hover : .clear))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

extension SelfTest {
    /// Marks text in a selectable answer with synthesized clicks (a double-click on a word, then a drag over a
    /// sentence) and checks the popup reads it and shows.
    /// `--bubble-select-test`: a drag that starts on your message bubble runs on into the reply under it (the bubble
    /// was a SwiftUI Text, which the chat-wide selection couldn't start from), the bubble hugs a short message, what
    /// you typed shows as typed, and ⌘F marks its hits inside a table. BUBBLE_SHOT=DIR saves a picture.
    static func bubbleSelectTest() async {
        var fails = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if !ok { fails += 1 }
            log("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : ": " + detail)")
        }
        let ask = TItem(kind: .user, text: "Please fix the *CSV* parser_v2, it drops the last line")
        let short = TItem(kind: .user, text: "Thanks")
        let reply = "The parser keeps the last line now.\n\n| Tool | Result |\n|---|---|\n| needle check | passed |\n| other | fine |"
        let w = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 720, height: 460), styleMask: [.titled, .closable, .resizable],
                         backing: .buffered, defer: false)
        w.contentView = NSHostingView(rootView: ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                UserBubble(item: ask)
                MarkdownText(text: reply)
                UserBubble(item: short)
            }
            .padding(24)
        }
        .environment(\.findQuery, "needle")
        .frame(width: 720, height: 460))
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        CrossSelect.shared.install()
        try? await Task.sleep(nanoseconds: 900_000_000)
        guard let content = w.contentView else { log("no content"); exit(1) }
        var texts: [FittingTextView] = []
        func walk(_ v: NSView) { if let t = v as? FittingTextView { texts.append(t) }; v.subviews.forEach(walk) }
        walk(content)
        texts.sort { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }    // top first
        check("the bubbles and the reply are native text views", texts.count >= 3, "\(texts.count)")
        guard texts.count >= 3 else { exit(1) }
        let bubble = texts[0], answer = texts[1], last = texts[texts.count - 1]
        check("what you typed shows as typed", bubble.string == ask.text, "\"\(bubble.string)\"")
        let bw = bubble.convert(bubble.bounds, to: nil), lw = last.convert(last.bounds, to: nil)
        check("a short message's bubble hugs its words", lw.width < 120 && lw.maxX > 600, "\(Int(lw.width)) wide, ending at \(Int(lw.maxX))")
        let from = NSPoint(x: bw.minX + 30, y: bw.midY)
        let aw = answer.convert(answer.bounds, to: nil)
        let to = NSPoint(x: aw.minX + 120, y: aw.midY)
        let copied = CrossSelect.shared.simulate(from: from, to: to, in: w)
        check("a drag from the bubble runs on into the reply", copied.contains("last line") && copied.contains("The parser"), "\"\(copied)\"")
        if let dir = ProcessInfo.processInfo.environment["BUBBLE_SHOT"] { Shots.capture(w, dir + "/bubble-select.png") }
        CrossSelect.shared.clear()
        log(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
        exit(fails == 0 ? 0 : 1)
    }

    static func selectionTest() async {
        var fails = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if !ok { fails += 1 }
            log("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : ": " + detail)")
        }
        let text = "Hugging Face's biggest recent release is Meituan's LongCat-Video-Avatar, found by reading the accounts directly."
        let w = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 640, height: 220), styleMask: [.titled, .closable, .resizable],
                         backing: .buffered, defer: false)
        w.contentView = NSHostingView(rootView: MarkdownText(text: text).padding(20).frame(width: 640, height: 220, alignment: .topLeading))
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        SelectionPopup.shared.start()
        SelectionPopup.shared.force = true
        try? await Task.sleep(nanoseconds: 800_000_000)
        func post(_ type: NSEvent.EventType, _ p: NSPoint, clicks: Int) {
            if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1) {
                NSApp.postEvent(e, atStart: false)
            }
        }
        // Window coordinates: the first line of text sits about 30 points under the top edge.
        let y = w.contentLayoutRect.height - 30
        post(.leftMouseDown, NSPoint(x: 70, y: y), clicks: 2)
        post(.leftMouseUp, NSPoint(x: 70, y: y), clicks: 2)
        try? await Task.sleep(nanoseconds: 500_000_000)
        let r = w.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
        let word = SelectionPopup.shared.selectedText(in: w)
        check("a double-clicked word is read", (word?.count ?? 0) >= 2, "\"\(word ?? "")\", first responder \(r)")
        check("the popup shows", SelectionPopup.shared.visible)
        post(.leftMouseDown, NSPoint(x: 24, y: y), clicks: 1)
        for x in stride(from: 40, through: 400, by: 40) { post(.leftMouseDragged, NSPoint(x: CGFloat(x), y: y), clicks: 1) }
        post(.leftMouseUp, NSPoint(x: 400, y: y), clicks: 1)
        try? await Task.sleep(nanoseconds: 500_000_000)
        let drag = SelectionPopup.shared.selectedText(in: w)
        check("a dragged selection is read", (drag?.count ?? 0) > 10, "\"\(drag ?? "")\"")
        check("the popup follows the new selection", SelectionPopup.shared.visible && SelectionPopup.shared.shownText == drag?.trimmed)
        if let dir = ProcessInfo.processInfo.environment["SELECTION_SHOT"], let win = SelectionPopup.shared.panelWindow {
            // The popup over the text, for a look.
            let f = w.frame.union(win.frame).insetBy(dx: -10, dy: -10)
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            let rect = CGRect(x: f.minX, y: top - f.maxY, width: f.width, height: f.height)    // CG counts from the top
            if let cg = CGWindowListCreateImage(rect, .optionOnScreenOnly, kCGNullWindowID, [.bestResolution]) {
                let rep = NSBitmapImageRep(cgImage: cg)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/selection-popup.png"))
            }
        }
        post(.leftMouseDown, NSPoint(x: 600, y: 20), clicks: 1)
        post(.leftMouseUp, NSPoint(x: 600, y: 20), clicks: 1)
        try? await Task.sleep(nanoseconds: 400_000_000)
        check("a click elsewhere hides it", !SelectionPopup.shared.visible)
        log(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
        exit(fails == 0 ? 0 : 1)
    }
}
