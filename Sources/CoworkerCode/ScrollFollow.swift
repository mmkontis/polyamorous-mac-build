import AppKit
import SwiftUI

/// Keeps an open chat at its end while you are there, and leaves it alone when you are not. Scrolling up stops
/// following; coming back to the end starts it again.
///
/// Every row drawn has its real height (TranscriptWindow), so the end is simply the end of the page: when the page or
/// the window changes size, it goes there, once. It used to be looked for: thirty times a second a timer paged toward
/// a marker the list kept placing somewhere else, and the chat was hidden until it had been found.
@MainActor
final class ScrollFollow: ObservableObject {
    /// At the end, and staying there while the chat grows. The place you read at before is over then: kept, it was put
    /// back under the next jump, and find never got further up than the chat's end.
    @Published var follow: Bool { didSet { if follow { opening = false; placeView = nil; stays = false; pinSoon() } } }

    private var opening: Bool
    init(follow: Bool = true) {
        _follow = Published(initialValue: follow)
        opening = !follow
    }

    /// The page's transcript (not a side chat's): the one that is in the window. It used to be the one that appeared
    /// last, and after flicking through chats SwiftUI can say so of a page already replaced: nothing followed then.
    static var current: ScrollFollow? { live.allObjects.first { $0.primary && $0.transcriptScrollView() != nil } }
    private static let live = NSHashTable<ScrollFollow>.weakObjects()
    static func contains(_ view: NSView) -> Bool {
        live.allObjects.contains { $0.transcriptScrollView().map { view.isDescendant(of: $0) } ?? false }
    }
    private var primary = false
    private weak var session: AgentSession?
    private weak var rowSizes: RowSizes?
    /// The transcript in the window's content, from its top left.
    var frame: CGRect = .zero
    /// You are within a screen and a half of the first or the last row drawn: the ones beyond it are asked for.
    var nearTop: (() -> Void)?, nearBottom: (() -> Void)?
    /// The page stops before the chat does (TranscriptView.last): its end isn't the chat's, so nothing follows it.
    var cut = false
    /// Home and End, and the scroll bar pulled all the way: the chat's own first and last rows, drawn or not.
    var toStart: (() -> Void)?, toEnd: (() -> Void)?
    /// How many times a page was put at its end (the tests: an open chat at rest is never moved).
    static var ticks = 0

    private weak var scrollView: NSScrollView?
    private var watches: [NSObjectProtocol] = []
    nonisolated(unsafe) private var monitor: Any?
    private var pinQueued = false
    private var lastUp = Date.distantPast
    private var lastMore = 0.0
    private var sawGesture = false

    // MARK: the scroll view

    /// The transcript's own scroll view, handed over by a view inside it (ScrollFinder).
    func transcriptScrollView() -> NSScrollView? {
        guard let sv = scrollView, sv.window != nil else { return nil }
        return sv
    }

    func adopt(_ sv: NSScrollView) {
        guard sv !== scrollView, let doc = sv.documentView else { return }
        forget()
        scrollView = sv
        let clip = sv.contentView
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        doc.postsFrameChangedNotifications = true
        watch(NSView.boundsDidChangeNotification, clip) { $0.moved() }
        watch(NSView.frameDidChangeNotification, clip) { $0.resized() }
        watch(NSView.frameDidChangeNotification, doc) { $0.resized() }
        noteSizes()
        pin()
    }

    private func watch(_ name: Notification.Name, _ v: NSView, _ then: @escaping @MainActor (ScrollFollow) -> Void) {
        watches.append(observe(name, v, then))
    }

    private func observe(_ name: Notification.Name, _ v: NSView, _ then: @escaping @MainActor (ScrollFollow) -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: name, object: v, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { if let self { then(self) } }
        }
    }

    private func forget() {
        watches.forEach { NotificationCenter.default.removeObserver($0) }
        watches = []
        placeView = nil
        scrollView = nil
    }

    /// Where the page can be scrolled to at most.
    private func end(_ sv: NSScrollView) -> CGFloat {
        guard let doc = sv.documentView else { return 0 }
        let clip = sv.contentView
        var far = clip.bounds
        far.origin.y = doc.frame.height
        return clip.constrainBoundsRect(far).minY
    }

    /// The chat's last words are in view (or nearly: the space under them doesn't count).
    var bottomVisible: Bool {
        guard !cut, let sv = transcriptScrollView() else { return false }
        return sv.contentView.bounds.minY >= end(sv) - 40
    }

    /// The whole page is in the window: there is nothing to scroll, so nothing would ever ask for the rows before it.
    var fits: Bool {
        guard let sv = transcriptScrollView(), let doc = sv.documentView else { return false }
        return doc.frame.height <= sv.contentView.bounds.height + 1
    }

    /// How much of the page is over and under the window, and how tall the window's part of it is.
    var room: (over: CGFloat, under: CGFloat, view: CGFloat) {
        guard let sv = transcriptScrollView(), let doc = sv.documentView else { return (0, 0, 0) }
        let b = sv.contentView.bounds
        return (b.minY, doc.frame.height - b.maxY, b.height)
    }

    // MARK: staying at the end

    /// Puts the page at its end now.
    func pin() {
        guard follow, let sv = transcriptScrollView() else { return }
        let clip = sv.contentView, y = end(sv)
        guard abs(clip.bounds.minY - y) > 0.5 else { return }
        Self.ticks += 1
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        sv.reflectScrolledClipView(clip)
    }

    /// Once the change going on is over: the page may not be moved while it is being laid out.
    private func pinSoon() {
        guard !pinQueued else { return }
        pinQueued = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pinQueued = false
                // Not while you select text or hold the scroll bar: that scrolls the page by itself.
                if !self.pressed { self.pin() }
                self.noteSizes()
            }
        }
    }

    /// The page or the window's part of it has another size: words came in, a picture loaded, the text box grew.
    private func resized() {
        if follow { pinSoon(); return }
        guard !holding else { return }
        holdPlace()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.follow else { return }
                // The text it held is gone (a reply that ended is drawn anew): what is there now is held from here on.
                if self.placeView?.window == nil { self.notePlace() } else { self.holdPlace(); self.noteSizes() }
            }
        }
        askForMore()
    }

    /// The page's and the window's part's sizes when the place was last right. macOS moves a page that became shorter
    /// by itself, and says so before it says that the size changed: only a move at these sizes is yours.
    private var sizes: (page: CGSize, view: CGSize) = (.zero, .zero)
    private func noteSizes() {
        guard let sv = scrollView, let doc = sv.documentView else { return }
        sizes = (doc.frame.size, sv.contentView.bounds.size)
    }
    private var sizeChanging: Bool {
        guard let sv = scrollView, let doc = sv.documentView else { return false }
        return doc.frame.size != sizes.page || sv.contentView.bounds.size != sizes.view
    }

    // MARK: staying where you read

    /// The line of text at the reading line and how far it is from the top of the window: what is held still while
    /// something above it changes height (a picture that loads, rows added, another width). The line, not the text it is
    /// in: a long reply is one text, and at another width everything over your line in it wraps again.
    private weak var placeView: NSView? { didSet { if placeView !== oldValue { watchPlace() } } }
    private var placeWatches: [NSObjectProtocol] = []
    private var placeChar = 0
    /// For what isn't text (a table, code, a tool line): how far down it the reading line is.
    private var placeShare: CGFloat = 0
    private var placeAt: CGFloat = 0
    private var noteQueued = false

    /// Under the header.
    private static let readingLine: CGFloat = 90

    private func notePlaceSoon() {
        guard !noteQueued else { return }
        noteQueued = true
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.noteQueued = false; self?.notePlace() } }
    }

    private func notePlace() {
        placeView = nil
        guard !follow, let sv = transcriptScrollView(), let doc = sv.documentView else { return }
        let clip = sv.contentView, line = clip.bounds.minY + Self.readingLine
        var best: (view: NSView, off: CGFloat, at: NSRect)?
        var stack: [NSView] = doc.subviews
        while let v = stack.popLast() {
            guard v is FittingTextView || v is CopyMarkerView else { stack += v.subviews; continue }
            let r = v.convert(v.bounds, to: doc)
            guard r.height > 0, r.maxY > clip.bounds.minY, r.minY < clip.bounds.maxY else { continue }
            let off = r.minY <= line && r.maxY >= line ? 0 : min(abs(r.minY - line), abs(r.maxY - line))
            if best == nil || off < best!.off || off == best!.off && v is FittingTextView { best = (v, off, r) }
        }
        if let b = best {
            let down = min(max(0, line - b.at.minY), b.at.height)
            placeView = b.view
            placeShare = down / b.at.height
            if let t = b.view as? FittingTextView, let lm = t.layoutManager, let tc = t.textContainer, lm.numberOfGlyphs > 0 {
                placeChar = lm.characterIndexForGlyph(at: lm.glyphIndex(for: NSPoint(x: 0, y: down), in: tc))
            }
            placeAt = place(b.view, in: doc) - clip.bounds.minY
        }
        noteSizes()
    }

    /// SwiftUI gives the page its new height first and moves the rows a moment later: the page follows what it holds in
    /// the same breath, before any of it is drawn.
    private func watchPlace() {
        placeWatches.forEach { NotificationCenter.default.removeObserver($0) }
        placeWatches = []
        guard let doc = scrollView?.documentView else { return }
        var v = placeView
        while let x = v, x !== doc {
            x.postsFrameChangedNotifications = true
            placeWatches.append(observe(NSView.frameDidChangeNotification, x) { $0.holdPlace() })
            v = x.superview
        }
    }

    /// Where what is held is on the page now.
    private func place(_ v: NSView, in doc: NSView, character: Int? = nil) -> CGFloat {
        let r = v.convert(v.bounds, to: doc)
        guard let t = v as? FittingTextView, let lm = t.layoutManager, let n = t.textStorage?.length, n > 0 else { return r.minY + placeShare * r.height }
        let line = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: min(character ?? placeChar, n - 1)), effectiveRange: nil)
        return t.convert(line, to: doc).minY
    }

    // MARK: changing chats

    /// Before SwiftUI removes the old page, while its coordinates are still good. A quick switch
    /// through a chat whose earlier rows are still loading must not replace the real bookmark.
    static func leaving(_ id: UUID) {
        for f in live.allObjects where f.session?.id == id && !f.opening {
            guard let sv = f.transcriptScrollView(), ChatWindows.shared.chat(of: sv.window) == nil,
                  let s = f.session, let sizes = f.rowSizes else { continue }
            if f.follow || f.bottomVisible { s.readingPlace = nil; continue }
            let y = sv.contentView.bounds.minY
            guard let (row, start) = sizes.starts.filter({ $0.value <= y + readingLine }).max(by: { $0.value < $1.value }) else { continue }
            var spot = ScrollMemory.Place(row: row, offset: y - start)
            // A width change can rewrap a long answer. Keep its line as well as the row offset.
            f.notePlace()
            if let text = f.placeView as? FittingTextView, let doc = sv.documentView,
               let height = sizes.tall[row], (start..<(start + height)).contains(text.convert(text.bounds, to: doc).midY) {
                spot.line = .init(character: f.placeChar, prefix: String(text.string.prefix(48)), at: f.placeAt)
            }
            s.readingPlace = spot
        }
    }

    /// Called inside jump, once the saved row and its neighbours have been laid out. No position
    /// means an explicit jump to the first row (Search, Home or a link to a message).
    func restore(_ spot: ScrollMemory.Place?) {
        guard let sv = transcriptScrollView(), let doc = sv.documentView else { return }
        let clip = sv.contentView
        var target = CGFloat.zero
        if let spot, let sizes = rowSizes, let top = sizes.starts[spot.row] {
            target = top + spot.offset
            if let line = spot.line, let height = sizes.tall[spot.row] {
                var views = doc.subviews, best = CGFloat.infinity
                while let v = views.popLast() {
                    guard let text = v as? FittingTextView else { views += v.subviews; continue }
                    guard (top..<(top + height)).contains(text.convert(text.bounds, to: doc).midY),
                          text.string.hasPrefix(line.prefix), (text.textStorage?.length ?? 0) > line.character else { continue }
                    let y = place(text, in: doc, character: line.character) - line.at
                    let distance = abs(y - (top + spot.offset))
                    if distance < best { target = y; best = distance }
                }
            }
        }
        var bounds = clip.bounds
        bounds.origin.y = target
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        sv.reflectScrolledClipView(clip)
    }

    private func holdPlace() {
        guard !follow, let sv = transcriptScrollView(), let doc = sv.documentView, let v = placeView, v.window === sv.window else { return }
        let clip = sv.contentView
        let moved = place(v, in: doc) - clip.bounds.minY - placeAt
        guard abs(moved) > 0.5 else { return }
        let was = still, inside = holding
        holding = true
        clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: moved)).origin)
        sv.reflectScrolledClipView(clip)
        holding = inside
        if was { stillAt = clip.bounds.minY }
    }
    /// The app itself is moving the page: none of it is you scrolling.
    private var holding = false

    /// The page was scrolled, by you or by a change of its size.
    private func moved() {
        guard !holding, !opening else { return }
        if follow {
            guard !bottomVisible else { return }
            // Selecting text upward, or the scroll bar: yours. Anything else goes back to the end.
            guard pressed else { pinSoon(); return }
            follow = false
        }
        // Scrolled by hand: another place to hold, and where find had put the page is over.
        let yours = !sizeChanging
        if yours { stays = false }
        if yours || placeView == nil { placeView = nil; notePlaceSoon() }
        if pressedBar, pulledAllTheWay() { return }
        askForMore()
        guard bottomVisible else { return }
        // Back at the end: follows again, unless you scrolled up a moment ago, or it only got there by growing shorter.
        if yours, Date().timeIntervalSince(lastUp) > 0.5 { follow = true } else { resumeSoon() }
    }

    /// A moment after it stopped following: with the end still in view, or nothing scrolled at all, it goes on. A swipe
    /// sideways over a table carries a point upward too, and a page that fits its window has nowhere to go.
    private func resumeSoon() {
        guard !resumeQueued else { return }
        resumeQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, 0.5 - Date().timeIntervalSince(lastUp)) + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.resumeQueued = false
                guard !self.follow, !self.stays, self.still || self.bottomVisible else { return }
                if Date().timeIntervalSince(self.lastUp) > 0.5 { self.follow = true } else { self.resumeSoon() }
            }
        }
    }
    private var resumeQueued = false
    /// Where the page was when it stopped following: still there, nothing was scrolled, however much was written since.
    private var stillAt: CGFloat?
    private var still: Bool { !cut && stillAt != nil && scrollView.map { abs($0.contentView.bounds.minY - stillAt!) < 0.5 } == true }
    /// How often you touched the page: what was asked before that, and is still being read from disk, is dropped.
    private(set) var touches = 0 { didSet { opening = false } }

    // MARK: going to a row

    /// Find went to a row: the page stays there, at the chat's end too, until you scroll or the find bar closes.
    private var stays = false

    /// The app goes to a row by itself: `draw` puts it among the rows, `scroll` brings it into view. Both at once, before
    /// anything is drawn. In steps the place held and the rows added above it pulled the page off the row again.
    func jump(_ draw: () -> Void, _ scroll: () -> Void) {
        opening = false
        if follow { stop() }
        let from = scrollView?.documentView?.frame.height
        stays = true
        placeView = nil
        guard let content = transcriptScrollView()?.window?.contentView else { draw(); scroll(); return }
        holding = true
        draw()
        content.layoutSubtreeIfNeeded()         // SwiftUI only scrolls to a row it has laid out
        scroll()
        content.layoutSubtreeIfNeeded()
        holding = false
        if scrollView?.documentView?.frame.height != from { stillAt = nil }     // other rows are drawn
        notePlace()
        askForMore()
    }

    /// The same for the page's top.
    func jumpToTop(_ draw: () -> Void) {
        jump(draw) { restore(nil) }
    }

    /// The find bar closed: where nothing was scrolled, or at the end, it follows again.
    func release() {
        stays = false
        if !follow, still || bottomVisible { follow = true }
    }

    // MARK: rows added and let go

    private var near: (top: Bool, bottom: Bool) {
        guard !follow, !holding, !opening else { return (false, false) }
        let r = room
        return (nearTop != nil && r.over < r.view * 1.5, cut && nearBottom != nil && r.under < r.view * 1.5)
    }

    private func askForMore() {
        guard !moreQueued, case let n = near, n.top || n.bottom else { return }
        moreQueued = true
        // At most ten times a second, and never inside the scroll itself (the rows change what is being scrolled). A
        // request that comes too soon waits its turn: at the very top nothing moves any more, so nothing would ask again.
        let wait = max(0, 0.1 - (CACurrentMediaTime() - lastMore))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.moreQueued = false
                self.lastMore = CACurrentMediaTime()
                if self.near.top { self.nearTop?() }
                if self.near.bottom { self.nearBottom?() }
            }
        }
    }
    private var moreQueued = false

    /// Runs `change` (rows added or let go above; `under`: below) and keeps what is on screen where it is.
    func keepPlace(under: Bool = false, _ change: () -> Void) {
        guard let sv = transcriptScrollView(), let doc = sv.documentView else { change(); return }
        let clip = sv.contentView
        // With no text in view (a page-tall picture), by the distance from the end, which nothing above changes.
        if !follow, placeView?.window == nil { notePlace() }
        let anchored = placeView != nil, fromEnd = doc.frame.height - clip.bounds.minY, was = still
        holding = true
        change()
        // Laid out and put back at once, before anything is drawn.
        sv.window?.contentView?.layoutSubtreeIfNeeded()
        holding = false
        if follow { pin(); noteSizes(); return }
        if anchored { holdPlace() } else if !under {
            holding = true
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: doc.frame.height - fromEnd), size: clip.bounds.size)).origin)
            sv.reflectScrolledClipView(clip)
            holding = false
        }
        if was { stillAt = clip.bounds.minY }
        noteSizes()
        askForMore()
    }

    // MARK: your hand on it

    /// The mouse button went down on this page and is still down. It used to be any button down anywhere on the Mac:
    /// dragging the window's edge, or a click in another app while the page changed size, read as scrolling up, and the
    /// chat stopped following its end (23 Dec 2026).
    private var pressed: Bool {
        // A press that ended inside a control's own tracking is never heard of (selecting text, the scroll bar).
        if NSEvent.pressedMouseButtons == 0, !Self.pretendPressed { pressedHere = false; pressedBar = false }
        return pressedHere && scrollView?.window?.inLiveResize != true
    }
    private var pressedHere = false
    /// That press was on this page's scroll bar.
    private var pressedBar = false
    /// The tests: events of theirs don't move the Mac's own mouse.
    static var pretendPressed = false

    /// What a wheel turn upward does: stop following the end for now.
    func userScrolledUp() {
        lastUp = Date()
        stays = false
        touches += 1
        if follow { stop() }
        resumeSoon()
    }

    private func stop() {
        stillAt = scrollView?.contentView.bounds.minY
        follow = false
    }

    /// The scroll bar held at one of its ends: the bar only shows the rows drawn, and what is meant is the chat's.
    private func pulledAllTheWay() -> Bool {
        let r = room
        guard pressed, pressedBar, r.over <= 0.5 || cut && r.under <= 0.5 else { return false }
        pressedBar = false          // once for each press
        if r.over <= 0.5 { toStart?() } else { toEnd?() }
        return true
    }

    /// primary: the page's transcript.
    func install(primary: Bool = true, session: AgentSession? = nil, sizes: RowSizes? = nil) {
        self.session = session
        self.rowSizes = sizes
        self.primary = primary
        Self.live.add(self)
        sawGesture = false
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .leftMouseUp, .keyDown]) { [weak self] e in
            MainActor.assumeIsolated { self?.handle(e) == true } ? nil : e
        }
    }

    deinit {
        // A page that never heard it was gone.
        if let m = monitor { NSEvent.removeMonitor(m) }
    }

    func uninstall() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        forget()
    }

    /// True: done here, and nobody else gets the event.
    private func handle(_ e: NSEvent) -> Bool {
        let model = AppModel.shared
        guard let w = e.window, let content = w.contentView, !(w is NSPanel), model.fullArtifact == nil, !model.showSearch else { return false }
        let p = NSPoint(x: e.locationInWindow.x, y: content.bounds.height - e.locationInWindow.y)
        switch e.type {
        case .scrollWheel:
            // A flick's glide that began in the chat open before this one is not a scroll of this chat: it stopped
            // following and the chat opened short of its end.
            if e.phase != [] { sawGesture = true }
            if e.momentumPhase != [] && !sawGesture { return false }
            guard frame.contains(p), overTranscript(e, in: content) else { return false }
            touches += 1
            // Positive: toward the top (macOS has already applied the natural-scrolling setting).
            if e.scrollingDeltaY > 0 { userScrolledUp() }
        case .leftMouseDown:
            // The window's edge isn't the page, however close it is.
            guard !w.inLiveResize else { return false }
            pressedHere = frame.contains(p)
            if pressedHere { touches += 1 }
            // The scroll bar itself, dragged or clicked above its knob: stop following; reaching the end again follows
            // again. It used to be any drag over the page's last points, and pulling the side panel wider was one.
            let bar = transcriptScrollView()?.verticalScroller
            pressedBar = pressedHere && bar != nil && content.hitTest(e.locationInWindow)?.isDescendant(of: bar!) == true
            if pressedBar { userScrolledUp() }
        case .leftMouseUp:
            // What came in while the button was down.
            (pressedHere, pressedBar) = (false, false)
            if follow { pinSoon() }
        case .keyDown:
            guard [115, 116, 119].contains(e.keyCode), e.modifierFlags.isDisjoint(with: [.command, .shift, .option, .control]), hasKeys(w) else { return false }
            touches += 1
            switch e.keyCode {
            case 115: toStart?(); return toStart != nil
            case 119: toEnd?(); return toEnd != nil
            default: userScrolledUp()
            }
        default:
            break
        }
        return false
    }

    /// Page Up, Home and End are the transcript's while nothing else has the keys (a text field, a list), or when you
    /// clicked in its own text.
    private func hasKeys(_ w: NSWindow) -> Bool {
        guard let mine = transcriptScrollView(), mine.window === w else { return false }
        guard let v = w.firstResponder as? NSView else { return primary }
        if v is MailTextView { return false }         // Home and End are its own while you write an email
        return v.isDescendant(of: mine) || primary && mine.isDescendant(of: v)
    }

    /// The wheel is on the transcript itself, not on something in it that scrolls up by itself (a long code block).
    private func overTranscript(_ e: NSEvent, in content: NSView) -> Bool {
        // The window's own coordinates: turned into the page's, they named the spot as far from the other edge.
        guard let mine = transcriptScrollView(), let hit = content.hitTest(e.locationInWindow) else { return true }
        var v: NSView? = hit
        while let view = v {
            if view === mine { return true }
            if let sv = view as? NSScrollView, let doc = sv.documentView, doc.frame.height > sv.contentView.bounds.height + 1,
               sv.contentView.bounds.minY > 0 { return false }
            v = view.superview
        }
        return true
    }
}
