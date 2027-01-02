import AppKit

/// --browser-modes-bench uses the same three tools as a chat, with empty profiles and a local page.
/// No accounts, model calls, Internet requests or personal tabs are needed.
@MainActor
enum BrowserModeBench {
    static let page = """
    <!doctype html><meta charset="utf-8"><title>Mode check</title>
    <style>body{font:18px system-ui}i{display:block;width:40px;height:40px;background:orange}</style>
    <h1>Local form</h1><label>Name <input id="entry"></label>
    <button onclick="document.getElementById('out').textContent='Saved '+document.getElementById('entry').value">Save</button>
    <a target="_blank" href="report.html">Report</a><p id="out"></p><input type="password" aria-label="Secret" value="masked-fixture"><i></i>
    <script>const dot=document.querySelector('i'); function draw(t){dot.style.transform='translateX('+Math.floor(t/5%320)+'px)';requestAnimationFrame(draw)} requestAnimationFrame(draw)</script>
    """

    static func run() async {
        let model = AppModel.shared, modes = model.browsers
        let root = Paths.support.appendingPathComponent("modes-" + UUID().uuidString)
        let file = root.appendingPathComponent("form.html")
        var failures = 0
        func check(_ ok: Bool, _ why: String) {
            if !ok { failures += 1; print("FAIL \(why)") }
        }
        func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
        func median(_ a: [Double]) -> String { a.isEmpty ? "n/a" : String(format: "%.1f", a.sorted()[a.count / 2]) }
        func ref(_ text: String, _ name: String) -> Int {
            guard let r = text.range(of: #"\[\d+\] [a-z ]+ ""# + name + "\"", options: .regularExpression) else { return 0 }
            return Int(text[r].dropFirst().prefix { $0.isNumber }) ?? 0
        }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try page.write(to: file, atomically: true, encoding: .utf8)
            try "<title>Report</title><p>New tab arrived</p>".write(to: root.appendingPathComponent("report.html"), atomically: true, encoding: .utf8)
        } catch { print("FAIL \(error.localizedDescription)"); exit(1) }
        let chat = model.sessions.create(provider: .claude, cwd: root.path, title: "Browser modes")
        chat.items = [TItem(kind: .user, text: "Try the form")]
        model.selection = .session(chat.id)
        let other = UUID()
        let order: [BrowserMode] = ProcessInfo.processInfo.environment["STANDARD_FIRST"] == "1" ? [.standard, .headless] : [.headless, .standard]
        var prior: [BrowserMode: String] = [:]
        var acts: [BrowserMode: [Double]] = [:], switches: [BrowserMode: [Double]] = [:]
        var tabs: [BrowserMode: String] = [:]
        var firstSize: CGSize?
        let bad = await modes.run("browser_read", ["mode": "bad"], chat: chat.id)
        check(bad.failed, "invalid mode")
        for mode in order {
            let b = modes.controller(mode), name = mode.rawValue
            b.profileDir = root.appendingPathComponent(mode.folder).path
            b.backend = .own
            let start = now()
            let open = await modes.run("browser_open", ["url": file.path, "mode": name], chat: chat.id)
            let cold = now() - start
            guard !open.failed, let id = b.hands.tabs[chat.id] else {
                check(false, "\(name) open \(open.text.clipped(180)) \(b.status)")
                continue
            }
            tabs[mode] = id
            check(modes.shown === b && id == b.active && open.text.contains("Local form"), "\(name) shown")
            for _ in 0..<40 where b.frame == nil || b.viewport == nil { try? await Task.sleep(for: .milliseconds(50)) }
            let beforePicture = await b.evaluate("innerWidth + 'x' + innerHeight") as? String
            let seen = await modes.run("browser_read", ["picture": true], chat: chat.id)
            check(!seen.failed && seen.picture != nil && !seen.text.contains("masked-fixture"), "\(name) picture and password field")
            let value = await b.evaluate("String(navigator.webdriver)") as? String ?? "unknown"
            // The live SwiftUI canvas supplies the real viewport. The tool picture must preserve it.
            let width = await b.evaluate("innerWidth") as? Int ?? 0
            let height = await b.evaluate("innerHeight") as? Int ?? 0
            check(beforePicture == "\(width)x\(height)", "\(name) screenshot resized the page from \(beforePicture ?? "unknown") to \(width)x\(height)")
            let size = CGSize(width: width, height: height)
            if firstSize == nil { firstSize = size }
            let timer = now(), count = b.frameCount
            try? await Task.sleep(for: .milliseconds(1300))
            let fps = Double(b.frameCount - count) * 1000 / (now() - timer)
            check(width > 120 && height > 100 && size == firstSize && size == b.viewport?.size && fps > 0 && b.frame != nil, "\(name) live view, width \(width)")
            print("MODE \(name) cold_ms=\(Int(cold.rounded())) webdriver=\(value) viewport=\(width)x\(height) fps=\(Int(fps.rounded()))")
            let denied = await modes.run("browser_act", ["mode": name, "steps": [["do": "close"]] as [JSON]], chat: other)
            check(denied.failed && b.active == id, "\(name) no cross-chat fallback")
            prior[mode] = ""
        }
        if tabs.count == 2 {
            for i in 1...7 {
                for mode in order {
                    let name = mode.rawValue, b = modes.controller(mode)
                    let start = now()
                    let read = await modes.run("browser_read", ["mode": name], chat: chat.id)
                    let time = now() - start
                    let input = ref(read.text, "Name"), button = ref(read.text, "Save")
                    let restored = modes.shown === b && b.active == tabs[mode] && !read.failed && input > 0 && button > 0
                        && (i == 1 || read.text.contains("Saved " + (prior[mode] ?? "")))
                    check(restored, "\(name) restore \(i): \(read.text.clipped(280))")
                    if restored { switches[mode, default: []].append(time) }
                    let word = "\(name)-\(i)"
                    let steps: [JSON] = [["do": "type", "ref": input, "text": word], ["do": "click", "ref": button]]
                    let began = now()
                    let result = await modes.run("browser_act", ["steps": steps], chat: chat.id)
                    let duration = now() - began
                    let ok = !result.failed && result.text.contains("Saved " + word) && !result.text.contains("masked-fixture")
                    check(ok, "\(name) act \(i): \(result.text.clipped(280))")
                    if ok { acts[mode, default: []].append(duration) }
                    prior[mode] = word
                }
            }
            for mode in order {
                let b = modes.controller(mode)
                await modes.choose(mode, chat: chat.id)
                let saved = await b.evaluate("document.getElementById('entry').value") as? String
                check(modes.shown === b && b.active == tabs[mode] && saved == prior[mode], "\(mode) manual switch")
                let a = acts[mode] ?? [], s = switches[mode] ?? []
                print("MODE \(mode.rawValue) form_ms=\(median(a)) forms=\(a.count)/7 resume_read_ms=\(median(s)) resumes=\(s.count)/7")
            }
            let hidden = order[0], visible = modes.shown
            let extra = await modes.run("browser_open", ["mode": hidden.rawValue, "url": file.path, "show": false], chat: other)
            let read = await modes.run("browser_read", ["picture": true], chat: other)
            check(!extra.failed && !read.failed && read.picture != nil && modes.shown === visible &&
                  modes.controller(hidden).hands.tabs[other] != tabs[hidden], "other chat behind panel")
            let explicit = await modes.run("browser_act", ["mode": hidden.rawValue, "steps": [["do": "scroll", "to": "top"]] as [JSON]], chat: chat.id)
            check(!explicit.failed && modes.current == hidden && modes.shown.active == tabs[hidden], "explicit action switch")
            for mode in order {
                let read = await modes.run("browser_read", ["mode": mode.rawValue], chat: chat.id)
                let link: [JSON] = [["do": "click", "ref": ref(read.text, "Report")]]
                let clicked = await modes.run("browser_act", ["steps": link], chat: chat.id)
                let b = modes.controller(mode)
                check(!clicked.failed && clicked.text.contains("New tab arrived") && b.active != tabs[mode] && b.active == b.hands.tabs[chat.id],
                      "\(mode) new tab \(clicked.text.clipped(180))")
            }
        }
        if modes.standard.ready {
            let b = modes.standard
            for tab in b.tabs { await b.closeTab(tab.id) }
            for _ in 0..<40 where !b.tabs.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
            let response = try? await b.socket?.send("Target.getTargets")
            let ids = response?.a("targetInfos") as? [JSON]
            let parked = ids?.contains { $0.s("targetId") == b.standbyFrame && $0.s("url") == "about:blank" } ?? false
            check(parked && b.tabs.isEmpty && b.active == nil, "only an internal blank remains after closing the last Standard tab")
            if ProcessInfo.processInfo.environment["CHECK_IDLE"] == "1" { try? await Task.sleep(for: .seconds(38)) }
            let again = await modes.run("browser_open", ["mode": "standard", "url": file.path], chat: chat.id)
            check(!again.failed && b.tabs.count == 1 && b.active != b.standbyFrame, "reopen Standard after last tab closes")
        }
        modes.stopAll()
        try? await Task.sleep(for: .milliseconds(700))
        print("MODE BENCH \(failures == 0 ? "PASS" : "FAIL") errors=\(failures)")
        exit(failures == 0 ? 0 : 1)
    }
}
