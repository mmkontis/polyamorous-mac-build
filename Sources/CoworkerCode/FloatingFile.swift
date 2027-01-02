import SwiftUI
import AppKit
import Combine

// A file taken out of the chat (docs/quiet/SPEC.md, Float): a small window with no title bar that stays over every app, in
// every space and beside full-screen windows. The file fills it; a slim strip with its name shows at the top under the
// pointer, and the window is dragged by that strip, by a picture itself, and resized from its edges. Its place in the chat
// keeps its height until × or a double-click on the strip puts it back. A page or a video that floats is the same one,
// moved: what you did in it stays, and it goes on playing.

@MainActor
final class FloatingFiles: ObservableObject {
    static let shared = FloatingFiles()
    @Published private(set) var open: [FilePlace: FloatPanel] = [:]
    /// How tall each one was in the chat.
    private var heights: [FilePlace: CGFloat] = [:]
    private var chats: AnyCancellable?
    private var follow: Any?

    func has(_ p: FilePlace) -> Bool { open[p] != nil }
    func height(_ p: FilePlace) -> CGFloat { heights[p] ?? 300 }
    func plays(_ player: MiniPlayer) -> Bool { open.values.contains { $0.player === player } }

    /// Out of the chat, where it was, or under the pointer that dragged it out by its caption.
    func lift(_ ref: ArtifactRef, _ place: FilePlace, spot: ScreenSpot? = nil, grabbed: NSPoint? = nil) {
        if let p = open[place] { p.orderFrontRegardless(); return }
        let kind = FileKind.of(ref), at = spot?.onScreen
        let screen = (spot?.view?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        // Pictures and videos keep their shape.
        let shape = kind == .picture || kind == .video ? FileSizes.shared.shape(ref.path, FileStamp.of(ref.url)).map { $0.width / max(1, $0.height) } : ref.widget == .simulator ? PhonesWidget.shape(ref) : nil
        var frame = FloatFrame.start(at, FloatFrame.size(at?.size ?? NSSize(width: 480, height: 320), kind, shape: shape), grabbed: grabbed, screen: screen)
        while grabbed == nil, open.values.contains(where: { abs($0.frame.minX - frame.minX) < 12 && abs($0.frame.maxY - frame.maxY) < 12 }) {
            frame = FloatFrame.inside(frame.offsetBy(dx: 26, dy: -26), screen)
            if frame.maxX >= screen.maxX - 1 || frame.minY <= screen.minY + 1 { break }
        }
        heights[place] = spot?.view?.bounds.height ?? 300
        let panel = FloatPanel(ref, place, kind, frame: frame, shape: shape)
        open[place] = panel
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.14; panel.animator().alphaValue = 1 }
        if let grabbed { carry(panel, from: grabbed) }
        watchChats()
    }

    /// Back into the chat.
    func back(_ place: FilePlace) {
        guard let p = open[place] else { return }
        p.empty()
        open[place] = nil
        heights[place] = nil
        p.orderOut(nil)
        if open.isEmpty { chats = nil }
    }

    /// Next to the chat instead.
    func toPanel(_ place: FilePlace) {
        guard let p = open[place] else { return }
        let ref = p.ref.asShown(place)
        back(place)
        ArtifactWidgets.showInPanel(ref)
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first { $0.isVisible && !($0 is NSPanel) && $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
    }

    /// The window stays under the pointer that dragged the caption out until the button is let go.
    private func carry(_ p: FloatPanel, from: NSPoint) {
        let off = NSSize(width: from.x - p.frame.minX, height: from.y - p.frame.minY)
        if let f = follow { NSEvent.removeMonitor(f) }
        follow = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self, weak p] e in
            MainActor.assumeIsolated {
                let m = NSEvent.mouseLocation
                p?.setFrameOrigin(NSPoint(x: m.x - off.width, y: m.y - off.height))
                if e.type == .leftMouseUp, let f = self?.follow { NSEvent.removeMonitor(f); self?.follow = nil }
            }
            return e
        }
    }

    /// A chat that is deleted takes its files with it.
    private func watchChats() {
        guard chats == nil else { return }
        chats = AppModel.shared.sessions.$sessions.sink { [weak self] list in
            MainActor.assumeIsolated {
                guard let self else { return }
                let there = Set(list.map(\.id))
                for p in self.open.keys where p.chat.map({ !there.contains($0) }) ?? false { self.back(p) }
            }
        }
    }
}

/// Where the file was in the chat, while it floats.
struct FloatingPlace: View {
    let height: CGFloat
    let back: () -> Void
    var body: some View {
        HStack(spacing: 0) {
            Text("In a small window.").font(.system(size: 12)).foregroundStyle(Theme.text3)
            WordButton(title: "Bring it back", strong: true, action: back)
        }
        // In the middle of what was there, but near the top of something long.
        .padding(.top, height > 700 ? 180 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: height > 700 ? .top : .center)
        .frame(height: max(30, height))
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.soft))
    }
}

// MARK: - Sizes and places

enum FloatFrame {
    static let most = NSSize(width: 560, height: 440), least = NSSize(width: 180, height: 100)
    static let strip: CGFloat = 28, sound = NSSize(width: 360, height: 44)

    struct Sides: OptionSet, Hashable {
        let rawValue: Int
        static let left = Sides(rawValue: 1), right = Sides(rawValue: 2), bottom = Sides(rawValue: 4), top = Sides(rawValue: 8)
    }

    /// Smaller than in the chat when it was large there. `shape`: width over height, for what keeps its own.
    static func size(_ was: NSSize, _ kind: FileKind, shape: CGFloat?) -> NSSize {
        if kind == .sound { return sound }
        guard let shape, shape > 0 else { return NSSize(width: min(most.width, max(320, was.width)), height: min(most.height, max(140, was.height))) }
        var w = min(most.width, max(was.width, least.width)), h = w / shape
        if h > most.height { h = most.height; w = h * shape }
        if h < 60 { h = 60; w = min(h * shape, most.width) }
        return NSSize(width: w.rounded(), height: h.rounded())
    }

    /// In the middle of where it was; dragged out, with the pointer on its strip.
    static func start(_ was: NSRect?, _ size: NSSize, grabbed: NSPoint?, screen: NSRect) -> NSRect {
        if let g = grabbed { return NSRect(x: g.x - size.width / 2, y: g.y - size.height + strip / 2, width: size.width, height: size.height) }
        let c = was.map { NSPoint(x: $0.midX, y: $0.midY) } ?? NSPoint(x: screen.midX, y: screen.midY)
        return inside(NSRect(x: (c.x - size.width / 2).rounded(), y: (c.y - size.height / 2).rounded(), width: size.width, height: size.height), screen)
    }

    static func inside(_ r: NSRect, _ screen: NSRect) -> NSRect {
        var r = r
        r.origin.x = min(max(r.minX, screen.minX + 8), max(screen.minX + 8, screen.maxX - r.width - 8))
        r.origin.y = min(max(r.minY, screen.minY + 8), max(screen.minY + 8, screen.maxY - r.height - 8))
        return r
    }

    /// The edges under a point of a window (its corner is two).
    static func sides(_ p: NSPoint, in b: NSRect, grip: CGFloat = 6, corner: CGFloat = 14) -> Sides {
        guard b.contains(p) else { return [] }
        var s: Sides = []
        if p.x < b.minX + grip { s.insert(.left) } else if p.x > b.maxX - grip { s.insert(.right) }
        if p.y < b.minY + grip { s.insert(.bottom) } else if p.y > b.maxY - grip { s.insert(.top) }
        guard !s.isEmpty else { return s }
        // Near a corner both edges are meant.
        if s.isDisjoint(with: [.left, .right]) { if p.x < b.minX + corner { s.insert(.left) } else if p.x > b.maxX - corner { s.insert(.right) } }
        if s.isDisjoint(with: [.top, .bottom]) { if p.y < b.minY + corner { s.insert(.bottom) } else if p.y > b.maxY - corner { s.insert(.top) } }
        return s
    }

    /// A window whose edges were dragged by `d`: the other edges stay, and what has a shape keeps it.
    static func dragged(_ r: NSRect, _ s: Sides, by d: NSSize, shape: CGFloat?, least: NSSize = FloatFrame.least) -> NSRect {
        var w = r.width + (s.contains(.right) ? d.width : s.contains(.left) ? -d.width : 0)
        var h = r.height + (s.contains(.top) ? d.height : s.contains(.bottom) ? -d.height : 0)
        if let shape, shape > 0 {
            let sideways = !s.isDisjoint(with: [.left, .right]), upright = !s.isDisjoint(with: [.top, .bottom])
            // From a corner: whichever way it was dragged further.
            if sideways, !upright || abs(w - r.width) >= abs(h - r.height) * shape { h = w / shape } else { w = h * shape }
            let k = max(1, min(least.width, least.height * shape) / max(1, w))
            w *= k; h *= k
        } else {
            w = max(least.width, w); h = max(least.height, h)
        }
        return NSRect(x: s.contains(.left) ? r.maxX - w : r.minX, y: s.contains(.bottom) ? r.maxY - h : s.contains(.top) || shape == nil ? r.minY : r.maxY - h, width: w, height: h)
    }
}

// MARK: - The window

final class FloatPanel: NSPanel {
    let ref: ArtifactRef
    let place: FilePlace
    let kind: FileKind
    let shape: CGFloat?
    /// The chat's own player, when it is a video or a sound.
    private(set) var player: MiniPlayer?
    private var seat: FloatSeat?

    init(_ ref: ArtifactRef, _ place: FilePlace, _ kind: FileKind, frame: NSRect, shape: CGFloat?) {
        self.ref = ref
        self.place = place
        self.kind = kind
        self.shape = shape
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = ref.name
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        // Over every app, in every space, beside full-screen windows.
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .ignoresCycle]
        // The message box keeps the keyboard until you click into a page or a text field in here.
        becomesKeyOnlyIfNeeded = true
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        let body = FloatBody(self)
        contentView = body
        body.fill(file(body))
        body.pointer.over = FileOnPage.allShown
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// ⌘W with the keyboard in it.
    override func performClose(_ sender: Any?) { FloatingFiles.shared.back(place) }

    /// As tall as what is in it, in its first second (a text is read first) and while nobody has touched its edges: its
    /// top stays where it is.
    func fit(_ tall: CGFloat) {
        guard !fitted else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.fitted = true }
        let h = min(FloatFrame.most.height, max(FloatFrame.least.height, tall.rounded(.up)))
        guard abs(h - frame.height) > 3 else { return }
        setFrame(NSRect(x: frame.minX, y: frame.maxY - h, width: frame.width, height: h), display: true)
    }
    var fitted = false

    /// Lets go of what goes back into the chat.
    func empty() {
        if let seat { LivePages.shared.known(place)?.comeBack(from: seat) }
        seat = nil
        contentView = nil
    }

    private func file(_ body: FloatBody) -> NSView {
        switch kind {
        case .web:
            let s = FloatSeat()
            s.page = LivePages.shared.page(place, ref, ref.pageURL, ref.ext == "webm" ? .fixed : .page)
            seat = s
            return s
        case .picture: return FloatPicture(ref.path, place)
        case .video:
            let p = FilePlayers.player(place, ref.url)
            player = p
            return FirstMouseHost(rootView: AnyView(FloatVideo(url: ref.url, player: p, pointer: body.pointer)))
        case .sound:
            let p = FilePlayers.player(place, ref.url), place = place
            player = p
            return FirstMouseHost(rootView: AnyView(SoundInReply(ref: ref, player: p) {
                QuietIcon(symbol: "xmark", size: 11, help: "Back into the chat") { FloatingFiles.shared.back(place) }
            }
            .padding(.leading, 9).padding(.trailing, 8).frame(maxHeight: .infinity).background(FloatGrip(place: place))))
        case .pdf: return FirstMouseHost(rootView: AnyView(ArtifactPDF(url: ref.url)))
        case .widget where ref.widget == .desktop:
            let s = FloatSeat()
            if let u = ref.options["url"].flatMap(URL.init(string:)) {
                let p = LivePages.shared.page(place, ref, u, .remote), word = TroubleHost(p)
                s.page = p
                word.frame = s.bounds
                word.autoresizingMask = [.width, .height]
                s.addSubview(word)
            }
            seat = s
            return s
        case .widget where ref.widget == .simulator: return FirstMouseHost(rootView: AnyView(PhonesWidget(ref: ref, full: true)))
        default: return FirstMouseHost(rootView: AnyView(FloatText(ref: ref, kind: kind) { [weak self] in self?.fit($0) }.environment(\.widgetChat, place.chat).environment(\.widgetPlace, place).asIn(AppModel.shared.sessions.session(place.chat), ref)))
        }
    }
}

/// A page's seat in a window of its own.
final class FloatSeat: NSView {
    weak var page: LivePage?
    override var isFlipped: Bool { true }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        page?.sit(in: self, .window, width: bounds.width)
        // Once it has been laid out for this width.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            MainActor.assumeIsolated { self?.page?.needs { [weak self] h in (self?.window as? FloatPanel)?.fit(h) } }
        }
    }
    override func layout() { super.layout(); page?.lay(in: self) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); page?.appearanceChanged() }
}

/// SwiftUI in a window that isn't in front: its buttons work at the first click.
final class FirstMouseHost: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class FloatPointer: ObservableObject { @Published var over = false }

/// What is in the window: the file, the strip over it, and the edges.
final class FloatBody: NSView {
    let pointer = FloatPointer()
    private weak var panel: FloatPanel?
    private var file: NSView?
    private var strip: NSView?
    private let edges = FloatEdges()

    init(_ panel: FloatPanel) {
        self.panel = panel
        super.init(frame: NSRect(origin: .zero, size: panel.frame.size))
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        addSubview(edges)
    }
    required init?(coder: NSCoder) { nil }

    func fill(_ v: NSView) {
        file = v
        addSubview(v, positioned: .below, relativeTo: edges)
        guard let p = panel, p.kind != .sound else { return }
        let s = FirstMouseHost(rootView: AnyView(FloatStrip(name: p.ref.name, place: p.place, pointer: pointer)))
        strip = s
        addSubview(s, positioned: .below, relativeTo: edges)
        needsLayout = true
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor(Theme.canvas).cgColor
        layer?.borderColor = NSColor(Theme.line).cgColor
        layer?.borderWidth = 0.5
    }

    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    override func layout() {
        super.layout()
        // Another computer's screen has its own menus along its top.
        let under = [.desktop, .simulator].contains(panel?.ref.widget) ? FloatFrame.strip : 0
        file?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - under))
        strip?.frame = NSRect(x: 0, y: bounds.maxY - FloatFrame.strip, width: bounds.width, height: FloatFrame.strip)
        edges.frame = bounds
        window?.invalidateShadow()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        // Also while another app is in front.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { pointer.over = true }
    override func mouseExited(with e: NSEvent) { pointer.over = false }
}

/// The slim strip: the name, next to the chat, and back into it. The window is dragged by it.
struct FloatStrip: View {
    let name: String
    let place: FilePlace
    @ObservedObject var pointer: FloatPointer

    var body: some View {
        HStack(spacing: 2) {
            Text(name).font(.system(size: 12)).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.middle).allowsHitTesting(false)
            Spacer(minLength: 8)
            QuietIcon(symbol: FileActions.besideSign, size: 12, help: "Open beside the chat") { FloatingFiles.shared.toPanel(place) }
            QuietIcon(symbol: "xmark", size: 11, help: "Back into the chat") { FloatingFiles.shared.back(place) }
        }
        .padding(.leading, 11).padding(.trailing, 3)
        .frame(height: FloatFrame.strip)
        .background(FloatGrip(place: place))
        .background(Theme.side.opacity(0.96))
        .overlay(alignment: .bottom) { Hairline() }
        .opacity(pointer.over ? 1 : 0)
        .animation(.easeOut(duration: 0.12), value: pointer.over)
    }
}

struct FloatGrip: NSViewRepresentable {
    let place: FilePlace
    func makeNSView(context: Context) -> FloatGripView { FloatGripView(place) }
    func updateNSView(_ v: FloatGripView, context: Context) {}
}

/// Drags its window; a double-click puts the file back.
class FloatGripView: NSView {
    let place: FilePlace
    init(_ place: FilePlace) { self.place = place; super.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) {
        if e.clickCount == 2 { FloatingFiles.shared.back(place) } else { window?.performDrag(with: e) }
    }
}

/// A picture that fills its window and is what you drag it by.
final class FloatPicture: FloatGripView {
    private let view = NSImageView()

    init(_ path: String, _ place: FilePlace) {
        super.init(place)
        view.imageScaling = .scaleProportionallyUpOrDown
        view.animates = true
        addSubview(view)
        // What the chat had drawn, then at the size of a larger window.
        for px in [1700, 960, 480] { if let i = Attachments.ready(Attachments.key(path, px)) { view.image = i; break } }
        Task { [weak self] in
            if let i = await Attachments.load(path, maxPixel: 2400, key: Attachments.key(path, 2400)) { self?.view.image = i }
        }
        setAccessibilityLabel((path as NSString).lastPathComponent)
    }
    required init?(coder: NSCoder) { nil }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); view.frame = bounds }
    /// The whole picture is the grip.
    override func hitTest(_ point: NSPoint) -> NSView? { superview.map { bounds.contains(convert(point, from: $0)) } == true ? self : nil }
}

struct FloatVideo: View {
    let url: URL
    let player: MiniPlayer
    @ObservedObject var pointer: FloatPointer
    var body: some View { InlineVideo(url: url, player: player, quiet: true, pointer: pointer.over) }
}

/// A note, a table, code or a widget in a window of its own: it scrolls there.
struct FloatText: View {
    let ref: ArtifactRef
    let kind: FileKind
    let tall: (CGFloat) -> Void
    var body: some View {
        GeometryReader { g in
            ScrollView {
                Group {
                    if kind == .widget { ArtifactWidgetBody(ref: ref, quiet: true) }
                    else { TextInReply(ref: ref, kind: kind == .other ? .code : kind, width: g.size.width - 32, whole: true) }
                }
                .padding(16).padding(.top, FloatFrame.strip - 10)       // the strip doesn't lie on the first line
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in if h > 60 { DispatchQueue.main.async { tall(h) } } }
                .frame(minWidth: g.size.width, minHeight: g.size.height, alignment: .topLeading)
            }
            .environment(\.readingWidth, g.size.width - 32)
        }
    }
}

/// The window's edges: resized by them, whatever is under them.
final class FloatEdges: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let s = superview else { return nil }
        return FloatFrame.sides(convert(point, from: s), in: bounds).isEmpty ? nil : self
    }

    override func mouseDown(with e: NSEvent) {
        guard let w = window as? FloatPanel else { return }
        let sides = FloatFrame.sides(convert(e.locationInWindow, from: nil), in: bounds), from = w.frame, at = NSEvent.mouseLocation
        w.fitted = true
        // Its own loop, so nothing under the edge hears of it.
        while let n = w.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), n.type != .leftMouseUp {
            let m = NSEvent.mouseLocation
            w.setFrame(FloatFrame.dragged(from, sides, by: NSSize(width: m.x - at.x, height: m.y - at.y), shape: w.shape, least: w.kind == .sound ? NSSize(width: 240, height: 44) : FloatFrame.least), display: true)
        }
    }

    override func resetCursorRects() {
        let b = bounds, g: CGFloat = 6, c: CGFloat = 14
        addCursorRect(NSRect(x: 0, y: c, width: g, height: max(0, b.height - 2 * c)), cursor: .resizeLeftRight)
        addCursorRect(NSRect(x: b.maxX - g, y: c, width: g, height: max(0, b.height - 2 * c)), cursor: .resizeLeftRight)
        addCursorRect(NSRect(x: c, y: 0, width: max(0, b.width - 2 * c), height: g), cursor: .resizeUpDown)
        addCursorRect(NSRect(x: c, y: b.maxY - g, width: max(0, b.width - 2 * c), height: g), cursor: .resizeUpDown)
        guard #available(macOS 15.0, *) else { return }
        for (x, y, at) in [(0, 0, NSCursor.FrameResizePosition.bottomLeft), (b.maxX - c, 0, .bottomRight), (0, b.maxY - c, .topLeft), (b.maxX - c, b.maxY - c, .topRight)] {
            addCursorRect(NSRect(x: x, y: y, width: c, height: c), cursor: .frameResize(position: at, directions: .all))
        }
    }
}
