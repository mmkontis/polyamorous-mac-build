import SwiftUI
import AppKit

// A page a server on this Mac gives (<artifact kind="page" url="http://localhost:…"/>) lasts as long as its server, and that one
// stops with the Mac, with an update of the app, with the turn that started it. The page was a white box then, with no word why
// (Minas, 26 Dec 2026: "on artifacts like those, I don't see anything"; 15 of the 24 given in the days before were).

/// Why a page at an address shows nothing.
enum PageTrouble: Equatable {
    /// Nothing listens there any more.
    case stopped
    /// It hasn't answered yet.
    case slow
    /// It came, and there is nothing on it.
    case empty
    case other(String)

    /// Seconds: until a page that doesn't answer is called slow, between two looks at a stopped server, and until a page that has come is looked at.
    static let patience = 6.0, again = 2.0, first = 1.2

    /// nil: nothing went wrong (another load took its place).
    static func of(_ e: NSError, _ url: URL) -> PageTrouble? {
        // Stopped for another load; a download, or a page that went on in between.
        if e.domain == NSURLErrorDomain, e.code == NSURLErrorCancelled { return nil }
        if e.domain == "WebKitErrorDomain", e.code == 102 || e.code == 204 { return nil }
        let gone = [NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost]
        if e.domain == NSURLErrorDomain, gone.contains(e.code), port(url) != nil { return .stopped }
        return .other(e.localizedDescription)
    }

    /// The port of an address on this Mac, nil for any other.
    static func port(_ u: URL) -> Int? {
        guard let h = u.host?.lowercased(), ["localhost", "127.0.0.1", "0.0.0.0", "::1", "[::1]"].contains(h) || h.hasSuffix(".localhost") else { return nil }
        return u.port ?? (u.scheme == "https" ? 443 : 80)
    }

    /// True in a page with no text, no picture, nothing to press and no part that draws itself.
    static let nothing = #"""
    (function () {
      var b = document.body;
      if (!b) return !document.documentElement || !document.documentElement.childElementCount;
      if ((b.innerText || '').trim()) return false;
      if (document.querySelector('img,svg,canvas,video,audio,iframe,embed,object,input,button,select,textarea,frame')) return false;
      var all = b.querySelectorAll('*');
      for (var i = 0; i < all.length && i < 2000; i++) {
        var s = getComputedStyle(all[i]), r = all[i].getBoundingClientRect();
        if (all[i].shadowRoot) return false;
        if (r.width > 1 && r.height > 1 && (s.backgroundImage !== 'none' || !/^(transparent|rgba\(.*, 0\))$/.test(s.backgroundColor))) return false;
      }
      return getComputedStyle(b).backgroundImage === 'none';
    })()
    """#

    /// What the chat is asked for by the button.
    static func ask(_ address: String) -> String {
        "The page \(address) doesn't open any more: its server isn't running. Start it again so that it goes on running after your turn, check that the page answers at that address, and change nothing else. If the page also works as a plain file, give me the file."
    }
}

/// An address in the chat, the side panel or a small window: the page, or the reason why there is none.
struct AddressPage: View {
    @ObservedObject var page: LivePage
    let width: CGFloat
    var seat = LivePage.Seat.reply
    var chat: UUID? = nil

    var body: some View {
        ZStack(alignment: .bottom) {
            // A page that is there brings its own ground (LivePage.say).
            if page.ref.isPage { Theme.soft } else { Color.black }
            PageBox(page: page, width: width, seat: seat)
            if page.ref.isPage || page.trouble != nil { PageTroubleView(page: page, chat: chat) }
        }
    }
}

/// The word over a page that shows nothing. While it only takes a moment, nothing.
struct PageTroubleView: View {
    @ObservedObject var page: LivePage
    var chat: UUID? = nil
    @State private var problem = false
    private var asked: Bool { page.askedAt.map { -$0.timeIntervalSinceNow < 300 } ?? false }

    private var place: String { page.url.host.map { $0 + (page.url.port.map { ":\($0)" } ?? "") } ?? page.url.absoluteString }

    var body: some View {
        switch page.trouble {
        case nil: EmptyView()
        case .empty?:
            HStack(spacing: 2) {
                Text("The page opened, but there is nothing on it.").font(.system(size: 12)).foregroundStyle(Theme.text2)
                WordButton(title: "Reload", strong: true) { page.reload() }
            }
            .padding(.leading, 10).padding(.trailing, 3).frame(height: 30)
            .overPicture(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .padding(.bottom, 12)
        case .stopped?:
            card(asked ? "Asked the chat to start it" : "This page isn't running", problem ? "The chat it came from isn't there any more." : asked ? "It opens here by itself as soon as it answers." : "Its server at \(place) has stopped.") {
                if !asked, !problem { InkWord(title: "Start again", help: "Asks this chat to start the page's server") { start() } }
            }
        case .slow?:
            card("Still loading", "\(place) hasn't answered yet.") { WordButton(title: "Reload", strong: true) { page.reload() } }
        case .other(let why)?:
            card("The page didn't open", why) { WordButton(title: "Reload", strong: true) { page.reload() } }
        }
    }

    private func card<B: View>(_ title: String, _ why: String, @ViewBuilder _ button: () -> B) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text1)
            Text(why).font(.system(size: 12)).foregroundStyle(Theme.text3).multilineTextAlignment(.center).lineLimit(3)
            button().padding(.top, 8)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.soft)
        .accessibilityElement(children: .contain)
    }

    private func start() {
        guard ArtifactWidgets.send(PageTrouble.ask(page.url.absoluteString), for: page.ref, in: chat ?? page.place.chat) else { problem = true; return }
        page.askedAt = Date()
    }
}

/// A server's page in the side panel or over the whole window: a page of its own, that scrolls.
struct AddressInPanel: View {
    let ref: ArtifactRef
    @StateObject private var page: LivePage

    init(ref: ArtifactRef, url: URL) {
        self.ref = ref
        _page = StateObject(wrappedValue: {
            let p = LivePage(FilePlace(chat: AppModel.shared.panelOwner(ref), item: "panel", file: ref.id), ref, url, .remote)
            p.ownMenu = false
            return p
        }())
    }

    var body: some View { AddressPage(page: page, width: 0, seat: .window) }
}

/// The word over a page in a small window; where there is none, the mouse is the page's.
final class TroubleHost: NSHostingView<PageTroubleView> {
    private weak var page: LivePage?
    init(_ page: LivePage) { self.page = page; super.init(rootView: PageTroubleView(page: page)) }
    required init(rootView: PageTroubleView) { super.init(rootView: rootView) }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ p: NSPoint) -> NSView? { page?.trouble == nil ? nil : super.hitTest(p) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
