import SwiftUI
import AppKit
import WebKit
import Network

/// Checks for files on the chat's page (FileOnPage.swift, PageInReply.swift, FloatingFile.swift, FileSizes.swift).
@MainActor
enum FilePageTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        sizes(check)
        folds(check)
        kept(check)
        words(check)
        wheel(check)
        frames(check)
        pages(check)
        served(check)
        camera(check)
        floats(check)
    }

    // MARK: a page a server gives

    /// A server of this Mac, as an agent starts one: gives `html` to every request, or takes them and says nothing.
    private final class Server: @unchecked Sendable {
        private let l: NWListener
        init?(_ port: UInt16, _ html: String?) {
            let p = NWParameters.tcp
            p.allowLocalEndpointReuse = true
            p.requiredInterfaceType = .loopback
            guard let l = try? NWListener(using: p, on: NWEndpoint.Port(rawValue: port)!) else { return nil }
            self.l = l
            l.newConnectionHandler = { c in
                c.start(queue: .global())
                c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                    guard let html else { return }
                    let body = Data(html.utf8), head = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                    c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
                }
            }
            l.start(queue: .global())
        }
        func stop() { l.cancel() }
    }

    /// The icon a page of this Mac's own server names, as the Activity Monitor shows it beside the page.
    static func servedIcon(_ check: (String, Bool, String) -> Void) {
        let ports = (46_000...46_900).shuffled().filter { !PageShots.answers($0) }.prefix(2).map { UInt16($0) }
        // The answer to every request is the page, and a page is no picture: so its icon is one that the page has in itself.
        let dot = "data:image/png;base64," + (NSImage(size: NSSize(width: 8, height: 8), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }.pngData?.base64EncodedString() ?? "")
        let with = Server(ports[0], "<!doctype html><link rel=\"icon\" href=\"\(dot)\"><title>Harbor</title>")
        defer { with?.stop() }
        spin(3) { PageShots.answers(Int(ports[0])) }
        func icon(_ port: UInt16) -> NSImage? { let p = OpenPage(url: "http://localhost:\(port)/a/b"); return LinkMeta.shared.icon(of: p.place, at: p.servers) }
        _ = (icon(ports[0]), icon(ports[1]))
        spin(8) { icon(ports[0]) != nil }
        spin(8) { !LinkMeta.shared.asking.contains("icon:localhost:\(ports[1])") }
        check("pages: the icon of a server on this Mac is there, and one that is gone has none", icon(ports[0]) != nil && icon(ports[1]) == nil, "\(icon(ports[0]) != nil) \(icon(ports[1]) != nil)")
    }

    /// Nothing may be a white box with no word: a server that has stopped, one that comes back, an empty page, one that never answers.
    private static func served(_ check: (String, Bool, String) -> Void) {
        let desk = Desk(), ports = (47_000...47_900).shuffled().filter { !PageShots.answers($0) }.prefix(3).map { UInt16($0) }
        defer { desk.window.orderOut(nil) }
        func page(_ port: UInt16) -> LivePage {
            let u = "http://localhost:\(port)/face", ref = ArtifactRef(path: "", title: "Face", widget: .desktop, options: ["url": u, "page": "1"])
            return LivePages.shared.page(FilePlace(chat: nil, item: "unit-" + UUID().uuidString, file: ref.id), ref, URL(string: u)!, .remote)
        }
        func title(_ p: LivePage) -> String {
            var t: String?
            p.web?.evaluateJavaScript("document.title") { r, _ in t = r as? String ?? "" }
            spin(3) { t != nil }
            return t ?? "no answer"
        }
        let gone = page(ports[0]), empty = page(ports[1]), mute = page(ports[2])
        let blank = Server(ports[1], "<!doctype html><title>Nothing</title><body><div id=root></div>"), dumb = Server(ports[2], nil)
        for (i, p) in [gone, empty, mute].enumerated() { _ = desk.host(p, y: CGFloat(i) * 150) }
        spin(12) { gone.trouble != nil }
        check("served: a page whose server has stopped says so", gone.trouble == .stopped && !gone.arrived, "\(String(describing: gone.trouble))")
        let back = Server(ports[0], "<!doctype html><title>Face</title><p>Hello")
        spin(12) { gone.arrived }
        spin(1)
        check("served: it opens by itself once the server answers again", gone.arrived && gone.trouble == nil && title(gone) == "Face", "\(String(describing: gone.trouble)) \(title(gone))")
        spin(12) { empty.trouble != nil }
        spin(3) { gone.web?.value(forKey: "drawsBackground") as? Bool == true }
        check("served: a page that is there has the ground it asks for, not white in dark mode", gone.web?.value(forKey: "drawsBackground") as? Bool == true, "")
        check("served: a page with nothing on it says so", empty.arrived && empty.trouble == .empty, "\(String(describing: empty.trouble))")
        empty.web?.evaluateJavaScript("document.getElementById('root').textContent = 'Here now'", completionHandler: nil)
        spin(8) { empty.trouble == nil }
        check("served: and no longer once something is there", empty.trouble == nil && empty.arrived, "\(String(describing: empty.trouble))")
        spin(12) { mute.trouble != nil }
        check("served: one that never answers is still loading, not white", mute.trouble == .slow && !mute.arrived, "\(String(describing: mute.trouble))")
        spin(PageTrouble.first + PageTrouble.again + 1)
        check("served: a page with a line of text is left alone", gone.trouble == nil, "\(String(describing: gone.trouble))")
        gone.reload()
        back?.stop()
        spin(0.5); gone.reload()
        spin(12) { gone.trouble == .stopped }
        check("served: stopped again, reloading says so again", gone.trouble == .stopped && !gone.arrived, "\(String(describing: gone.trouble))")
        blank?.stop(); dumb?.stop()
        [gone, empty, mute].forEach { $0.drop() }
    }

    /// A page of this Mac you clicked in gets the camera and the microphone, and they are off while the page is out of sight. With WebKit's made-up ones.
    private static func camera(_ check: (String, Bool, String) -> Void) {
        func given(_ scheme: String, _ host: String, whole: Bool = true, touched: Bool = true) -> Bool {
            PageCamera.given(scheme: scheme, host: host, whole: whole, touched: touched)
        }
        check("camera: a page of this Mac you clicked in gets it", given("http", "localhost") && given("http", "127.0.0.1") && given("file", ""), "")
        check("camera: one that turns it on by itself, one from the web and a frame are asked about", !given("http", "localhost", touched: false)
              && !given("https", "example.com") && !given("http", "localhost.example.com") && !given("http", "localhost", whole: false), "")
        let ask = NSSelectorFromString("webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:")
        check("camera: WebKit asks us, in a reply and in the side panel", LivePage.instancesRespond(to: ask) && ArtifactWeb.Coordinator.instancesRespond(to: ask), "")

        PageCamera.madeUp = true
        defer { PageCamera.madeUp = false }
        let desk = Desk(), port = UInt16((48_000...48_900).shuffled().first { !PageShots.answers($0) } ?? 48_000)
        defer { desk.window.orderOut(nil) }
        let html = "<!doctype html><title>off</title><p>Camera</p><video autoplay muted playsinline></video><script>function go(){if(!navigator.mediaDevices){document.title='none';return}"
            + "navigator.mediaDevices.getUserMedia({audio:false,video:true}).then(function(s){document.querySelector('video').srcObject=s;document.title='on'},function(e){document.title=e.name})}"
            + "function hear(){document.title='asked';navigator.mediaDevices.getUserMedia({audio:true}).then(function(s){window.heard=s;document.title='hears'},function(e){document.title=e.name})}</script>"
        let server = Server(port, html), u = "http://localhost:\(port)/camera", ref = ArtifactRef(path: "", title: "Camera", widget: .desktop, options: ["url": u, "page": "1"])
        let p = LivePages.shared.page(FilePlace(chat: nil, item: "unit-" + UUID().uuidString, file: ref.id), ref, URL(string: u)!, .remote)
        _ = desk.host(p, y: 0)
        spin(12) { p.arrived }
        spin(1)
        p.web?.used?()
        p.web?.evaluateJavaScript("go()", completionHandler: nil)
        func state() -> String { p.web.map { "\($0.cameraCaptureState.rawValue)" } ?? "no page" }
        spin(12) { p.web?.cameraCaptureState == .active }
        check("camera: it is on after a click in a server's page", p.web?.cameraCaptureState == .active, "\(state()) \(p.web?.title ?? "")")
        desk.go(5000)
        spin(6) { p.web?.cameraCaptureState == .muted }
        check("camera: off while the page is out of sight", p.web?.cameraCaptureState == .muted, state())
        desk.go(0)
        spin(6) { p.web?.cameraCaptureState == .active }
        check("camera: on again when it is back", p.web?.cameraCaptureState == .active, state())
        // Our part is the answer: a Mac with no sound device (a rented one) may still say that it has no microphone.
        p.web?.evaluateJavaScript("hear()", completionHandler: nil)
        spin(12) { !["on", "asked"].contains(p.web?.title ?? "on") }
        let said = p.web?.title ?? "", none = ["NotFoundError", "NotReadableError", "OverconstrainedError"].contains(said)
        check("microphone: a page you clicked in gets it", p.web?.microphoneCaptureState == .active || none, said)
        if !none {
            desk.go(5000)
            spin(6) { p.web?.microphoneCaptureState == .muted && p.web?.cameraCaptureState == .muted }
            check("microphone: off with the camera while the page is out of sight", p.web?.microphoneCaptureState == .muted && p.web?.cameraCaptureState == .muted, "\(p.web?.microphoneCaptureState.rawValue ?? -1) \(state())")
            desk.go(0)
            spin(6) { p.web?.microphoneCaptureState == .active }
            check("microphone: on again when it is back", p.web?.microphoneCaptureState == .active, "\(p.web?.microphoneCaptureState.rawValue ?? -1)")
        }
        server?.stop()
        p.drop()
    }

    private static func spin(_ seconds: Double, until done: () -> Bool = { false }) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !done() { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    }
    private static func temp(_ name: String, _ text: String) -> URL {
        let u = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cc-page-" + name)
        try? text.write(to: u, atomically: true, encoding: .utf8)
        return u
    }

    // MARK: remembered heights

    private static func sizes(_ check: (String, Bool, String) -> Void) {
        let file = Paths.support.appendingPathComponent("sizes-test-\(UUID().uuidString.prefix(6)).json")
        let s = FileSizes(file), a = FileStamp(size: 10, time: 1.5), b = FileStamp(size: 11, time: 2)
        s.note("/x/a.html", a, width: 784, height: 640)
        s.note("/x/a.html", a, width: 368, height: 1200)
        check("sizes: a page has the height it had at this width", s.height("/x/a.html", a, width: 784) == 640 && s.height("/x/a.html", a, width: 368) == 1200, "")
        check("sizes: another width takes the nearest one", s.height("/x/a.html", a, width: 772) == 640 && s.height("/x/a.html", a, width: 400) == 1200, "")
        check("sizes: a file written again takes its height from before", s.height("/x/a.html", b, width: 784) == 640 && s.height("/x/b.html", a, width: 784) == nil, "")
        s.note("/x/a.html", b, width: 784, height: 700)
        check("sizes: the new file's height replaces the old one", s.height("/x/a.html", b, width: 784) == 700 && s.height("/x/a.html", b, width: 368) == 700, "")
        s.note("/x/p.png", a, shape: CGSize(width: 600, height: 300))
        check("sizes: a picture's shape, for the file as it is", s.shape("/x/p.png", a) == CGSize(width: 600, height: 300) && s.shape("/x/p.png", b) == nil && s.height("/x/p.png", a, width: 600) == nil, "")
        for w in 0..<20 { s.note("/x/many.html", a, width: CGFloat(300 + w * 12), height: 100) }
        for i in 0..<520 { s.note("/y/\(i).html", a, width: 784, height: CGFloat(i + 1)) }
        s.write(now: true)
        let again = FileSizes(file)
        check("sizes: the newest \(FileSizes.most) are kept, in a small file", again.count == FileSizes.most && again.height("/y/519.html", a, width: 784) == 520 && again.height("/x/a.html", b, width: 784) == nil,
              "\(again.count) kept, \((try? Data(contentsOf: file).count) ?? 0) bytes")
        let t = CACurrentMediaTime()
        _ = FileSizes(file)
        let ms = (CACurrentMediaTime() - t) * 1000
        check("sizes: read in a moment when the first chat opens", ms < 60, String(format: "%.1f ms", ms))
        try? FileManager.default.removeItem(at: file)
    }

    // MARK: files from a folder the Mac empties, addresses, live pages

    private static func kept(_ check: (String, Bool, String) -> Void) {
        let home = URL(fileURLWithPath: "/private/tmp/cc-kept-\(UUID().uuidString.prefix(8))"), fm = FileManager.default
        defer { try? fm.removeItem(at: home); if let c = KeptFiles.copy(of: home.path) { try? fm.removeItem(atPath: c) } }
        try? fm.createDirectory(at: home.appendingPathComponent("img"), withIntermediateDirectories: true)
        func put(_ n: String, _ t: String) -> String { let u = home.appendingPathComponent(n); try? Data(t.utf8).write(to: u); return u.path }
        let pic = put("img/a.png", "picture"), css = put("look.css", "body{background:url(img/b.png)}"), page = put("page.html", "<link href='look.css'><img src=\"img/a.png?v=2\"><a href='https://x.example/y.png'>y</a>")
        let behind = put("img/b.png", "ground"), short = page.replacingOccurrences(of: "/private/tmp", with: "/tmp")
        let reply = "Here:\n\n<artifact path=\"\(short)\" title=\"Page\"/>\n\n| What | Sound |\n|---|---|\n| One | \(pic) |"
        check("kept: the files of a reply that a restart takes, in tags and tables", KeptFiles.named(reply) == [short, pic] && KeptFiles.named("<artifact path=\"/Users/x/a.png\"/>").isEmpty, "\(KeptFiles.named(reply))")
        check("kept: files behind plain links too, without their line", KeptFiles.named("See [the log](/private/tmp/x/run.log:12), [b](file:///tmp/y%20z/b.txt#L4) and [mine](/Users/x/a.txt).") == ["/private/tmp/x/run.log", "/tmp/y z/b.txt"],
              "\(KeptFiles.named("See [the log](/private/tmp/x/run.log:12), [b](file:///tmp/y%20z/b.txt#L4) and [mine](/Users/x/a.txt)."))")
        check("kept: only from folders that are emptied", KeptFiles.passing("/tmp/a/../b.png") == "/private/tmp/b.png" && KeptFiles.passing("/tmp/../Users/x/a.png") == nil && KeptFiles.passing("/Users/x/tmp/a.png") == nil, "")
        check("kept: a page brings what it draws, also what its styles name", Set(KeptFiles.neighbours(page)) == [pic, css, behind], "\(KeptFiles.neighbours(page))")
        let odd = put("img/my shot (2).png", "picture"), more = put("more.html", "<img src=\"img/my%20shot (2).png\"><img src='img/a.png'><div style=\"background:url('img/b.png')\"></div><img src=img/a.png>")
        check("kept: also names with a space or brackets", Set(KeptFiles.neighbours(more)) == [odd, pic, behind], "\(KeptFiles.neighbours(more))")
        KeptFiles.keep([short])
        check("kept: the file itself is shown while it is there", KeptFiles.at(short) == short, "")
        try? fm.removeItem(at: home)
        let now = KeptFiles.at(short)
        check("kept: after a restart the copy stands in, with the files beside it", now.hasSuffix("/given" + page) && fm.contents(atPath: now) != nil
              && fm.fileExists(atPath: (now as NSString).deletingLastPathComponent + "/img/b.png"), now)
        check("kept: the tag finds the copy", Artifacts.split(reply).refs.first?.path == now, "\(Artifacts.split(reply).refs.map(\.path))")
        check("kept: one that is really gone says why", KeptFiles.gone("/tmp/nowhere.png").contains("empties its folder") && !KeptFiles.gone("/Users/x/a.png").contains("empties"), "")
        KeptFiles.tidy(days: 60, most: .max, now: Date().addingTimeInterval(59 * 86_400))
        let stays = fm.fileExists(atPath: now)
        KeptFiles.tidy(days: 60, most: .max, now: Date().addingTimeInterval(61 * 86_400))
        check("kept: copies go after sixty days", stays && !fm.fileExists(atPath: now), "")

        func drawn(_ tag: String) -> [String] { Artifacts.pieces(tag).map { p in switch p { case .text(_, let t): return t; case .file(_, let r): return r.isPage ? "page" : r.path } } }
        check("a page tag with an online address is a link, one with a file's address the file", drawn("<artifact kind=\"page\" url=\"https://shop.pages.dev/a_(b)\" title=\"Shop\"/>") == ["[Shop](https://shop.pages.dev/a_%28b%29)"]
              && drawn("<artifact kind=\"page\" url=\"file:///Users/x/My%20Game/index.html\" title=\"Game\"/>") == ["/Users/x/My Game/index.html"] && drawn("<artifact kind=\"page\" url=\"http://localhost:5173/\"/>") == ["page"],
              "\(drawn("<artifact kind=\"page\" url=\"https://shop.pages.dev/a_(b)\" title=\"Shop\"/>"))")

        check("a link made of a tag keeps its words and its address in one piece", drawn("<artifact kind=\"page\" url=\"https://shop.pages.dev/a\" title=\"\"/>") == ["[shop.pages.dev](https://shop.pages.dev/a)"]
              && drawn("<artifact kind=\"page\" url=\"https://shop.pages.dev/a b\" title=\"One [two] \\\"/>") == ["[One (two) /](https://shop.pages.dev/a%20b)"], "\(drawn("<artifact kind=\"page\" url=\"https://shop.pages.dev/a b\" title=\"One [two] \\\"/>"))")

        // What a page asks for at each height it is given, until it stays.
        func settles(_ width: CGFloat = 824, clicks: Bool = false, _ asks: (Int, CGFloat) -> CGFloat) -> CGFloat {
            var look = LiveHeight.Look(), h = LiveHeight.window(width)
            for n in 0..<12 {
                if clicks { look.box = 0 }          // as a click in the page does
                h = LiveHeight.next(asks(n, h), box: h, &look, width: width)
            }
            return h
        }
        let long = settles { _, _ in 1830 }, tool = settles { _, _ in 210 }, app = settles { _, _ in 0 }
        check("live: a page is as tall as what is on it, an app gets a window", long == 1830 && tool == 210 && app == LiveHeight.window(824) && app >= 560, "\(long) \(tool) \(app)")
        let hero = settles { _, h in h + 900 }, most = settles { _, h in h * 0.8 + 900 }, half = settles { _, h in h * 0.5 + 700 }
        check("live: one that grows with its window doesn't grow for ever, one that settles gets what it settles at", hero == LiveHeight.window(824) && most == hero && abs(half - 1400) < 8, "\(hero) \(most) \(half)")
        let calm = settles { _, h in h > 125 ? 120 : 125 }
        check("live: a few points to and fro move nothing", calm == 125 || calm == 120, "\(calm)")
        let list = settles(clicks: true) { n, _ in 240 + CGFloat(n) * 44 }
        check("live: a list you add to grows with every line", list == 240 + 11 * 44, "\(list)")
    }

    // MARK: how much is shown

    private static func folds(_ check: (String, Bool, String) -> Void) {
        check("show all: over 1,400 points, not for a few more", FileFold.folds(1600, whole: false) && !FileFold.folds(1600, whole: true) && !FileFold.folds(1480, whole: false) && !FileFold.folds(900, whole: false), "")
        check("show all: a page is whole up to 4,000 points", !FileFold.folds(3900, whole: false, at: FileFold.page) && FileFold.folds(5200, whole: false, at: FileFold.page), "")
        check("show all: 24 lines of 300, and all of 26", FileFold.cut(300, at: 24) == 24 && FileFold.cut(26, at: 24) == nil && FileFold.cut(3, at: 24) == nil, "")
        let note = (0..<60).map { "Paragraph \($0) with a few words in it." }.joined(separator: "\n\n")
        let part = FileFold.words(note)
        check("show all: a long note is cut where a paragraph ends", part != nil && note.hasPrefix(part!) && part!.hasSuffix("it.") && FileFold.words("Short.\n\nNote.") == nil, "\(part?.count ?? 0) of \(note.count)")
        let code = "Intro.\n\n```\n" + (0..<90).map { "line \($0)\n" }.joined(separator: "\n") + "```\n"
        check("show all: never cut inside code", FileFold.words(code) == "Intro.", FileFold.words(code).map { String($0.prefix(40)) } ?? "nil")

        let big = FilePictures.shown(CGSize(width: 3000, height: 1500), width: 784), high = FilePictures.shown(CGSize(width: 1000, height: 2000), width: 784)
        let phone = FilePictures.shown(CGSize(width: 1170, height: 2532), width: 824, most: FilePictures.tallest(824)), portrait = FilePictures.shown(CGSize(width: 1500, height: 2000), width: 824, most: FilePictures.tallest(824))
        check("pictures: an upright 3:4 has the whole width, a phone's whole screen stops at the most", portrait == CGSize(width: 824, height: 1099) && phone.height == 1112 && phone.width < 520, "\(portrait) \(phone)")
        check("pictures: the text's whole width in their own shape, an upright one as high as a window shows", big == CGSize(width: 784, height: 392) && high == CGSize(width: 450, height: 900), "\(big) \(high)")
        let shapes: [(CGFloat, CGFloat)] = [(1000, 1000), (1280, 1024), (1920, 1080), (1600, 900), (3000, 900), (1100, 1200)]
        let full = shapes.map { FilePictures.shown(CGSize(width: $0.0, height: $0.1), width: 784) }
        check("pictures: square, 5:4, 16:9 and wider ones all fill the width, none in a box of another shape", zip(shapes, full).allSatisfy { s, f in f.width == 784 && abs(f.height - 784 * s.1 / s.0) < 1 }, "\(full)")
        check("pictures: one a little narrower than the text is drawn as wide as it", FilePictures.shown(CGSize(width: 600, height: 300), width: 784) == CGSize(width: 784, height: 392) && FilePictures.shown(CGSize(width: 400, height: 200), width: 784).width == 400, "")
        check("pictures: a small one stays small", FilePictures.shown(CGSize(width: 64, height: 48), width: 784) == CGSize(width: 64, height: 48), "")
        let boxed = FilePictures.svg("<?xml version=\"1.0\"?><svg xmlns=\"x\" viewBox=\"0 0 200 100\"><path/></svg>"), sized = FilePictures.svg("<svg width='320px' height=\"80\" viewBox=\"0 0 32 8\">")
        let tiny = FilePictures.svg("<svg width=\"24\" height=\"24\">")
        check("pictures: an SVG's size from its first lines, and a tiny one is large enough to see", boxed == CGSize(width: 1600, height: 800) && sized == CGSize(width: 320, height: 80) && tiny == CGSize(width: 160, height: 160) && FilePictures.svg("no") == nil,
              "\(String(describing: boxed)) \(String(describing: sized)) \(String(describing: tiny))")

        check("widgets: as many in a row as fit, else they wrap", QuietRow.each(4, in: 784, gap: 22, least: 118, most: 172) == 172 && QuietRow.each(5, in: 784, gap: 12, least: 112, most: 180) == 147
              && QuietRow.each(9, in: 784, gap: 12, least: 112, most: 180) == 120 && QuietRow.each(3, in: 100, gap: 12, least: 112, most: 180) == 100, "")
        let shot = CGSize(width: 1179, height: 2556), fours = QuietScreens.tall(Array(repeating: shot, count: 4), in: 824), pads = QuietScreens.tall([shot, CGSize(width: 1668, height: 2388)], in: 784)
        check("screens: four phones stand in one row, and wider pictures fit too", fours * PhoneFrame.share(shot) * 4 + 66 <= 824 && fours > 370 && pads * PhoneFrame.share(CGSize(width: 1668, height: 2388)) <= 260, "\(fours) \(pads)")
        check("choose: up to three side by side, four wide ones in two rows", QuietRow.columns(3, shape: 1.5) == 3 && QuietRow.columns(4, shape: 1.6) == 2 && QuietRow.columns(4, shape: 0.5) == 4 && QuietRow.columns(6, shape: 1) == 3, "")
    }

    // MARK: deploys

    private static func deploys(_ check: (String, Bool, String) -> Void) {
        let pr = "https://github.com/o/r/pull/12"
        let reply = """
        **Out**

        <artifact kind="deploy" title="Faster check" url="\(pr)" state="merged" time="150" cost="0.014"/>
        <artifact kind="deploy" title="Site" url="https://harbor.example/" state="deployed" time="1m 42s" cost="$0"/>

        **Tests:** All pass.

        <artifact kind="deploy" title="API" state="building"/>
        """
        let pieces = Artifacts.pieces(reply), refs = pieces.compactMap { p -> ArtifactRef? in if case .file(_, let r) = p { return r }; return nil }
        let rows = refs.first.map(DeployRow.rows) ?? []
        check("deploys: tags under one another are one widget, text between them parts it", pieces.count == 4 && refs.count == 2 && rows.map(\.title) == ["Faster check", "Site"] && refs.allSatisfy { $0.widget == .deploy }, "\(pieces.count), \(rows.map(\.title))")
        check("deploys: state, time and cost as people read them", rows.map(\.state) == [.merged, .live] && rows.map(\.time) == ["2m 30s", "1m 42s"] && rows.map(\.cost) == ["$0.014", "Free"] && rows.map(\.pull) == [12, nil], "\(rows)")
        check("deploys: a copy of the reply has them in words, once", AnswerFooter.plainReply(reply).contains("Faster check: merged, 2m 30s, $0.014, \(pr)\nSite: live, 1m 42s, Free, https://harbor.example/")
              && !AnswerFooter.plainReply(reply).contains("<artifact"), AnswerFooter.plainReply(reply))
        func row(_ a: [String: String]) -> DeployRow? { DeployRow(a) }
        check("deploys: a tag with nothing to show is none, one without a title has its number or address", row(["state": "live"]) == nil && row(["url": pr])?.title == "Pull request #12" && row(["url": pr])?.state == .open
              && row(["url": "https://harbor.example/x"])?.title == "harbor.example" && row(["title": "x", "url": "file:///etc/hosts"])?.link == nil, "")
        check("deploys: a cost nobody knows takes no room, and a narrow chat keeps the cost", DeployColumns([row(["title": "x", "state": "live"])!], in: 700).cost == 0 && DeployColumns(rows, in: 700).state > 0
              && DeployColumns(rows, in: 400).state == 0 && DeployColumns(rows, in: 320).time == 0 && DeployColumns(rows, in: 320).cost > 0, "")
        // What was running takes its end from the reply after it, not from a second deploy.
        let api = row(["title": "API", "state": "building"])!
        func said(_ s: String, _ c: String = "") -> String { "Now: <artifact kind=\"deploy\" title=\"API\" state=\"\(s)\" cost=\"\(c)\"/>" }
        check("deploys: one that was running ends with what a later reply says", DeployRow.later(api, in: ["no", said("building"), said("live", "$0.02"), said("failed")])?.state == .live
              && DeployRow.later(api, in: [said("live", "$0.02")])?.cost == "$0.02" && DeployRow.later(api, in: ["API is live"]) == nil, "")
        func gh(_ state: String, _ checks: String) -> DeployHub.Seen? { DeployHub.parse("{\"number\":12,\"title\":\"From GitHub\",\"state\":\"\(state)\",\"isDraft\":false,\"url\":\"\(pr)\",\"statusCheckRollup\":[\(checks)]}") }
        func run(_ status: String, _ end: String, _ to: String) -> String { "{\"__typename\":\"CheckRun\",\"status\":\"\(status)\",\"conclusion\":\"\(end)\",\"startedAt\":\"2026-12-28T02:00:00Z\",\"completedAt\":\"2026-12-28T02:0\(to)Z\"}" }
        let fine = gh("OPEN", run("COMPLETED", "SUCCESS", "1:00") + "," + run("COMPLETED", "SUCCESS", "2:30")), bad = gh("OPEN", run("COMPLETED", "FAILURE", "1:00")), going = gh("OPEN", run("IN_PROGRESS", "", "0:00"))
        check("deploys: GitHub's checks give the state and the time", fine?.checks == .passed && fine?.time == "2m 30s" && bad?.checks == .failed && going?.checks == .running && going?.time == "" && gh("MERGED", "")?.checks == DeployRow.Checks.none, "\(String(describing: fine))")
        let mine = row(["title": "Mine", "url": pr, "state": "open", "time": "9s"])!, bare = row(["url": pr])!
        if let fine, let bad, let merged = gh("MERGED", "") {
            check("deploys: what the agent wrote stays, GitHub has the state", DeployHub.with(mine, merged).state == .merged && DeployHub.with(mine, fine).time == "9s" && DeployHub.with(mine, fine).title == "Mine"
                  && DeployHub.with(bare, fine).title == "From GitHub" && DeployHub.with(bare, fine).time == "2m 30s" && DeployHub.with(mine, bad).word == "Checks failed", "")
        } else { check("deploys: what the agent wrote stays, GitHub has the state", false, "not read") }
        // Who did it: only when it was another chat or an agent.
        let store = AppModel.shared.sessions, there = NSTemporaryDirectory() + "deploy-branch"
        let here = store.create(provider: .claude, cwd: "/tmp", accountId: "", title: "deploy here"), other = store.create(provider: .codex, cwd: there, accountId: "", title: "deploy there")
        for s in [here, other] { s.items = [TItem(kind: .user, text: "Ship it"), TItem(kind: .assistant, text: "Out.")] }
        func who(_ by: String, _ url: String = pr) -> String {
            switch DeployWho.of(row(["title": "x", "url": url, "by": by])!, in: here.id) { case .chat(let s)?: return s.title; case .agent(let n)?: return "agent " + n; case nil: return "" }
        }
        let said = [who(other.id.uuidString), who("chat:" + other.id.uuidString), who(ChatTags.tag("deploy there", other.id)), who(here.id.uuidString), who(UUID().uuidString), who("Security reviewer"), who("")]
        check("deploys: the chat or agent that did it, never the chat it stands in", said == ["deploy there", "deploy there", "deploy there", "", "", "agent Security reviewer", ""], "\(said)")
        PRStore.shared.show(PRInfo(number: 12, state: "OPEN", isDraft: false, url: pr, title: "x"), for: there)
        let found = who(""), elsewhere = who("", "https://harbor.example")
        PRStore.shared.show(nil, for: there)
        PRStore.shared.show(PRInfo(number: 12, state: "OPEN", isDraft: false, url: pr, title: "x"), for: "/tmp")
        let mineToo = who("")
        PRStore.shared.show(nil, for: "/tmp")
        store.delete(here); store.delete(other)
        check("deploys: the chat of a pull request is found by its branch", found == "deploy there" && elsewhere.isEmpty && mineToo.isEmpty, "\(found), \(elsewhere), \(mineToo)")
        check("deploys: a copy names an agent, and a later word keeps who it was", row(["title": "x", "state": "live", "by": "Reviewer"])?.line == "x: live, by Reviewer" && row(["title": "x", "by": other.id.uuidString])?.line == "x"
              && DeployRow.later(row(["title": "API", "state": "building", "by": "Reviewer"])!, in: ["<artifact kind=\"deploy\" title=\"API\" state=\"live\"/>"])?.by == "Reviewer", "")
        check("deploys: GitHub is asked only while something can change", DeployHub.asks(mine) && DeployHub.asks(bare) && !DeployHub.asks(rows[0]) && !DeployHub.asks(rows[1]) && !DeployHub.asks(api), "")
        check("deploys: agents are told to use them, with the cost, and not to say it twice", AgentPrompts.artifacts.contains("kind=\"deploy\"") && AgentPrompts.artifacts.contains("in the text again") && AgentPrompts.artifacts.contains("not as a range"), "")
    }

    // MARK: emails

    /// Send stands only under an email that still waits to go out, and one press of it is one request.
    private static func mails(_ check: (String, Bool, String) -> Void) {
        func tag(_ status: String?, to: String = "a@b.example", subject: String = "Hours", body: String = "Hi", url: String = "") -> String {
            "<artifact kind=\"email\" to=\"\(to)\" subject=\"\(subject)\"" + (body.isEmpty ? "" : " body=\"\(body)\"") + (url.isEmpty ? "" : " url=\"\(url)\"") + (status.map { " status=\"\($0)\"" } ?? "") + "/>"
        }
        func ref(_ t: String) -> ArtifactRef { Artifacts.split(t).refs.first ?? ArtifactRef(path: "") }
        let draft = ref(tag("draft")), press = MailState.request(draft)
        func after(_ rows: [(mine: Bool, text: String)], _ r: ArtifactRef? = nil) -> MailState { MailState.of(r ?? draft, later: rows) }
        let drafts = ["draft", "Draft", "", "saved draft", "not sent", "unsent", "ready to send", "not yet sent"], out = ["sent", "Sent", "sent today", "delivered"], others = ["received", "scheduled", "inbox", "reply"]
        check("emails: only a draft has Send; not one that came in, was sent or waits for its hour", MailState(status: nil) == .draft && drafts.allSatisfy { MailState(status: $0) == .draft }
              && out.allSatisfy { MailState(status: $0) == .sent } && others.allSatisfy { MailState(status: $0) == .other }, (drafts + out + others).map { "\($0): \(MailState(status: $0))" }.joined(separator: ", "))
        check("emails: a press of Send is remembered by the chat, also of a build before", after([(true, press)]) == .asked && after([(true, "Send the email draft “Hours” now.")]) == .asked && after([(true, "Send it")]) == .draft && after([(false, press)]) == .draft, press)
        check("emails: once a reply shows it as sent, the draft further up has no Send", after([(true, "yes, send it"), (false, "Sent.\n\n" + tag("sent", body: ""))]) == .sent && after([(true, press), (false, tag("sent"))]) == .sent, "")
        check("emails: written anew, only the last one has Send", after([(true, "shorter"), (false, tag("draft", body: "Hey"))]) == .changed && after([(false, tag("draft", body: "Hey")), (false, tag("sent"))]) == .sent, "")
        let id = "https://mail.example/#drafts/18f0c2a9b7d6e5f4"
        check("emails: the same draft under a new subject is known by its address in the mailbox", after([(false, tag("sent", subject: "New hours", url: id))], ref(tag("draft", url: id))) == .sent
              && after([(false, tag("sent", subject: "New hours", url: "https://mail.example/#drafts"))], ref(tag("draft", url: "https://mail.example/#drafts"))) == .draft, "")
        let other = ref(tag("draft", to: "Cy <c@d.example>"))
        check("emails: the same words to somebody else are another email", after([(true, press), (false, tag("sent"))], other) == .draft && after([(true, MailState.request(other))], other) == .asked && after([(false, tag("sent", to: "C@d.example"))], other) == .sent, MailState.request(other))
        let named = tag("draft", to: "Cy <c@d.example>, Bo <b@d.example>", body: "3 > 2, and that's all"), whole = Artifacts.split("Here:\n\n" + named + "\n\nShall I?"), at = named.range(of: "that")!
        let begun = String(named[..<at.lowerBound]), half = Artifacts.split("Here:\n\n" + begun)
        check("emails: a name with its address in brackets doesn't cut the email, also while it is being written", whole.text == "Here:\n\nShall I?" && whole.refs.count == 1 && whole.refs.first?.options["subject"] == "Hours"
              && whole.refs.first?.options["body"] == "3 > 2, and that's all" && half.text == "Here:" && half.refs.isEmpty && Artifacts.pieces("Here:\n\n" + begun).count == 1, "\(whole) \(half)")
        // In a chat of its own: found where it stands, and the row under it counts, not the one over it.
        let store = AppModel.shared.sessions, s = store.create(provider: .claude, cwd: "/tmp", accountId: "", title: "an email, unit")
        let row = TItem(kind: .assistant, text: tag("draft"))
        s.items = [TItem(kind: .user, text: press), row]
        let before = MailState.of(draft, in: s.id, item: row.id)
        s.items.append(TItem(kind: .user, text: press))
        check("emails: after the chat is opened again a sent one has no Send", before == .draft && MailState.of(draft, in: s.id, item: row.id) == .asked && MailState.of(draft, in: s.id, item: nil) == .asked, "\(before)")
        store.delete(s)
        // Typed in the draft: exactly those words go with Send, and to nobody who stood there before.
        var typed = MailEdit(); typed.body = "Hey,\nten it is."
        let says = MailState.request(draft, typed)
        check("emails: what you typed in a draft goes with Send, word for word", says.hasPrefix("Send the email draft “Hours” to a@b.example now.") && says.hasSuffix("Text:\nHey,\nten it is.") && !says.contains("Subject:") && after([(true, says)]) == .asked, says)
        var moved = MailEdit(); moved.to = "Cy <c@d.example>"; moved.cc = ""
        let goes = MailState.request(draft, moved)
        check("emails: somebody else's address is said first, in place of the old one", goes.hasPrefix("Send the email draft “Hours” now, to Cy <c@d.example> instead of a@b.example.") && goes.hasSuffix("Cc: nobody") && !goes.contains("to a@b.example now")
              && after([(true, goes)]) == .asked && after([(true, goes)], ref(tag("draft", to: "z@z.example"))) == .draft, goes)
        // An answer: asked for, drafted, sent.
        let got = ref("<artifact kind=\"email\" from=\"Sam Reed <sam@press.example>\" to=\"a@b.example\" subject=\"Menus\" body=\"When?\" status=\"received\"/>")
        func then(_ rows: [(mine: Bool, text: String)]) -> MailState.Answer { MailState.answered(got, later: rows) }
        let mine = (mine: true, text: MailState.answer(got, "On Friday.")), back = tag("sent", to: "sam@press.example", subject: "Re: Menus")
        check("emails: an answer is followed until it has gone", then([]) == .none && then([mine]) == .asked && then([(true, MailState.draftAnswer(got, "", all: true))]) == .asked && then([mine, (false, back)]) == .sent
              && then([(false, tag("draft", to: "sam@press.example", subject: "Re: Menus"))]) == .drafted && then([(false, tag("sent", to: "x@press.example", subject: "Re: Menus"))]) == .none, mine.text)
        // Who.
        let list = MailPerson.list("Reed, Sam <sam@a.example>, \"Lee, Bo\" <bo@a.example>; cy@a.example,, Dee <d@a.example>")
        check("emails: a list of people, with commas in their names", list == ["Reed, Sam <sam@a.example>", "\"Lee, Bo\" <bo@a.example>", "cy@a.example", "Dee <d@a.example>"], "\(list)")
        let sam = MailPerson("Sam Reed <sam@a.example>"), plain = MailPerson("sam@a.example")
        check("emails: a name, its letters and its address", sam.shown == "Sam Reed" && sam.short == "Sam" && sam.letters == "SR" && sam.address == "sam@a.example" && plain.shown == "sam@a.example" && plain.letters == "S" && MailPerson("a@b.example <a@b.example>").name == "", "\(sam) \(plain)")
        check("emails: nobody answers a program, and a wrong address is seen", ["no-reply@a.example", "noreply@a.example", "do-not-reply@a.example", "notifications@a.example"].allSatisfy { MailPerson($0).machine } && !sam.machine && !MailPerson("norel@a.example").machine
              && sam.works && !MailPerson("sam@a").works && !MailPerson("Sam").works, "")
        // What was said before.
        let quoted = "Yes.\n\nSam\n\nOn Mon, 28 Dec 2026 at 17:40, Alex <a@b.example> wrote:\n> When?\n> Alex", wrapped = "Yes.\n\nOn Mon, 28 Dec 2026 at 17:40, Alex Long\n<a@b.example> wrote:\n> When?"
        let outlook = "Yes.\n\nFrom: Alex <a@b.example>\nSent: Monday\nTo: Sam\nSubject: When\n\nWhen?", between = "> When?\nOn Friday.\n> Where?\nHere.", passed = "See below.\n\n---------- Forwarded message ---------\nFrom: Bo <b@b.example>\nDate: Monday\nSubject: Hi\nTo: Alex\n\nHello"
        func said(_ t: String) -> String { MailWords.split(t).said }
        let folded = [quoted, wrapped, outlook].map(said), first = MailWords.split(quoted).before ?? ""
        check("emails: what was said before is folded away", folded == ["Yes.\n\nSam", "Yes.", "Yes."] && first.hasPrefix("On Mon") && said("Ναι.\n\nΣτις Δευ 28 Δεκ 2026 στις 5:40 μ.μ., Alex <a@b.example> έγραψε:\n> Πότε;") == "Ναι.", "\(folded)")
        let letters = [between, passed, "Hello.\nOn Monday we open at ten.\nSee you."]
        check("emails: answers between the lines, and what is passed on, are the email", letters.map(said) == letters && MailWords.split(outlook, subject: "Fwd: Hi").before == nil, "\(letters.map(said))")
        let now = MailWords.date("2026-12-30T14:00")!
        let whens = ["2026-12-30T09:12", "2026-12-29 19:22", "2026-12-28T17:40", "2025-03-02T10:00", "last week", ""].map { MailWords.when($0, now: now) }
        check("emails: when, as short as it can be said", whens == ["09:12", "Yesterday, 19:22", "28 Dec, 17:40", "2 Mar 2025", "last week", ""], "\(whens)")
        // Several.
        let came = tag("received", to: "x@y.example"), went = tag("sent", to: "x@y.example", subject: "Re: Hours")
        func pieces(_ t: String) -> [ArtifactRef] { Artifacts.pieces(t).compactMap { p -> ArtifactRef? in if case .file(_, let r) = p { return r }; return nil } }
        let both = pieces(came + "\n" + went), three = pieces(came + "\n" + tag("draft") + "\n" + went), gone = pieces(came + "\n" + tag("sent", body: "")), apart = pieces(came + "\n\nAnd:\n\n" + went)
        check("emails: under one another they are one widget, a draft stands by itself", both.count == 1 && both.first.map { EmailWidget.mails($0).map { $0.options["subject"] ?? "" } } == ["Hours", "Re: Hours"] && three.count == 3 && gone.count == 2 && apart.count == 2, "\(both.count) \(three.count) \(apart.count)")
        check("emails: one subject is a conversation, and its last one is open", MailStack.talk(EmailWidget.mails(both[0])) && !MailStack.talk([ref(came), got]) && MailStack.opens(1, of: 2, talk: true) && !MailStack.opens(0, of: 2, talk: true) && !MailStack.opens(2, of: 3, talk: false) && MailStack.opens(0, of: 2, talk: false), "")
        // What you typed is there again, until it has gone.
        let desk = FileManager.default.temporaryDirectory.appendingPathComponent("mail-desk-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: desk, withIntermediateDirectories: true)
        let one = KeptBits<MailEdit>("e.json", most: 2, in: desk)
        for k in ["a", "b", "c"] { var e = MailEdit(); e.body = k; one[k] = e; Thread.sleep(forTimeInterval: 0.01) }
        one.save()
        let again = KeptBits<MailEdit>("e.json", most: 2, in: desk)
        check("emails: what you typed is kept over a restart, the newest ones", again["a"] == nil && again["b"]?.body == "b" && again["c"]?.body == "c", "")
        try? FileManager.default.removeItem(at: desk)
        // The text as it is typed: as tall as its words, and Send can be called back.
        let short = MailTextView.height("One", 15, width: 400), tall = MailTextView.height("One\nTwo\n", 15, width: 400)
        check("emails: the text is as tall as its lines, an empty last one too", tall > short * 2.6 && tall < short * 3.6 && MailTextView.height(String(repeating: "word ", count: 60), 15, width: 200) > short * 5, "\(short) \(tall)")
        let paper = MailDraft("unit", "Hi", nil), pause = MailDraft.pause
        var sent = 0
        MailDraft.pause = 0.05
        paper.leave { sent += 1 }; paper.back()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let kept = sent
        paper.leave { sent += 1 }; paper.leave { sent += 1 }
        let end = Date().addingTimeInterval(5)
        while sent == 0, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        MailDraft.pause = pause
        check("emails: Send goes once, after the time to call it back", kept == 0 && sent == 1 && paper.leaves == nil, "\(kept) \(sent)")
        // In a window: typed, sent with the keys, called back.
        let live = MailDraft("unit-live", "Hi", nil), pane = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 420), styleMask: [.titled], backing: .buffered, defer: true)
        pane.isReleasedWhenClosed = false
        pane.contentView = NSHostingView(rootView: MailLetter(ref: draft, chat: nil, draft: live).frame(width: 460))
        func box(_ v: NSView?) -> MailTextView? { v.flatMap { $0 as? MailTextView ?? $0.subviews.lazy.compactMap { box($0) }.first } }
        func soon(_ ok: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(5)
            while Date() < end { pane.contentView?.layoutSubtreeIfNeeded(); if ok() { return true }; RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
            return ok()
        }
        _ = soon { box(pane.contentView) != nil }
        if let b = box(pane.contentView) {
            let low = b.frame.height
            pane.makeFirstResponder(b)
            b.setSelectedRange(NSRange(location: 2, length: 0))
            b.insertText(" all,\nten it is.", replacementRange: NSRange(location: NSNotFound, length: 0))
            let typed = live.edit.body, grows = soon { b.frame.height > low * 1.6 }
            check("emails: a draft is typed in where it stands, and grows with its text", typed == "Hi all,\nten it is." && grows, "\(typed ?? "nil") \(low) \(b.frame.height)")
            let keys = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: pane.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)
            let took = keys.map { b.performKeyEquivalent(with: $0) } ?? false, goes = live.leaves != nil, shut = soon { !b.isEditable }
            live.back()
            let open = soon { b.isEditable }
            live.edit.forget()
            let old = soon { b.string == "Hi" }
            check("emails: ⌘↩ sends it, Undo keeps it, and your changes can be taken back", took && goes && shut && open && old && live.leaves == nil, "\(took) \(goes) \(shut) \(open) \(old)")
        } else { check("emails: a draft is typed in where it stands, and grows with its text", false, "no text to type in") }
        pane.contentView = nil
        check("emails: agents are told how people, dates and several of them are written", AgentPrompts.artifacts.contains("date=\"") && AgentPrompts.artifacts.contains("attachments=\"") && AgentPrompts.artifacts.contains("exactly as they stand"), "")
        check("emails: agents are told to say where one stands, and to show it as sent", AgentPrompts.artifacts.contains("only a draft gets Send") && AgentPrompts.artifacts.contains("status=\"sent\""), "")
    }

    // MARK: sizes

    /// How large something stands: as you chose, else as the tag says, else by what it is.
    private static func fits(_ check: (String, Bool, String) -> Void) {
        func said(_ o: [String: String]) -> FileFit { FileFit.said(o) }
        let wide: [Double?] = ["icon", "Small", "medium", "full", "200px", "huge", ""].map { said(["size": $0]).wide }
        let tall: [Double?] = ["420", "scroll", "all", "5", "tall", ""].map { said(["height": $0]).tall }
        check("sizes: the words and numbers a tag can say", wide == [128, 320, 560, 0, 200, nil, nil] && tall == [420, 420, 0, 100, nil, nil] && said([:]) == FileFit(), "\(wide) \(tall)")
        let square = CGSize(width: 1024, height: 1024)
        let small: [Double?] = [FileFit.mark("Project icon", square), FileFit.mark("logo", square), FileFit.mark("Harbor wordmark", CGSize(width: 1200, height: 400))]
        check("sizes: one icon or logo is small by itself", small == [128, 128, 288], "\(small)")
        let large: [Double?] = [FileFit.mark("Meet icon, before and after", CGSize(width: 1020, height: 450)), FileFit.mark("Icons", square), FileFit.mark("Harbor at night", square), FileFit.mark("Icon", CGSize(width: 1600, height: 900)),
                                FileFit.mark("Cloud icon and All / Project sidebar", CGSize(width: 1038, height: 1100)), FileFit.mark("The icon in the sidebar", square), FileFit.mark("New icon", CGSize(width: 1000, height: 1100))]
        check("sizes: a sheet of icons, a before and after and a photo stay large", large.allSatisfy { $0 == nil }, "\(large)")
        let a = FileFits.steps(824, 824), b = FileFits.steps(128, 824), c = FileFits.steps(320, 360)
        let steps: [Double?] = [a.smaller, a.larger, b.smaller, b.larger, c.smaller, c.larger]
        check("sizes: one step smaller, one larger, and back to the whole width", steps == [560, nil, nil, 320, 128, 0], "\(steps)")
        let drawn: [CGFloat] = [FileFit(wide: 560), FileFit(wide: 0), FileFit(wide: 128), FileFit()].map { $0.points(400) }
        check("sizes: never wider than the text", drawn == [400, 400, 128, 400], "\(drawn)")
        let r = Artifacts.split("<artifact path=\"/x/run.log\" title=\"Log\" size=\"medium\" height=\"300\"/>").refs.first, place = FilePlace(chat: UUID(), item: "unit", file: "x")
        let before = r.map { FileFits.shared.of($0, place) }
        FileFits.shared.set(place) { $0.tall = 0 }
        let now = r.map { FileFits.shared.of($0, place) }
        check("sizes: what you chose goes before the tag", before == FileFit(wide: 560, tall: 300) && now == FileFit(wide: 560, tall: 0), "\(String(describing: before)) \(String(describing: now))")
        check("sizes: agents are told to decide it", AgentPrompts.artifacts.contains("size=\"icon\"") && AgentPrompts.artifacts.contains("scrolls inside") && AgentPrompts.artifacts.contains("height=\"420\""), "")
    }

    // MARK: text, tables, names

    private static func words(_ check: (String, Bool, String) -> Void) {
        func kind(_ p: String) -> FileKind { FileKind.of(ArtifactRef(path: p)) }
        check("files: each kind is drawn as what it is", kind("/a.html") == .web && kind("/a.PNG") == .picture && kind("/a.mov") == .video && kind("/a.wav") == .sound && kind("/a.pdf") == .pdf && kind("/a.md") == .words
              && kind("/a.csv") == .table && kind("/a.swift") == .code && kind("/a.json") == .code && kind("/a.zip") == .other && FileKind.of(ArtifactRef(path: "", widget: .linear)) == .widget, "")
        check("files: newer pictures and lossless sounds are what they are too", kind("/a.avif") == .picture && kind("/a.flac") == .sound && kind("/a.txt") == .code, "\(kind("/a.avif")) \(kind("/a.flac"))")
        // More lines than Show all opens in the chat: the rest is said, and one click away.
        let long = FileText.Read(text: (1...5000).map { "l\($0)" }.joined(separator: "\n"), lines: 5000), brief = FileText.Read(text: "a\nb", lines: 2)
        check("files: a very long text ends at 1,500 lines and says so", FileFold.most(long).hasSuffix("\nl1500") && FileFold.most(brief) == "a\nb"
              && FileFold.short(lines: 5000, more: false) == "\(1500.formatted()) of \(5000.formatted()) lines." && FileFold.short(lines: 5000, more: true)?.contains("more than") == true
              && FileFold.short(lines: 900, more: false) == nil && FileFold.short(lines: 900, more: true) != nil, FileFold.short(lines: 5000, more: false) ?? "nil")
        // The screenshots' phones, chosen in the ⋯ under them.
        let shots = ArtifactRef(path: "", widget: .screens, paths: ["/a.png", "/b.png"]), spot = FilePlace(chat: nil, item: "unit-phones", file: "x")
        let first = PhoneFrames.shared.others(shots, spot).map(\.title)
        PhoneFrames.shared.others(shots, spot).first { $0.title == "In Android phones" }?.run()
        PhoneFrames.shared.others(shots, spot).first { $0.title == "White frame" }?.run()
        check("phones: the menu has what they aren't in yet, and what you pick stays", first == ["In Android phones", "In one of each", "White frame"] && PhoneFrames.shared.pick(shots, spot) == .init(device: "android", theme: "light")
              && PhoneFrames.shared.others(shots, spot).map(\.title) == ["In iPhones", "In one of each", "Black frame"], first.joined(separator: ", "))
        // A widget's answer goes to the chat it stands in, also when a fork holds the same text.
        let store = AppModel.shared.sessions, tag = "<artifact kind=\"choose\" paths=\"/a.png|/b.png\" question=\"Which one, unit?\"/>"
        let mine = store.create(provider: .claude, cwd: "/tmp", accountId: "", title: "widget owner"), fork = store.create(provider: .claude, cwd: "/tmp", accountId: "", title: "widget owner, a fork")
        for (k, s) in [mine, fork].enumerated() { s.items = [TItem(kind: .user, text: "x"), TItem(kind: .assistant, text: tag)] + (k == 0 ? [TItem(kind: .user, text: "I pick b.png")] : []); s.updated = Date().addingTimeInterval(Double(k) * 60) }
        if let w = ref(tag) {
            check("widgets: an answer goes to the chat it stands in, not to a copy of it", ArtifactWidgets.owner(of: w, in: mine.id) === mine && ArtifactWidgets.owner(of: w, in: fork.id) === fork
                  && ArtifactWidgets.earlierPick(w, in: mine.id) == "/b.png" && ArtifactWidgets.earlierPick(w, in: fork.id) == nil, "")
            store.delete(mine); store.delete(fork)
            check("widgets: with its chat gone nothing is sent anywhere", ArtifactWidgets.owner(of: w, in: mine.id) == nil && !ArtifactWidgets.send("I pick b.png", for: w, in: mine.id), "")
        }
        let t = FileTable.parse("Name,\"What, and why\",N\n\"Ann \"\"A\"\" Lee\",\"two\nlines\",3\nBo,x\n\n", tab: false)
        check("tables: a .csv with quotes, commas and new lines in cells", t?.header == ["Name", "What, and why", "N"] && t?.rows == [["Ann \"A\" Lee", "two lines", "3"], ["Bo", "x", ""]], "\(String(describing: t?.rows))")
        check("tables: semicolons and tabs", FileTable.parse("a;b;c\n1,5;2;3", tab: false)?.rows == [["1,5", "2", "3"]] && FileTable.parse("a\tb\n1\t2", tab: true)?.rows == [["1", "2"]], "")
        let odd = FileTable.parse("k,v\nsnake_case_name,*x*", tab: false)?.rows.first?.first ?? ""
        check("tables: a cell shows as it is written", String(MarkdownText.inline(odd).characters) == "snake_case_name", odd)
        let md = FileText.read(temp("a.md", "---\ntitle: x\n---\n# Hello\r\nyou\n\n").path), js = FileText.read(temp("a.json", "{\"a\":\"" + String(repeating: "x", count: 200) + "\",\"b\":[1,2]}").path)
        check("text: front matter and line ends of others are left out", md.text == "# Hello\nyou" && md.lines == 2, md.text)
        check("text: JSON on one line is laid out", js.lines > 4 && js.text.contains("\n"), "\(js.lines) lines")
        check("text: a file that isn't there says so", !FileText.read("/nowhere/x.txt").readable, "")

        func ref(_ tag: String) -> ArtifactRef? { Artifacts.pieces(tag).compactMap { p -> ArtifactRef? in if case .file(_, let r) = p { return r }; return nil }.first }
        let mail = ref("<artifact kind=\"email\" to=\"a@b.example\" subject=\"Hours\" body=\"Hi\" status=\"draft\"/>"), pick = ref("<artifact kind=\"choose\" paths=\"/a.png|/b.png\" question=\"Which?\"/>")
        check("the line under a widget doesn't say again what it shows", mail?.caption == "Email" && pick?.caption == "2 pictures" && ref("<artifact path=\"/x/a.png\" title=\"A chart\"/>")?.caption == "A chart" && ref("<artifact path=\"/x/a.png\"/>")?.caption == "a.png",
              "\(mail?.caption ?? "nil"), \(pick?.caption ?? "nil")")
        mails(check)
        fits(check)
        deploys(check)
        var bash = TItem(kind: .permission), edit = TItem(kind: .permission), other = TItem(kind: .permission)
        bash.toolName = "Bash"; edit.toolName = "Edit"; other.toolName = "mcp__crm__send_mail"
        check("approvals ask in plain words", PermissionCard.asks(bash) == "Run this command?" && PermissionCard.asks(edit) == "Change this file?" && PermissionCard.asks(other) == "Allow \(ToolStyle.title(other))?", PermissionCard.asks(other))
        check("agents are told how a page is shown", AgentPrompts.artifacts.contains("exactly as wide as your text") && AgentPrompts.artifacts.contains("never in /tmp") && !AgentPrompts.artifacts.contains("680") && AgentPrompts.artifacts.contains("color-scheme: light dark"), "")

        let page = temp("guess.html", "<p>x</p>"), was = Look.shared.files, width = TranscriptView.Column.last(false)
        Look.shared.files = .page
        FileSizes.shared.note(page.path, FileStamp.of(page), width: width, height: 720)
        let one = FileGuess.height("Here:\n\n<artifact path=\"\(page.path)\"/>\n\n<artifact kind=\"linear\" issues=\"A-1|A-2\"/>")
        Look.shared.files = .card
        let card = FileGuess.height("<artifact path=\"\(page.path)\"/>")
        Look.shared.files = was
        check("how tall a reply will be counts its files as they were", one == 720 + 40 + 66 + 40 && card == 340, "\(one), \(card)")

        let p = MiniPlayer(url: temp("x.wav", "no sound"))
        check("a sound makes its player when it is played", Mirror(reflecting: p).children.first { $0.label == "made" }.map { "\($0.value)" } == "nil", "")
    }

    // MARK: whose the wheel is

    private static func wheel(_ check: (String, Bool, String) -> Void) {
        var w = WheelOwner()
        let a = w.takes(dx: 0, dy: -8, begins: true, plain: false, at: 1)
        w.down = true                   // something that scrolls passes under the pointer
        let b = w.takes(dx: 0, dy: -8, begins: false, plain: false, at: 1.1), c = w.takes(dx: 0, dy: -8, begins: true, plain: false, at: 2), d = w.takes(dx: 0, dy: 8, begins: true, plain: false, at: 3)
        check("wheel: over a page it scrolls the chat, and a flick that began there stays there", a == .chat && b == .chat, "")
        check("wheel: over something that scrolls by itself it scrolls that, in the way it can", c == .page && d == .chat, "")
        var s = WheelOwner()
        check("wheel: sideways stays with the page, also when it turns", s.takes(dx: 9, dy: 1, begins: true, plain: false, at: 1) == .page && s.takes(dx: 0, dy: 7, begins: false, plain: false, at: 1.1) == .page, "")
        var m = WheelOwner()
        check("wheel: fingers resting are nobody's", m.takes(dx: 0, dy: 0, begins: true, plain: false, at: 1) == nil && m.takes(dx: 0, dy: 3, begins: true, plain: false, at: 1.1) == .chat, "")
        var n = WheelOwner()
        n.up = true
        check("wheel: a mouse's wheel is looked at again after a pause", n.takes(dx: 0, dy: 1, begins: false, plain: true, at: 1) == .page && { n.up = false; return n.takes(dx: 0, dy: 1, begins: false, plain: true, at: 1.1) == .page && n.takes(dx: 0, dy: 1, begins: false, plain: true, at: 2) == .chat }(), "")

        // A page whose height follows its window's: every time it has what it asked for, it asks for 80 more.
        var loop = PageClimb(), has: CGFloat = 600, t = 0.0, stuck = false
        for _ in 0..<60 where !stuck {
            t += 0.02
            switch loop.asks(has + 80, has: has, seen: has, at: t) {
            case .give: has += 80
            case .wait: t += PageClimb.pause
            case .never: stuck = true
            }
        }
        check("a page that asks for more each time it gets some keeps the height it first asked for", stuck && loop.first == 680 && has < 1600, "\(has)")
        // A list that opens: every frame a little taller, for a third of a second, whatever it is given.
        var list = PageClimb(), tall: CGFloat = 600, given: CGFloat = 600, ok = true
        t = 100
        for k in 0..<40 {
            t += 0.016
            tall = 600 + CGFloat(min(k, 24)) * 9
            if tall > given || k == 39 { switch list.asks(tall, has: given, seen: given, at: t) { case .give: given = tall; case .wait: break; case .never: ok = false } }
        }
        t += PageClimb.pause
        if list.asks(tall, has: given, seen: given, at: t) == .give { given = tall }
        t += 5
        for k in 1...3 { t += 0.016; if list.asks(tall + CGFloat(k) * 9, has: given, seen: given, at: t) == .never { ok = false }; given = tall + CGFloat(k) * 9 }
        check("a list that opens in a page gets all it asks for, then and later", ok && given == tall + 27, "\(given) of \(tall + 27)")

        let now = 1000.0
        check("pages out of sight go after a while, one you worked in later, one that plays never",
              LivePages.goes([(990, false, false), (995, false, false), (980, true, false), (600, true, false), (100, false, true)], now: now) == [0, 3], "\(LivePages.goes([(990, false, false), (995, false, false), (980, true, false), (600, true, false), (100, false, true)], now: now))")
        check("pages out of sight: at most \(LivePages.spare) wait for it", LivePages.goes((0..<8).map { (999 - Double($0) * 0.1, false, false) }, now: now) == [3, 4, 5, 6, 7], "")
    }

    // MARK: small windows

    private static func frames(_ check: (String, Bool, String) -> Void) {
        typealias F = FloatFrame
        let screen = NSRect(x: 0, y: 0, width: 1500, height: 900), page = F.size(NSSize(width: 784, height: 1400), .web, shape: nil), pic = F.size(NSSize(width: 784, height: 392), .picture, shape: 2)
        check("float: smaller than in the chat, a picture in its shape", page == NSSize(width: 560, height: 440) && pic == NSSize(width: 560, height: 280) && F.size(NSSize(width: 784, height: 80), .words, shape: nil).height == 140, "\(page) \(pic)")
        let at = F.start(NSRect(x: 400, y: 300, width: 784, height: 392), pic, grabbed: nil, screen: screen), out = F.start(NSRect(x: 1300, y: 700, width: 784, height: 392), pic, grabbed: nil, screen: screen)
        check("float: starts where the file was, and stays on the screen", at.midX == 792 && at.midY == 496 && out.maxX <= 1492 && out.maxY <= 892, "\(at) \(out)")
        let g = F.start(nil, pic, grabbed: NSPoint(x: 700, y: 500), screen: screen)
        check("float: dragged out, the strip is under the pointer", g.midX == 700 && g.maxY == 514, "\(g)")
        let b = NSRect(x: 0, y: 0, width: 300, height: 200)
        check("float: edges and corners", F.sides(NSPoint(x: 2, y: 100), in: b) == .left && F.sides(NSPoint(x: 298, y: 198), in: b) == [.right, .top] && F.sides(NSPoint(x: 10, y: 1), in: b) == [.left, .bottom] && F.sides(NSPoint(x: 150, y: 100), in: b).isEmpty, "")
        let r = NSRect(x: 100, y: 100, width: 400, height: 200)
        check("float: the other edges stay", F.dragged(r, .left, by: NSSize(width: -50, height: 9), shape: nil) == NSRect(x: 50, y: 100, width: 450, height: 200)
              && F.dragged(r, [.right, .bottom], by: NSSize(width: 20, height: -30), shape: nil) == NSRect(x: 100, y: 70, width: 420, height: 230) && F.dragged(r, .right, by: NSSize(width: -900, height: 0), shape: nil).width == F.least.width, "")
        let k = F.dragged(r, [.right, .bottom], by: NSSize(width: 100, height: 0), shape: 2), small = F.dragged(r, .right, by: NSSize(width: -390, height: 0), shape: 2)
        check("float: what has a shape keeps it", k == NSRect(x: 100, y: 50, width: 500, height: 250) && small.width / small.height == 2 && small.width >= F.least.width, "\(k) \(small)")
    }

    // MARK: real pages

    /// A window with a tall page of its own to scroll, and web pages in it as a chat has them.
    private final class Desk {
        let window: NSWindow, scroll: NSScrollView, doc: NSView
        final class Flip: NSView { override var isFlipped: Bool { true } }
        init(height: CGFloat = 6000) {
            window = NSWindow(contentRect: NSRect(x: 180, y: 180, width: 760, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .aqua)      // whatever this Mac shows at this hour
            scroll = NSScrollView(frame: window.contentView!.bounds)
            doc = Flip(frame: NSRect(x: 0, y: 0, width: 720, height: height))
            scroll.documentView = doc
            window.contentView = scroll
            window.orderFront(nil)
        }
        func host(_ page: LivePage, y: CGFloat, width: CGFloat = 700) -> PageHost {
            let h = PageHost(frame: NSRect(x: 0, y: y, width: width, height: 300))
            h.width = width
            h.page = page
            doc.addSubview(h)
            return h
        }
        func go(_ y: CGFloat) { scroll.contentView.scroll(to: NSPoint(x: 0, y: y)); scroll.reflectScrolledClipView(scroll.contentView) }
    }

    private static func pages(_ check: (String, Bool, String) -> Void) {
        let desk = Desk()
        defer { desk.window.orderOut(nil) }
        func page(_ name: String, _ html: String) -> LivePage {
            let u = temp(name, html), ref = ArtifactRef(path: u.path)
            return LivePages.shared.page(FilePlace(chat: nil, item: "unit-" + UUID().uuidString, file: ref.id), ref, u)
        }
        func settle(_ p: LivePage, _ want: (CGFloat) -> Bool, _ seconds: Double = 8) { spin(seconds) { want(p.tall(700)) } }

        let plain = page("plain.html", "<!doctype html><meta name=color-scheme content='light dark'><style>body{margin:0;background:#fafafa}</style><div style='height:412px'></div>")
        check("page: 300 points until it has said how tall it is", plain.tall(700) == 300, "\(plain.tall(700))")
        let h = desk.host(plain, y: 0)
        settle(plain) { $0 == 412 }
        check("page: as tall as what is in it", plain.tall(700) == 412 && FileSizes.shared.height(plain.url.path, plain.stamp, width: 700) == 412, "\(plain.tall(700))")
        check("page: its own light ground goes on a light chat", plain.clear && h.layer?.cornerRadius == 0, "")

        plain.web?.evaluateJavaScript("var d=document.createElement('div');d.style.height='300px';document.body.appendChild(d);window.kept=7", completionHandler: nil)
        settle(plain) { $0 == 712 }
        check("page: grows when something in it opens", plain.tall(700) == 712, "\(plain.tall(700))")

        let window = page("window.html", "<!doctype html><style>body{margin:0;min-height:100vh}header{height:60px}main{min-height:100vh}.chart{height:50vh}</style><header></header><main><div class=chart></div></main>")
        _ = desk.host(window, y: 320)
        settle(window) { $0 != 300 }
        spin(0.8)
        check("page: heights by the window's height don't make it grow and grow", window.tall(700) == 360, "\(window.tall(700))")

        let fills = page("fills.html", "<!doctype html><style>html,body,#map{height:100%;margin:0}</style><div id=map></div>")
        _ = desk.host(fills, y: 640)
        settle(fills) { $0 == PageScript.window }
        check("page: one that only fills its window gets a window", fills.tall(700) == PageScript.window, "\(fills.tall(700))")

        let night = page("night.html", "<!doctype html><style>body{margin:0;background:#101014;color:#eee}</style><p>dark only</p>")
        let nh = desk.host(night, y: 900)
        desk.go(700)
        settle(night) { $0 != 300 }
        check("page: a dark ground on a light chat stays, with round corners", !night.clear && nh.layer?.cornerRadius == 10, "clear \(night.clear)")

        // A design's ground carries what is on it: a website stood on the chat's own color, its drawings in boxes.
        let sites = [("blend.html", "body{margin:0;background:#fdfdfd}img{mix-blend-mode:multiply;width:90px;height:90px}", "<p>Plan</p><img>"),
                     ("bands.html", "body{margin:0;background:#fff}section{background:#e8f6d0;height:90px}", "<section>One</section><p>Words</p>"),
                     ("tinted.html", "body{margin:0;background:#fff0da}", "<p>Warm paper</p>")]
        let designs = sites.map { n, css, body in page(n, "<!doctype html><style>\(css)</style>\(body)") }
        for p in designs { _ = desk.host(p, y: 900); settle(p) { $0 != 300 } }
        check("page: a design keeps its own ground", designs.allSatisfy { !$0.clear }, "\(zip(sites, designs).map { ($0.0, $1.clear) })")
        let report = page("report.html", "<!doctype html><meta name=color-scheme content='light dark'><style>body{margin:0;padding:24px;background:#fff}.card{background:#f1f5f9;padding:20px;border-radius:12px}</style><h1>Report</h1><div class=card>One card</div>")
        _ = desk.host(report, y: 900)
        settle(report) { $0 != 300 }
        check("page: a report with cards stands on the chat's", report.clear, "")

        let wide = page("wide.html", "<!doctype html><style>body{margin:0}</style><div style='width:1000px;height:200px'></div>")
        _ = desk.host(wide, y: 960)
        settle(wide) { $0 == 140 }
        check("page: one wider than the text is drawn smaller, all of it", wide.tall(700) == 140 && abs((wide.web?.pageZoom ?? 1) - 0.7) < 0.01, "\(wide.tall(700)), zoom \(wide.web?.pageZoom ?? 0)")

        // Loaded again, a page that fills itself in a moment later keeps its height meanwhile.
        let late = page("late.html", "<!doctype html><style>body{margin:0}</style><div style='height:200px'></div><script>setTimeout(function(){document.body.firstElementChild.style.height='500px'},500)</script>")
        _ = desk.host(late, y: 1300)
        settle(late) { $0 == 500 }
        late.drop()
        late.leave(late.holder!)
        var least = late.tall(700)
        late.sit(in: late.holder!, .reply, width: 700)
        spin(1.2) { least = min(least, late.tall(700)); return false }
        check("page: loaded again, it doesn't shrink before its script has filled it in", least == 500 && late.web != nil, "\(least)")

        // The wheel.
        final class Under: NSView { var got = 0; override func scrollWheel(with e: NSEvent) { got += 1 } }
        let under = Under(frame: h.frame)
        desk.doc.addSubview(under)
        h.removeFromSuperview(); under.addSubview(h)
        spin(4) { plain.web?.superview === h }
        if let web = plain.web, let c = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -12, wheel2: 0, wheel3: 0), let e = NSEvent(cgEvent: c) {
            web.scrollWheel(with: e)
            let chat = under.got
            web.owner = WheelOwner(); web.owner.down = true
            web.scrollWheel(with: e)
            check("page: the wheel goes on to the chat, but not from something that scrolls by itself", chat == 1 && under.got == 1, "\(chat), \(under.got)")
        } else { check("page: the wheel goes on to the chat", false, "no web view") }

        // Out of sight: it goes, and leaves a picture and its height; back in sight it comes again.
        let first = plain.web
        desk.go(5000)
        spin(1)
        check("page: out of sight it is kept for a moment", plain.web === first && plain.awaySince != nil, "")
        LivePages.shared.sweep(now: ProcessInfo.processInfo.systemUptime + LivePages.rest + 1)
        spin(5) { plain.web == nil && plain.still != nil }
        check("page: then its web view goes and a picture stays", plain.web == nil && plain.still != nil && plain.tall(700) == 712, "web \(plain.web != nil), picture \(plain.still?.image.count ?? 0) bytes")
        desk.go(0)
        spin(6) { plain.web != nil && plain.tall(700) == 412 }
        check("page: back in sight it is there again", plain.web != nil && plain.web !== first && plain.tall(700) == 412, "\(plain.tall(700))")

        // The file is written again: loaded again when it is next shown.
        spin(0.4)
        desk.go(5000); spin(0.3)
        _ = temp("plain.html", "<!doctype html><style>body{margin:0}</style><div style='height:222px'></div>")
        desk.go(0)
        settle(plain) { $0 == 222 }
        check("page: a file written again is loaded again", plain.tall(700) == 222, "\(plain.tall(700))")

        // Moved into a window of its own and back: the same web view, with what you did in it.
        plain.web?.evaluateJavaScript("window.kept=7", completionHandler: nil)
        spin(0.2)
        let same = plain.web
        FloatingFiles.shared.lift(plain.ref, plain.place, spot: ScreenSpot(h))
        let panel = FloatingFiles.shared.open[plain.place]
        spin(0.5)
        check("float: a page moves, it isn't loaded again", panel != nil && plain.web === same && same?.window === panel && plain.seat == .window, "")
        check("float: its place in the chat keeps its height", FloatingFiles.shared.height(plain.place) == h.bounds.height, "")
        check("float: the wheel is its own there", same?.inReply == false, "")
        FloatingFiles.shared.back(plain.place)
        h.look()
        spin(2) { same?.superview === h }
        var kept: Any?
        plain.web?.evaluateJavaScript("window.kept") { r, _ in kept = r }
        spin(2) { kept != nil }
        check("float: brought back, it is the same page with what you did in it", plain.web === same && same?.superview === h && (kept as? NSNumber)?.intValue == 7, "\(kept ?? "nil")")
    }

    private static func floats(_ check: (String, Bool, String) -> Void) {
        let store = AppModel.shared.sessions
        let s = store.create(provider: .claude, cwd: NSTemporaryDirectory(), title: "Float test")
        let pic = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cc-page-float.png")
        if let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 200, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
            try? rep.representation(using: .png, properties: [:])?.write(to: pic)
        }
        let ref = ArtifactRef(path: pic.path, title: "Two to one"), place = FilePlace(chat: s.id, item: "a", file: ref.id)
        check("pictures: their shape is read from the head of the file", FilePictures.own(pic.path, width: 700) == CGSize(width: 400, height: 200), "")
        let key = NSApp.keyWindow
        FloatingFiles.shared.lift(ref, place)
        guard let p = FloatingFiles.shared.open[place] else { check("float: a window opens", false, ""); return }
        // Runs nobody should notice put every window under the desktop's icons.
        check("float: over every app, in every space, beside full screen", (p.level == .floating || p.level.rawValue < 0) && p.isVisible && !p.hidesOnDeactivate && p.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary]) && p.styleMask.contains(.nonactivatingPanel), "")
        check("float: it doesn't take the keyboard", NSApp.keyWindow === key && p.becomesKeyOnlyIfNeeded && !p.canBecomeMain, "")
        check("float: a picture keeps its shape", abs(p.frame.width / p.frame.height - 2) < 0.03, "\(p.frame.size)")
        FloatingFiles.shared.lift(ref, place)
        check("float: once for each place", FloatingFiles.shared.open.count == 1, "")
        let two = FilePlace(chat: s.id, item: "b", file: ref.id)
        FloatingFiles.shared.lift(ref, two)
        check("float: several can float, not on top of each other", FloatingFiles.shared.open.count == 2 && FloatingFiles.shared.open[two]?.frame.origin != p.frame.origin, "")
        FloatingFiles.shared.back(two)
        check("float: back into the chat", !FloatingFiles.shared.has(two) && FloatingFiles.shared.has(place), "")
        store.delete(s)
        check("float: it goes with its chat", FloatingFiles.shared.open.isEmpty && !p.isVisible, "")
    }
}
