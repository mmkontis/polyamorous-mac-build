import AppKit

// A tab Safari isn't drawing: behind another tab of the agents' window, or in a window on a Space nobody looks at. There is no picture
// of it anywhere, but the page still knows where each of its words and boxes stands, in which size and color. That is asked for once
// after every step, and the page is drawn from it here. Its pictures stay gray, and what is typed into a password or card field is never read.

struct ScreenWords: @unchecked Sendable {
    struct Box: @unchecked Sendable {
        enum Kind: Sendable { case box, picture, words }
        var kind: Kind, frame: CGRect, color: CGColor?, edge: CGColor?
        var round: CGFloat = 0
        var text = "", size: CGFloat = 0, weight: CGFloat = 400
    }
    var size: CGSize
    var paper: CGColor
    var boxes: [Box] = []
    /// The middle of what the agent pressed last, when it is still there.
    var press: CGPoint?
    /// Its tab is the one its window shows.
    var front = false
    /// Where it stands in Safari.
    var window = 0, tab = 0
    /// The address of the tab that supplied the picture, even when the tool only named a window and tab.
    var url = ""

    // MARK: asking

    /// Which tab: the one with its address, wherever it stands now (tabs of other chats come and go before it). When that one went on by
    /// itself, or two have it, what its driver wrote into the page says whose it is: its own number for the tab, which can be another than
    /// its place. Else the only one left on that site, or the one in that place. 0: none of them for sure.
    static let choose = #"""
    const choose = (urls, want, i, id, mark) => {
      const site = u => (String(u || '').match(/^https?:\/\/(?:www\.)?([^\/?#]+)/) || [])[1] || ''
      const all = urls.map((_, n) => n + 1), hit = want ? all.filter(n => urls[n - 1] === want) : []
      if (hit.length === 1) return hit[0]
      let may = hit.length ? hit : want ? all.filter(n => site(urls[n - 1]) === site(want)) : all
      if (id) {
        const free = [], ours = id.slice(0, id.indexOf(':') + 1)
        for (const n of may.includes(i) ? [i].concat(may.filter(n => n !== i)) : may) {
          const m = mark(n)
          if (m.includes(id)) return n
          if (m.some(x => x.startsWith(ours))) continue
          if (!want && n === i) return i
          free.push(n)
        }
        may = free
      }
      return want && may.length === 1 ? may[0] : may.includes(i) ? i : 0
    }
    """#

    /// What the page is asked itself: its size and its paper, where the pressed thing is, and its words and boxes when `whole`.
    static let page = #"""
    function (ref, whole) {
      var W = innerWidth, H = innerHeight, out = [], n = 0, x, known = {}, dot = null
      var css = function (e) { return getComputedStyle(e) }
      var rgb = function (c) {
        if (!c || /^rgb/.test(c)) return c
        if (known[c]) return known[c]
        try { var v = document.createElement('canvas'); v.width = v.height = 1; var g = v.getContext('2d'); g.fillStyle = c; g.fillRect(0, 0, 1, 1); var d = g.getImageData(0, 0, 1, 1).data; return known[c] = 'rgba(' + d[0] + ', ' + d[1] + ', ' + d[2] + ', ' + d[3] / 255 + ')' } catch (e) { return known[c] = 'rgba(128, 128, 128, 0.5)' }
      }
      if (ref) { var e = document.querySelector('[data-mcp-ref="' + ref + '"]'), z = e && e.getBoundingClientRect(); if (z && z.width && z.bottom > 0 && z.top < H && z.right > 0 && z.left < W) dot = [z.left + z.width / 2, z.top + z.height / 2] }
      if (whole && document.body) {
        var seen = function (b) { return b.width >= 2 && b.height >= 2 && b.bottom > 0 && b.top < H && b.right > 0 && b.left < W }
        var there = function (e) { return !e.checkVisibility || e.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true }) }
        var top = function (e, b, c) {
          if (c.pointerEvents === 'none') return true
          // Only what can't be seen through covers it: many pages have an empty sheet over all of it.
          var on = document.elementsFromPoint(Math.min(W - 1, Math.max(0, b.left + Math.min(b.width / 2, 40))), Math.min(H - 1, Math.max(0, b.top + b.height / 2)))
          for (var i = 0; i < on.length; i++) {
            var f = on[i]
            if (f === e || f.contains(e) || e.contains(f)) return true
            var a = css(f).backgroundColor.match(/^rgb\(|, (0\.9\d*|1)\)$/)
            if (a || /^(IMG|VIDEO|CANVAS|IFRAME)$/.test(f.tagName)) return false
          }
          return true
        }
        var say = function (t, b, c, color) { out.push(['t', b.left, b.top, b.width, b.height, rgb(color || c.color), parseFloat(c.fontSize), +c.fontWeight || 400, t.slice(0, 700)]) }
        var walk = document.createTreeWalker(document.body, 5), r = document.createRange()
        while ((x = walk.nextNode()) && out.length < 500 && n++ < 9000) {
          if (x.nodeType === 3) {
            var t = x.data.replace(/\s+/g, ' ').trim(), p = x.parentElement
            if (!t || !p || /^(SCRIPT|STYLE|NOSCRIPT|OPTION|TEXTAREA)$/.test(p.tagName)) continue
            // Words only for a screen reader stand in a box of one point.
            var a = p.getBoundingClientRect(), o = p.parentElement && p.parentElement.getBoundingClientRect()
            if (a.width <= 2 || a.height <= 2 || o && o.width <= 2 && o.height <= 2) continue
            r.selectNodeContents(x)
            var b = r.getBoundingClientRect(); if (!seen(b) || !there(p)) continue
            var c = css(p); if (top(p, b, c)) say(t, b, c)
            continue
          }
          var q = x.getBoundingClientRect(); if (!seen(q) || q.width < 5 || q.height < 5) continue
          var k = css(x), img = /^(IMG|VIDEO|CANVAS|SVG|IFRAME)$/i.test(x.tagName), bg = k.backgroundColor, clear = bg === 'rgba(0, 0, 0, 0)' || bg === 'transparent', line = parseFloat(k.borderTopWidth) > 0 && parseFloat(k.borderBottomWidth) > 0
          if (!img && clear && !line && k.backgroundImage === 'none' && !/^(INPUT|SELECT|TEXTAREA)$/.test(x.tagName)) continue
          if (!there(x)) continue
          // A box to tick is drawn by the browser itself, and none of its colors says so.
          if (x.tagName === 'INPUT' && /^(checkbox|radio)$/.test(x.type) && k.appearance !== 'none') {
            var on = x.checked || x.indeterminate, round = x.type === 'radio', blue = /^rgb/.test(k.accentColor) ? k.accentColor : 'rgb(0, 122, 255)'
            out.push(['b', q.left, q.top, q.width, q.height, on ? blue : 'rgba(128, 128, 128, 0.12)', round ? 999 : 3, on ? '' : 'rgba(128, 128, 128, 0.8)'])
            if (on && round) out.push(['b', q.left + q.width / 3, q.top + q.height / 3, q.width / 3, q.height / 3, 'rgb(255, 255, 255)', 999, ''])
            else if (on) say(x.indeterminate ? '-' : '\u2713', q, k, 'rgb(255, 255, 255)')
            continue
          }
          out.push([img || clear && k.backgroundImage !== 'none' ? 'i' : 'b', q.left, q.top, q.width, q.height, clear ? '' : rgb(bg), k.borderTopLeftRadius.indexOf('%') > 0 ? 999 : parseFloat(k.borderTopLeftRadius) || 0, line ? rgb(k.borderTopColor) : ''])
          if (/^(INPUT|SELECT|TEXTAREA)$/.test(x.tagName) && !/^(password|hidden|checkbox|radio|range|color|file|image)$/.test(x.type) && !/^cc-|password|one-time/.test(x.autocomplete || '')) {
            var v = x.tagName === 'SELECT' ? (x.selectedOptions[0] || {}).text : x.value || x.placeholder, left = parseFloat(k.paddingLeft) || 4, tall = Math.min(q.height, parseFloat(k.fontSize) * 1.5)
            if (v) say(v.replace(/\s+/g, ' '), { left: q.left + left, top: x.tagName === 'TEXTAREA' ? q.top + 4 : q.top + (q.height - tall) / 2, width: Math.max(4, q.width - 2 * left), height: tall }, k, x.value ? '' : 'rgba(128, 128, 128, 0.9)')
          }
        }
      }
      var body = document.body ? css(document.body).backgroundColor : '', html = css(document.documentElement), none = /^(rgba\(0, 0, 0, 0\)|transparent|)$/
      var paper = !none.test(html.backgroundColor) ? html.backgroundColor : !none.test(body) ? body : /dark/.test(html.colorScheme) && matchMedia('(prefers-color-scheme: dark)').matches ? 'rgb(30, 30, 30)' : 'rgb(255, 255, 255)'
      return JSON.stringify({ w: W, h: H, paper: rgb(paper), press: dot, out: out.map(function (o) { return o.map(function (v) { return typeof v === 'number' ? Math.round(v * 10) / 10 : v }) }) })
    }
    """#

    /// All of it, as Safari gets it.
    static let script = choose + "\n" + #"""
    function run(a) {
      const s = Application('Safari'), want = a[2]
      let i = Number(a[1]), w = null, urls = []
      if (Number(a[0])) { w = s.windows.byId(Number(a[0])); urls = w.tabs.url() }
      // Only its address is known: the first window that has it.
      else for (const x of s.windows()) { try { const u = x.tabs.url(), n = u.indexOf(want); if (n >= 0) { w = x; urls = u; i = n + 1; break } } catch (e) {} }
      if (!w) return ''
      const marks = "JSON.stringify(Object.keys(window).filter(function (k) { return k.indexOf('__mcpTab_') === 0 }).map(function (k) { return String(window[k]) }))"
      const mark = n => { try { return JSON.parse(s.doJavaScript(marks, { in: w.tabs[n - 1] }) || '[]') } catch (e) { return [] } }
      i = choose(urls, want, i, Number(a[0]) && Number(a[1]) ? 'w' + a[0] + ':' + a[1] : '', mark)
      if (!i || i > urls.length) return ''
      const page = \#(page)
      const said = s.doJavaScript('(' + page + ')(' + JSON.stringify(a[3] || '') + ', ' + (a[4] === 'whole') + ')', { in: w.tabs[i - 1] })
      return said ? JSON.stringify({ front: w.currentTab.index() === i, window: w.id(), tab: i, url: urls[i - 1], page: JSON.parse(said) }) : ''
    }
    """#

    /// Nil when Safari doesn't answer in time, doesn't let itself be asked, or the tab is gone.
    static func read(_ s: ScreenSeen, whole: Bool = true) async -> ScreenWords? {
        let r = await Shell.run("/usr/bin/osascript", ["-l", "JavaScript", "-e", script, String(s.window), String(s.tab), s.url, s.ref, whole ? "whole" : ""], timeout: 10)
        return JSONText.decode(r.out.trimmed).flatMap(parse)
    }

    static func parse(_ j: JSON) -> ScreenWords? {
        guard let p = j.d("page"), let w = p.n("w"), let h = p.n("h"), w > 50, h > 50 else { return nil }
        var page = ScreenWords(size: CGSize(width: w, height: h), paper: color(p.s("paper")) ?? CGColor(gray: 1, alpha: 1))
        page.front = j.b("front") ?? false
        page.url = j.s("url") ?? ""
        (page.window, page.tab) = (Int(j.n("window") ?? 0), Int(j.n("tab") ?? 0))
        if let c = p["press"] as? [NSNumber], c.count == 2 { page.press = CGPoint(x: c[0].doubleValue, y: c[1].doubleValue) }
        for case let o as [Any] in (p["out"] as? [Any]) ?? [] {
            let n = o.map { ($0 as? NSNumber)?.doubleValue ?? 0 }
            guard o.count >= 8, let kind = o[0] as? String else { continue }
            var b = Box(kind: kind == "t" ? .words : kind == "i" ? .picture : .box, frame: CGRect(x: n[1], y: n[2], width: n[3], height: n[4]), color: color(o[5] as? String), edge: nil)
            if kind == "t" {
                guard o.count >= 9, let t = o[8] as? String else { continue }
                b.size = CGFloat(n[6]); b.weight = CGFloat(n[7]); b.text = t
            } else { b.round = CGFloat(n[6]); b.edge = color(o[7] as? String) }
            page.boxes.append(b)
        }
        return page
    }

    /// "rgb(18, 18, 18)" and "rgba(0, 0, 0, 0.5)"; nil for none and for one nobody could see.
    static func color(_ s: String?) -> CGColor? {
        guard let s, s.hasPrefix("rgb") else { return nil }
        let n = s.split(whereSeparator: { !$0.isNumber && $0 != "." }).compactMap { Double($0) }
        guard n.count >= 3, n.count < 4 || n[3] > 0.01 else { return nil }
        return CGColor(srgbRed: n[0] / 255, green: n[1] / 255, blue: n[2] / 255, alpha: n.count > 3 ? n[3] : 1)
    }

    // MARK: drawing

    /// The page as large as it is needed. Off the main thread.
    func picture(_ pixels: Int) -> CGImage? {
        let k = min(2, CGFloat(pixels) / size.width), w = Int(size.width * k), h = Int(size.height * k)
        guard w > 10, h > 10, let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.setFillColor(paper)
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.translateBy(x: 0, y: CGFloat(h))
        c.scaleBy(x: k, y: -k)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        defer { NSGraphicsContext.restoreGraphicsState() }
        for b in boxes {
            switch b.kind {
            case .words: write(b)
            case .box, .picture:
                let r = min(b.round, b.frame.width / 2, b.frame.height / 2), p = CGPath(roundedRect: b.frame, cornerWidth: r, cornerHeight: r, transform: nil)
                if let f = b.color ?? (b.kind == .picture ? CGColor(gray: 0.5, alpha: 0.22) : nil) { c.addPath(p); c.setFillColor(f); c.fillPath() }
                if let e = b.edge { c.addPath(p); c.setStrokeColor(e); c.setLineWidth(1); c.strokePath() }
            }
        }
        return c.makeImage()
    }

    /// The words in the room they have on the page: as many lines as there, and a little smaller when the Mac's own letters are wider.
    private func write(_ b: Box) {
        guard b.size >= 4, let color = b.color.flatMap(NSColor.init(cgColor:)) else { return }
        let lines = max(1, (b.frame.height / (b.size * 1.45)).rounded()), weight: NSFont.Weight = b.weight >= 700 ? .bold : b.weight >= 600 ? .semibold : b.weight >= 500 ? .medium : .regular
        var font = NSFont.systemFont(ofSize: b.size, weight: weight)
        let wide = (b.text as NSString).size(withAttributes: [.font: font]).width, room = b.frame.width * (lines > 1 ? lines * 0.94 : 1)
        if wide > room, room > 0 { font = .systemFont(ofSize: max(b.size * 0.7, b.size * room / wide), weight: weight) }
        let style = NSMutableParagraphStyle(), line = b.frame.height / lines
        style.lineBreakMode = lines > 1 ? .byWordWrapping : .byClipping
        (style.minimumLineHeight, style.maximumLineHeight) = (line, line)
        // Letters stand in the middle of their line, as in a browser.
        let lift = max(0, (line - (font.ascender - font.descender)) / 2)
        (b.text as NSString).draw(with: CGRect(x: b.frame.minX, y: b.frame.minY, width: b.frame.width + 2, height: b.frame.height + 2), options: [.usesLineFragmentOrigin], attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style, .baselineOffset: lift])
    }
}
