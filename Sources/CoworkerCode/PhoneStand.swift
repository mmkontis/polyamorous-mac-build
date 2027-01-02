import AppKit
import Combine
import CoreVideo
import SwiftUI

// The simulators of a tag (PhoneLive.swift) as they stand in the chat, beside it, over the whole page and in a small window: each in a slim
// frame of its own, an iPhone with its island or notch, an Android phone with its camera where it has one. The glass is the phone's: a click is a
// tap, a drag a swipe, and once you have clicked in it the wheel and the keyboard are its own too, until Esc or a click elsewhere.

// MARK: - How large

enum PhoneFit {
    static let most: CGFloat = 580, least: CGFloat = 260, gap: CGFloat = 28
    /// The frame's thickness, in parts of its height.
    static let bezel: CGFloat = 0.0125

    /// A frame's width, by its height and its screen's shape.
    static func wide(_ high: CGFloat, _ shape: CGFloat) -> CGFloat {
        let b = edge(high)
        return ((high - b * 2) * shape + b * 2).rounded()
    }
    static func edge(_ high: CGFloat) -> CGFloat { max(4, (high * bezel).rounded()) }

    /// How high the frames stand, so that all are in one row; no less than `least`, then they wrap. One alone is never wider than its place.
    static func tall(_ shapes: [CGFloat], in width: CGFloat, most: CGFloat = PhoneFit.most) -> CGFloat {
        guard let widest = shapes.max(), width > 0 else { return most }
        func fits(_ h: CGFloat, _ l: [CGFloat]) -> Bool { l.reduce(0) { $0 + wide(h, $1) } + gap * CGFloat(l.count - 1) <= width }
        var h = most
        while h > least, !fits(h, shapes) { h -= 2 }
        while h > 80, !fits(h, [widest]) { h -= 2 }
        return h
    }
}

// MARK: - The glass

/// The phone's screen: its picture, and your hand on it.
final class PhoneScreenView: NSView {
    private(set) var phone: PhoneLive?
    var round: CGFloat = 0 { didSet { if round != oldValue { layer?.cornerRadius = round } } }
    private let picture = CALayer()
    private var edge = 0, down = false
    private var held: Set<UInt16> = []
    /// The wheel's finger on the glass.
    private var wheel: CGPoint?, wheelNo = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.cgColor
        picture.contentsGravity = .resize
        picture.minificationFilter = .trilinear
        layer?.addSublayer(picture)
    }
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var focusRingType: NSFocusRingType { get { .none } set {} }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = bounds
        CATransaction.commit()
    }

    /// Somebody can see it now.
    var seen: Bool {
        guard let w = window, !isHiddenOrHasHiddenAncestor, !visibleRect.isEmpty else { return false }
        return w.occlusionState.contains(.visible) || Lifecycle.developerRun
    }

    func look(at p: PhoneLive) {
        guard phone !== p else { return }
        phone?.leave(self)
        phone = p
        if window != nil { p.watch(self) }
    }
    func leave() { phone?.leave(self); phone = nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { phone?.watch(self) } else { phone?.leave(self) }
    }

    func show(_ b: CVPixelBuffer?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = b.flatMap { CVPixelBufferGetIOSurface($0)?.takeUnretainedValue() }
        CATransaction.commit()
    }

    // MARK: fingers

    /// From 0 to 1, from the top left.
    private func place(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return CGPoint(x: min(1, max(0, p.x / max(1, bounds.width))), y: min(1, max(0, p.y / max(1, bounds.height))))
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        guard let phone, phone.touches else { return }
        liftWheel()
        let p = place(e)
        // From the iPhone's lower edge a swipe comes from outside the glass: the one that goes to the home screen.
        edge = !phone.android && p.y > 0.972 ? 3 : 0
        down = true
        phone.touch("d", p, edge: edge)
    }
    override func mouseDragged(with e: NSEvent) { if down { phone?.touch("m", place(e), edge: edge) } }
    override func mouseUp(with e: NSEvent) {
        guard down else { return }
        down = false
        phone?.touch("u", place(e), edge: edge)
    }

    /// The chat's until you have clicked in the phone. Then a finger that is drawn along; the phone lets it run out by itself.
    override func scrollWheel(with e: NSEvent) {
        guard window?.firstResponder === self, let phone, phone.touches, !down else { super.scrollWheel(with: e); return }
        guard e.momentumPhase == [] else { return }
        if e.phase == .ended || e.phase == .cancelled { liftWheel(); return }
        let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 12
        let dx = e.scrollingDeltaX * k / max(1, bounds.width), dy = e.scrollingDeltaY * k / max(1, bounds.height)
        guard dx != 0 || dy != 0 else { return }
        if wheel == nil {
            let p = place(e)
            // Not from an edge, where a finger means something else.
            wheel = CGPoint(x: min(0.9, max(0.1, p.x)), y: min(0.88, max(0.12, p.y)))
            phone.touch("d", wheel!)
        }
        wheel!.x += dx; wheel!.y += dy
        phone.touch("m", wheel!)
        // At the glass's end it is lifted and put down anew.
        if wheel!.x < 0.03 || wheel!.x > 0.97 || wheel!.y < 0.06 || wheel!.y > 0.94 { liftWheel(); return }
        wheelNo += 1
        let n = wheelNo
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in MainActor.assumeIsolated { if let self, self.wheelNo == n { self.liftWheel() } } }
    }
    private func liftWheel() {
        guard let p = wheel else { return }
        wheel = nil
        phone?.touch("u", p)
    }

    // MARK: keys

    override func resignFirstResponder() -> Bool {
        for k in held { if let n = PhoneKeys.hid[k] { phone?.hid(n, false) } }
        held = []
        liftWheel()
        return super.resignFirstResponder()
    }

    override func keyDown(with e: NSEvent) {
        // Esc gives the keyboard back.
        if e.keyCode == 53 { window?.makeFirstResponder(nil); return }
        guard let phone, phone.touches else { super.keyDown(with: e); return }
        if phone.android {
            if let k = PhoneKeys.android[e.keyCode] { phone.input("input keyevent \(k)") }
            else if let t = e.characters.flatMap(PhoneKeys.typed) { phone.input(t) }
            else { NSSound.beep() }
        } else if !e.isARepeat, let k = PhoneKeys.hid[e.keyCode] {
            held.insert(e.keyCode)
            phone.hid(k, true)
        }
    }
    override func keyUp(with e: NSEvent) {
        if held.remove(e.keyCode) != nil, let k = PhoneKeys.hid[e.keyCode] { phone?.hid(k, false) }
    }
    override func flagsChanged(with e: NSEvent) {
        guard let phone, !phone.android, phone.touches, let k = PhoneKeys.hid[e.keyCode] else { super.flagsChanged(with: e); return }
        if held.remove(e.keyCode) != nil { phone.hid(k, false) } else { held.insert(e.keyCode); phone.hid(k, true) }
    }

    /// ⌘V puts what you copied on the Mac into the phone. The other ⌘ keys stay the app's.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard window?.firstResponder === self, let phone, phone.touches, e.type == .keyDown, e.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
              e.keyCode == 9, let s = NSPasteboard.general.string(forType: .string) else { return super.performKeyEquivalent(with: e) }
        phone.paste(s)
        return true
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { phone.map { $0.name + ", live" } }
}

struct PhoneGlass: NSViewRepresentable {
    let phone: PhoneLive
    let round: CGFloat
    func makeNSView(context: Context) -> PhoneScreenView {
        let v = PhoneScreenView(frame: .zero)
        v.round = round
        v.look(at: phone)
        return v
    }
    func updateNSView(_ v: PhoneScreenView, context: Context) {
        v.round = round
        v.look(at: phone)
    }
    static func dismantleNSView(_ v: PhoneScreenView, coordinator: ()) { v.leave() }
}

// MARK: - The frame

/// One phone in its frame, `high` points high with it.
struct PhoneStand: View {
    @ObservedObject var phone: PhoneLive
    let high: CGFloat

    var body: some View {
        let l = phone.look, b = PhoneFit.edge(high), h = high - b * 2, w = PhoneFit.wide(high, l.shape) - b * 2
        // Parts of the shorter side, which is the width of a phone held upright.
        let side = min(w, h), round = side * l.round, shell = RoundedRectangle(cornerRadius: round + b, style: .continuous)
        ZStack {
            if l.shape < 0.7 { buttons(w + b * 2, h + b * 2) }
            shell.fill(Color(white: 0.04)).overlay(shell.strokeBorder(Color(white: 0.36), lineWidth: 1))
            PhoneGlass(phone: phone, round: round).frame(width: w, height: h)
                .overlay { word.frame(width: w, height: h).background(phone.state == .live ? Color.clear : Color(white: 0.07).opacity(phone.state == .looking ? 0 : 1))
                    .clipShape(RoundedRectangle(cornerRadius: round, style: .continuous)).allowsHitTesting(phone.state == .off) }
                .overlay(alignment: .top) { top(l, w).allowsHitTesting(false) }
        }
        .frame(width: w + b * 2, height: high)
    }

    /// What sits at the top of the glass, where the phone itself leaves room for it.
    @ViewBuilder private func top(_ l: PhoneLook, _ w: CGFloat) -> some View {
        switch l.top {
        case .island: Capsule().fill(.black).frame(width: w * 0.311, height: w * 0.092).padding(.top, w * 0.035)
        case .notch: UnevenRoundedRectangle(bottomLeadingRadius: w * 0.055, bottomTrailingRadius: w * 0.055, style: .continuous).fill(.black).frame(width: w * 0.415, height: w * 0.082)
        case .camera: Circle().fill(.black).frame(width: w * 0.052, height: w * 0.052).padding(.top, max(0, w * (l.camera - 0.026)))
        case .none: EmptyView()
        }
    }

    /// The keys at its sides, hardly seen: volume at the left of an iPhone, all at the right of the others.
    private func buttons(_ w: CGFloat, _ h: CGFloat) -> some View {
        func key(_ x: CGFloat, _ y: CGFloat, _ tall: CGFloat) -> some View {
            Capsule().fill(Color(white: 0.28)).frame(width: 4, height: h * tall).position(x: x, y: h * y)
        }
        return ZStack {
            if phone.android {
                key(w, 0.25, 0.06); key(w, 0.36, 0.11)
            } else {
                key(0, 0.185, 0.035); key(0, 0.255, 0.065); key(0, 0.335, 0.065); key(w, 0.28, 0.105)
            }
        }
        .frame(width: w, height: h)
        .allowsHitTesting(false)
    }

    /// Why there is nothing to see.
    @ViewBuilder private var word: some View {
        VStack(spacing: 10) {
            switch phone.state {
            case .looking, .live: EmptyView()
            case .off:
                Text("It is off").font(.system(size: 12)).foregroundStyle(Color(white: 0.62))
                Button { phone.start() } label: {
                    Text("Start").font(.system(size: 12, weight: .medium)).foregroundStyle(.black).padding(.horizontal, 12).frame(height: 26)
                        .background(Color.white, in: Capsule()).contentShape(Capsule())
                }
                .buttonStyle(.plain).help("Starts \(phone.name) here, without a window of its own")
            case .starting:
                ProgressView().controlSize(.small).colorScheme(.dark)
                Text("Starting").font(.system(size: 12)).foregroundStyle(Color(white: 0.62))
            case .gone: note("It isn't on this Mac any more")
            case .noTools: note(phone.android ? "Needs Android Studio on this Mac" : "Needs Xcode on this Mac")
            }
        }
        .padding(12)
    }
    private func note(_ s: String) -> some View { Text(s).font(.system(size: 12)).foregroundStyle(Color(white: 0.62)).multilineTextAlignment(.center) }
}

/// The phones of a tag, side by side.
struct PhonesWidget: View {
    let ref: ArtifactRef
    /// Beside the chat, over the page, in a small window: as large as there is room.
    var full = false
    @Environment(\.readingWidth) private var width

    var body: some View {
        let phones = ref.phones.map { PhoneLives.shared.phone($0) }
        if full { GeometryReader { g in
            PhoneRow(phones: phones, width: g.size.width - 32, most: max(160, g.size.height - (phones.count > 1 ? 48 : 24))).frame(width: g.size.width, height: g.size.height)
        } } else {
            PhoneRow(phones: phones, width: width > 0 ? width : 640, most: PhoneFit.most).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct PhoneRow: View {
    let phones: [PhoneLive]
    let width: CGFloat
    let most: CGFloat
    /// Goes up when one of them has another shape.
    @State private var turn = 0

    var body: some View {
        let _ = turn
        let high = PhoneFit.tall(phones.map(\.look.shape), in: width, most: most)
        FlowLayout(spacing: PhoneFit.gap, lineSpacing: 16) {
            ForEach(phones, id: \.id) { p in
                VStack(spacing: 7) {
                    PhoneStand(phone: p, high: high)
                    if phones.count > 1 { PhoneName(phone: p).frame(maxWidth: PhoneFit.wide(high, p.look.shape)) }
                }
                .onReceive(p.$look.map(\.shape).removeDuplicates().dropFirst()) { _ in DispatchQueue.main.async { turn += 1 } }
            }
        }
    }
}

/// Which one it is, where there are several.
struct PhoneName: View {
    @ObservedObject var phone: PhoneLive
    var body: some View { Text(phone.name).font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.middle) }
}

extension PhonesWidget {
    /// What its ⋯ menu has besides what every file has.
    @MainActor static func acts(_ ref: ArtifactRef) -> [FileActions.Act] {
        let all = ref.phones.map { PhoneLives.shared.phone($0) }
        func act(_ title: String, _ symbol: String, _ run: @escaping (PhoneLive) -> Void) -> [FileActions.Act] {
            all.map { p in .init(title: all.count > 1 ? title + ", " + p.name : title, symbol: symbol) { run(p) } }
        }
        return act("Home screen", "house") { $0.home() } + act("Copy picture", "photo.on.rectangle") { $0.copyPicture() }
            + [.init(title: "Reload", symbol: "arrow.clockwise") { all.forEach { $0.again() } }]
    }

    /// The row's shape, for a small window of its own.
    @MainActor static func shape(_ ref: ArtifactRef) -> CGFloat {
        let h = PhoneFit.most, l = ref.phones.map { PhoneFit.wide(h, PhoneLives.shared.phone($0).look.shape) }
        return (l.reduce(0, +) + PhoneFit.gap * CGFloat(l.count - 1) + 24) / (h + 24)
    }
}
