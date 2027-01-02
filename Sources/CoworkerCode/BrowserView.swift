import SwiftUI
import AppKit

/// The browser pane: back, forward, reload, address bar, tabs and the live page, which takes clicks, scrolling and
/// typing. A chat can use the same page while you watch (BrowserHands.swift).
struct BrowserPane: View {
    @ObservedObject var browsers: BrowserModes

    var body: some View {
        BrowserContents().environmentObject(browsers.shown).id(browsers.current)
    }
}

private struct BrowserContents: View {
    @EnvironmentObject var browser: BrowserController
    @State private var editing = ""
    @FocusState private var addressFocused: Bool
    /// Capture the chosen site when the sheet opens, even if a chat navigates away.
    private enum Sheet: Identifiable {
        case profile(URL), passwords(String?), save(String)
        var id: String {
            switch self {
            case .profile: return "profile"
            case .passwords: return "passwords"
            case .save: return "save"
            }
        }
    }
    @State private var sheet: Sheet?

    var body: some View {
        if let request = browser.pageRequest {
            opening(request).id(request.id)
        } else {
            contents
        }
    }

    /// Hide the old canvas, its address and its login controls together.
    private func opening(_ request: BrowserPageRequest) -> some View {
        let local = request.localPage
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                if request.state == .opening { ProgressView().controlSize(.small) }
                if local != nil {
                    Text("Local preview").foregroundStyle(.secondary)
                        .help("Chrome did not respond. This page uses the local preview’s separate sign-in.")
                }
                Text(ToolStyle.site(request.url.absoluteString))
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                if request.state != .opening {
                    Button(local == nil ? "Retry" : "Try Chrome") { browser.openPreview(request.url) }
                        .buttonStyle(.borderless)
                }
                QuietIcon(symbol: "xmark", size: 12, help: "Back to browser tabs") { browser.dismissPage() }
            }
            .font(.system(size: 12)).padding(.horizontal, 10).frame(height: 34)
            Divider().opacity(0.5)
            if let local {
                AddressInPanel(ref: local, url: request.url)
            } else {
                Text(request.state == .opening ? "Opening page…" : "The browser couldn’t open this page.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var contents: some View {
        VStack(spacing: 0) {
            toolbar
            Divider().opacity(0.5)
            if browser.ready, browser.preview.enabled {
                BrowserDeviceBar(preview: $browser.preview)
                Divider().opacity(0.5)
            }
            if let a = browser.ask {
                BrowserAskLine(ask: a)
                Divider().opacity(0.5)
            }
            if browser.ready, let l = browser.loginLine {
                BrowserLoginLine(login: l, add: { sheet = .save(VaultSites.host(l.origin) ?? l.site) },
                                 bring: { sheet = .passwords(URL(string: l.origin).flatMap(LoginImport.site)) })
                Divider().opacity(0.5)
            }
            ZStack {
                if browser.ready {
                    BrowserCanvas(browser: browser)
                    if browser.active == nil, browser.panelTabs.isEmpty {
                        Text("Enter an address or search above")
                            .font(.callout).foregroundStyle(.secondary)
                            .allowsHitTesting(false)
                    }
                } else {
                    VStack(spacing: 10) {
                        if browser.starting { ProgressView().controlSize(.small) }
                        Text(browser.starting ? "Starting \(browser.backend.title)…"
                             : (browser.status.isEmpty ? "The built-in browser is off." : browser.status))
                            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 340)
                        if !browser.starting {
                            Button("Start \(browser.backend.short)") { browser.enabled = true; Task { await browser.start() } }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            footer
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: browser.address) { if !addressFocused { editing = browser.address } }
        .sheet(item: $sheet) { choice in
            switch choice {
            case .save(let site): NewVaultItemSheet(site: site)
            case .passwords(let site): ImportPasswordsSheet(site: site)
            case .profile(let url): BrowserProfileSheet(url: url)
            }
        }
        // A form can come without another page.
        .task(id: browser.active) {
            while !Task.isCancelled {
                if NSApp.occlusionState.contains(.visible) || Lifecycle.developerRun { await browser.lookForLogin() }
                // A password is pasted and sent in less than that.
                try? await Task.sleep(for: .seconds(browser.active.flatMap { browser.loginWants[$0] } == nil ? 1.2 : 0.4))
            }
        }
        .task {
            editing = browser.address
            browser.readSetup()
            if browser.enabled, !browser.ready { await browser.start() }
        }
    }

    var toolbar: some View {
        HStack(spacing: 4) {
            Group {
                Button { Task { await browser.history(-1) } } label: { Image(systemName: "chevron.left").frame(width: 22, height: 22) }
                    .help("Back")
                Button { Task { await browser.history(1) } } label: { Image(systemName: "chevron.right").frame(width: 22, height: 22) }
                    .help("Forward")
                Button { Task { await browser.reload() } } label: { Image(systemName: "arrow.clockwise").frame(width: 22, height: 22) }
                    .help("Reload")
            }
            .disabled(!browser.ready || browser.active == nil)
            TextField("Address or search", text: $editing)
                .textFieldStyle(.roundedBorder)
                .focused($addressFocused)
                .onSubmit {
                    let key = browser.panelKey, text = editing
                    Task { if browser.panelKey == key { await browser.navigate(text) } }
                }
                .disabled(!browser.ready)
            if browser.backend == .own {
                Button { browser.preview.enabled.toggle() } label: {
                    Image(systemName: "macbook.and.iphone")
                        .foregroundStyle(browser.preview.enabled ? Color.accentColor : Color.primary)
                        .frame(width: 26, height: 22)
                }
                .disabled(!browser.ready || browser.active == nil)
                .help(browser.preview.enabled ? "Return to full pane" : "Preview devices and aspect ratios")
                .accessibilityLabel(browser.preview.enabled ? "Return to full pane" : "Preview devices and aspect ratios")
            }
            Menu {
                ForEach(browser.panelTabs) { t in
                    Button { Task { try? await browser.select(t.id) } } label: {
                        Text((t.id == browser.active ? "✓ " : "") + (t.title.isEmpty ? t.url : t.title).clipped(60))
                    }
                }
                Divider()
                Button("New Tab") {
                    let key = browser.panelKey
                    Task { try? await browser.newTab("about:blank", in: key) }
                }
                if let a = browser.active { Button("Close This Tab") { Task { await browser.closeTab(a) } } }
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "square.on.square")
                    if browser.panelTabs.count > 1 { Text("\(browser.panelTabs.count)").font(.caption2.monospacedDigit()) }
                }
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .disabled(!browser.ready)
            .help("Tabs")
            Menu {
                Button("Open in Profile…") { if let page = BrowserProfiles.page(browser.address) { sheet = .profile(page) } }
                    .disabled(!browser.ready || BrowserProfiles.page(browser.address) == nil)
                Button("Import Passwords…") { sheet = .passwords(nil) }
                Divider()
                if browser.choices.count > 1 {
                    Picker("Browser", selection: Binding(get: { browser.backend }, set: { b in Task { await browser.switchBackend(b) } })) {
                        ForEach(browser.choices) { b in Text(b.title).tag(b) }
                    }
                    .pickerStyle(.inline)
                    Divider()
                }
                if let o = browser.mediaAllowedHere {
                    Button("Take Back the Microphone and Camera Here") { browser.takeMediaBack(o) }
                    Divider()
                }
                if let o = browser.loginAllowedHere {
                    Button("Ask Again Before Chats Sign In Here") { BrowserLogins.allow(o, nil) }
                    Divider()
                }
                if browser.ready {
                    Button(browser.backend == .own ? "Quit " + browser.mode.title + " Chrome" : "Detach from the Harness") { browser.enabled = false; browser.stop() }
                } else {
                    Button("Start") { browser.enabled = true; Task { await browser.start() } }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Profiles, passwords and browser settings")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8).padding(.vertical, 6)
    }

    var footer: some View {
        HStack(spacing: 6) {
            Circle().fill(browser.ready ? Color.green : Color.secondary.opacity(0.5)).frame(width: 6, height: 6)
            if browser.backend == .own {
                Menu {
                    Picker("Chrome mode", selection: Binding(get: { browser.mode }, set: { mode in
                        let m = AppModel.shared, chat = m.selectedSession?.id
                        Task { await m.browsers.choose(mode, chat: chat) }
                    })) {
                        ForEach(BrowserMode.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
                    }.pickerStyle(.inline)
                } label: {
                    HStack(spacing: 3) { Text(browser.mode.title); Image(systemName: "chevron.down").font(.system(size: 8)) }
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Chrome mode, " + browser.mode.title)
                .help("Switch between Headless and Standard Chrome. Each keeps its own tabs and logins.")
            } else {
                Text(browser.backend.short)
            }
            if browser.loading { ProgressView().controlSize(.mini) }
            Text(browser.title).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 6)
            // What a chat does here, as it does it.
            if !browser.doing.isEmpty { Text(browser.doing).foregroundStyle(Theme.text1).lineLimit(1).layoutPriority(1) }
            else if browser.ready, browser.backend == .harness { Text("Agents: Harness tools") }
        }
        .font(.caption2).foregroundStyle(.secondary)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .help(browser.backend == .own
              ? "Chrome in the background, with a separate profile for each mode in \(AppInfo.name)'s folder. Every chat can open pages here and use them while you watch."
              : "The Browser Harness's dedicated Chrome, shown here. Agents use its `browser-harness-dedicated` MCP tools.")
    }
}

/// One row only while previewing. Turn the frame off to use the whole width without changing the layout.
private struct BrowserDeviceBar: View {
    @Binding var preview: BrowserPreview

    var body: some View {
        HStack(spacing: 4) {
            HStack(spacing: 1) {
                ForEach(BrowserPreview.Device.allCases, id: \.self) { device in
                    Button { preview.choose(device) } label: {
                        Image(systemName: device.symbol)
                            .frame(width: 25, height: 22)
                            .foregroundStyle(preview.device == device ? Color.accentColor : Color.secondary)
                            .background(preview.device == device ? Color.accentColor.opacity(0.13) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(device.rawValue)
                    .accessibilityAddTraits(preview.device == device ? .isSelected : [])
                    .help(device.rawValue)
                }
            }
            Spacer(minLength: 0)
            let size = preview.size
            let dimensions = "\(Int(size.width)) × \(Int(size.height))"
            ViewThatFits(in: .horizontal) {
                Text("\(preview.device.rawValue)  \(dimensions)").fixedSize()
                Text(dimensions).fixedSize()
                EmptyView()
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Menu {
                Picker("Aspect Ratio", selection: Binding(get: { preview.ratio }, set: {
                    preview.rotated = false
                    preview.ratio = $0
                })) {
                    ForEach(BrowserPreview.Ratio.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "aspectratio")
                    Text(preview.ratio.rawValue).font(.caption.monospacedDigit())
                }
            }
            .menuStyle(.borderlessButton).fixedSize().help("Aspect ratio")
            Button { preview.rotate() } label: { Image(systemName: "rotate.right").frame(width: 22, height: 22) }
                .disabled(preview.ratio == .square).help("Rotate device").accessibilityLabel("Rotate device")
            Button { preview.framed.toggle() } label: {
                Image(systemName: "rectangle.inset.filled").frame(width: 22, height: 22)
                    .foregroundStyle(preview.framed ? Color.accentColor : Color.secondary)
            }
            .help(preview.framed ? "Hide device frame" : "Show device frame")
            .accessibilityLabel(preview.framed ? "Hide device frame" : "Show device frame")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8).padding(.vertical, 4)
    }
}

/// AppKit asks views about shortcuts before keyDown. Only the page with the keyboard can take them.
@MainActor
enum BrowserEditing {
    static func shortcut(_ event: NSEvent, in page: NSView) -> Bool {
        guard event.type == .keyDown, let window = page.window,
              FocusOnClick.page(containing: window.firstResponder) === page else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags == .command else { return false }
        let action: Selector
        switch SideKeys.letter(event) {
        case "c": action = #selector(NSText.copy(_:))
        case "v": action = #selector(NSText.paste(_:))
        case "a": action = #selector(NSResponder.selectAll(_:))
        default: return false
        }
        return NSApp.sendAction(action, to: page, from: nil)
    }

    static func focus(_ page: NSView) {
        BoxCursor.stop()
        guard let w = page.window, FocusOnClick.page(containing: w.firstResponder) !== page else { return }
        w.makeFirstResponder(page)
    }
}

/// The live page: draws the latest screencast frame scaled to fit, and turns clicks, drags, scrolling and keys into
/// Chrome input events at the matching page coordinates.
struct BrowserCanvas: NSViewRepresentable {
    @ObservedObject var browser: BrowserController

    func makeNSView(context: Context) -> CanvasView {
        let v = CanvasView()
        v.browser = browser
        return v
    }

    func updateNSView(_ v: CanvasView, context: Context) {
        v.preview = browser.preview
        v.touch = browser.touch
    }

    final class CanvasView: NSView {
        weak var browser: BrowserController?
        // The window checks use their own pasteboard.
        var pasteboard: NSPasteboard = .general
        private let picture = CALayer(), dot = CALayer()
        var preview = BrowserPreview() {
            didSet { if preview != oldValue { needsLayout = true; needsDisplay = true } }
        }
        var pageSize = CGSize(width: 1280, height: 900)
        /// Where a chat pressed a moment ago.
        var touch: BrowserTouch? { didSet { if touch != oldValue { needsLayout = true } } }
        private var lastMove = Date.distantPast
        private var tracking: NSTrackingArea?
        /// The window loses the keyboard: another app, a menu, a panel.
        private var blur: NSObjectProtocol?

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            picture.masksToBounds = true
            picture.cornerCurve = .continuous
            layer?.addSublayer(picture)
            dot.cornerRadius = 13
            dot.borderWidth = 2
            dot.isHidden = true
            layer?.addSublayer(dot)
        }
        required init?(coder: NSCoder) { nil }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            fit()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let blur { NotificationCenter.default.removeObserver(blur); self.blur = nil }
            guard let window else { browser?.releaseKeys(); browser?.leave(self); return }
            blur = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.browser?.releaseKeys() }
            }
            browser?.watch(self)
            fit()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            fit()
        }

        private func fit() {
            guard let window else { return }
            browser?.fit(to: bounds.size, backing: window.backingScaleFactor)
            needsLayout = true
            needsDisplay = true
        }

        func show(_ image: CGImage?, size: CGSize) {
            if size != pageSize { pageSize = size; needsLayout = true; needsDisplay = true }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            picture.contents = image
            CATransaction.commit()
        }

        /// Where the page is drawn inside the view.
        var pageRect: CGRect {
            preview.screen(in: bounds, page: pageSize, backing: window?.backingScaleFactor ?? 1)
        }

        private var radius: CGFloat {
            guard preview.enabled && preview.framed else { return 0 }
            switch preview.device {
            case .mobile: return min(22, min(pageRect.width, pageRect.height) * 0.065)
            case .tablet: return 9
            case .laptop, .desktop: return 3
            }
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let r = pageRect
            picture.frame = r
            picture.cornerRadius = radius
            dot.isHidden = touch == nil
            if let t = touch {
                dot.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.28).cgColor
                dot.borderColor = NSColor.controlAccentColor.cgColor
                dot.frame = CGRect(x: r.minX + t.x * r.width / pageSize.width - 13,
                                   y: r.minY + t.y * r.height / pageSize.height - 13, width: 26, height: 26)
            }
            CATransaction.commit()
        }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.windowBackgroundColor.setFill()
            bounds.fill()
            guard preview.enabled && preview.framed else { return }
            let r = pageRect, edge: CGFloat = preview.device.handheld ? 7 : 5
            let shell = r.insetBy(dx: -edge, dy: -edge), corner = radius + edge
            let rim = NSBezierPath(roundedRect: shell, xRadius: corner, yRadius: corner)
            let metal = NSColor(white: 0.63, alpha: 1)
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 8
            shadow.shadowOffset = CGSize(width: 0, height: -3)
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
            shadow.set()
            NSColor(white: 0.075, alpha: 1).setFill()
            rim.fill()
            NSGraphicsContext.restoreGraphicsState()
            metal.setStroke()
            rim.lineWidth = 1
            rim.stroke()
            metal.setFill()
            if preview.device == .laptop {
                let base = CGRect(x: shell.minX - 13, y: shell.maxY - 2, width: shell.width + 26, height: 6)
                NSBezierPath(roundedRect: base, xRadius: 3, yRadius: 3).fill()
            } else if preview.device == .desktop {
                CGRect(x: shell.midX - 12, y: shell.maxY, width: 24, height: 21).fill()
                let base = CGRect(x: shell.midX - 35, y: shell.maxY + 20, width: 70, height: 4)
                NSBezierPath(roundedRect: base, xRadius: 2, yRadius: 2).fill()
            }
        }

        override func updateTrackingAreas() {
            if let t = tracking { removeTrackingArea(t) }
            let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
            addTrackingArea(t)
            tracking = t
            super.updateTrackingAreas()
        }

        private func page(_ e: NSEvent) -> (Double, Double)? {
            page(at: convert(e.locationInWindow, from: nil))
        }

        func page(at p: CGPoint) -> (Double, Double)? {
            let r = pageRect
            guard r.contains(p), !r.isEmpty else { return nil }
            return (Double((p.x - r.minX) * pageSize.width / r.width), Double((p.y - r.minY) * pageSize.height / r.height))
        }

        override func mouseDown(with e: NSEvent) {
            guard let (x, y) = page(e) else { return }
            BrowserEditing.focus(self)
            browser?.mouse("mousePressed", x: x, y: y, clicks: e.clickCount)
        }

        override func mouseUp(with e: NSEvent) {
            guard let (x, y) = page(e) else { return }
            browser?.mouse("mouseReleased", x: x, y: y, clicks: e.clickCount)
        }

        override func mouseDragged(with e: NSEvent) {
            guard let (x, y) = page(e) else { return }
            browser?.mouse("mouseMoved", x: x, y: y, dragging: true)
        }

        override func mouseMoved(with e: NSEvent) {
            guard Date().timeIntervalSince(lastMove) > 0.008, let (x, y) = page(e) else { return }
            lastMove = Date()
            browser?.mouse("mouseMoved", x: x, y: y)
        }

        override func scrollWheel(with e: NSEvent) {
            guard let (x, y) = page(e) else { return }
            let k: CGFloat = (e.hasPreciseScrollingDeltas ? 1 : 12) * pageSize.height / pageRect.height
            browser?.mouse("mouseWheel", x: x, y: y, deltaY: Double(-e.scrollingDeltaY * k), deltaX: Double(-e.scrollingDeltaX * k))
        }

        // These are also the Edit menu's actions. A Chrome process without a window has its own clipboard.
        @objc func copy(_ sender: Any?) { browser?.copySelection(to: pasteboard) }
        @objc func paste(_ sender: Any?) {
            if let text = pasteboard.string(forType: .string) { browser?.type(text) }
        }
        override func selectAll(_ sender: Any?) { browser?.key("a", code: 65, modifiers: 4, command: "selectAll") }

        override func performKeyEquivalent(with e: NSEvent) -> Bool {
            BrowserEditing.shortcut(e, in: self) || super.performKeyEquivalent(with: e)
        }

        override func keyDown(with e: NSEvent) {
            if e.modifierFlags.contains(.command) {
                if !BrowserEditing.shortcut(e, in: self) { super.keyDown(with: e) }
                return
            }
            guard let place = BrowserKeys.place(e.keyCode) else { return interpretKeyEvents([e]) }
            let held = BrowserKeys.held(e.modifierFlags)
            var text = "", key = place.name ?? ""
            if place.name == nil {
                // Let the active Mac layout compose accents and other text before sending it.
                if !e.modifierFlags.contains(.control) {
                    composed = ""
                    interpretKeyEvents([e])
                    text = composed ?? ""
                    composed = nil
                }
                let plain = e.charactersIgnoringModifiers ?? ""
                key = text.count == 1 ? text : plain.isEmpty || (text.isEmpty && held & 2 == 0) ? "Dead" : plain
            } else if place.name == "Enter" { text = "\r" }
            var at = place
            // A letter's number goes by what the layout has there, its place by the keyboard.
            if place.code.hasPrefix("Key"), let c = key.uppercased().unicodeScalars.first, ("A"..."Z").contains(c), key.count == 1 { at.vk = Int(c.value) }
            browser?.keyDown(e.keyCode, at, key: key, text: text, modifiers: held, again: e.isARepeat)
        }

        override func keyUp(with e: NSEvent) { browser?.keyUp(e.keyCode, modifiers: BrowserKeys.held(e.modifierFlags)) }

        override func flagsChanged(with e: NSEvent) {
            // With Command held macOS no longer says when another key comes up.
            if e.modifierFlags.contains(.command) { browser?.releaseKeys(); return }
            guard let flag = BrowserKeys.flag(e.keyCode), let place = BrowserKeys.place(e.keyCode), let browser else { return }
            let held = BrowserKeys.held(e.modifierFlags)
            if e.modifierFlags.contains(flag), !browser.holdsKey(e.keyCode) {
                browser.keyDown(e.keyCode, place, key: place.name ?? "", text: "", modifiers: held, again: false)
            } else { browser.keyUp(e.keyCode, modifiers: held) }
        }

        override func resignFirstResponder() -> Bool {
            browser?.releaseKeys()
            return super.resignFirstResponder()
        }

        /// What the key going down types, while the layout is asked; nil: words that come by themselves, such as from dictation.
        private var composed: String?

        /// A key the layout has an action for, and no text: the page has got the key itself. macOS would beep.
        override func doCommand(by selector: Selector) {}

        override func insertText(_ value: Any) {
            guard let text = (value as? NSAttributedString)?.string ?? value as? String else { return }
            if composed != nil { composed? += text } else { browser?.type(text) }
        }
    }
}
