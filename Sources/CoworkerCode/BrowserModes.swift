import AppKit
import Darwin

/// Two independent Chrome profiles. A mode change switches tabs without copying a URL, cookies or form contents.
enum BrowserMode: String, CaseIterable {
    case headless, standard
    var title: String { self == .headless ? "Headless" : "Standard" }
    var folder: String { self == .headless ? "browser-profile" : "browser-profile-standard" }

    func retryCreation(_ message: String, attempt: Int) -> Bool {
        self == .standard && attempt < 40 && message.contains("Hidden target can be created only when remote debugging is enabled")
    }

    func target(_ url: String, forChat: Bool) -> JSON {
        if self == .standard { return ["url": url, "hidden": true, "background": true] }
        return forChat ? ["url": url, "newWindow": true] : ["url": url]
    }
}

/// The mode in a chat and the one on screen can differ. A background chat must never switch the visible panel.
@MainActor
final class BrowserModes: ObservableObject {
    let headless = BrowserController()
    let standard = BrowserController(mode: .standard)
    @Published private(set) var current: BrowserMode = .headless
    var shown: BrowserController { controller(current) }
    private var modeByChat: [UUID: BrowserMode] = [:]
    // A tool can use another mode with show=false without changing the panel the user left.
    private var panelModes: [String: BrowserMode] = [:]
    private var pending: [UUID: (UUID, Task<BrowserHands.Said, Never>)] = [:]

    func controller(_ mode: BrowserMode) -> BrowserController { mode == .standard ? standard : headless }
    /// Discard the old panel's picture (also in the parked profile) before SwiftUI can draw the next chat.
    func follow(_ key: String) {
        guard key != shown.panelKey else { return }
        headless.switchPanel(to: key)
        standard.switchPanel(to: key)
        show(controller(panelModes[key] ?? .headless))
        shown.restoreTab()
    }

    func remember(_ b: BrowserController, for key: String) {
        panelModes[key] = b.mode
        if key == shown.panelKey { show(b) }
    }
    func browser(for chat: UUID) -> BrowserController {
        if let mode = modeOf(chat) { return controller(mode) }
        let m = AppModel.shared
        return m.showDock && m.dockTab == .browser && shown.hands.inView(chat) ? shown : headless
    }

    /// The one with this tab, else the chat's.
    func browser(for chat: UUID, tab: String) -> BrowserController { has(tab) ?? browser(for: chat) }
    private func has(_ tab: String) -> BrowserController? {
        guard !tab.isEmpty else { return nil }
        for b in [headless, standard] where b.tabs.contains(where: { $0.id == tab }) { return b }
        return nil
    }
    /// You closed it. While none of the two runs nobody can say.
    func closed(_ tab: String) -> Bool { !tab.isEmpty && (headless.ready || standard.ready) && has(tab) == nil }
    /// A sign-in there waits for your word (BrowserLogin.swift).
    func asks(_ tab: String) -> Bool { has(tab)?.loginAsks[tab] != nil }

    /// A helper begins in its chat's.
    private func modeOf(_ chat: UUID) -> BrowserMode? { modeByChat[chat] ?? modeByChat[Helper.chat(chat)] }

    private func show(_ b: BrowserController) {
        guard b === controller(b.mode), current != b.mode else { return }
        shown.cast(false)
        current = b.mode
        b.cast(true)
    }

    /// The picker resumes the page the user left in this profile.
    func choose(_ mode: BrowserMode, chat: UUID?) async {
        let b = controller(mode)
        guard b !== shown, AppModel.shared.selectedSession?.id == chat else { return }
        let key = b.panelKey
        if let chat {
            shown.hands.rememberCurrent(chat)
            modeByChat[chat] = mode
        }
        remember(b, for: key)
        guard await b.up(), b === shown, b.panelKey == key, let id = b.savedTab, b.going != id else { return }
        try? await b.select(id)
    }

    func stopAll() { headless.stop(); standard.stop() }

    /// Resolve the default *after* the previous call, even when it started a different process.
    func run(_ tool: String, _ a: JSON, chat id: UUID, call: String? = nil) async -> BrowserHands.Said {
        // A helper that has opened nothing looks at its chat's page, as its chat's agent would.
        let chat = Helper.known(id) && tool != "browser_open" && !BrowserMode.allCases.contains { controller($0).hands.tabs[id] != nil } ? Helper.chat(id) : id
        let previous = pending[chat]?.1, token = UUID()
        let next = Task { () -> BrowserHands.Said in
            _ = await previous?.value
            let explicit = a["mode"] != nil
            let b: BrowserController
            if explicit {
                guard let mode = a.s("mode").flatMap(BrowserMode.init(rawValue:)) else {
                    return .init(text: "Use mode headless or standard.", failed: true)
                }
                b = controller(mode)
            } else if tool == "browser_open", modeOf(chat) == nil {
                b = headless
            } else {
                b = browser(for: chat)
            }
            guard b.backend == .own else {
                return .init(text: "Choose the built-in browser in the side panel first.", failed: true)
            }
            let name = b.mode.rawValue
            if tool != "browser_open" {
                let mine = b.hands.tabs[chat].map { id in b.tabs.contains { $0.id == id } } ?? false
                let visible = b === shown && b.hands.inView(chat) && AppModel.shared.showDock && AppModel.shared.dockTab == .browser
                let ownedElsewhere = b.hands.tabs.contains { $0.key != chat && $0.value == b.active }
                guard mine || (visible && !ownedElsewhere && (!explicit || b === browser(for: chat))) else {
                    return .init(text: "No page for this chat in \(name). Use browser_open with mode \(name) and a URL.", failed: true)
                }
                if explicit, mine, a.b("show") ?? !Helper.known(chat) { await b.hands.bring(chat) }
            }
            var result = await b.hands.run(tool, a, chat: chat, call: call)
            if !result.failed || (explicit && b.hands.tabs[chat] != nil && b === shown) {
                modeByChat[chat] = b.mode
            }
            result.text = "Browser mode: \(name)\n" + result.text
            return result
        }
        pending[chat] = (token, next)
        let result = await next.value
        if pending[chat]?.0 == token { pending[chat] = nil }
        return result
    }
}

/// A regular Chrome instance with no window. Only accept the loopback endpoint announced on our own child's
/// stderr. Another app winning the race for the port cannot cause us to attach to that other browser.
final class BrowserListener: @unchecked Sendable {
    let port: Int
    private let lock = NSLock()
    private var tail = Data()
    private var address: String?
    var url: String? { lock.withLock { address } }

    init() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        let failure = EngineError("Chrome could not reserve a local port.")
        guard fd >= 0 else { throw failure }
        defer { Darwin.close(fd) }
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        var count = socklen_t(a.sin_len)
        let ok = withUnsafeMutablePointer(to: &a) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, count) == 0 && Darwin.getsockname(fd, $0, &count) == 0
            }
        }
        guard ok, a.sin_port != 0 else { throw failure }
        port = Int(UInt16(bigEndian: a.sin_port))
    }

    func listen(_ process: Process) {
        let pipe = Pipe()
        process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return }
            self.take(chunk)
        }
    }

    func take(_ chunk: Data) {
        lock.withLock {
            guard address == nil else { return }
            tail.append(chunk)
            let prefix = "DevTools listening on ws://127.0.0.1:\(port)/devtools/browser/"
            while let end = tail.firstIndex(of: 10) {
                let line = String(decoding: tail[..<end], as: UTF8.self).trimmed
                tail.removeSubrange(...end)
                if line.hasPrefix(prefix), UUID(uuidString: String(line.dropFirst(prefix.count))) != nil {
                    address = String(line.dropFirst("DevTools listening on ".count))
                    tail.removeAll()
                    return
                }
            }
            if tail.count > 512 { tail.removeAll() }
        }
    }
}
