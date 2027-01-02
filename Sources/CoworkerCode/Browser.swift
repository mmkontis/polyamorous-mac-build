import Foundation
import AppKit
import ImageIO

/// One picture being decoded, at most one waiting. Never make a slow display play back old frames.
private struct BrowserFrame: Sendable {
    let session: String
    let data: String
    let surface: CGSize
    let zoom: Double
    let scrollY: Double

    func decode() -> CGImage? {
        guard let bytes = Data(base64Encoded: data),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}

/// One Chrome DevTools Protocol connection over a WebSocket: commands with replies, and events (on the main queue).
/// Flat mode: page commands go over the browser connection with the sessionId from Target.attachToTarget.
final class CDPSocket: NSObject, @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    private let lock = NSLock()
    private var nextId = 0
    private var pending: [Int: CheckedContinuation<JSON, Error>] = [:]
    private var closed = false
    fileprivate let frames = AsyncStream<BrowserFrame>.makeStream(bufferingPolicy: .bufferingNewest(1))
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
        guard let (id, text) = message(method, params, session) else { throw EngineError("The browser connection is closed.") }
        let response: JSON = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<JSON, Error>) in
            lock.lock(); pending[id] = cont; lock.unlock()
            task.send(.string(text)) { [weak self] err in
                if let err { self?.finish(id, .failure(err)) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.finish(id, .failure(EngineError("\(method) timed out")))
            }
        }
        // Chrome calls hidden tabs "other", as it does some of its own background tasks.
        // Track the exact IDs returned to this connection rather than admitting every "other".
        if method == "Target.createTarget", params.b("hidden") == true, let tab = response.s("targetId") {
            _ = lock.withLock { hidden.insert(tab) }
        }
        return response
    }

    private var hidden = Set<String>()
    func ownsHiddenTab(_ id: String) -> Bool { lock.withLock { hidden.contains(id) } }
    func forgetHiddenTab(_ id: String) { _ = lock.withLock { hidden.remove(id) } }

    private func message(_ method: String, _ params: JSON, _ session: String?) -> (Int, String)? {
        let next: Int? = lock.withLock {
            if closed { return nil }
            nextId += 1
            return nextId
        }
        guard let id = next else { return nil }
        var msg: JSON = ["id": id, "method": method, "params": params]
        if let session { msg["sessionId"] = session }
        return (id, JSONText.encode(msg))
    }

    /// Ordered writes without a round trip between successive keystrokes, wheel ticks or frame acknowledgments.
    func post(_ method: String, _ params: JSON, session: String? = nil) {
        guard let (_, text) = message(method, params, session) else { return }
        task.send(.string(text)) { _ in }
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
                        if method == "Page.screencastFrame", let sid {
                            if let ack = params.n("sessionId") {
                                self.post("Page.screencastFrameAck", ["sessionId": Int(ack)], session: sid)
                            }
                            if let data = params.s("data"), let m = params.d("metadata") {
                                self.frames.continuation.yield(BrowserFrame(session: sid, data: data,
                                    surface: CGSize(width: m.n("deviceWidth") ?? 0, height: m.n("deviceHeight") ?? 0),
                                    zoom: m.n("pageScaleFactor") ?? 1, scrollY: m.n("scrollOffsetY") ?? 0))
                            }
                        } else {
                            DispatchQueue.main.async { self.onEvent?(method, params, sid) }
                        }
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
        frames.continuation.finish()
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

/// Until a preview opens, keep the previous tab out of the way without navigating it.
struct BrowserPageRequest: Identifiable {
    enum State { case opening, unavailable, failed }
    let id = UUID()
    let url: URL
    var state: State = .opening

    /// Only a local page, and only before sending any navigation. Never replay a sign-in or a form.
    var localPage: ArtifactRef? {
        guard state == .unavailable, url.user == nil, url.password == nil, PageTrouble.port(url) != nil,
              let page = PageShots.page(url.absoluteString, in: ""), page.file.isEmpty else { return nil }
        return page.ref()
    }
}

/// Target IDs live only as long as their browser. The panel that opened a tab owns it, including
/// after another tab comes to the front. A link inherits the opener's panel.
struct BrowserTabIndex {
    private(set) var owner: [String: String] = [:]
    private(set) var current: [String: String] = [:]

    mutating func add(_ id: String, to key: String) {
        if owner[id] == nil { owner[id] = key }
    }

    mutating func remember(_ id: String, in key: String) {
        guard owner[id] == key else { return }
        current[key] = id
    }

    mutating func opened(_ id: String, from opener: String) {
        guard let key = owner[opener] else { return }
        add(id, to: key)
        if current[key] == opener { remember(id, in: key) }
    }

    mutating func closed(_ id: String, returningTo opener: String?, remaining: [BrowserTab]) {
        guard let key = owner.removeValue(forKey: id), current[key] == id else { return }
        let mine = remaining.filter { owner[$0.id] == key }
        current[key] = (mine.first { $0.id == opener } ?? mine.last)?.id
    }
}

/// The browser built into Coworker Code: a Chrome page shown live in the app (CDP screencast) that the user can click
/// and type into, and that every chat can use with the app's own tools (BrowserHands.swift).
/// Own Chromium: Chrome in its own headless or standard profile (no window). Harness: the Browser Harness's
/// dedicated Chrome, attached read-only through its debugging port (only when the Harness is running and not paused).
@MainActor
final class BrowserController: ObservableObject {
    static let backendKey = "browserBackend"
    static let enabledKey = "browserEnabled"

    let mode: BrowserMode
    @Published var backend: BrowserBackend { didSet { if mode == .headless { UserDefaults.standard.set(backend.rawValue, forKey: Self.backendKey) } } }
    @Published var enabled: Bool { didSet { if mode == .headless { UserDefaults.standard.set(enabled, forKey: Self.enabledKey) } } }
    @Published var status = ""
    @Published var ready = false
    @Published var starting = false
    // Send pictures straight to the canvases. Redrawing the whole SwiftUI panel on every tick stalls input.
    private let canvases = NSHashTable<BrowserCanvas.CanvasView>.weakObjects()
    private(set) var frame: CGImage?
    private(set) var pageSize = CGSize(width: 1280, height: 900)   // visible CSS pixels, also on a zoomed mobile page
    private(set) var scrollY = 0.0
    private(set) var viewport: BrowserViewport?
    @Published private var previews: [String: BrowserPreview] = [:]
    var preview: BrowserPreview {
        get { backend == .own ? (active.flatMap { previews[$0] } ?? BrowserPreview()) : BrowserPreview() }
        set {
            guard backend == .own, let active, newValue != preview else { return }
            // The device bar adds or removes a row. Combine that layout change with
            // the new preview instead of sending Chrome two different scales.
            let changesBar = preview.enabled != newValue.enabled
            previews[active] = newValue
            requestFit(immediate: !changesBar)
        }
    }
    @Published var tabs: [BrowserTab] = []
    @Published private(set) var active: String?
    @Published private var index = BrowserTabIndex()
    private(set) var panelKey = "pages"
    var panelTabs: [BrowserTab] { tabs(in: panelKey) }
    func tabs(in key: String) -> [BrowserTab] {
        backend == .own ? tabs.filter { index.owner[$0.id] == key } : tabs
    }
    func siblings(of id: String) -> [BrowserTab] {
        guard let key = index.owner[id] else { return [] }
        return tabs(in: key)
    }
    var savedTab: String? {
        guard let id = index.current[panelKey], panelTabs.contains(where: { $0.id == id }) else { return nil }
        return id
    }
    func remember(_ id: String, in key: String) { index.remember(id, in: key) }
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
    /// Only the initial empty page is free. Reserve it before the first navigation can suspend.
    private var startupBlank: String?
    // Chrome refuses to create hidden tabs when it has no frame targets left. Keep a single empty
    // frame for this connection, outside every panel and tool tab list. It never navigates.
    private(set) var standbyFrame: String?

    private(set) var endpoint: String?        // http://127.0.0.1:<port>
    private var proc: Process?
    private var announced: String?
    private(set) var socket: CDPSocket?
    private var pageSession: String? {
        didSet {
            guard oldValue != pageSession else { return }
            releaseKeys(in: oldValue)
            fitTask?.cancel()
            startOver()
            viewport = nil
            frame = nil
            scrollY = 0
            touch = nil
            for v in canvases.allObjects { v.show(nil, size: pageSize) }
        }
    }
    /// For the benchmark: screencast frames received, and when.
    private(set) var frameCount = 0
    private(set) var frameTimes: [Date] = []

    /// The checks give it another one.
    var profileDir: String
    private var casting = true
    static let harnessProfile = Paths.home + "/Library/Application Support/Browser Harness Profile"

    init(mode: BrowserMode = .headless) {
        self.mode = mode
        profileDir = Paths.support.appendingPathComponent(mode.folder).path
        if mode == .standard {
            backend = .own
            enabled = false
            casting = false
            // A hidden standard tab has no native view to give it an initial size.
            fitSize = CGSize(width: 1280, height: 900)
            return
        }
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
        let c: [BrowserBackend] = mode == .headless && Self.harnessConnected ? BrowserBackend.allCases : [.own]
        if c != choices { choices = c }
    }

    static var chromeBinary: String? {
        ["/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
         "/Applications/Chromium.app/Contents/MacOS/Chromium",
         "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    // MARK: start and stop

    /// A reused Chrome may have arbitrary pages open. Never adopt one as this chat's page at startup.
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
            s.onEvent = { [weak self, weak s] m, p, sid in
                if let s, self?.socket === s { self?.event(m, p, sid) }
            }
            s.onClose = { [weak self, weak s] in if self?.socket === s { self?.connectionLost() } }
            Task.detached(priority: .userInitiated) { [weak self, stream = s.frames.stream] in
                for await raw in stream {
                    if let pixels = autoreleasepool(invoking: { raw.decode() }) { await self?.present(pixels, raw) }
                }
            }
            socket = s
            _ = try await s.send("Target.setDiscoverTargets", ["discover": true])
            if mode == .standard {
                // With no startup window there is no initial page. Prepare one before reporting readiness.
                _ = try await createTarget("about:blank", forChat: false, on: s)
            }
            try await refreshTabs()
            guard socket === s else { return }
            if backend == .own {
                let blank = tabs.first { $0.url == "about:blank" }?.id
                if mode == .standard {
                    standbyFrame = blank
                    tabs.removeAll { $0.id == blank }
                } else { startupBlank = blank }
            } else if let first = tabs.first { try await select(first.id) }
            ready = true
            status = backend == .own ? "\(mode.title) Chrome, profile in \(AppInfo.name)'s folder." : "Browser Harness's Chrome."
        } catch {
            status = error.localizedDescription
            stop(quitOwn: mode == .standard)
        }
    }

    func stop(quitOwn: Bool = true) {
        // Own Chromium: close Chrome itself (it may be one reused from an earlier launch, not our child process).
        if quitOwn, backend == .own, let s = socket { Task { _ = try? await s.send("Browser.close", timeout: 3) } }
        socket?.close()
        socket = nil
        resetPanel()
        ready = false
        (ask, touched, inner) = (nil, false, [])
        (login, loginAsks, loginWants) = (nil, [:], [:])
        hands.forget()
        previews.removeAll()
        if quitOwn, let p = proc, p.isRunning { p.terminate() }
        if quitOwn { proc = nil; endpoint = nil; announced = nil }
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
        if let p = proc, p.isRunning {
            if mode == .standard, let ws = announced { return ws }
            if mode == .headless, let ws = try? await Self.browserWS(endpoint ?? "") { return ws }
        }
        let fm = FileManager.default
        try? fm.createDirectory(atPath: profileDir, withIntermediateDirectories: true)
        let portFile = profileDir + "/DevToolsActivePort"
        // Only headless uses Chrome's DevToolsActivePort file. Standard verifies its own child instead.
        if mode == .headless {
            if let ws = await Self.wsFromPortFile(portFile) { endpoint = Self.httpFrom(ws); return ws }
            try? fm.removeItem(atPath: portFile)
        }
        let listener = mode == .standard ? try BrowserListener() : nil
        let p = Process()
        p.executableURL = URL(fileURLWithPath: chrome)
        // Mock keychain: no Keychain prompt; logins made here stay readable by this profile only.
        // The pane already sets the viewport density and exact surface pixels.
        // Without a 1x host surface, Standard applies the Mac's Retina scale again.
        let launch = listener.map { ["--no-startup-window", "--remote-debugging-port=\($0.port)", "--force-device-scale-factor=1"] }
            ?? ["--headless=new", "--remote-debugging-port=0"]
        p.arguments = launch + ["--remote-debugging-address=127.0.0.1",
                       "--user-data-dir=" + profileDir, "--use-mock-keychain", "--no-first-run", "--no-default-browser-check",
                       "--window-size=1280,900", "--disable-background-timer-throttling",
                       "--disable-backgrounding-occluded-windows", "--disable-renderer-backgrounding"]
            + (PageCamera.madeUp && Lifecycle.developerRun ? ["--use-fake-device-for-media-stream"] : []) + (mode == .headless ? ["about:blank"] : [])
        p.standardOutput = FileHandle.nullDevice
        if let listener { listener.listen(p) } else { p.standardError = FileHandle.nullDevice }
        try p.run()
        proc = p
        announced = nil
        for _ in 0..<100 {
            guard proc === p else { throw EngineError("The browser stopped.") }
            if let listener {
                guard p.isRunning else { throw EngineError("Standard Chrome closed before it was ready. Check that its profile is free.") }
                if let ws = listener.url { announced = ws; endpoint = Self.httpFrom(ws); return ws }
            } else if let ws = await Self.wsFromPortFile(portFile) { endpoint = Self.httpFrom(ws); return ws }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if p.isRunning { p.terminate() }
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
        resetPanel()
        previews.removeAll()
        ready = false
        (ask, touched, inner) = (nil, false, [])
        (login, loginAsks, loginWants) = (nil, [:], [:])
        hands.forget()
        status = "The browser closed. Open it again to restart."
    }

    // MARK: tabs and pages

    func refreshTabs(timeout: TimeInterval = 30) async throws {
        guard let s = socket else { return }
        let r = try await s.send("Target.getTargets", timeout: timeout)
        guard socket === s else { return }
        let list = (r.a("targetInfos") as? [JSON]) ?? []
        tabs = list.filter { info in
            guard let id = info.s("targetId"), id != standbyFrame, !(info.s("url") ?? "").hasPrefix("chrome-extension://") else { return false }
            return info.s("type") == "page" || s.ownsHiddenTab(id)
        }
            .compactMap { t in t.s("targetId").map { BrowserTab(id: $0, url: t.s("url") ?? "", title: t.s("title") ?? "") } }
    }

    /// The tab the panel is on its way to. Of two chats clicked one right after the other the last one counts, also when the first
    /// one's page comes later.
    private var heading: String?
    var going: String? { heading ?? active }
    private var revision = 0

    /// Disconnect only the panel. The tab and its independent tool connection keep running.
    /// Clear the canvas and address synchronously, including on the way to a chat with no page.
    private func clearPanel() {
        revision += 1
        heading = nil
        guard pageSession != nil || active != nil || !doing.isEmpty || ask != nil else { return }
        dropMedia()
        if let old = pageSession {
            inner = []
            pageSession = nil
            socket?.post("Page.stopScreencast", [:], session: old)
            socket?.post("Target.detachFromTarget", ["sessionId": old])
        }
        active = nil
        (address, title, loading, doing, login) = ("", "", false, "", nil)
    }

    private func resetPanel() {
        clearPanel()
        startupBlank = nil
        standbyFrame = nil
        index = BrowserTabIndex()
        openedOnce.removeAll()
        tabs = []
    }

    func switchPanel(to key: String) {
        dismissPage()
        clearPanel()
        panelKey = key
    }

    func restoreTab() {
        guard pageRequest == nil, let id = savedTab, id != going else { return }
        let request = revision
        Task {
            guard pageRequest == nil, revision == request, savedTab == id else { return }
            try? await select(id)
        }
    }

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

    func select(_ targetId: String, opening: UUID? = nil) async throws {
        guard let s = socket, panelTabs.contains(where: { $0.id == targetId }) else { return }
        if let opening {
            guard pageRequest?.id == opening else { return }
        } else { dismissPage() }
        index.remember(targetId, in: panelKey)
        clearPanel()
        let request = revision
        heading = targetId
        defer { if request == revision { heading = nil } }
        let r = try await s.send("Target.attachToTarget", ["targetId": targetId, "flatten": true])
        guard let sid = r.s("sessionId") else { throw EngineError("Could not attach to the tab.") }
        // Even a switch away and back to the same target invalidates the first attachment.
        guard request == revision, socket === s, let tab = panelTabs.first(where: { $0.id == targetId }) else {
            s.post("Target.detachFromTarget", ["sessionId": sid])
            return
        }
        pageSession = sid
        active = targetId
        (address, title) = (tab.url, tab.title)
        // Headless: activating paints the tab. Never in the Harness's visible window, where it would take the screen
        // and keyboard from the user (the Harness's own tools guard this; a direct connection would bypass that).
        if backend == .own, mode == .headless { _ = try? await s.send("Target.activateTarget", ["targetId": targetId], timeout: 5) }
        _ = try await s.send("Page.enable", session: sid)
        if mode == .standard {
            // Paint and direct keyboard input to the tab without activating a Chrome window.
            _ = try await s.send("Emulation.setFocusEmulationEnabled", ["enabled": true], session: sid)
        }
        await listenForMedia(sid)
        guard going == targetId, pageSession == sid else { return }
        applyFit()
        if casting { _ = try await s.send("Page.startScreencast", castOptions, session: sid) }
    }

    private var castOptions: JSON { ["format": "jpeg", "quality": 92, "everyNthFrame": 1] }

    /// Keep a parked mode's pages alive without decoding an invisible stream.
    func cast(_ on: Bool) {
        guard casting != on else { return }
        casting = on
        guard let sid = pageSession else { return }
        socket?.post(on ? "Page.startScreencast" : "Page.stopScreencast", on ? castOptions : [:], session: sid)
    }

    private var fitSize: CGSize?
    private var backing: CGFloat = 1
    private var fitTask: Task<Void, Never>?

    func fit(to size: CGSize, backing: CGFloat) {
        guard backend == .own, size.width > 120, size.height > 100, backing > 0 else { return }
        guard size != fitSize || self.backing != backing || viewport == nil else { return }
        let immediate = viewport == nil || self.backing != backing
        (fitSize, self.backing) = (size, backing)
        requestFit(immediate: immediate)
    }

    private func requestFit(immediate: Bool) {
        fitTask?.cancel()
        if immediate { applyFit(); return }
        fitTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(65))
            guard let self, !Task.isCancelled else { return }
            self.applyFit()
        }
    }

    var requestedViewport: BrowserViewport? {
        guard backend == .own, let size = fitSize else { return nil }
        return BrowserViewport(pane: size, backing: backing, preview: preview)
    }

    private func applyFit() {
        guard let next = requestedViewport, next != viewport, let s = socket, let sid = pageSession else { return }
        viewport = next
        s.post("Emulation.setDeviceMetricsOverride", next.metrics, session: sid)
        s.post("Emulation.setVisibleSize", ["width": Int(next.pixels.width), "height": Int(next.pixels.height)], session: sid)
        startOver()
        seeThrough()
    }

    /// The size the last picture has, who waits for one of the right size, and how often the stream was begun anew for it.
    private var inView: CGSize?
    private var sizing: Task<Void, Never>?
    private var again = 0
    /// For the checks: what a busy Mac does to a picture on its way. Nil is a lost one.
    var onTheWay: ((CGImage) -> CGImage?)?

    private func startOver() {
        sizing?.cancel()
        (sizing, inView, again) = (nil, nil, 0)
    }

    /// Chrome keeps a frame back while two are on their way, also the one that shows a new size, and after a change of size or a screenshot
    /// one can come that was made for the size before. A page that stands still sends no other: the old picture stayed, or a blurred one,
    /// until something moved. A stream that begins anew starts with the page as it is.
    private func seeThrough() {
        guard sizing == nil, again < 3 else { return }
        let wait = [350, 700, 1400][again]
        sizing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(wait))
            guard let self, !Task.isCancelled else { return }
            self.sizing = nil
            guard self.casting, let sid = self.pageSession, let right = self.viewport?.pixels, self.inView != right else { return }
            self.again += 1
            self.socket?.post("Page.stopScreencast", [:], session: sid)
            self.socket?.post("Page.startScreencast", self.castOptions, session: sid)
            self.seeThrough()
        }
    }

    func watch(_ v: BrowserCanvas.CanvasView) {
        canvases.add(v)
        v.show(frame, size: pageSize)
    }

    func leave(_ v: BrowserCanvas.CanvasView) { canvases.remove(v) }

    private func present(_ sent: CGImage, _ raw: BrowserFrame) {
        guard raw.session == pageSession, raw.zoom > 0 else { return }
        // A frame from before the resize must not replace the new page or give it the wrong hit targets.
        if let viewport, viewport.pixels != raw.surface { return }
        guard let image = onTheWay == nil ? sent : onTheWay?(sent) else { return }
        // What Chrome says of its size is the page's: only the picture itself tells for which one it was made.
        inView = CGSize(width: image.width, height: image.height)
        if inView == viewport?.pixels { again = 0 } else if viewport != nil { seeThrough() }
        let size = viewport?.size ?? raw.surface
        guard size.width > 0, size.height > 0 else { return }
        pageSize = CGSize(width: size.width / raw.zoom, height: size.height / raw.zoom)
        scrollY = raw.scrollY
        frame = image
        for v in canvases.allObjects { v.show(image, size: pageSize) }
        frameCount += 1
        frameTimes.append(Date())
        if frameTimes.count > 400 { frameTimes.removeFirst(frameTimes.count - 400) }
    }

    @discardableResult
    func newTab(_ address: String, in key: String) async throws -> String {
        guard let url = URL(string: address) else { throw EngineError("Invalid address.") }
        let id = try await make(url, in: key, forChat: false)
        index.remember(id, in: key)
        if panelKey == key { try await select(id) }
        return id
    }

    /// A tab for a chat, which the panel doesn't go to by itself. In a window of its own (none is seen): a page behind another one
    /// in the same window isn't drawn.
    func make(_ url: URL, in key: String, forChat: Bool = true) async throws -> String {
        guard let s = socket else { throw EngineError("The browser is closed.") }
        let first = mode == .standard ? "about:blank" : url.absoluteString
        let id: String
        if let blank = startupBlank, tabs.contains(where: { $0.id == blank && $0.blank }) {
            startupBlank = nil
            id = blank
            index.add(id, to: key)
            if url.absoluteString != "about:blank" { try await hands.go(id, url) }
        } else {
            id = try await createTarget(first, forChat: forChat, on: s)
            index.add(id, to: key)
            try await refreshTabs()
            if first != url.absoluteString { try await hands.go(id, url) }
        }
        guard socket === s, index.owner[id] == key else { throw EngineError("The tab was closed.") }
        return id
    }

    /// Chrome's listener can accept a connection before the first frame target is registered.
    /// Retry only its explicit refusal. A timeout may already have created a tab and must never be replayed.
    private func createTarget(_ first: String, forChat: Bool, on s: CDPSocket) async throws -> String {
        let options = mode.target(first, forChat: forChat)
        for attempt in 0...40 {
            guard socket === s else { throw EngineError("The browser closed.") }
            do {
                guard let id = try await s.send("Target.createTarget", options).s("targetId"), socket === s
                    else { throw EngineError("It opened no tab.") }
                return id
            } catch {
                guard mode.retryCreation(error.localizedDescription, attempt: attempt) else { throw error }
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        throw EngineError("Chrome could not open a background tab.")
    }

    private var openedOnce: [String: [String: String]] = [:]

    /// Runs, started when it doesn't yet. When it can't, `status` says why.
    func up() async -> Bool {
        if !ready, !starting { await start() }
        for _ in 0..<150 where !ready && starting { try? await Task.sleep(for: .seconds(0.1)) }
        return ready
    }

    /// A link opened here: in the empty page it starts with, else in a tab of its own. When it can't start, the panel says why.
    func open(_ url: URL, in panel: String? = nil) async {
        let key = panel ?? panelKey
        if key == panelKey { dismissPage() }
        guard await up() else { return }
        if key == panelKey, let t = panelTabs.first(where: { $0.id == active }), t.blank {
            await navigate(url.absoluteString)
        } else { _ = try? await newTab(url.absoluteString, in: key) }
    }

    @Published private(set) var pageRequest: BrowserPageRequest?

    func dismissPage() {
        if pageRequest != nil { pageRequest = nil }
    }

    /// Set the destination before revealing the pane. A failed or superseded request cannot select
    /// the previous page, even if its tab was once at this address.
    @discardableResult
    func openPreview(_ url: URL) -> Task<Void, Never> {
        let request = BrowserPageRequest(url: url), key = panelKey
        pageRequest = request
        return Task { await showPreview(request, in: key) }
    }

    private func showPreview(_ request: BrowserPageRequest, in key: String) async {
        func current() -> Bool { panelKey == key && pageRequest?.id == request.id }
        guard current() else { return }
        do {
            guard backend == .own, await up(), current(), let connection = socket else {
                if current() { pageRequest?.state = .unavailable }
                return
            }
            // A stalled browser can still have an open socket and a plausible last picture.
            try await refreshTabs(timeout: 3)
            guard current() else { return }
            guard socket === connection else { pageRequest?.state = .unavailable; return }
        } catch {
            if current() { pageRequest?.state = .unavailable }
            return
        }
        do {
            let id: String
            let address = request.url.absoluteString, previous = openedOnce[key]?[address]
            // Only reuse this preview's own tab or the exact page already on screen.
            if let match = panelTabs.first(where: { ($0.id == previous || $0.id == active) && $0.url == address }) {
                id = match.id
            } else {
                id = try await make(request.url, in: key, forChat: false)
            }
            guard current() else { return }
            if active != id || going != id { try await select(id, opening: request.id) }
            guard current() else { return }
            guard active == id else { pageRequest?.state = .failed; return }
            openedOnce[key, default: [:]][address] = id
            dismissPage()
        } catch {
            if current() { pageRequest?.state = .failed }
        }
    }

    func navigate(_ text: String) async {
        var url = text.trimmed
        guard !url.isEmpty, let s = socket else { return }
        if !url.contains("://") && !url.hasPrefix("about:") {
            url = url.contains(".") && !url.contains(" ") ? "https://" + url
                : "https://www.google.com/search?q=" + (url.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? url)
        }
        guard let sid = pageSession else {
            _ = try? await newTab(url, in: panelKey)
            return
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

    private func enqueueInput(_ method: String, _ params: JSON) {
        guard let s = socket, let sid = pageSession else { return }
        s.post(method, params, session: sid)
    }

    /// A capture restores the device metrics of the DevTools session that took it. On a displayed tab
    /// that must be the same session that resized the page to the panel.
    func displaySession(for id: String) -> String? { id == active ? pageSession : nil }

    /// CDP positions follow the emulated surface scale. Deltas and element coordinates stay in CSS points.
    func inputScale(for id: String?) -> Double {
        id == active ? Double(viewport?.scale ?? 1) : 1
    }

    func mouse(_ type: String, x: Double, y: Double, clicks: Int = 1, deltaY: Double = 0, deltaX: Double = 0, dragging: Bool = false) {
        let k = inputScale(for: active)
        var p: JSON = ["type": type, "x": x * k, "y": y * k]
        if type == "mousePressed" { touched = true; loginTouched() }
        if type == "mousePressed" || type == "mouseReleased" { p["button"] = "left"; p["clickCount"] = clicks }
        if type == "mouseMoved" { p["button"] = dragging ? "left" : "none" }
        if type == "mousePressed" || dragging { p["buttons"] = 1 }
        if type == "mouseWheel" { p["deltaX"] = deltaX; p["deltaY"] = deltaY }
        enqueueInput("Input.dispatchMouseEvent", p)
    }

    func type(_ text: String) {
        guard !text.isEmpty else { return }
        touched = true
        loginTouched()
        enqueueInput("Input.insertText", ["text": text])
    }

    /// Ask only on Copy, in an isolated world. A page cannot replace the selection APIs or ask us to write to the Mac.
    private static let selection = """
    (() => {
      if (window !== window.top && !document.hasFocus()) return null;
      let el = document.activeElement;
      while (el?.shadowRoot?.activeElement) el = el.shadowRoot.activeElement;
      if (el instanceof HTMLIFrameElement || el instanceof HTMLFrameElement) return null;
      if (el instanceof HTMLInputElement && el.type === 'password') return '';
      if ((el instanceof HTMLInputElement || el instanceof HTMLTextAreaElement) && el.selectionStart != null)
        return el.value.slice(el.selectionStart, el.selectionEnd);
      return window.getSelection()?.toString() || '';
    })()
    """

    private var copyNumber = 0

    func copySelection(to board: NSPasteboard) {
        guard let s = socket, let sid = pageSession else { return }
        copyNumber += 1
        let number = copyNumber, stamp = board.changeCount, sessions = [sid] + Array(inner)
        Task {
            // Same-process frames appear in the tree. Other sites' frames have their own sessions.
            func frames(_ tree: JSON) -> [String] {
                guard let id = tree.d("frame")?.s("id") else { return [] }
                return [id] + ((tree.a("childFrames") as? [JSON]) ?? []).flatMap(frames)
            }
            for session in sessions {
                guard let tree = try? await s.send("Page.getFrameTree", session: session, timeout: 2).d("frameTree") else { continue }
                for id in frames(tree) {
                    guard socket === s, pageSession == sid, number == copyNumber, board.changeCount == stamp else { return }
                    guard let context = try? await s.send("Page.createIsolatedWorld", ["frameId": id, "worldName": "polyamorous"],
                                                         session: session, timeout: 2).n("executionContextId"),
                          let text = try? await s.send("Runtime.evaluate", ["expression": Self.selection, "contextId": Int(context), "returnByValue": true],
                                                       session: session, timeout: 2).d("result")?.s("value") else { continue }
                    guard !text.isEmpty, socket === s, pageSession == sid, number == copyNumber, board.changeCount == stamp else { return }
                    board.clearContents()
                    board.setString(text, forType: .string)
                    return
                }
            }
        }
    }

    /// The keys you hold down in the page, by their number on the Mac's keyboard, with what lets each go.
    private var keysDown: [UInt16: JSON] = [:]

    func holdsKey(_ keyCode: UInt16) -> Bool { keysDown[keyCode] != nil }

    /// A key goes down, and stays down until `keyUp`. `text` is what it types, `key` what the page calls it.
    func keyDown(_ keyCode: UInt16, _ place: BrowserKeys.Place, key: String, text: String, modifiers: Int, again: Bool) {
        guard pageSession != nil else { return }
        touched = true
        if BrowserKeys.flag(keyCode) == nil { loginTouched() }
        // With Option held, or for more than one letter, the key types nothing by itself: the words follow it.
        let own = modifiers & 7 == 0 && text.utf16.count == 1
        var p: JSON = ["type": own ? "keyDown" : "rawKeyDown", "key": key, "code": place.code, "windowsVirtualKeyCode": place.vk, "nativeVirtualKeyCode": place.vk,
                       "modifiers": modifiers, "location": place.location]
        if place.location == 3 { p["isKeypad"] = true }
        var up = p
        up["type"] = "keyUp"
        keysDown[keyCode] = up
        if again { p["autoRepeat"] = true }
        if own { p["text"] = text; p["unmodifiedText"] = text }
        enqueueInput("Input.dispatchKeyEvent", p)
        if !own, !text.isEmpty { enqueueInput("Input.insertText", ["text": text]) }
    }

    func keyUp(_ keyCode: UInt16, modifiers: Int) {
        guard var p = keysDown.removeValue(forKey: keyCode) else { return }
        p["modifiers"] = modifiers
        enqueueInput("Input.dispatchKeyEvent", p)
    }

    /// The keyboard went elsewhere, or the page did: nobody will tell it that a key came up, and a game would walk on for good.
    func releaseKeys() { releaseKeys(in: pageSession) }

    private func releaseKeys(in session: String?) {
        let all = keysDown.values
        keysDown = [:]
        guard let session else { return }
        for var p in all { p["modifiers"] = 0; socket?.post("Input.dispatchKeyEvent", p, session: session) }
    }

    /// Special keys and editing commands need a key-down followed by a key-up with the same modifiers.
    func key(_ name: String, code: Int, modifiers: Int = 0, command: String? = nil) {
        touched = true
        loginTouched()
        let physical = BrowserTools.key(name)?.code ?? name
        for t in ["rawKeyDown", "keyUp"] {
            var p: JSON = ["type": t, "key": name, "code": physical, "windowsVirtualKeyCode": code, "nativeVirtualKeyCode": code, "modifiers": modifiers]
            if let command, t == "rawKeyDown" { p["commands"] = [command] }
            if name == "Enter" && t == "rawKeyDown" { p["type"] = "keyDown"; p["text"] = "\r" }
            enqueueInput("Input.dispatchKeyEvent", p)
        }
    }

    // MARK: events

    private func event(_ method: String, _ p: JSON, _ sid: String?) {
        switch method {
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
        case "Page.windowOpen":
            // A hidden WebContents has no window to receive a new-tab link. Handle the panel event once,
            // or the chat's own event when its tab is out of sight. Never replay a form or a script popup.
            guard let sid, p.b("userGesture") == true, let url = p.s("url"),
                  let from = sid == pageSession ? active : hands.tab(line: sid),
                  from != active || sid == pageSession else { return }
            let hidden = socket?.ownsHiddenTab(from) == true
            hands.opens(from: from, within: hidden ? BrowserTools.load : 3)
            guard hidden else { return }
            Task { await self.openHiddenLink(url, from: from); self.hands.opened(from: from) }
        case "Target.targetCreated":
            guard let t = p.d("targetInfo"), t.s("type") == "page", let id = t.s("targetId") else { return }
            if slowTab > 0, t.s("openerId") != nil {
                Task { await self.slowed(); self.event(method, p, sid) }
                return
            }
            if !tabs.contains(where: { $0.id == id }) { tabs.append(BrowserTab(id: id, url: t.s("url") ?? "", title: t.s("title") ?? "")) }
            // Creation can precede the reply to make(). A target with no opener is selected by
            // its caller, never by whichever chat happens to be on screen when the event arrives.
            if let from = t.s("openerId") {
                index.opened(id, from: from)
                hands.grew(id, from: from)
                loginWants[from]?.window = id
                if going == from || (going == nil && savedTab == id) { restoreTab() }
            } else if backend == .harness, ready {
                Task { try? await self.select(id) }
            }
        case "Target.targetInfoChanged":
            if let t = p.d("targetInfo"), let id = t.s("targetId") { known(id, t) }
        case "Target.targetDestroyed":
            guard let id = p.s("targetId") else { return }
            socket?.forgetHiddenTab(id)
            previews.removeValue(forKey: id)
            tabs.removeAll { $0.id == id }
            (loginAsks[id], loginWants[id]) = (nil, nil)
            let from = loginWindowClosed(id)
            hands.closed(id)
            index.closed(id, returningTo: from, remaining: tabs)
            if id == going {
                clearPanel()
                restoreTab()
            }
        case "Page.javascriptDialogOpening":
            question(p, sid)
        default:
            break
        }
    }

    /// For the checks: how many seconds the next tab a link opens is in coming, as from a slow site or on a busy Mac.
    var slowTab = 0.0
    private func slowed() async {
        let secs = slowTab
        slowTab = 0
        if secs > 0 { try? await Task.sleep(for: .seconds(secs)) }
    }

    private func openHiddenLink(_ text: String, from: String) async {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              let source = tabs.first(where: { $0.id == from }),
              Self.canFollowHiddenLink(scheme, from: source.url) else { return }
        let link = try? await hands.js(from, """
        (() => { const a = document.activeElement?.closest('a[href]');
          return {url: a && a.target.toLowerCase() === '_blank' && !a.hasAttribute('download') ? a.href : null}; })()
        """, tries: 1)
        await slowed()
        guard link?.s("url") == text, socket?.ownsHiddenTab(from) == true, let key = index.owner[from],
              let id = try? await make(url, in: key) else { return }
        index.opened(id, from: from)
        hands.grew(id, from: from)
        if going == from { try? await select(id) }
    }

    nonisolated static func canFollowHiddenLink(_ scheme: String, from: String) -> Bool {
        scheme == "http" || scheme == "https" || (scheme == "file" && URL(string: from)?.isFileURL == true)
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
