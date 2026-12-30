import SwiftUI
import AppKit

/// The browser pane: back, forward, reload, address bar, tabs and the live page, which takes clicks, scrolling and
/// typing. Agents drive the same page through their browser MCP tools while you watch.
struct BrowserPane: View {
    @EnvironmentObject var browser: BrowserController
    @State private var editing = ""
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider().opacity(0.5)
            ZStack {
                if browser.ready {
                    BrowserCanvas(browser: browser)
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
            .disabled(!browser.ready)
            TextField("Address or search", text: $editing)
                .textFieldStyle(.roundedBorder)
                .focused($addressFocused)
                .onSubmit { Task { await browser.navigate(editing) } }
                .disabled(!browser.ready)
            Menu {
                ForEach(browser.tabs) { t in
                    Button { Task { try? await browser.select(t.id) } } label: {
                        Text((t.id == browser.active ? "✓ " : "") + (t.title.isEmpty ? t.url : t.title).clipped(60))
                    }
                }
                Divider()
                Button("New Tab") { Task { try? await browser.newTab("about:blank") } }
                if let a = browser.active { Button("Close This Tab") { Task { await browser.closeTab(a) } } }
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "square.on.square")
                    if browser.tabs.count > 1 { Text("\(browser.tabs.count)").font(.caption2.monospacedDigit()) }
                }
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .disabled(!browser.ready)
            .help("Tabs")
            Menu {
                if browser.choices.count > 1 {
                    Picker("Browser", selection: Binding(get: { browser.backend }, set: { b in Task { await browser.switchBackend(b) } })) {
                        ForEach(browser.choices) { b in Text(b.title).tag(b) }
                    }
                    .pickerStyle(.inline)
                    Divider()
                }
                if browser.ready {
                    Button(browser.backend == .own ? "Quit the Browser" : "Detach from the Harness") { browser.enabled = false; browser.stop() }
                } else {
                    Button("Start") { browser.enabled = true; Task { await browser.start() } }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Which browser, and stop it")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8).padding(.vertical, 6)
    }

    var footer: some View {
        HStack(spacing: 6) {
            Circle().fill(browser.ready ? Color.green : Color.secondary.opacity(0.5)).frame(width: 6, height: 6)
            Text(browser.backend.short)
            if browser.loading { ProgressView().controlSize(.mini) }
            Text(browser.title).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 6)
            if browser.ready {
                Text(browser.backend == .own ? (browser.hasDriver ? "Agents: browser tools" : "Agents: no driver MCP found")
                     : "Agents: Harness tools")
            }
        }
        .font(.caption2).foregroundStyle(.secondary)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .help(browser.backend == .own
              ? "Google Chrome without a window, with its own profile in \(AppInfo.name)'s folder. New chats get the `browser` MCP tools (your driver server) attached to it."
              : "The Browser Harness's dedicated Chrome, shown here. Agents use its `browser-harness-dedicated` MCP tools.")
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
        v.browser = browser
        v.image = browser.frame
        v.pageSize = browser.pageSize
        v.needsDisplay = true
    }

    final class CanvasView: NSView {
        weak var browser: BrowserController?
        var image: NSImage?
        var pageSize = CGSize(width: 1280, height: 900)
        private var lastMove = Date.distantPast
        private var tracking: NSTrackingArea?

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            browser?.fit(to: newSize)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            browser?.fit(to: bounds.size)
        }

        /// Where the page is drawn inside the view.
        var pageRect: CGRect {
            guard pageSize.width > 0, pageSize.height > 0 else { return bounds }
            let scale = min(bounds.width / pageSize.width, bounds.height / pageSize.height)
            let w = pageSize.width * scale, h = pageSize.height * scale
            return CGRect(x: (bounds.width - w) / 2, y: 0, width: w, height: h)
        }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.textBackgroundColor.setFill()
            bounds.fill()
            image?.draw(in: pageRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
        }

        override func updateTrackingAreas() {
            if let t = tracking { removeTrackingArea(t) }
            let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
            addTrackingArea(t)
            tracking = t
            super.updateTrackingAreas()
        }

        private func page(_ e: NSEvent) -> (Double, Double)? {
            let p = convert(e.locationInWindow, from: nil)
            let r = pageRect
            guard r.contains(p), r.width > 0 else { return nil }
            let scale = r.width / pageSize.width
            return (Double((p.x - r.minX) / scale), Double((p.y - r.minY) / scale))
        }

        override func mouseDown(with e: NSEvent) {
            window?.makeFirstResponder(self)
            guard let (x, y) = page(e) else { return }
            browser?.mouse("mousePressed", x: x, y: y, clicks: e.clickCount)
        }

        override func mouseUp(with e: NSEvent) {
            guard let (x, y) = page(e) else { return }
            browser?.mouse("mouseReleased", x: x, y: y, clicks: e.clickCount)
        }

        override func mouseDragged(with e: NSEvent) { move(e) }
        override func mouseMoved(with e: NSEvent) { move(e) }

        private func move(_ e: NSEvent) {
            guard Date().timeIntervalSince(lastMove) > 0.04, let (x, y) = page(e) else { return }
            lastMove = Date()
            browser?.mouse("mouseMoved", x: x, y: y)
        }

        override func scrollWheel(with e: NSEvent) {
            guard let (x, y) = page(e) else { return }
            let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 12
            browser?.mouse("mouseWheel", x: x, y: y, deltaY: Double(-e.scrollingDeltaY * k), deltaX: Double(-e.scrollingDeltaX * k))
        }

        override func keyDown(with e: NSEvent) {
            if e.modifierFlags.contains(.command) {
                if Attachments.isPasteKey(e), let s = NSPasteboard.general.string(forType: .string) { browser?.type(s) }
                return
            }
            let special: [UInt16: (String, Int)] = [36: ("Enter", 13), 76: ("Enter", 13), 51: ("Backspace", 8), 48: ("Tab", 9),
                                                    53: ("Escape", 27), 117: ("Delete", 46), 123: ("ArrowLeft", 37),
                                                    124: ("ArrowRight", 39), 125: ("ArrowDown", 40), 126: ("ArrowUp", 38)]
            if let (name, code) = special[e.keyCode] {
                browser?.key(name, code: code)
            } else if let s = e.characters, !s.isEmpty {
                browser?.type(s)
            }
        }
    }
}
