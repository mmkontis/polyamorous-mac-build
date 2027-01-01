import Foundation
import AppKit

/// One Chrome DevTools Protocol connection over a WebSocket: commands with replies, and events (on the main queue).
/// Flat mode: page commands go over the browser connection with the sessionId from Target.attachToTarget.
final class CDPSocket: NSObject, @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    private let lock = NSLock()
    private var nextId = 0
    private var pending: [Int: CheckedContinuation<JSON, Error>] = [:]
    private var closed = false
    var onEvent: ((String, JSON, String?) -> Void)?
    var onClose: (() -> Void)?

    init(url: URL) {
        task = URLSession(configuration: .ephemeral).webSocketTask(with: url)
        task.maximumMessageSize = 64 * 1024 * 1024
        super.init()
        task.resume()
        receive()
    }

    @discardableResult
    func send(_ method: String, _ params: JSON = [:], session: String? = nil, timeout: TimeInterval = 30) async throws -> JSON {
        let next: Int? = lock.withLock {
            if closed { return nil }
            nextId += 1
            return nextId
        }
        guard let id = next else { throw EngineError("The browser connection is closed.") }
        var msg: JSON = ["id": id, "method": method, "params": params]
        if let session { msg["sessionId"] = session }
        let text = JSONText.encode(msg)
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<JSON, Error>) in
            lock.lock(); pending[id] = cont; lock.unlock()
            task.send(.string(text)) { [weak self] err in
                if let err { self?.finish(id, .failure(err)) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.finish(id, .failure(EngineError("\(method) timed out")))
            }
        }
    }

    private func finish(_ id: Int, _ r: Result<JSON, Error>) {
        lock.lock()
        let c = pending.removeValue(forKey: id)
        lock.unlock()
        c?.resume(with: r)
    }

    private func receive() {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure:
                self.shutdown()
            case .success(let m):
                var data: Data?
                switch m {
                case .string(let s): data = s.data(using: .utf8)
                case .data(let d): data = d
                @unknown default: break
                }
                if let data, let j = (try? JSONSerialization.jsonObject(with: data)) as? JSON {
                    if let id = (j["id"] as? NSNumber)?.intValue {
                        if let e = j.d("error") { self.finish(id, .failure(EngineError(e.s("message") ?? "Browser error"))) }
                        else { self.finish(id, .success(j.d("result") ?? [:])) }
                    } else if let method = j.s("method") {
                        let params = j.d("params") ?? [:]
                        let sid = j.s("sessionId")
                        DispatchQueue.main.async { self.onEvent?(method, params, sid) }
                    }
                }
                self.receive()
            }
        }
    }

    private func shutdown() {
        lock.lock()
        let all = pending
        pending = [:]
        let was = closed
        closed = true
        lock.unlock()
        for (_, c) in all { c.resume(throwing: EngineError("The browser connection closed.")) }
        if !was { DispatchQueue.main.async { self.onClose?() } }
    }

    func close() {
        task.cancel(with: .goingAway, reason: nil)
        shutdown()
    }
}

/// Which Chrome the built-in browser shows and agents control.
enum BrowserBackend: String, CaseIterable, Identifiable {
    case own, harness
    var id: String { rawValue }
    var title: String { self == .own ? "\(AppInfo.name)'s Chromium" : "Browser Harness" }
    var short: String { self == .own ? "Own Chromium" : "Harness" }
}

struct BrowserTab: Identifiable, Hashable {
    var id: String
    var url: String
    var title: String
    var blank: Bool { url.isEmpty || url == "about:blank" }
}

/// The browser built into Coworker Code: a Chrome page shown live in the app (CDP screencast) that the user can click
/// and type into, and that every chat can use with the app's own tools (BrowserHands.swift).
/// Own Chromium: Google Chrome started headless with its own profile (no window). Harness: the Browser Harness's
/// dedicated Chrome, attached read-only through its debugging port (only when the Harness is running and not paused).
@MainActor
final class BrowserController: ObservableObject {
    static let backendKey = "browserBackend"
    static let enabledKey = "browserEnabled"

    @Published var backend: BrowserBackend { didSet { UserDefaults.standard.set(backend.rawValue, forKey: Self.backendKey) } }
    @Published var enabled: Bool { didSet { UserDefaults.standard.set(enabled, forKey: Self.enabledKey) } }
    @Published var status = ""
    @Published var ready = false
    @Published var starting = false
    @Published var frame: NSImage?
    @Published var pageSize = CGSize(width: 1280, height: 900)   // CSS pixels of the shown page
    @Published var tabs: [BrowserTab] = []
    @Published var active: String? { didSet { if active != oldValue { AppModel.shared.browserTabChanged(active) } } }
    @Published var address = ""
    @Published var title = ""
    @Published var loading = false
    /// What a chat does here now, and where it pressed last.
    @Published var doing = ""
    @Published var touch: BrowserTouch?
    /// What the page in view asks for: the microphone or the camera (BrowserMedia.swift).
    @Published var ask: BrowserAsk?
    /// The sign-in of the page in view, and the chats that wait for your word on one, by tab (BrowserLogin.swift).
    @Published var login: BrowserLogin?
    @Published var loginAsks: [String: BrowserLogin] = [:]
    var loginNo: Set<String> = []
    /// What chats need a sign-in for, by tab, until you have seen to it.
    var loginWants: [String: LoginWant] = [:]
    /// Sites whose line you put away, until the app quits; tabs a login is being filled in on.
    var loginAway: Set<String> = [], signing: Set<String> = []
    /// For the pictures: the line stays as it was put there.
    var loginPinned = false
    /// You pressed or typed in the page in view.
    var touched = false
    /// Pages of other sites inside the one in view, which have lines of their own.
    private var inner: Set<String> = []
    private(set) lazy var hands: BrowserHands = BrowserHands(self)
    /// Tabs being opened by a chat: the panel doesn't go to them by itself.
    private var making = 0

    private(set) var endpoint: String?        // http://127.0.0.1:<port>
    private var proc: Process?
    private(set) var socket: CDPSocket?
    private var pageSession: String?
    /// For the benchmark: screencast frames received, and when.
    private(set) var frameCount = 0
    private(set) var frameTimes: [Date] = []

    /// The checks give it another one.
    var profileDir = Paths.support.appendingPathComponent("browser-profile").path
    static let harnessProfile = Paths.home + "/Library/Application Support/Browser Harness Profile"

    init() {
        let d = UserDefaults.standard
        let kept = BrowserBackend(rawValue: d.string(forKey: Self.backendKey) ?? "") ?? .own
        // The Harness picked here once and disconnected since: chats must not go on being told to use it.
        let gone = kept == .harness && !Self.harnessConnected
        if gone { d.removeObject(forKey: Self.backendKey); d.set(false, forKey: Self.enabledKey) }
        backend = gone ? .own : kept
        enabled = d.bool(forKey: Self.enabledKey)
    }

    static let harnessServer = "browser-harness-dedicated"
    /// Only a Browser Harness that Claude Code itself still has (~/.claude.json) is one agents may be sent to.
    static var harnessConnected: Bool { JSONText.read(Paths.home + "/.claude.json")?.d("mcpServers")?[harnessServer] != nil }
    /// The browsers to pick from.
    @Published private(set) var choices: [BrowserBackend] = [.own]
    /// Read when the browser is shown or started, never while a page moves: that file can be megabytes.
    func readSetup() {
        let c: [BrowserBackend] = Self.harnessConnected ? BrowserBackend.allCases : [.own]
        if c != choices { choices = c }
    }

    static var chromeBinary: String? {
        ["/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
         "/Applications/Chromium.app/Contents/MacOS/Chromium",
         "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    // MARK: start and stop

    /// Starts (own) or attaches to (Harness) Chrome, then shows its first page.
    func start() async {
        guard !ready, !starting else { return }
        starting = true
        readSetup()
        defer { starting = false }
        do {
            let ws: String
            switch backend {
            case .own: ws = try await launchOwn()
            case .harness: ws = try await attachHarness()
            }
            guard let url = URL(string: ws) else { throw EngineError("Bad browser address.") }
            let s = CDPSocket(url: url)
            s.onEvent = { [weak self] m, p, sid in self?.event(m, p, sid) }
            s.onClose = { [weak self] in self?.connectionLost() }
            socket = s
            _ = try await s.send("Target.setDiscoverTargets", ["discover": true])
            try await refreshTabs()
            if let first = tabs.first {
                try await select(first.id)
            } else {
                try await newTab("about:blank")
            }
            ready = true
            status = backend == .own ? "Own Chromium, headless, profile in \(AppInfo.name)'s folder." : "Browser Harness's Chrome."
        } catch {
            status = error.localizedDescription
            stop(quitOwn: false)
        }
    }

    func stop(quitOwn: Bool = true) {
        // Own Chromium: close Chrome itself (it may be one reused from an earlier launch, not our child process).
        if quitOwn, backend == .own, let s = socket { Task { _ = try? await s.send("Browser.close", timeout: 3) } }
        socket?.close()
        socket = nil
        pageSession = nil
        ready = false
        (ask, touched, inner) = (nil, false, [])
        (login, loginAsks, loginWants) = (nil, [:], [:])
        hands.forget()
        frame = nil
        tabs = []
        active = nil
        if quitOwn, let p = proc, p.isRunning { p.terminate() }
        if quitOwn { proc = nil; endpoint = nil }
    }

    /// Restarts on the other backend (sessions started afterwards get its MCP server).
    func switchBackend(_ b: BrowserBackend) async {
        guard b != backend else { return }
        stop()
        backend = b
        await start()
    }

    private func launchOwn() async throws -> String {
        guard let chrome = Self.chromeBinary else { throw EngineError("No Chrome, Chromium or Edge found in /Applications.") }
        if let p = proc, p.isRunning, let ws = try? await Self.browserWS(endpoint ?? "") { return ws }
        let fm = FileManager.default
        try? fm.createDirectory(atPath: profileDir, withIntermediateDirectories: true)
        let portFile = profileDir + "/DevToolsActivePort"
        // A Chrome left running on this profile from an earlier launch: reuse it.
        if let ws = await Self.wsFromPortFile(portFile) { endpoint = Self.httpFrom(ws); return ws }
        try? fm.removeItem(atPath: portFile)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: chrome)
        // Mock keychain: no Keychain prompt; logins made here stay readable by this profile only.
        p.arguments = ["--headless=new", "--remote-debugging-port=0", "--remote-debugging-address=127.0.0.1",
                       "--user-data-dir=" + profileDir, "--use-mock-keychain", "--no-first-run", "--no-default-browser-check",
                       "--window-size=1280,900", "--disable-background-timer-throttling",
                       "--disable-backgrounding-occluded-windows", "--disable-renderer-backgrounding"]
            + (PageCamera.madeUp && Lifecycle.developerRun ? ["--use-fake-device-for-media-stream"] : []) + ["about:blank"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        proc = p
        for _ in 0..<100 {
            if let ws = await Self.wsFromPortFile(portFile) { endpoint = Self.httpFrom(ws); return ws }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        p.terminate()
        throw EngineError("Chrome started but did not open its debugging port.")
    }

    /// The Harness's Chrome, read-only: never starts or resumes it (a paused Harness is waiting for your sign-in).
    private func attachHarness() async throws -> String {
        if let j = JSONText.read(Self.harnessProfile + "/.harness-manual-signin.json"), (j.s("phase") ?? "manual") != "done" {
            throw EngineError("The Browser Harness is paused for a manual sign-in. Finish it, then run: node ~/Projects/browser-harness-dedicated/browser.mjs manual-resume")
        }
        guard let ws = await Self.wsFromPortFile(Self.harnessProfile + "/DevToolsActivePort") else {
            throw EngineError("The Browser Harness's Chrome isn't running with automation on (it may be paused for a sign-in). Start or resume it, then try again.")
        }
        endpoint = Self.httpFrom(ws)
        return ws
    }

    /// Reads Chrome's DevToolsActivePort file and checks the port answers.
    static func wsFromPortFile(_ path: String) async -> String? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let lines = text.split(separator: "\n").map(String.init)
        guard let port = lines.first.flatMap(Int.init), port > 0, port < 65536 else { return nil }
        return try? await browserWS("http://127.0.0.1:\(port)")
    }

    static func browserWS(_ http: String) async throws -> String {
        guard let u = URL(string: http + "/json/version") else { throw EngineError("Bad address") }
        var r = URLRequest(url: u)
        r.timeoutInterval = 1.5
        let (data, _) = try await URLSession.shared.data(for: r)
        guard let j = (try? JSONSerialization.jsonObject(with: data)) as? JSON, let ws = j.s("webSocketDebuggerUrl") else {
            throw EngineError("No browser at \(http)")
        }
        return ws
    }

    static func httpFrom(_ ws: String) -> String? {
        guard let u = URL(string: ws), let host = u.host, let port = u.port else { return nil }
        return "http://\(host):\(port)"
    }

    private func connectionLost() {
        guard socket != nil else { return }
        socket = nil
        pageSession = nil
        ready = false
        (ask, touched, inner) = (nil, false, [])
        (login, loginAsks, loginWants) = (nil, [:], [:])
        hands.forget()
        status = "The browser closed. Open it again to restart."
    }

    // MARK: tabs and pages

    func refreshTabs() async throws {
        guard let s = socket else { return }
        let r = try await s.send("Target.getTargets")
        let list = (r.a("targetInfos") as? [JSON]) ?? []
        tabs = list.filter { $0.s("type") == "page" && !($0.s("url") ?? "").hasPrefix("chrome-extension://") }
            .compactMap { t in t.s("targetId").map { BrowserTab(id: $0, url: t.s("url") ?? "", title: t.s("title") ?? "") } }
    }

    /// The tab the panel is on its way to. Of two chats clicked one right after the other the last one counts, also when the first
    /// one's page comes later.
    private var heading: String?
    var going: String? { heading ?? active }

    /// Where a tab is and what it is called.
    func known(_ id: String, _ t: JSON) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        let now = BrowserTab(id: id, url: t.s("url") ?? tabs[i].url, title: t.s("title") ?? tabs[i].title)
        if now != tabs[i] { tabs[i] = now }
        if id == active { if address != now.url { address = now.url }; if title != now.title { title = now.title } }
    }

    /// Chrome tells the address of a page at once, but not always the title it gets a moment later: a file kept its name for one.
    private func named(_ id: String) async {
        guard let s = socket, let t = try? await s.send("Target.getTargetInfo", ["targetId": id], timeout: 5).d("targetInfo") else { return }
        known(id, t)
    }

    func select(_ targetId: String) async throws {
        guard let s = socket else { return }
        heading = targetId
        defer { if heading == targetId { heading = nil } }
        if let old = pageSession {
            dropMedia()
            inner = []
            pageSession = nil
            _ = try? await s.send("Page.stopScreencast", session: old, timeout: 5)
            _ = try? await s.send("Target.detachFromTarget", ["sessionId": old], timeout: 5)
        }
        let r = try await s.send("Target.attachToTarget", ["targetId": targetId, "flatten": true])
        guard let sid = r.s("sessionId") else { throw EngineError("Could not attach to the tab.") }
        // Another tab was asked for meanwhile, or this one is here already.
        guard going == targetId, pageSession == nil else { _ = try? await s.send("Target.detachFromTarget", ["sessionId": sid], timeout: 5); return }
        pageSession = sid
        active = targetId
        if let t = tabs.first(where: { $0.id == targetId }) { address = t.url; title = t.title }
        // Headless: activating paints the tab. Never in the Harness's visible window, where it would take the screen
        // and keyboard from the user (the Harness's own tools guard this; a direct connection would bypass that).
        if backend == .own { _ = try? await s.send("Target.activateTarget", ["targetId": targetId], timeout: 5) }
        _ = try await s.send("Page.enable", session: sid)
        await listenForMedia(sid)
        _ = try await s.send("Page.startScreencast", ["format": "jpeg", "quality": 72, "maxWidth": 1600, "maxHeight": 1200, "everyNthFrame": 1], session: sid)
        guard going == targetId else { return }
        if let size = fitSize { applyFit(size) }
    }

    private var fitSize: CGSize?
    private var fitTask: Task<Void, Never>?

    /// Own Chromium: the page takes the pane's size, so it fills the pane at 1:1 like a normal browser window.
    /// (The Harness's Chrome is a visible window of its own, so its size is left alone.)
    func fit(to size: CGSize) {
        guard backend == .own, size.width > 240, size.height > 200 else { return }
        let rounded = CGSize(width: size.width.rounded(), height: size.height.rounded())
        guard rounded != fitSize else { return }
        fitSize = rounded
        fitTask?.cancel()
        fitTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard let self, !Task.isCancelled else { return }
            self.applyFit(rounded)
        }
    }

    private func applyFit(_ size: CGSize) {
        guard backend == .own, let s = socket, let sid = pageSession else { return }
        Task {
            _ = try? await s.send("Emulation.setDeviceMetricsOverride",
                                  ["width": Int(size.width), "height": Int(size.height), "deviceScaleFactor": 1, "mobile": false],
                                  session: sid, timeout: 5)
        }
    }

    func newTab(_ url: String) async throws {
        guard let s = socket else { return }
        let r = try await s.send("Target.createTarget", ["url": url])
        if let id = r.s("targetId") {
            try await refreshTabs()
            try await select(id)
        }
    }

    /// A tab for a chat, which the panel doesn't go to by itself. In a window of its own (none is seen): a page behind another one
    /// in the same window isn't drawn.
    func make(_ url: URL) async throws -> String {
        guard let s = socket else { throw EngineError("The browser is closed.") }
        making += 1
        // Chrome tells of the new tab about when it answers.
        defer { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in MainActor.assumeIsolated { self?.making -= 1 } } }
        guard let id = try await s.send("Target.createTarget", ["url": url.absoluteString, "newWindow": true]).s("targetId") else { throw EngineError("It opened no tab.") }
        try await refreshTabs()
        return id
    }

    private var openedOnce: [String: String] = [:]

    /// Runs, started when it doesn't yet. When it can't, `status` says why.
    func up() async -> Bool {
        if !ready, !starting { await start() }
        for _ in 0..<150 where !ready && starting { try? await Task.sleep(for: .seconds(0.1)) }
        return ready
    }

    /// A link opened here: in the empty page it starts with, else in a tab of its own. When it can't start, the panel says why.
    /// `once`: where that page was opened from the same place before and its tab is still there, that one comes, as you left it.
    func open(_ url: URL, once: Bool = false) async {
        guard await up() else { return }
        if once, let id = openedOnce[url.absoluteString], tabs.contains(where: { $0.id == id }) { if active != id { try? await select(id) }; return }
        defer { if once { openedOnce[url.absoluteString] = active } }
        if let t = tabs.first(where: { $0.id == active }), t.blank { await navigate(url.absoluteString) }
        else { try? await newTab(url.absoluteString) }
    }

    func navigate(_ text: String) async {
        var url = text.trimmed
        guard !url.isEmpty, let s = socket, let sid = pageSession else { return }
        if !url.contains("://") && !url.hasPrefix("about:") {
            url = url.contains(".") && !url.contains(" ") ? "https://" + url
                : "https://www.google.com/search?q=" + (url.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? url)
        }
        loading = true
        _ = try? await s.send("Page.navigate", ["url": url], session: sid)
    }

    func history(_ delta: Int) async {
        guard let s = socket, let sid = pageSession else { return }
        guard let h = try? await s.send("Page.getNavigationHistory", session: sid),
              let entries = h.a("entries") as? [JSON], let index = h.n("currentIndex") else { return }
        let i = Int(index) + delta
        guard i >= 0, i < entries.count, let id = entries[i].n("id") else { return }
        _ = try? await s.send("Page.navigateToHistoryEntry", ["entryId": Int(id)], session: sid)
    }

    func reload() async {
        guard let s = socket, let sid = pageSession else { return }
        _ = try? await s.send("Page.reload", session: sid)
    }

    func closeTab(_ id: String) async {
        guard let s = socket else { return }
        _ = try? await s.send("Target.closeTarget", ["targetId": id])
    }

    /// Runs JavaScript in the shown page and returns its value (for tests and the benchmark).
    func evaluate(_ js: String) async -> Any? {
        guard let s = socket, let sid = pageSession,
              let r = try? await s.send("Runtime.evaluate", ["expression": js, "returnByValue": true, "awaitPromise": true], session: sid) else { return nil }
        return r.d("result")?["value"]
    }

    // MARK: input from the pane

    private var inputTail: Task<Void, Never>?

    /// Input goes out one event after another, in the order it happened (separate tasks could reorder a press and
    /// its release, or text and the Backspace after it).
    private func enqueueInput(_ method: String, _ params: JSON) {
        guard let s = socket, let sid = pageSession else { return }
        let prev = inputTail
        inputTail = Task {
            await prev?.value
            _ = try? await s.send(method, params, session: sid, timeout: 5)
        }
    }

    func mouse(_ type: String, x: Double, y: Double, clicks: Int = 1, deltaY: Double = 0, deltaX: Double = 0) {
        var p: JSON = ["type": type, "x": x, "y": y]
        if type == "mousePressed" { touched = true }
        if type == "mousePressed" || type == "mouseReleased" { p["button"] = "left"; p["clickCount"] = clicks }
        if type == "mouseMoved" { p["button"] = "none" }
        if type == "mouseWheel" { p["deltaX"] = deltaX; p["deltaY"] = deltaY }
        enqueueInput("Input.dispatchMouseEvent", p)
    }

    func type(_ text: String) {
        guard !text.isEmpty else { return }
        touched = true
        enqueueInput("Input.insertText", ["text": text])
    }

    /// Keys that are not text: Enter, Backspace, Tab, Escape, arrows, Delete.
    func key(_ name: String, code: Int) {
        touched = true
        for t in ["rawKeyDown", "keyUp"] {
            var p: JSON = ["type": t, "key": name, "code": name, "windowsVirtualKeyCode": code, "nativeVirtualKeyCode": code]
            if name == "Enter" && t == "rawKeyDown" { p["type"] = "keyDown"; p["text"] = "\r" }
            enqueueInput("Input.dispatchKeyEvent", p)
        }
    }

    // MARK: events

    private func event(_ method: String, _ p: JSON, _ sid: String?) {
        switch method {
        case "Page.screencastFrame":
            guard sid == pageSession, let s = socket, let b64 = p.s("data"), let data = Data(base64Encoded: b64) else { return }
            if let ack = p.n("sessionId") {
                Task { _ = try? await s.send("Page.screencastFrameAck", ["sessionId": Int(ack)], session: sid, timeout: 5) }
            }
            if let img = NSImage(data: data) { frame = img }
            if let m = p.d("metadata"), let w = m.n("deviceWidth"), let h = m.n("deviceHeight"), w > 0, h > 0 {
                pageSize = CGSize(width: w, height: h)
            }
            frameCount += 1
            frameTimes.append(Date())
            if frameTimes.count > 400 { frameTimes.removeFirst(frameTimes.count - 400) }
        case "Page.frameNavigated":
            // Another page: what the last one asked, and your click in it, are gone with it.
            if sid == pageSession, let f = p.d("frame"), f.s("parentId") == nil { dropMedia() }
        case "Runtime.bindingCalled":
            if let sid, sid == pageSession || inner.contains(sid) { mediaAsked(p, session: sid, whole: sid == pageSession) }
        case "Target.attachedToTarget":
            guard sid != nil, sid == pageSession || inner.contains(sid ?? ""), p.d("targetInfo")?.s("type") == "iframe", let its = p.s("sessionId") else { return }
            inner.insert(its)
            Task { await listenForMedia(its) }
        case "Target.detachedFromTarget":
            if let its = p.s("sessionId") { inner.remove(its) }
        case "Page.frameStartedLoading":
            if sid == pageSession { loading = true }
        case "Page.loadEventFired", "Page.frameStoppedLoading":
            if sid == pageSession { loading = false; if let id = active { Task { await self.named(id) } } }
        case "Target.targetCreated":
            guard let t = p.d("targetInfo"), t.s("type") == "page", let id = t.s("targetId") else { return }
            if !tabs.contains(where: { $0.id == id }) { tabs.append(BrowserTab(id: id, url: t.s("url") ?? "", title: t.s("title") ?? "")) }
            let from = t.s("openerId")
            if let from { hands.grew(id, from: from); loginWants[from]?.window = id }
            if Self.follows(opener: from, active: active, making: making > 0, ready: ready) { Task { try? await self.select(id) } }
        case "Target.targetInfoChanged":
            if let t = p.d("targetInfo"), let id = t.s("targetId") { known(id, t) }
        case "Target.targetDestroyed":
            guard let id = p.s("targetId") else { return }
            tabs.removeAll { $0.id == id }
            (loginAsks[id], loginWants[id]) = (nil, nil)
            let from = loginWindowClosed(id)
            hands.closed(id)
            if id == active {
                (ask, touched, inner) = (nil, false, [])
                pageSession = nil
                active = nil
                frame = nil
                if let next = tabs.first(where: { $0.id == from }) ?? tabs.last { Task { try? await self.select(next.id) } }
            }
        case "Page.javascriptDialogOpening":
            question(p, sid)
        default:
            break
        }
    }

    /// Whether the panel goes to a tab that has just come: one opened by the page in view, or by a program that uses this browser.
    /// Not one that a chat opens, which says itself whether it is shown, nor one from a page out of sight.
    nonisolated static func follows(opener: String?, active: String?, making: Bool, ready: Bool) -> Bool {
        if let opener { return opener == active }
        return ready && !making
    }

    /// An alert, or a question with yes and no, holds the page until it is answered; without a window Chrome shows none, and the
    /// page stood still for good. A chat at work there answers its own, else you do.
    private func question(_ p: JSON, _ sid: String?) {
        guard let s = socket, let sid else { return }
        let line = hands.tab(line: sid), kind = p.s("type") ?? "", words = p.s("message") ?? ""
        func say(_ yes: Bool, _ text: String? = nil) {
            var a: JSON = ["accept": yes]
            if let text { a["promptText"] = text }
            Task { _ = try? await s.send("Page.handleJavaScriptDialog", a, session: sid, timeout: 5) }
        }
        if let line { if let yes = hands.dialog(p, tab: line) { say(yes) } else if line != active { say(kind == "alert" || kind == "beforeunload") }; return }
        guard sid == pageSession, active.map(hands.atWork) != true else { return }
        guard kind != "beforeunload", let w = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain && !($0 is NSPanel) }), w.attachedSheet == nil else { return say(kind == "beforeunload" || kind == "alert") }
        let a = NSAlert()
        a.messageText = words.clipped(600)
        a.informativeText = ToolStyle.site(address)
        a.addButton(withTitle: "OK")
        if kind != "alert" { a.addButton(withTitle: "Cancel") }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        if kind == "prompt" { field.stringValue = p.s("defaultPrompt") ?? ""; a.accessoryView = field }
        a.beginSheetModal(for: w) { r in MainActor.assumeIsolated { say(r == .alertFirstButtonReturn, kind == "prompt" ? field.stringValue : nil) } }
    }

    /// Frames per second over the last `seconds` (for the benchmark and the status line).
    func fps(over seconds: Double = 3) -> Double {
        let since = Date().addingTimeInterval(-seconds)
        return Double(frameTimes.filter { $0 > since }.count) / seconds
    }

    // MARK: what agents get

    /// The Browser Harness shown here has tools of its own, set up in every profile. For this app's own browser: BrowserTools.hint.
    var agentHint: String? {
        guard enabled, ready, backend == .harness else { return nil }
        return "Coworker Code shows the Browser Harness live. For web pages, use the `browser-harness-dedicated` MCP tools; the user watches that browser in the app."
    }
}
