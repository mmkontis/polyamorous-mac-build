import SwiftUI

// How tall a page from a server on this Mac stands in a reply. It was in a box of 100 by 62 whatever was on it: a small tool
// stood over an empty half, a long page scrolled inside after a click (Minas, 26 Dec 2026: "in line and full"). Now it is as
// tall as what is on it, like an HTML file. A page that draws in its window (a game, a viewer, an app) gets a window.
// Unlike a file's (PageScript), its styles are never touched: it is only measured.
enum LiveHeight {
    /// The window of a page that fills it, at most: the same a file's page thinks it has.
    nonisolated static let window: CGFloat = PageScript.window
    nonisolated static let least: CGFloat = 96, most: CGFloat = 2400
    /// The line that says why there is no page.
    nonisolated static let word: CGFloat = 132
    /// When a page that has come is measured, in seconds: it fills itself in.
    nonisolated static let looks = [0.15, 0.6, 1.5, 3.5, 8]

    nonisolated static func window(_ width: CGFloat) -> CGFloat { width > 0 ? min(window, (width * 0.75).rounded()) : window }

    /// What the measures of one page have said: the height it stood at, what it asked for there, and how often it only grew with its
    /// window. `soon`: looks taken at once because the last one changed the height, so that it comes to rest in a moment.
    struct Look { var box: CGFloat = 0, asks: CGFloat = 0, grew = 0, soon = 0, doubt = false, sure = false, holds: [Int: CGFloat] = [:] }

    /// What a measure means, for a page that stands `box` high. One that asks for more because it got more (a first screen of
    /// 100vh over a long page) follows its window: it gets one, and scrolls in it after a click. One that asks for more because
    /// more is on it (a list you add to) gets it, however often.
    nonisolated static func next(_ asks: CGFloat, box: CGFloat, _ l: inout Look, width: CGFloat) -> CGFloat {
        guard asks > 0 else { return window(width) }
        if l.doubt {
            // Looked at again at the same height, and no more is on it: it was the height that made it ask.
            l.doubt = false
            if asks <= l.asks + 1 { l.grew += l.sure ? 3 : 1 }
        } else if l.box > 0, box > l.box + 1, asks > l.asks + 1 {
            let more = asks - l.asks, got = box - l.box
            // One that asks for half of what it got, or less, comes to rest by itself (a first screen of 50vh).
            if more > got * 0.6 { (l.box, l.asks, l.doubt, l.sure) = (box, asks, true, abs(more - got) < 3); return box }
        }
        // It asked for this height when it had less, and now that it has it asks for what it had: it needs it (a least height, room at its foot).
        if l.box > 0, box > l.box + 1, abs(l.asks.rounded(.up) - box) < 2, asks <= l.box + 2 { l.holds[Int(width.rounded())] = box }
        (l.box, l.asks) = (box, asks)
        let least = max(least, l.holds[Int(width.rounded())] ?? 0)
        if l.grew > 1, box >= most, asks > most + 1 { l.grew = 3 }
        if l.grew > 2 { return window(width) }
        // A little less isn't worth a move of the text under it, and a page whose edge is counted a hair short would go to and fro.
        if asks < box, box - asks < 24 { return min(most, max(least, box)) }
        return min(most, max(least, asks.rounded(.up)))
    }

    /// Whether anything in the page scrolls at the height it has.
    nonisolated static let scrolls = #"""
    (function () {
      var D = document, H = D.documentElement, B = D.body;
      if (!B || Math.max(H.scrollHeight, B.scrollHeight) > window.innerHeight + 1 || D.querySelector('canvas,iframe,embed,object')) return true;
      var all = B.getElementsByTagName('*'), n = Math.min(all.length, 4000);
      for (var i = 0; i < n; i++) if (all[i].scrollHeight > all[i].clientHeight + 1 && /auto|scroll/.test(getComputedStyle(all[i]).overflowY)) return true;
      return false;
    })()
    """#

    /// How far down the page draws; 0 when it draws in its window.
    nonisolated static let script = #"""
    (function () {
      var D = document, H = D.documentElement, B = D.body;
      if (!B) return 0;
      // Against the first window, not the one it has now: as tall as its words, a page's own list or picture filled it and
      // the height went to and fro.
      var V = window.innerHeight, W = window.innerWidth, F = Math.max(V, Math.min(600, W * 0.75)), b = getComputedStyle(B), y0 = window.scrollY;
      if (/hidden|clip/.test(getComputedStyle(H).overflowY) || /hidden|clip/.test(b.overflowY)) return 0;
      var big = D.querySelectorAll('canvas,video,iframe,embed,object');
      for (var i = 0; i < big.length; i++) { var q = big[i].getBoundingClientRect(); if (q.height > F * 0.8 && q.width > W * 0.6) return 0; }
      var all = B.getElementsByTagName('*'), n = Math.min(all.length, 4000), low = 0, last = null, inside = null, screen = null;
      function words(e) { for (var c = e.firstChild; c; c = c.nextSibling) if (c.nodeType === 3 && c.nodeValue.trim()) return true; return false; }
      for (var k = 0; k < n; k++) {
        var e = all[k];
        // In a list that scrolls or is cut: only its own edge counts, not the rows below it.
        if (inside && inside.contains(e)) continue;
        inside = null;
        var r = e.getBoundingClientRect();
        if (r.width < 1 || r.height < 1) continue;
        var s = getComputedStyle(e);
        if (s.visibility === 'hidden') continue;
        // A list as tall as the window that scrolls by itself: an app.
        if ((r.height > F * 0.6 || V < Math.min(600, W * 0.75) - 1 && Math.abs(r.bottom + y0 - V) < 2) && /auto|scroll/.test(s.overflowY) && e.scrollHeight > e.clientHeight + 1) return 0;
        if (s.position === 'fixed') {
          // Not a ground under the page, a place for notices or a drawer that is shut.
          if (r.height > F * 0.8 && r.width > W * 0.6 && r.left < W && r.right > 0 && s.pointerEvents !== 'none' && s.opacity !== '0' && !(parseInt(s.zIndex) < 0)) return 0;
          inside = e; continue;
        }
        // Two screens of 100vh under each other: they would grow with every point.
        if (Math.abs(r.height - V) < 1) { if (screen === null) screen = r.top; else if (Math.abs(r.top - screen) > V - 2) return 0; }
        var cut = s.overflowY !== 'visible' && e.scrollHeight > e.clientHeight + 1;
        if (cut) inside = e;
        // Its colour or line, unless it is only as tall as the window it was given.
        var there = cut || /^(img|svg|input|button|select|textarea|audio|video|canvas|hr|iframe|embed|object)$/i.test(e.tagName) || e.shadowRoot || words(e)
          || (r.height < Math.min(F * 0.8, V - 2) && (s.backgroundImage !== 'none' || !/^(transparent|rgba\(.*, 0\))$/.test(s.backgroundColor) || parseFloat(s.borderBottomWidth) > 0));
        if (there && r.bottom + y0 > low) { low = r.bottom + y0; last = e; }
      }
      var long = Math.max(H.scrollHeight, B.scrollHeight);
      if (long > V + 1) return Math.ceil(long);
      if (!last) return 0;
      // The room the page itself leaves under the last thing on it.
      var room = 0;
      for (var a = last; a && a !== H; a = a.parentElement) { var t = getComputedStyle(a); room += (a === last ? 0 : parseFloat(t.paddingBottom) + parseFloat(t.borderBottomWidth)) + Math.max(0, parseFloat(t.marginBottom) || 0); }
      // All of it fits, so it needs no more than it has.
      return Math.min(Math.ceil(V), Math.ceil(low + Math.max(16, Math.min(160, room || 0))));
    })()
    """#
}

/// A server's page in a reply.
struct LiveInReply: View {
    @ObservedObject var page: LivePage
    let width: CGFloat
    var body: some View {
        AddressPage(page: page, width: width).frame(maxWidth: .infinity).frame(height: page.high(width)).pictureEdge()
    }
}
