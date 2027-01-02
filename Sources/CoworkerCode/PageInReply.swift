import SwiftUI
import AppKit
import WebKit

// A web page an agent made, drawn on the chat's own page (Look.files == .page): as wide as the text and as tall as it
// asks to be, with no frame and no scrolling inside.
//
// PageScript   runs in the page: says how tall it is, takes its own background away where it would only be a box, and
//              whether something under the pointer scrolls by itself
// LivePage     one page and its web view. It outlives the view that shows it, so it moves between the chat and a small
//              window of its own (FloatingFile.swift) without being loaded again
// LivePages    all of them. A page out of sight for a while leaves a still picture and lets its web view go: each one is
//              a process of 45 to 80 MB, and a chat with ten pages held ten
// PageHost     the page's place in the chat

/// Where a file is shown: its chat and the reply it is in. What floats finds its way back by it.
struct FilePlace: Hashable {
    var chat: UUID?
    var item = ""
    /// ArtifactRef.id.
    var file = ""
}

// MARK: - In the page

enum PageScript {
    /// The window a page thinks it has when it sizes things by the window's height (`100vh`, a map, a canvas).
    static let window: CGFloat = 600

    static func text(dark: Bool, free: Bool) -> String {
        source.replacingOccurrences(of: "$DARK", with: dark ? "true" : "false").replacingOccurrences(of: "$FREE", with: free ? "true" : "false")
            .replacingOccurrences(of: "$FULL", with: "\(Int(window))").replacingOccurrences(of: "$STRIP", with: "\(Int(FloatFrame.strip))")
    }

    private static let source = #"""
    (function () {
      if (window.ccPage) return;
      var D = document, H = D.documentElement, port = window.webkit.messageHandlers.ccPage;
      var FULL = $FULL, STRIP = $STRIP, dark = $DARK, free = $FREE, loose = false, filled = false, clear = true;
      var last = '', lastReach = '', under = null, seen = new WeakMap(), own = D.createElement('style');

      // Heights that follow the window's height would grow with every point the chat gives the page. They are read as if
      // the window were FULL tall; what only fills the window up is left out, so a small page stays small.
      var VH = /(-?[\d.]+)(?:[dsl]?v(?:h|b|min|max))\b/g, WHOLE = /(^|[^\d.])(9\d|100)([dsl]?v[hb])/;
      function calm(style) {
        for (var i = style.length - 1; i >= 0; i--) {
          var p = style[i], v = style.getPropertyValue(p);
          VH.lastIndex = 0;
          if (v.indexOf('url(') >= 0 || !VH.test(v)) continue;
          var how = style.getPropertyPriority(p), px = v.replace(VH, function (_, n) { return (n * FULL / 100) + 'px'; });
          if (p === 'min-height' || p === 'min-block-size') style.setProperty(p, '0px', how);
          else if (p === 'height' && WHOLE.test(v)) { style.setProperty('height', 'auto', how); style.setProperty('min-height', px, how); }
          else style.setProperty(p, px, how);
        }
      }
      function rules(list) {
        for (var i = 0; i < list.length; i++) {
          if (list[i].style) calm(list[i].style);
          if (list[i].cssRules) rules(list[i].cssRules);
        }
      }
      function sheets() {
        if (free) return;
        for (var i = 0; i < D.styleSheets.length; i++) {
          var s = D.styleSheets[i], list = null;
          if (s.ownerNode === own) continue;
          try { list = s.cssRules; } catch (e) { continue; }     // a sheet from elsewhere can't be read
          if (!list || seen.get(s) === list.length) continue;
          seen.set(s, list.length);
          rules(list);
        }
        var inline = D.querySelectorAll('[style*="vh"]');
        for (var k = 0; k < inline.length; k++) calm(inline[k].style);
      }

      function color(c) {
        var m = /rgba?\(([\d.]+)[ ,]+([\d.]+)[ ,]+([\d.]+)(?:[ ,\/]+([\d.]+))?/.exec(c);
        return m ? { r: m[1] / 255, g: m[2] / 255, b: m[3] / 255, light: (0.2126 * m[1] + 0.7152 * m[2] + 0.0722 * m[3]) / 255, there: m[4] === undefined || +m[4] > 0.05 }
          : { r: 0, g: 0, b: 0, light: 0, there: false };
      }
      function pinned() {
        var all = D.body.getElementsByTagName('*'), n = Math.min(all.length, 600);
        for (var i = 0; i < n; i++) { var p = getComputedStyle(all[i]).position; if (p === 'fixed' || p === 'sticky') return true; }
        return false;
      }
      // A page that is a design, not a report: its ground carries what is on it. A website's near-black was taken for a box, its
      // burgundy too: its drawings, blended into the ground, stood in black boxes, and its sections as stripes on the chat's gray.
      function design(c) {
        if (Math.max(c.r, c.g, c.b) - Math.min(c.r, c.g, c.b) > 0.11) return true;
        var all = D.body.getElementsByTagName('*'), n = Math.min(all.length, 2000), wide = H.clientWidth;
        for (var i = 0; i < n; i++) {
          var s = getComputedStyle(all[i]);
          if (s.mixBlendMode !== 'normal') return true;
          var k = color(s.backgroundColor), other = k.there && Math.max(Math.abs(k.r - c.r), Math.abs(k.g - c.g), Math.abs(k.b - c.b)) > 0.015;
          if (!other && s.backgroundImage === 'none') continue;
          var r = all[i].getBoundingClientRect();
          if (r.left < 1 && r.width > wide - 2 && r.height > 40) return true;       // a section from edge to edge
        }
        return false;
      }
      // The page's own background goes where it is the chat's own color or close to it: then it is only a box around the
      // content. With it goes the margin that kept the content off the box's edge.
      function ground() {
        if (!D.body) return;
        own.textContent = '';
        var h = getComputedStyle(H), b = getComputedStyle(D.body);
        var c = color(h.backgroundColor), image = h.backgroundImage;
        if (!c.there) { c = color(b.backgroundColor); if (image === 'none') image = b.backgroundImage; }
        if (image !== 'none') clear = false;
        else if (!c.there) clear = dark ? color(b.color).light > 0.5 : color(b.color).light < 0.6;
        else clear = (dark ? c.light < 0.2 : c.light > 0.9) && !design(c);
        var css = '';
        if (clear) css += 'html,body{background:transparent!important}';
        if (free) {
          // Room for the window's strip, so it doesn't lie on the first line.
          css += 'html{padding-top:' + STRIP + 'px!important;box-sizing:border-box}';
          if (clear && parseFloat(b.paddingLeft) + parseFloat(b.marginLeft) < 9) css += 'body{margin:0!important;padding:6px 16px 16px!important;box-sizing:border-box}';
        } else {
          if (!loose) css += 'html{overflow-y:hidden!important}';
          css += filled ? 'html{height:' + FULL + 'px!important}' : 'html,body{height:auto!important;min-height:0!important}';
          if (clear && parseFloat(b.paddingLeft) <= 64) css += 'body{max-width:none!important;margin-left:0!important;margin-right:0!important;padding-left:0!important;padding-right:0!important}';
          if (clear && parseFloat(b.paddingTop) <= 64 && !pinned()) css += 'body{margin-top:0!important;margin-bottom:0!important;padding-top:0!important;padding-bottom:0!important}';
        }
        own.textContent = css;
        if (!own.isConnected) (D.head || H).appendChild(own);
      }

      // How far down the page draws. Its scroll height is never less than the window, so a page shorter than that is
      // measured by what is in it.
      function tall() {
        if (!D.body) return 0;
        var top = window.scrollY, most = H.getBoundingClientRect().bottom + top;
        if (H.scrollHeight > window.innerHeight) return Math.max(most, H.scrollHeight);
        var all = D.body.getElementsByTagName('*'), n = Math.min(all.length, 4000);
        for (var i = 0; i < n; i++) {
          var r = all[i].getBoundingClientRect(), y = r.bottom + top;
          if (y > most + 1 && r.width > 0 && r.height > 0 && getComputedStyle(all[i]).position !== 'fixed') most = y;
        }
        return Math.min(most, window.innerHeight);
      }
      function tell() {
        if (free) return;
        var m = { t: 'size', h: Math.ceil(tall()), v: window.innerHeight, w: window.innerWidth, sw: H.scrollWidth, clear: clear };
        var k = JSON.stringify(m);
        if (k !== last) { last = k; port.postMessage(m); }
      }

      // What under the pointer can scroll by itself, and which way: the wheel stays with the page there.
      function reach() {
        var up = false, down = false;
        function look(n) {
          if (n.scrollHeight <= n.clientHeight + 1) return;
          if (n.scrollTop > 0) up = true;
          if (n.scrollTop + n.clientHeight < n.scrollHeight - 1) down = true;
        }
        for (var n = under; n && n !== D.body && n !== H; n = n.parentElement) {
          if (n.scrollHeight <= n.clientHeight + 1) continue;
          var o = getComputedStyle(n).overflowY;
          if (o === 'auto' || o === 'scroll' || o === 'overlay') look(n);
        }
        if (loose) look(H);
        var k = up + '|' + down;
        if (k !== lastReach) { lastReach = k; port.postMessage({ t: 'reach', up: up, down: down }); }
      }
      D.addEventListener('mouseover', function (e) { under = e.target && e.target.nodeType === 1 ? e.target : null; reach(); }, true);
      D.addEventListener('mouseout', function (e) { if (!e.relatedTarget) { under = null; reach(); } }, true);
      D.addEventListener('scroll', reach, true);

      function playing() {
        var on = false, m = D.querySelectorAll('video,audio');
        for (var i = 0; i < m.length; i++) if (!m[i].paused && !m[i].ended && !m[i].muted) on = true;
        port.postMessage({ t: 'play', on: on });
      }
      ['play', 'pause', 'ended', 'volumechange'].forEach(function (n) { D.addEventListener(n, playing, true); });

      window.ccPage = {
        be: function (f, d, l) { var was = free; free = f; dark = d; loose = l; last = ''; sheets(); ground(); if (was && !f) fill(); tell(); },
        again: function () { last = ''; tell(); },
        needs: function () { return Math.ceil(tall()); },
        at: function (id) { var e = D.getElementById(id) || D.getElementsByName(id)[0]; return e ? e.getBoundingClientRect().top + window.scrollY : -1; }
      };
      if (!D.body) return;
      sheets(); ground();
      // A page that only fills its window (a map, a canvas) has no height of its own: it gets a window of FULL.
      function fill() { if (!free && !filled && D.body && tall() < 24 && D.body.childElementCount > 0) { filled = true; ground(); } }
      fill();
      new ResizeObserver(tell).observe(H);
      new ResizeObserver(tell).observe(D.body);
      new MutationObserver(function () { sheets(); tell(); }).observe(D.head || H, { childList: true, subtree: true, characterData: true });
      D.addEventListener('load', tell, true);                    // a picture came in
      window.addEventListener('load', function () { sheets(); ground(); tell(); });
      if (D.fonts && D.fonts.ready) D.fonts.ready.then(tell);
      tell();
    })();
    """#
}

/// Whose a turn of the wheel over a page is: the page's when it goes sideways or when something under the pointer can
/// scroll that way, else the chat's. Decided where a gesture begins and kept until its glide is over, so a flick through
/// the chat isn't caught by what passes under the pointer.
struct WheelOwner {
    enum Whose { case page, chat }
    /// Something under the pointer can still scroll that way.
    var up = false, down = false
    private(set) var now: Whose?
    private var last = 0.0

    /// nil: no direction yet, nobody's.
    mutating func takes(dx: CGFloat, dy: CGFloat, begins: Bool, plain: Bool, at t: Double) -> Whose? {
        // A mouse's wheel has no gestures: a pause begins a new one.
        if begins || plain && t - last > 0.4 { now = nil }
        last = t
        if now == nil, dx != 0 || dy != 0 {
            now = abs(dx) > abs(dy) || (dy > 0 ? up : down) ? .page : .chat
        }
        return now
    }
}

/// A page whose height follows its window's in a way the script couldn't read (a style sheet of its own) asks for more
/// every time it gets what it asked for. A page that grows by itself does that too, for a while: an opening list, lines
/// coming in. So after many steps in a row nothing is given for a moment. Growth that goes on meanwhile is the page's own;
/// growth that begins again only with the next step is not, and the page keeps the height it first asked for.
struct PageClimb {
    enum Answer { case give, wait, never }
    static let steps = 8, pause = 0.35
    private(set) var first: CGFloat = 0
    private var up = 0, last = 0.0, waitsFrom: (at: Double, tall: CGFloat)?, doubt = false, stuck = false

    /// `tall`: what it asks for, `has`: what it was given, `seen`: the window it had when it asked.
    mutating func asks(_ tall: CGFloat, has: CGFloat, seen: CGFloat, at t: Double) -> Answer {
        if first == 0 { first = tall }
        if stuck { return .never }
        if let w = waitsFrom {
            if t - w.at < Self.pause - 0.02 { return .wait }
            // It grew while nothing was given: its own doing.
            waitsFrom = nil
            doubt = tall <= w.tall + 1
            up = 0
            last = t
            return .give
        }
        guard tall > has + 1, abs(seen - has) < 2 else { return .give }
        // A new growth, long after the last one.
        if t - last > 0.5 { up = 0; doubt = false }
        up += 1
        last = t
        if doubt {
            if up >= 2 { stuck = true; return .never }
            return .give
        }
        guard up >= Self.steps else { return .give }
        waitsFrom = (t, tall)
        return .wait
    }
}

/// A page's web view. In a reply the wheel goes on to the chat (WheelOwner); in a window of its own, it scrolls.
final class PageWKWebView: WKWebView {
    var inReply = true
    /// A remote desktop takes the wheel once you have clicked into it.
    var wheelWhenFocused = false
    var owner = WheelOwner()
    var used: (() -> Void)?
    /// The file's own menu, above the page's.
    var extraMenu: (() -> [NSMenuItem])?

    override func scrollWheel(with e: NSEvent) {
        guard inReply, !(wheelWhenFocused && window?.firstResponder === self) else { super.scrollWheel(with: e); return }
        let begins = !e.phase.isDisjoint(with: [.began, .mayBegin])
        switch owner.takes(dx: e.scrollingDeltaX, dy: e.scrollingDeltaY, begins: begins, plain: e.phase.isEmpty && e.momentumPhase.isEmpty, at: e.timestamp) {
        case .page?: super.scrollWheel(with: e)
        case .chat?: nextResponder?.scrollWheel(with: e)
        case nil: break
        }
    }

    override func mouseDown(with e: NSEvent) {
        BrowserEditing.focus(self)
        used?()
        super.mouseDown(with: e)
    }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        BrowserEditing.shortcut(e, in: self) || super.performKeyEquivalent(with: e)
    }
    override func keyDown(with e: NSEvent) { used?(); super.keyDown(with: e) }
    // In a floating window: a click works at once, and only a click into the page gives it the keyboard.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { window is FloatPanel || super.acceptsFirstMouse(for: event) }
    override var needsPanelToBecomeKey: Bool { true }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard let extra = extraMenu?(), !extra.isEmpty else { return }
        if !menu.items.isEmpty { menu.insertItem(.separator(), at: 0) }
        for i in extra.reversed() { menu.insertItem(i, at: 0) }
    }
}

// MARK: - One page

@MainActor
final class LivePage: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    /// A file shown whole; a file with a height of its own (a video WebKit plays); an address (a remote desktop).
    enum Kind { case page, fixed, remote }
    /// In a reply, or in a window of its own.
    enum Seat { case reply, window }

    let place: FilePlace
    let ref: ArtifactRef
    let url: URL
    let kind: Kind
    /// Goes up when the page asks for another height: the reply asks `tall` again.
    @Published private(set) var version = 0
    private(set) var web: PageWKWebView?
    private(set) var seat = Seat.reply
    /// The page's background is the chat's: no corners to draw.
    private(set) var clear = true
    private(set) weak var holder: NSView?
    /// Its picture while there is no web view.
    private(set) var still: Still?
    /// Why an address shows nothing (PageTrouble.swift), and whether anything of it has come yet.
    @Published private(set) var trouble: PageTrouble?
    @Published private(set) var arrived = false
    /// How tall a server's page stands in the reply, by the text's width (LiveHeight.swift); by its address, for when it is made again.
    private var highs: [Int: CGFloat] = [:], measure = LiveHeight.Look(), lookNo = 0
    private static var knownHighs: [String: CGFloat] = [:]
    /// The chat was asked to start its server; the button is there again after a while.
    @Published var askedAt: Date?
    /// In the side panel it has no menu of its own: the panel has one.
    var ownMenu = true
    private var watching = false, looks = 0

    private(set) var stamp: FileStamp?
    /// Asked for by the page as it is now, by the text's width.
    private var asked: [Int: CGFloat] = [:]
    /// The height the web view has, and the width that goes with it.
    private(set) var given = PageScript.window
    private var width: CGFloat = 0
    private var climb = PageClimb(), loose = false
    /// How wide the page has to be, when that is more than the text's width: then it is drawn smaller.
    private var needs: CGFloat?, fits = 0
    private var making = false, shown = false
    /// When the page first said how tall it is, since it was loaded; and how long it may take to fill itself in.
    private var heardFirst = 0.0, filling = false
    /// Its picture is asked for; it is from before the page's height changed.
    private var pictureWaits = false, stillOld = false
    nonisolated static let filling = 1.5
    /// Out of sight since; still near when nil.
    private(set) var awaySince: Double?
    /// You clicked or typed in it, or it plays sound: what is in it isn't let go so soon.
    private(set) var touched = false, playing = false
    private var leaving = false, restarts = 0
    /// Its camera, its microphone was turned off because it went out of sight.
    private var cameraRests = false, micRests = false
    private let marks = ArtifactWeb.Coordinator()
    nonisolated static let world = WKContentWorld.world(name: "coworkerPage")

    struct Still { let image: Data; let size: CGSize; let dark: Bool }

    init(_ place: FilePlace, _ ref: ArtifactRef, _ url: URL, _ kind: Kind) {
        self.place = place
        self.ref = ref
        self.url = url
        self.kind = kind
        stamp = kind == .remote ? nil : FileStamp.of(url)
        awaySince = ProcessInfo.processInfo.systemUptime
        super.init()
    }

    /// As tall as it asks at this width: what it said, else what it said the last time, else 300 to begin with.
    func tall(_ width: CGFloat) -> CGFloat {
        let w = Int(width.rounded())
        if let h = asked[w] { return h }
        if let h = FileSizes.shared.height(url.path, stamp, width: width) { return h }
        return asked.min { abs($0.key - w) < abs($1.key - w) }?.value ?? 300
    }

    /// The height of a server's page: what is on it, a window for one that fills it, a line where there is none.
    func high(_ width: CGFloat) -> CGFloat {
        if let trouble, trouble != .empty, !arrived { return LiveHeight.word }
        let w = Int(width.rounded())
        // At a width it wasn't measured at yet, the nearest one's: dragging the window's edge put it back to a window at every step.
        return highs[w] ?? Self.knownHighs["\(url.absoluteString)|\(w)"] ?? highs.min { abs($0.key - w) < abs($1.key - w) }?.value ?? LiveHeight.window(width)
    }

    /// Measured a few times after it has come, and again after a click in it or at another width.
    private func lookHowTall(_ now: Int, _ at: [Double] = LiveHeight.looks, since: Double = 0) {
        guard kind == .remote, ref.isPage, let first = at.first else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, first - since)) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.looks == now, self.seat == .reply, self.awaySince == nil, let web = self.web, self.arrived, let v = self.holder else { return }
                web.evaluateJavaScript(LiveHeight.script, in: nil, in: Self.world) { [weak self] r in
                    MainActor.assumeIsolated {
                        guard let self, self.looks == now, self.seat == .reply, self.width > 0 else { return }
                        if case .success(let h) = r, let h = (h as? NSNumber)?.doubleValue {
                            let w = Int(self.width.rounded()), was = v.bounds.height > 1 ? v.bounds.height : self.high(self.width)
                            let next = LiveHeight.next(CGFloat(h), box: was, &self.measure, width: self.width)
                            self.highs[w] = next
                            Self.knownHighs["\(self.url.absoluteString)|\(w)"] = next
                            // Once clicked it takes the wheel only while something in it scrolls: at its full height it held the whole chat still.
                            web.evaluateJavaScript(LiveHeight.scrolls, in: nil, in: Self.world) { r in
                                MainActor.assumeIsolated { if case .success(let v) = r { web.wheelWhenFocused = (v as? NSNumber)?.boolValue ?? true } }
                            }
                            let moved = abs(next - was) > 1
                            if moved { self.grow(v) }
                            if self.measure.doubt || moved && self.measure.soon < 8 {
                                if !self.measure.doubt { self.measure.soon += 1 }
                                self.lookHowTall(now, [first + 0.12] + at.dropFirst(), since: first)
                                return
                            }
                        }
                        self.lookHowTall(now, Array(at.dropFirst()), since: first)
                    }
                }
            }
        }
    }

    /// One more look a moment after the last of several clicks or steps, not one for each.
    private func lookSoon(_ after: Double) {
        lookNo += 1
        let n = lookNo
        DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in
            MainActor.assumeIsolated { if let self, self.lookNo == n { self.lookHowTall(self.looks, [0.05]) } }
        }
    }

    // MARK: where it sits

    /// Sits in a view: the page's place in the chat, or a window of its own. The same web view, moved.
    func sit(in v: NSView, _ seat: Seat, width: CGFloat) {
        let moved = holder !== v || self.seat != seat
        holder = v
        self.seat = seat
        // Another width is another page: what it asked for at the last one says nothing about how it grows.
        if arrived, self.width != width { (measure.box, measure.soon, measure.doubt) = (0, 0, false); lookSoon(0.3) }
        // Back in view: the looks that fell due meanwhile weren't taken.
        if arrived, awaySince != nil { lookHowTall(looks) }
        self.width = width
        awaySince = nil
        leaving = false
        renew()
        if trouble == .stopped { watch() }
        guard web != nil else { make(); return }
        capture(rests: false)
        if moved || web?.superview !== v { settle() }
    }

    /// The view that showed it is gone, or it is out of sight.
    func leave(_ v: NSView) {
        guard holder === v, awaySince == nil else { return }
        awaySince = ProcessInfo.processInfo.systemUptime
        capture(rests: true)
        LivePages.shared.sweepSoon()
    }

    /// Out of sight its camera and microphone are off, and on again once the page is back: nothing films or listens for a page nobody sees.
    private func capture(rests: Bool) {
        guard let web else { return }
        let to: WKMediaCaptureState = rests ? .muted : .active
        if (rests ? web.cameraCaptureState == .active : cameraRests) { cameraRests = rests; web.setCameraCaptureState(to, completionHandler: nil) }
        if (rests ? web.microphoneCaptureState == .active : micRests) { micRests = rests; web.setMicrophoneCaptureState(to, completionHandler: nil) }
    }

    /// The page asks for the camera or the microphone (PageCamera.swift).
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) {
        decisionHandler(PageCamera.answer(origin, frame, touched: touched))
    }

    /// Out of the view that is going away.
    func stand(up v: NSView) {
        guard holder === v else { return }
        leave(v)
        holder = nil
        if web?.superview === v { web?.removeFromSuperview() }
        // Its chat was closed or deleted: nothing is left on the screen to stop the sound with. A moment later, for a page
        // that only moves (into a window, back into its reply) sits again at once.
        guard playing else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in MainActor.assumeIsolated { if let self, self.holder == nil { self.web?.pauseAllMediaPlayback {} } } }
    }

    /// Out of its own window: the chat gets it back when it next shows its place, else it goes in a while.
    func comeBack(from v: NSView) {
        stand(up: v)
        seat = .reply
    }

    /// How tall what is in it is, for the window it has just been given.
    func needs(_ then: @escaping @MainActor (CGFloat) -> Void) {
        web?.evaluateJavaScript("window.ccPage ? ccPage.needs() : 0", in: nil, in: Self.world) { r in
            MainActor.assumeIsolated { if case .success(let h) = r, let h = (h as? NSNumber)?.doubleValue, h > 0 { then(CGFloat(h)) } }
        }
    }

    private func settle() {
        guard let web, let v = holder else { return }
        if web.superview !== v { v.addSubview(web, positioned: .below, relativeTo: v.subviews.first) }
        web.inReply = seat == .reply
        web.allowsMagnification = seat == .window || kind != .page
        if seat == .window { web.pageZoom = 1 }
        say("ccPage.be(\(seat == .window), \(Self.dark(v)), \(loose))")
        v.needsLayout = true
    }

    /// Its web view's place in the view that holds it: in a reply as tall as the page asks, whatever part of it shows.
    func lay(in v: NSView) {
        guard let web, web.superview === v else { return }
        if seat == .window || kind != .page { if web.frame != v.bounds { web.frame = v.bounds }; return }
        if abs(web.frame.width - v.bounds.width) > 0.5 { fit(v.bounds.width) }
        let f = CGRect(x: 0, y: 0, width: v.bounds.width, height: max(1, given))
        if web.frame != f { web.frame = f }
        // Only what is in view is drawn of a very tall page (118 MB for 8,000 points, 48 this way).
        let part = given > FileFold.at + FileFold.spare
        if web.responds(to: NSSelectorFromString("_setClipsToVisibleRect:")), (web.value(forKey: "clipsToVisibleRect") as? Bool) != part {
            web.setValue(part, forKey: "clipsToVisibleRect")
        }
    }

    private func fit(_ width: CGFloat) {
        let z = needs.map { min(1, max(0.6, width / $0)) } ?? 1
        if let web, abs(web.pageZoom - z) > 0.001 { web.pageZoom = z }
    }

    static func dark(_ v: NSView?) -> Bool { (v?.effectiveAppearance ?? NSApp.effectiveAppearance).bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

    /// Light or dark changed: the page's ground is looked at again, and its old picture is of no use.
    func appearanceChanged() {
        // Also said when its view comes into a window, with nothing changed.
        if let s = still, s.dark != Self.dark(holder) { still = nil }
        settle()
    }

    // MARK: its web view

    /// Whether the page has a dark look is read from the file, away from the main thread; then it is made.
    private func make() {
        guard web == nil, !making else { return }
        making = true
        let u = url, file = kind != .remote
        Task { [weak self] in
            let handlesDark = await Task.detached(priority: .userInitiated) { !file || ArtifactWeb.handlesDark(u) }.value
            guard let self else { return }
            self.making = false
            // Scrolled past, or another chat was opened meanwhile.
            guard self.web == nil, self.awaySince == nil, let v = self.holder, v.window != nil else { return }
            self.build(handlesDark, in: v)
        }
    }

    private func build(_ handlesDark: Bool, in v: NSView) {
        let c = WKWebViewConfiguration(), u = c.userContentController
        PageCamera.prepare(c)
        if kind != .remote { c.mediaTypesRequiringUserActionForPlayback = .all }
        if kind == .page {
            u.addUserScript(WKUserScript(source: PageScript.text(dark: Self.dark(v), free: seat == .window), injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Self.world))
            u.add(WeakScriptHandler(self), contentWorld: Self.world, name: "ccPage")
        }
        if kind != .remote {
            // Text marked in the page gets the transcript's popup: Add to chat, Add to side chat (SelectionPopup).
            u.addUserScript(WKUserScript(source: ArtifactWeb.selectionScript, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
            u.add(WeakScriptHandler(marks), name: "ccSel")
        }
        given = kind == .page ? (asked[Int(width.rounded())] ?? FileSizes.shared.height(url.path, stamp, width: width) ?? PageScript.window) : v.bounds.height
        let w = PageWKWebView(frame: CGRect(x: 0, y: 0, width: max(1, v.bounds.width), height: max(1, given)), configuration: c)
        w.setValue(false, forKey: "drawsBackground")
        // A page made only for light stays light: its form controls and scroll bars too.
        if !handlesDark { w.appearance = NSAppearance(named: .aqua) }
        w.wheelWhenFocused = kind == .remote
        // Pictures and checks run from a shell: their window may be covered, and WebKit empties what isn't seen.
        if Lifecycle.developerRun, w.responds(to: NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")) { w.setValue(false, forKey: "windowOcclusionDetectionEnabled") }
        w.navigationDelegate = self
        w.uiDelegate = self
        w.used = { [weak self] in
            guard let self else { return }
            (self.touched, self.usedAt) = (true, ProcessInfo.processInfo.systemUptime)
            (self.measure.box, self.measure.soon, self.measure.doubt) = (0, 0, false)
            self.lookSoon(0.5)
        }
        if ownMenu { w.extraMenu = { [weak self] in self.map { p in FileActions(ref: p.ref, place: p.place, spot: ScreenSpot(p.holder), floats: p.seat == .window) { p.reload() }.menuItems } ?? [] } }
        web = w
        shown = kind == .remote
        w.alphaValue = shown ? 1 : 0
        (climb, fits, loose, heardFirst) = (PageClimb(), 0, false, 0)
        settle()
        load()
    }

    private func load() {
        guard let web else { return }
        if kind == .remote {
            web.load(URLRequest(url: url, cachePolicy: ref.isPage ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy, timeoutInterval: 60))
            looks += 1
            let now = looks
            DispatchQueue.main.asyncAfter(deadline: .now() + PageTrouble.patience) { [weak self] in
                MainActor.assumeIsolated { if let self, self.looks == now, self.web != nil, !self.arrived, self.trouble == nil { self.trouble = .slow } }
            }
        } else { web.loadFileURL(url, allowingReadAccessTo: ArtifactWeb.room(url)) }
    }

    // MARK: an address that shows nothing

    /// Said after this turn of the run loop: it can come while the chat is being laid out.
    private func say(_ t: PageTrouble?, arrived came: Bool) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.trouble != t { self.trouble = t }
                if self.arrived != came { self.arrived = came }
                // On the ground the page itself asks for, as in a browser. The app painted white behind it, and a page made for light and
                // dark had white words on that in dark mode (26 Dec 2026).
                if self.ref.isPage { self.web?.setValue(came, forKey: "drawsBackground") }
                if came { self.askedAt = nil }
                if t == .stopped { self.watch() }
            }
        }
    }

    /// A server that had stopped: the page opens by itself once it answers again. Asked only while the page is in view.
    private func watch() {
        guard !watching, let port = PageTrouble.port(url) else { return }
        watching = true
        DispatchQueue.main.asyncAfter(deadline: .now() + PageTrouble.again) { [weak self] in
            Task { @MainActor in
                let up = await Task.detached(priority: .utility) { PageShots.answers(port) }.value
                guard let self else { return }
                self.watching = false
                guard self.trouble == .stopped, self.web != nil, self.awaySince == nil else { return }
                if up { self.load() } else { self.watch() }
            }
        }
    }

    /// The page has come and there is nothing on it: said under it, and taken back when something comes.
    private func lookForNothing(_ now: Int, _ after: Double) {
        guard ref.isPage else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.looks == now, self.awaySince == nil, let web = self.web, self.trouble == nil || self.trouble == .empty else { return }
                web.evaluateJavaScript(PageTrouble.nothing, in: nil, in: Self.world) { [weak self] r in
                    MainActor.assumeIsolated {
                        guard let self, self.looks == now, case .success(let v) = r else { return }
                        let bare = (v as? NSNumber)?.boolValue ?? false
                        // Twice in a row: a page that fills itself in has had its time.
                        if !bare { if self.trouble == .empty { self.trouble = nil }; return }
                        if after > PageTrouble.first { self.trouble = .empty }
                        self.lookForNothing(now, PageTrouble.again)
                    }
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { if kind == .remote { say(nil, arrived: true) } }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError e: Error) { failed(e) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError e: Error) { if !arrived { failed(e) } }
    private func failed(_ e: Error) {
        guard kind == .remote, let t = PageTrouble.of(e as NSError, url) else { return }
        looks += 1
        say(t, arrived: false)
    }

    /// Loaded again, from the file as it is now.
    func reload() {
        if kind != .remote { stamp = FileStamp.of(url) }
        (asked, needs, climb, fits, loose, still, heardFirst) = ([:], nil, PageClimb(), 0, false, nil, 0)
        web?.pageZoom = 1
        if kind == .remote { say(nil, arrived: false); measure = LiveHeight.Look() }
        load()
        // Not at once: this can come while the chat is being laid out.
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.version += 1 } }
    }

    /// The file changed while the page stands in the chat: loaded again, unless you are using it.
    func renewUnlessUsed() { if web != nil, !touched, !playing { renew() } }

    /// The agent wrote the file again since it was loaded.
    private func renew() {
        guard kind != .remote, let now = FileStamp.of(url) else { return }
        guard let was = stamp else { stamp = now; return }
        if !now.matches(was) { reload() }
    }

    /// Lets the web view go and keeps a picture of it.
    func letGo() {
        guard let v = web, !leaving, awaySince != nil, seat == .reply else { return }
        // Its chat is closed: WebKit draws nothing outside a window, so the picture from when it was in view stays.
        guard kind == .page, v.window != nil else { drop(); return }
        leaving = true
        takePicture { [weak self] in if let self, self.leaving, self.web === v { self.drop() } }
        // A page that no longer answers.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in MainActor.assumeIsolated { if let self, self.leaving, self.web === v { self.drop() } } }
    }

    /// A page that has settled leaves its picture for the next time its chat is opened, once.
    private func pictureSoon() {
        guard !pictureWaits, still == nil || stillOld else { return }
        pictureWaits = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pictureWaits = false
                if self.still == nil || self.stillOld, self.shown, self.awaySince == nil, self.seat == .reply { self.takePicture {} }
            }
        }
    }

    /// What the page shows, as a small file: as much of it as a reply shows (cut shorter, a tall page's lower part was empty until
    /// it had loaded again).
    private func takePicture(_ then: @escaping @MainActor () -> Void) {
        guard let v = web, v.window != nil else { then(); return }
        let c = WKSnapshotConfiguration(), dark = Self.dark(holder ?? v)
        c.rect = CGRect(x: 0, y: 0, width: v.frame.width, height: min(v.frame.height, FileFold.page + FileFold.spare))
        let size = c.rect.size
        v.takeSnapshot(with: c) { [weak self] img, _ in
            MainActor.assumeIsolated {
                then()
                guard let cg = img?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
                Task { [weak self] in
                    let d = await Task.detached(priority: .utility) { NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) }.value
                    if let d, let self { self.still = Still(image: d, size: size, dark: dark); self.stillOld = false }
                }
            }
        }
    }

    func drop() {
        leaving = false
        guard let v = web else { return }
        web = nil
        shown = false
        (touched, playing, cameraRests, micRests) = (false, false, false, false)
        looks += 1
        if kind == .remote { say(nil, arrived: false) }
        v.stopLoading()
        if v.cameraCaptureState != .none { v.setCameraCaptureState(.none, completionHandler: nil) }
        if v.microphoneCaptureState != .none { v.setMicrophoneCaptureState(.none, completionHandler: nil) }
        v.navigationDelegate = nil
        v.uiDelegate = nil
        v.configuration.userContentController.removeAllScriptMessageHandlers()
        v.removeFromSuperview()
    }

    private func say(_ js: String) {
        guard kind == .page else { return }
        web?.evaluateJavaScript("window.ccPage && (" + js + ")", in: nil, in: Self.world, completionHandler: nil)
    }

    // MARK: what the page says

    func userContentController(_ ucc: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let d = m.body as? [String: Any], let web, m.webView === web else { return }
        switch d["t"] as? String {
        case "size": sized(d)
        case "reach": web.owner.up = d["up"] as? Bool ?? false; web.owner.down = d["down"] as? Bool ?? false
        case "play": playing = d["on"] as? Bool ?? false
        default: break
        }
    }

    private func sized(_ d: [String: Any]) {
        func n(_ k: String) -> CGFloat { CGFloat((d[k] as? NSNumber)?.doubleValue ?? 0) }
        guard seat == .reply, let web, let v = holder, n("w") > 0 else { return }
        let z = web.pageZoom
        // For the width it has now; a word about the width before is late.
        guard abs(n("w") * z - web.frame.width) < 3 else { return }
        ground(d["clear"] as? Bool ?? true)
        // Wider than the text: drawn smaller, so it is all there. Twice at most (its width may follow the window's).
        if n("sw") > n("w") + 8, fits < 2 {
            fits += 1
            needs = n("sw")
            fit(web.frame.width)
            if abs(web.pageZoom - z) > 0.001 { return }
        }
        var tall = ceil(n("h") * z)
        guard tall > 0 else { return }
        reveal()
        // Loaded again, a page may be short until its script has filled it in: it keeps the height it had for a moment,
        // else the chat would go up and down each time you come by.
        let clock = ProcessInfo.processInfo.systemUptime
        if heardFirst == 0 { heardFirst = clock }
        if let had = asked[Int(width.rounded())] ?? FileSizes.shared.exact(url.path, stamp, width: width), tall < had - 1, clock - heardFirst < Self.filling {
            if !filling {
                filling = true
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.filling) { [weak self] in MainActor.assumeIsolated { self?.filling = false; self?.say("ccPage.again()") } }
            }
            return
        }
        switch climb.asks(tall, has: given, seen: n("v") * z, at: ProcessInfo.processInfo.systemUptime) {
        case .give: break
        case .wait:
            // Asked again when the wait is over.
            DispatchQueue.main.asyncAfter(deadline: .now() + PageClimb.pause) { [weak self] in MainActor.assumeIsolated { self?.say("ccPage.again()") } }
            return
        case .never:
            // It scrolls inside, at the height it first asked for.
            tall = max(climb.first, 300)
            if !loose { loose = true; say("ccPage.be(false, \(Self.dark(v)), true)") }
        }
        let w = Int(width.rounded())
        guard asked[w] != tall || given != tall else { pictureSoon(); return }
        stillOld = true
        pictureSoon()
        asked[w] = tall
        given = tall
        FileSizes.shared.note(url.path, stamp, width: width, height: tall)
        v.needsLayout = true
        grow(v)
    }

    /// Has the reply give it its new height. The chat is laid out and put back in the same turn, so what is being read
    /// doesn't move; when you have just clicked in the page (a list that opens), the page itself stays where it is.
    private func grow(_ v: NSView) {
        if ProcessInfo.processInfo.systemUptime - usedAt < 2 { HoldTop.run(ScreenSpot(v)) { version += 1 }; return }
        if let f = ScrollFollow.current, let sv = v.enclosingScrollView, f.transcriptScrollView() === sv { f.keepPlace { version += 1 } } else { version += 1 }
    }
    private var usedAt = -10.0

    /// See-through on the chat's page, or on white with round corners where the page is made for light only.
    private func ground(_ see: Bool) {
        web?.setValue(!see, forKey: "drawsBackground")
        guard clear != see else { return }
        clear = see
        (holder as? PageHost)?.corners()
    }

    private func reveal() {
        guard !shown, let web else { return }
        shown = true
        NSAnimationContext.runAnimationGroup { $0.duration = 0.12; web.animator().alphaValue = 1 }
        // The picture under it goes once the page itself has been drawn.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in MainActor.assumeIsolated { (self?.holder as? PageHost)?.showStill(nil) } }
    }

    // MARK: going somewhere

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard kind != .remote, action.navigationType == .linkActivated, let u = action.request.url else { decisionHandler(.allow); return }
        // A place in the page itself: the chat scrolls there, the page has nothing to scroll.
        if let id = u.fragment, u.isFileURL, u.path == url.path {
            decisionHandler(seat == .window ? .allow : .cancel)
            if seat == .reply { go(to: id) }
            return
        }
        // Links open in the browser, not in the chat.
        Browsers.open(u)
        decisionHandler(.cancel)
    }

    private func go(to id: String) {
        let name = JSONText.encode([id]).dropFirst().dropLast()
        web?.evaluateJavaScript("window.ccPage ? ccPage.at(\(name)) : -1", in: nil, in: Self.world) { [weak self] r in
            MainActor.assumeIsolated {
                guard let self, let web = self.web, let v = self.holder, let clip = v.enclosingScrollView?.contentView, let doc = clip.documentView,
                      case .success(let y) = r, let y = (y as? NSNumber)?.doubleValue, y >= 0 else { return }
                ScrollFollow.current?.userScrolledUp()
                let at = v.convert(NSPoint(x: 0, y: y * web.pageZoom), to: doc).y - SessionHeader.height
                clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: at), size: clip.bounds.size)).origin)
                v.enclosingScrollView?.reflectScrolledClipView(clip)
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // A page that says nothing about its height (a video, a plain picture) shows as it is.
        if kind != .page { reveal(); if kind == .remote { lookForNothing(looks, PageTrouble.first); (measure.box, measure.soon, measure.doubt) = (0, 0, false); lookHowTall(looks) }; return }
        // The script it starts with was written when its web view was made. Loaded again after it moved (into a window of its
        // own, back into the chat, light to dark) it began as it was then: it couldn't be scrolled, or never told its height.
        if holder != nil { settle() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in MainActor.assumeIsolated { self?.reveal() } }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        drop()
        restarts += 1
        if restarts < 4, awaySince == nil { make() } else if kind == .remote { say(.other("It closed itself several times."), arrived: false) }
    }
}

// MARK: - All of them

@MainActor
final class LivePages {
    static let shared = LivePages()
    /// Out of sight this long, a page's web view goes; one you worked in stays longer.
    nonisolated static let rest = 10.0, restTouched = 300.0
    /// At most this many out of sight at once, however lately they went.
    nonisolated static let spare = 3
    nonisolated static let stills = 24

    private var all: [FilePlace: LivePage] = [:]
    private var sweeping = false

    /// The page at a place: the same one for as long as anything of it is kept.
    func page(_ place: FilePlace, _ ref: ArtifactRef, _ url: URL, _ kind: LivePage.Kind = .page) -> LivePage {
        if let p = all[place], p.url == url, p.kind == kind { return p }
        let p = LivePage(place, ref, url, kind)
        all[place] = p
        return p
    }

    func known(_ place: FilePlace) -> LivePage? { all[place] }
    var everyone: [LivePage] { Array(all.values) }
    var live: Int { all.values.filter { $0.web != nil }.count }

    /// Which of the pages out of sight go now: (since when, touched, plays sound), as positions in the list.
    nonisolated static func goes(_ away: [(since: Double, touched: Bool, playing: Bool)], now: Double) -> [Int] {
        var out = Set(away.indices.filter { !away[$0].playing && now - away[$0].since >= (away[$0].touched ? restTouched : rest) })
        let left = away.indices.filter { !out.contains($0) && !away[$0].playing && !away[$0].touched }.sorted { away[$0].since > away[$1].since }
        out.formUnion(left.dropFirst(spare))
        return out.sorted()
    }

    /// Looks a moment from now, and again only while a page out of sight still has its web view.
    func sweepSoon() {
        guard !sweeping else { return }
        sweeping = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in MainActor.assumeIsolated { self?.sweep() } }
    }

    func sweep(now: Double = ProcessInfo.processInfo.systemUptime) {
        sweeping = false
        let away = all.values.filter { $0.web != nil && $0.awaySince != nil && $0.seat == .reply }
        // Sound keeps a page only while it stands somewhere (scrolled past), not once its chat is closed.
        let go = Self.goes(away.map { ($0.awaySince ?? now, $0.touched, $0.playing && $0.holder != nil) }, now: now)
        for i in go { away[i].letGo() }
        if go.count < away.count { sweepSoon() }
        // What is left of a page nobody shows is a few hundred bytes and its picture: the oldest go.
        let idle = all.filter { $0.value.web == nil && $0.value.holder == nil && $0.value.seat == .reply }
        if idle.count > Self.stills {
            for (k, _) in idle.sorted(by: { ($0.value.awaySince ?? 0) > ($1.value.awaySince ?? 0) }).dropFirst(Self.stills) { all[k] = nil }
        }
    }
}

// MARK: - Its place in the chat

/// The page's place in a reply: holds its web view while it is near the screen, its picture until then.
final class PageHost: NSView {
    weak var page: LivePage?
    /// The text's width, as the chat has it.
    var width: CGFloat = 0
    /// In a reply, or filling the side panel, where the page scrolls itself.
    var seat = LivePage.Seat.reply
    private var eyes: [NSObjectProtocol] = []
    private var near = false, waiting = false
    private let picture = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = true
        picture.contentsGravity = .resize
        picture.isHidden = true
        layer?.addSublayer(picture)
    }
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        eyes.forEach { NotificationCenter.default.removeObserver($0) }
        eyes = []
        guard window != nil else { near = false; page?.stand(up: self); return }
        corners()
        if let clip = enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            for (name, v) in [(NSView.boundsDidChangeNotification, clip as NSView), (NSView.frameDidChangeNotification, clip.documentView ?? clip)] {
                v.postsFrameChangedNotifications = true
                eyes.append(NotificationCenter.default.addObserver(forName: name, object: v, queue: nil) { [weak self] _ in MainActor.assumeIsolated { self?.look() } })
            }
        }
        look()
    }

    deinit { eyes.forEach { NotificationCenter.default.removeObserver($0) } }

    /// Within a window's height of what is in view.
    private var isNear: Bool {
        guard window != nil else { return false }
        guard let clip = enclosingScrollView?.contentView else { return true }
        let seen = clip.convert(clip.bounds, to: self)
        return bounds.insetBy(dx: 0, dy: -seen.height).intersects(seen)
    }

    /// Something moved: the page is made a moment after it came near, so a flick through a long chat makes none.
    func look() {
        let now = isNear
        guard now != near || now && !waiting && page?.holder !== self else { return }
        near = now
        guard now else { page?.leave(self); return }
        if page?.web != nil, page?.seat == seat { page?.sit(in: self, seat, width: width); return }
        showStill(page?.still)
        waiting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.waiting = false
                guard self.near, self.isNear, let p = self.page, p.seat == self.seat || p.holder == nil else { return }
                p.sit(in: self, self.seat, width: self.width)
            }
        }
    }

    override func layout() {
        super.layout()
        page?.lay(in: self)
        look()
    }

    func set(_ p: LivePage, _ w: CGFloat) {
        if page !== p { page?.stand(up: self); page = p; near = false; look() }
        guard w != width else { return }
        width = w
        // Another width is another height: asked again once the web view has it.
        if p.holder === self, near { p.sit(in: self, seat, width: w) }
        needsLayout = true
    }

    /// A page on a ground of its own ends in round corners.
    func corners() {
        layer?.cornerRadius = page?.clear == false ? 10 : 0
        layer?.cornerCurve = .continuous
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        page?.appearanceChanged()
    }

    func showStill(_ s: LivePage.Still?) {
        guard let s, s.dark == LivePage.dark(self) else { picture.isHidden = true; picture.contents = nil; return }
        let data = s.image, size = s.size
        Task { [weak self] in
            let img = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) }
            }.value
            guard let self, let img, self.page?.web == nil || self.page?.web?.alphaValue == 0 else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            self.picture.contents = img
            self.picture.frame = CGRect(x: 0, y: 0, width: self.bounds.width, height: size.height * self.bounds.width / max(1, size.width))
            self.picture.isHidden = false
            CATransaction.commit()
        }
    }
}

struct PageBox: NSViewRepresentable {
    let page: LivePage
    let width: CGFloat
    var seat = LivePage.Seat.reply
    func makeNSView(context: Context) -> PageHost { let v = PageHost(); v.width = width; v.page = page; v.seat = seat; return v }
    func updateNSView(_ v: PageHost, context: Context) { v.set(page, width) }
    static func dismantleNSView(_ v: PageHost, coordinator: ()) { v.page?.stand(up: v) }
}
