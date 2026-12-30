import SwiftUI
import AppKit

// The first run's page (docs/quiet/SPEC.md, First run): the kitten's scene (FirstRunScene.swift) over the whole
// window and, at its right, one thing at a time. What it shows and does is OnboardingState (Onboarding.swift).

struct OnboardingView: View {
    @ObservedObject var state = OnboardingState.shared
    @EnvironmentObject private var accounts: AccountStore      // the logos' marks follow it
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var otherWays = false       // Add Account, as a sheet on this window

    static let left: CGFloat = 456, width: CGFloat = 376

    var body: some View {
        ZStack(alignment: .topLeading) {
            Scene(opening: state.windowRequests, moment: state.moment, asleep: state.hello, waiting: state.moment == .agents && state.waitsForBrowser,
                  connected: Provider.allCases.map { state.link($0) == .connected }, kitten: state.kittenPlace, leaving: state.leaving)
            Heap(asleep: state.hello && state.shown, woken: state.woken, calm: calm)
            ZStack(alignment: .leading) { if state.hello { hello.transition(goes) } else { page.environment(\.comesFrom, calm ? 0 : state.backward ? -40 : 40).id(state.moment).transition(goes) } }
                .frame(width: Self.width, height: Onboarding.windowSize.height - 16, alignment: .leading)
                .offset(x: Self.left)
                .opacity(state.leaving ? 0 : 1)
                .offset(x: state.leaving && !calm ? -26 : 0)
            if state.moment != .ready, state.moment != .agree, !state.hello, !state.leaving {
                Button { state.goOn() } label: { Image(systemName: "arrow.right").font(.system(size: 17, weight: .semibold)).frame(width: 44) }
                    .buttonStyle(SceneButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .help("Go on").accessibilityLabel("Go on")
                    .offset(x: 796, y: 476)
                    .transition(calm ? .opacity : .scale(scale: 0.5).combined(with: .opacity))
            }
            if state.canGoBack, !state.leaving {
                QuietIcon(symbol: "chevron.left", size: 13, color: Scenery.faint, help: "Back") { state.goBack() }
                    .offset(x: 32, y: 0.5)
                    .transition(.opacity)
            }
        }
        .animation(calm ? .easeOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.72), value: state.moment)
        .animation(calm ? .easeOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.72), value: state.hello)
        .animation(.easeIn(duration: 0.17), value: state.leaving)
        .frame(width: Onboarding.windowSize.width, height: Onboarding.windowSize.height, alignment: .topLeading)
        // SwiftUI adds the title bar to a window's height: it reaches up under it, or the window would be that much too tall.
        .frame(width: Onboarding.windowSize.width, height: Onboarding.windowSize.height - Onboarding.titleBar, alignment: .bottom)
        .background(WindowHook { state.adopt($0) })
        .background { if state.canEscape { Button("") { state.escape() }.keyboardShortcut(.cancelAction).hidden() } }
        .sheet(isPresented: $otherWays) { AddAccountSheet() }
        .modifier(GuestJoinHost(firstRun: true))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in state.cameBack() }
    }

    /// Who they are, before anything is asked.
    private var hello: some View {
        VStack(alignment: .leading, spacing: 0) {
            BrandWord(width: 330).accessibilityAddTraits(.isHeader).comes(0)
            Text(Brand.fact).font(.system(size: 18)).foregroundStyle(Scenery.ink).padding(.top, 14).padding(.leading, 3).comes(1)
            Button { state.wakeUp(calm: calm) } label: { Text("Wake them up").font(.system(size: 15, weight: .semibold)).frame(width: 172) }
                .buttonStyle(SceneButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(state.woken)
                .padding(.top, 34).comes(2)
        }
        .padding(.leading, 40)
        .environment(\.comesFrom, calm ? 0 : 40)
    }

    /// The three in a heap, one eye open. Woken, all look at you; then the heap goes down behind the edge, and the black one comes up alone.
    private struct Heap: View {
        let asleep: Bool, woken: Bool, calm: Bool
        @State private var pictures: [NSImage] = []

        var body: some View {
            ZStack {
                if asleep, pictures.count == 2 {
                    ZStack {
                        Image(nsImage: pictures[0]).resizable().interpolation(.high)
                        Image(nsImage: pictures[1]).resizable().interpolation(.high).opacity(woken ? 1 : 0.001)
                    }
                    .aspectRatio(4 / 3, contentMode: .fit).frame(width: 484)
                    .scaleEffect(woken && !calm ? 1.035 : 1, anchor: .bottom)
                    .animation(calm ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.45), value: woken)
                    .shadow(color: Color(nsColor: Brand.ink).opacity(0.18), radius: 18, y: 12)
                    .transition(calm ? .opacity : .asymmetric(insertion: .opacity, removal: .offset(y: 520).animation(.timingCurve(0.5, 0, 0.9, 0.6, duration: 0.42))))
                }
            }
            .frame(width: 484, height: 363)
            .offset(x: 6, y: 148)
            .allowsHitTesting(false).accessibilityHidden(true)
            .onAppear { read() }.onChange(of: asleep) { _, _ in read() }
        }

        /// Only while they are there, and the window is: together they are 7 MB.
        private func read() {
            if !asleep { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if !OnboardingState.shared.hello || !OnboardingState.shared.shown { pictures = [] } } }
            else if pictures.isEmpty { pictures = [Brand.Art.catsOneAwake, .catsAwake].compactMap(Brand.image) }
        }
    }

    @ViewBuilder private var page: some View {
        switch state.moment {
        case .name: NamePage(state: state)
        case .kitten: KittenPage(state: state)
        case .agents: agents
        case .ready: ready
        case .agree:
            VStack(alignment: .leading, spacing: 28) {
                Question("Sends crash reports,\nnever your chats.").help(Onboarding.reportsHelp).comes(0)
                open("Agree").comes(1)
            }
        }
    }

    /// What was asked goes quickly, to the side it came from; what comes does so by its own parts (`comes`).
    private var goes: AnyTransition {
        guard !calm else { return .opacity }
        return .asymmetric(insertion: .identity, removal: .offset(x: state.backward ? 26 : -26).combined(with: .opacity).animation(.easeIn(duration: 0.16)))
    }

    private var agents: some View {
        VStack(alignment: .leading, spacing: 26) {
            Question("Who works with you?").comes(0)
            HStack(spacing: 11) {
                ForEach(Array(Provider.allCases.enumerated()), id: \.element) { i, p in
                    LogoTile(provider: p, link: state.link(p), key: i + 1, email: state.connected(p).first?.email, under: state.preview?.under == p,
                             connect: { state.connect(p) }, cancel: { state.cancelSignIn() })
                        .onHover { state.scene?.see($0 ? i : nil) }
                        .contextMenu { Button("Other Ways to Connect…") { otherWays = true } }
                }
            }
            .comes(1)
            Button { GuestJoin.shared.start() } label: { Text("I have an invite").font(.system(size: 12.5)).foregroundStyle(Scenery.faint).contentShape(Rectangle()) }
                .buttonStyle(.plain).help("Somebody gave you credit or a seat, by link or by mail").comes(2)
        }
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let k = state.kitten.flatMap(FirstRunKitten.named) {
                Pearl(size: 76).overlay { if let i = k.image { Image(nsImage: i).resizable().foregroundStyle(Scenery.ink).padding(6) } }
                    .padding(.leading, -2).padding(.bottom, 22).accessibilityHidden(true).comes(0)
            }
            Question(state.name.trimmed.isEmpty ? "Ready." : "Ready, \(state.name.trimmed).").comes(1)
            open(state.fromMenu ? "Done" : "Open").onHover { if $0 { state.scene?.perkUp() } }.padding(.top, 26).comes(2)
            Text(Onboarding.reportsLine).font(.system(size: 11)).foregroundStyle(Scenery.faint).help(Onboarding.reportsHelp)
                .padding(.top, 16).comes(3).opacity(state.needsAgree ? 1 : 0).accessibilityHidden(!state.needsAgree)
        }
    }

    private func open(_ label: String) -> some View {
        Button { state.leave(calm: calm) } label: { Text(label).font(.system(size: 15, weight: .semibold)).frame(width: 124) }
            .buttonStyle(SceneButtonStyle())
            .keyboardShortcut(.defaultAction)
    }

    /// The scene, told what happens beside it.
    private struct Scene: NSViewRepresentable {
        let opening: Int
        let moment: FirstRunCat.Moment
        /// The heap is there: the kitten waits below the edge.
        let asleep: Bool
        let waiting: Bool, connected: [Bool], kitten: Int?, leaving: Bool

        final class Seen { var last: Scene? }
        func makeCoordinator() -> Seen { Seen() }
        func makeNSView(context: Context) -> FirstRunSceneView {
            let v = FirstRunSceneView(frame: NSRect(origin: .zero, size: Onboarding.windowSize))
            OnboardingState.shared.scene = v
            return v
        }
        func updateNSView(_ v: FirstRunSceneView, context: Context) {
            if asleep { context.coordinator.last = nil; v.hide(); return }
            let was = context.coordinator.last
            context.coordinator.last = self
            if leaving { if was?.leaving != true { v.leave() }; return }
            // The first kitten is the one that sits there already.
            if was == nil || was?.opening != opening || was?.leaving == true || was?.moment != moment { v.go(moment, wearing: moment == .kitten && kitten != 0 ? kitten : nil) }
            else if let kitten, moment == .kitten, was?.kitten != kitten { v.pick(kitten) }
            else if moment == .agents, let i = connected.indices.first(where: { connected[$0] && was?.connected[$0] == false }) { v.connected(i) }
            if was?.waiting ?? false != waiting { v.wait(waiting) }
        }
    }
}

/// How far to the side the parts of a page start; 0 when nothing should move.
private struct ComesFromKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }
private extension EnvironmentValues { var comesFrom: CGFloat { get { self[ComesFromKey.self] } set { self[ComesFromKey.self] = newValue } } }

/// One after another, a little, the parts of a page come in once what was there has gone.
private struct Comes: ViewModifier {
    let order: Int
    @Environment(\.comesFrom) private var from
    @State private var here = false
    func body(content: Content) -> some View {
        let there = here || from == 0
        content.opacity(there ? 1 : 0).offset(x: there ? 0 : from)
            .onAppear { withAnimation(.timingCurve(0.2, 1.1, 0.32, 1, duration: 0.52).delay(0.15 + Double(order) * 0.045)) { here = true } }
    }
}
private extension View { func comes(_ order: Int) -> some View { modifier(Comes(order: order)) } }

// MARK: - What the scene's things look like

/// The colors of what stands on the wall of the brand's colors, by day and by night.
enum Scenery {
    private static func white(_ day: CGFloat, _ night: CGFloat) -> Color { Theme.adaptive(light: NSColor(white: 1, alpha: day), dark: NSColor(white: 1, alpha: night)) }
    static let ink = Theme.adaptive(light: Brand.ink, dark: Brand.cream), onInk = Theme.adaptive(light: Brand.cream, dark: Brand.ink)
    static let faint = Theme.adaptive(light: Theme.hex(0x26161A, alpha: 0.76), dark: Theme.hex(0xFFF1E1, alpha: 0.78))
    static let line = Theme.adaptive(light: Theme.hex(0x26161A, alpha: 0.38), dark: Theme.hex(0xFFF1E1, alpha: 0.4))
    static let cast = Theme.adaptive(light: Theme.hex(0x4A1026, alpha: 0.24), dark: NSColor(white: 0, alpha: 0.55))
    static let kitten = Theme.adaptive(light: Theme.hex(0x5A3A3E), dark: Theme.hex(0xE6CFC4))

    private static func both(_ day: UInt32, _ night: UInt32) -> Color { Theme.adaptive(light: Theme.hex(day), dark: Theme.hex(night)) }
    static func pearl(_ size: CGFloat) -> RadialGradient {
        RadialGradient(stops: [.init(color: both(0xFFFFFF, 0x7A3A62), location: 0), .init(color: both(0xFFFAF2, 0x5B2A4A), location: 0.37), .init(color: both(0xFFEAD6, 0x3E1C34), location: 0.75),
                               .init(color: both(0xFBD5B8, 0x2E1427), location: 1)], center: UnitPoint(x: 0.66, y: 0.21), startRadius: 0, endRadius: size * 1.03)
    }

    static let button = LinearGradient(colors: [both(0x4A3037, 0xFFFAF2), both(0x26161A, 0xF6DFC8)], startPoint: UnitPoint(x: 0.56, y: 0), endPoint: UnitPoint(x: 0.44, y: 1))
    static let glass = LinearGradient(colors: [white(0.82, 0.15), white(0.4, 0.055)], startPoint: UnitPoint(x: 0.7, y: 0), endPoint: UnitPoint(x: 0.3, y: 1))
    static let glassEdge = LinearGradient(colors: [white(0.95, 0.24), white(0.5, 0.06)], startPoint: .top, endPoint: .bottom)
    static let glassOver = white(0.4, 0.07)
}

/// The one thing asked, large. VoiceOver starts there when it changes.
private struct Question: View {
    let text: String
    @AccessibilityFocusState private var here: Bool
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 30, weight: .semibold)).tracking(-0.5).foregroundStyle(Scenery.ink)
            .lineLimit(2).minimumScaleFactor(0.6)
            .accessibilityAddTraits(.isHeader)
            .accessibilityFocused($here)
            .onAppear { here = true }
    }
}

/// The scene's ink button, round: the arrow at the lower right, and Open.
private struct SceneButtonStyle: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View { Look(c: c) }
    private struct Look: View {
        let c: Configuration
        @State private var over = false
        var body: some View {
            c.label.foregroundStyle(Scenery.onInk).frame(height: 44)
                .background(Capsule().fill(Scenery.button).shadow(color: Scenery.cast, radius: 9, y: 7))
                .contentShape(Capsule())
                .scaleEffect(c.isPressed ? 0.95 : over ? 1.04 : 1)
                .animation(.spring(response: 0.3, dampingFraction: 0.6), value: over)
                .animation(.spring(response: 0.2, dampingFraction: 0.7), value: c.isPressed)
                .onHover { over = $0 }
        }
    }
}

// MARK: - 1. Your name

private struct NamePage: View {
    @ObservedObject var state: OnboardingState
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Question("What’s your name?").comes(0)
            TextField("Your name", text: $state.name, prompt: Text(""))
                .textFieldStyle(.plain)
                .font(.system(size: state.name.count > 22 ? 21 : 30, weight: .semibold)).foregroundStyle(Scenery.ink)
                .hint("Your name", state.name.isEmpty, .system(size: 30, weight: .semibold), color: Scenery.faint)
                .focused($typing)
                .onSubmit { state.goOn() }
                .accessibilityLabel("Your name")
                .frame(height: 52)
                .overlay(alignment: .bottom) { Rectangle().fill(Scenery.line).frame(height: 1) }
                .comes(1)
        }
        .onAppear { focus() }
        .onChange(of: state.shown) { _, on in if on { focus() } }
    }

    /// The caret goes after the name, in ink: the name marked, or the accent color, would be the page's loudest thing.
    private func focus() {
        DispatchQueue.main.async {
            typing = true
            DispatchQueue.main.async {
                guard let editor = state.window?.firstResponder as? NSTextView else { return }
                editor.insertionPointColor = NSColor(Scenery.ink)
                editor.moveToEndOfDocument(nil)
            }
        }
    }
}

// MARK: - 2. Your kitten

/// The disc a kitten sits on, lit from the right like all of it.
private struct Pearl: View {
    let size: CGFloat
    var body: some View { Circle().fill(Scenery.pearl(size)).shadow(color: Scenery.cast, radius: 6, y: 6).frame(width: size, height: size) }
}

private struct KittenPage: View {
    @ObservedObject var state: OnboardingState
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            Question("Pick your kitten.").comes(0)
            VStack(alignment: .leading, spacing: 16) {
                let all = FirstRunKitten.all, across = FirstRunKitten.across
                ForEach(Array(stride(from: 0, to: all.count, by: across)), id: \.self) { row in
                    HStack(spacing: 18) {
                        ForEach(all[row..<min(row + across, all.count)]) { k in
                            KittenChoice(kitten: k, on: state.kitten == k.id, over: { state.scene?.hear() }) { state.kitten = k.id }
                        }
                    }
                }
            }
            // The arrow keys walk over them.
            .focusable().focusEffectDisabled().focused($focused)
            .onMoveCommand { state.moveKitten($0) }
            .accessibilityElement(children: .contain).accessibilityLabel("Kittens")
            .comes(1)
        }
        .onAppear { DispatchQueue.main.async { focused = true } }
    }
}

private struct KittenChoice: View {
    let kitten: FirstRunKitten, on: Bool
    let over: () -> Void, pick: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: pick) {
            ZStack {
                Pearl(size: 66).overlay { Circle().strokeBorder(Scenery.ink, lineWidth: 2).padding(-2) }
                    .opacity(on ? 1 : 0).scaleEffect(on ? 1 : 0.8)
                if let i = kitten.image {
                    Image(nsImage: i).resizable().frame(width: 66, height: 66)
                        .foregroundStyle(on || hovering ? Scenery.ink : Scenery.kitten)
                        .shadow(color: Scenery.cast.opacity(on ? 0 : 0.8), radius: 4, y: 5)
                        .scaleEffect(on ? 0.82 : 1).offset(y: on ? 1 : hovering ? -3 : 0)
                }
            }
            .frame(width: 60, height: 60)
            .contentShape(Circle().inset(by: -3))
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.36, dampingFraction: 0.6), value: hovering)
        .animation(.spring(response: 0.36, dampingFraction: 0.6), value: on)
        .onHover { hovering = $0; if $0 { over() } }
        .help(kitten.title).accessibilityLabel(kitten.title).accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - 3. Who works with you

/// One account to connect, on glass: its logo and its name. A click signs in. While the browser is open a ring turns
/// around the logo and the name gives its place to Cancel, and to Try again when the sign-in didn't end well.
struct LogoTile: View {
    let provider: Provider
    let link: OnboardingState.Link
    let key: Int
    let email: String?
    var under = false        // drawn as under the pointer (pictures)
    let connect: () -> Void
    let cancel: () -> Void
    @State private var hovering = false

    var body: some View {
        let clicks = link == .open || link == .failed, lit = clicks && (hovering || under)
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        Button(action: connect) {
            VStack(spacing: 0) {
                ProviderLogo(provider: provider, size: 34, color: Scenery.ink)
                    .frame(width: 58, height: 58)
                    .overlay { if link == .waiting { SpinRing().transition(.opacity) } }
                    .padding(.top, 18)
                    .accessibilityHidden(true)
                Text(link == .failed ? "Try again" : provider.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Scenery.ink)
                    .opacity(link == .waiting ? 0 : 1)
                    .padding(.top, 11)
                Spacer(minLength: 0)
            }
            .frame(width: 118, height: 128)
            .opacity(link == .missing ? 0.38 : 1)
            .background(shape.fill(Scenery.glass).opacity(link == .missing ? 0.6 : 1).shadow(color: Scenery.cast.opacity(0.55), radius: 13, y: 9))
            .background(shape.fill(Scenery.glassOver).opacity(lit ? 1 : 0))
            .overlay(shape.strokeBorder(Scenery.glassEdge, lineWidth: 1))
            .overlay(alignment: .topTrailing) { mark.padding(10) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(KeyEquivalent(Character("\(key)")))
        .accessibilityLabel(provider.name)
        .accessibilityValue(state)
        .accessibilityRespondsToUserInteraction(clicks)
        .allowsHitTesting(clicks)
        // Only the word cancels: a double-click on the logo must not end what its first click began.
        .overlay(alignment: .top) {
            if link == .waiting {
                Button(action: cancel) { Text("Cancel").font(.system(size: 13)).foregroundStyle(Scenery.faint).frame(width: 74, height: 24).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cancel the \(provider.name) sign-in")
                    .padding(.top, 83)
            }
        }
        .offset(y: lit ? -3 : 0)
        .contentShape(Rectangle())
        .animation(.spring(response: 0.36, dampingFraction: 0.62), value: lit)
        .animation(.spring(response: 0.34, dampingFraction: 0.6), value: link)
        .onHover { hovering = $0 }
        .help(link == .open ? "Connect (⌘\(key))" : link == .connected ? email ?? state : state)
    }

    /// Said by the tooltip, and to VoiceOver.
    var state: String {
        switch link {
        case .open: return "Not connected"
        case .missing: return "Not installed"
        case .waiting: return provider == .antigravity ? "Finish in Terminal" : "Finish in your browser"
        case .failed: return "The sign-in didn’t finish"
        case .connected: return "Connected"
        }
    }

    @ViewBuilder private var mark: some View {
        if link == .connected || link == .failed {
            Image(systemName: link == .connected ? "checkmark" : "exclamationmark").font(.system(size: 9.5, weight: .bold)).foregroundStyle(Scenery.onInk)
                .frame(width: 20, height: 20).background(Circle().fill(Scenery.ink))
                .transition(.scale(scale: 0.3).combined(with: .opacity))
        }
    }
}
