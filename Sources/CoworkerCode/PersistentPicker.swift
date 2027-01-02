import SwiftUI

// The top of the model panel, a copy of ChatGPT's Codex picker (Minas, 25 Dec 2026; sizes and colours read from
// chatgpt.com): the Agents button where ChatGPT has Fast, the effort over the model, and a pill slider whose last stop
// is ∞ Persistent. Dragging onto ∞ keeps the effort you came from: Persistent at XHigh goes on until done, thinking at
// XHigh. Off ∞ a chat answers once. Agents is Claude Code's `ultracode` on every message, at any effort.

enum PickColors {
    static let accent = Theme.adaptive(light: Theme.hex(0x0169CC), dark: Theme.hex(0x99CEFF))
    static let max = Theme.adaptive(light: Theme.hex(0x8A3FFC), dark: Theme.hex(0xB98CFF))
    static let persistent = Theme.adaptive(light: Theme.hex(0x7C4DDB), dark: Theme.hex(0xBE95FA))
    static let fill = Color(nsColor: Theme.hex(0x0285FF))
    static let iconOn = Theme.adaptive(light: Theme.hex(0x0285FF), dark: Theme.hex(0x339CFF))
    static let track = Theme.adaptive(light: NSColor(white: 0, alpha: 0.06), dark: NSColor(red: 237 / 255, green: 237 / 255, blue: 237 / 255, alpha: 0.1))
    static let ring = Theme.adaptive(light: NSColor(white: 0, alpha: 0.1), dark: NSColor(white: 1, alpha: 0.15))
    static let tickOff = Theme.adaptive(light: NSColor(white: 0, alpha: 0.22), dark: NSColor(red: 175 / 255, green: 175 / 255, blue: 175 / 255, alpha: 0.5))
    static let tertiary = Theme.adaptive(light: Theme.hex(0x8F8F8F), dark: Theme.hex(0xAFAFAF))
    static let secondary = Theme.adaptive(light: Theme.hex(0x5D5D5D), dark: Theme.hex(0xCDCDCD))
    static let deep = Theme.adaptive(light: Theme.hex(0x4B1DBC), dark: Theme.hex(0x4525A0))
    static let lavender = Theme.adaptive(light: Theme.hex(0xB48BFF), dark: Theme.hex(0xB28CFF))
    static let infOn = Color(red: 83 / 255, green: 45 / 255, blue: 141 / 255)
}

/// Two little bots, the back one peeking over the front one: Agents. Drawn on a 16 point grid.
struct BotsIcon: View {
    var size: CGFloat = 16

    var body: some View {
        Canvas { c, sz in
            let k = sz.width / 16
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
            let line = StrokeStyle(lineWidth: 1.4 * k, lineCap: .round, lineJoin: .round)
            var back = Path()
            back.move(to: p(7.75, 6))
            back.addLine(to: p(7.75, 4.4))
            back.addArc(tangent1End: p(7.75, 2.6), tangent2End: p(9.55, 2.6), radius: 1.8 * k)
            back.addLine(to: p(12.65, 2.6))
            back.addArc(tangent1End: p(14.45, 2.6), tangent2End: p(14.45, 4.4), radius: 1.8 * k)
            back.addLine(to: p(14.45, 7.2))
            back.addArc(tangent1End: p(14.45, 9), tangent2End: p(12.65, 9), radius: 1.8 * k)
            back.addLine(to: p(10.75, 9))
            back.move(to: p(11.1, 2.6)); back.addLine(to: p(11.1, 1.4))
            c.stroke(back, with: .foreground, style: line)
            c.stroke(Path(roundedRect: CGRect(x: 1.5 * k, y: 6.2 * k, width: 8.6 * k, height: 7.6 * k), cornerRadius: 2.2 * k), with: .foreground, style: line)
            var antenna = Path(); antenna.move(to: p(5.8, 6.2)); antenna.addLine(to: p(5.8, 4.6))
            c.stroke(antenna, with: .foreground, style: line)
            for (x, y, r) in [(5.8, 4.1, 0.55), (4.15, 10, 0.85), (7.45, 10, 0.85), (12.2, 5.3, 0.7)] as [(CGFloat, CGFloat, CGFloat)] {
                c.fill(Path(ellipseIn: CGRect(x: (x - r) * k, y: (y - r) * k, width: 2 * r * k, height: 2 * r * k)), with: .foreground)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The ∞ of ChatGPT's picker, drawn as its icon is: one stroke through two loops.
struct LoopIcon: View {
    var body: some View {
        Canvas { c, sz in
            let k = sz.width / 16
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
            var path = Path()
            path.move(to: p(8, 8))
            path.addCurve(to: p(3.7, 5.2), control1: p(6.6, 6.4), control2: p(5.6, 5.2))
            path.addArc(center: p(3.7, 8), radius: 2.8 * k, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: true)
            path.addCurve(to: p(8, 8), control1: p(5.6, 10.8), control2: p(6.6, 9.6))
            path.addCurve(to: p(12.3, 5.2), control1: p(9.4, 6.4), control2: p(10.4, 5.2))
            path.addArc(center: p(12.3, 8), radius: 2.8 * k, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
            path.addCurve(to: p(8, 8), control1: p(10.4, 10.8), control2: p(9.4, 9.6))
            c.stroke(path, with: .foreground, style: StrokeStyle(lineWidth: 1.9 * k, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

/// What the card does to a chat, apart from the view (tests use it too).
@MainActor
enum Persistent {
    /// The slider's efforts: Auto isn't one of them (a chat on Auto shows no knob until you choose).
    static func stops(_ p: Provider) -> [(label: String, value: String)] {
        ModelCatalog.efforts(p).filter { !$0.value.isEmpty }.map { ($0.value == "medium" ? "Medium" : $0.label, $0.value) }
    }

    static func level(_ s: AgentSession) -> String {
        stops(s.provider).first { $0.value == s.config.effort }?.label ?? "Auto"
    }

    /// The word over the model: the effort, Persistent, or Codex's Ultra when Agents take its place.
    static func word(_ s: AgentSession) -> String {
        if Goals.on(s) { return "Persistent" }
        if s.provider == .codex, s.config.agents == true { return "Ultra" }
        return level(s)
    }

    @discardableResult
    private static func choose(_ effort: String, for s: AgentSession) -> (() -> Void)? {
        s.config.effort = effort
        s.config.effortBefore = nil
        AppModel.shared.sessions.save()
        return StartOn.shared.remember(s)
    }

    /// The slider stopped on one of its stops: `index` past the efforts is ∞. Persistent keeps the effort as it was.
    static func land(_ s: AgentSession, at index: Int) {
        let list = stops(s.provider)
        if index >= list.count {
            Goals.turnOn(s)
        } else {
            if Goals.on(s) { s.persistent = false }
            choose(list[max(0, index)].value, for: s)
        }
    }

    /// The stop after this one, from the last back to the first.
    static func after(_ value: String, _ list: [(label: String, value: String)]) -> String {
        list[list.firstIndex { $0.value == value }.map { ($0 + 1) % list.count } ?? 0].value
    }

    /// ⇧ in the open panel (ShiftKey.swift): the next effort, from Max back to Low. Never onto ∞ or off it: on the way
    /// past it a chat at rest would start to work, and one that goes on would stop. What it answers takes the step back.
    @discardableResult
    static func next(_ s: AgentSession) -> () -> Void {
        let was = (s.config.effort, s.config.effortBefore)
        let undo = choose(after(s.config.effort, stops(s.provider)), for: s)
        return { (s.config.effort, s.config.effortBefore) = was; undo?(); AppModel.shared.sessions.save() }
    }

    /// The stop `by` further, as far as they go. From none of them (Auto) the first.
    static func step(_ value: String, _ list: [(label: String, value: String)], by: Int) -> String {
        list[list.firstIndex { $0.value == value }.map { min(list.count - 1, max(0, $0 + by)) } ?? 0].value
    }

    /// ← and → in the open panel: a level down or up, never onto ∞ or off it, as with ⇧.
    static func step(_ s: AgentSession, by: Int) {
        let new = step(s.config.effort, stops(s.provider), by: by)
        guard new != s.config.effort else { return }
        choose(new, for: s)
    }

    static func setAgents(_ s: AgentSession, _ on: Bool) {
        guard ModelCatalog.hasAgents(s.provider) else { return }
        s.config.agents = on ? true : nil
        AppModel.shared.sessions.save()
    }
}

/// ChatGPT's picker for one chat: 51 points of Agents, effort and model, then the 40 point slider row.
struct EffortCard: View {
    @ObservedObject var session: AgentSession
    /// The model list under the card, opened and folded by the model's name.
    @Binding var models: Bool
    /// The model the arrows are on (ModelChip).
    var aim: ModelOption?
    /// How many times slower the knob and the fill move: for their check, which a slow Mac looks at too late otherwise.
    static var pace = 1.0
    @State private var hoverIcon = false
    @State private var hoverPick = false
    /// Where the knob is while you drag it (nil: at its stop).
    @State private var dragX: CGFloat?

    var body: some View {
        let on = Goals.on(session), agents = session.config.agents == true, has = ModelCatalog.hasAgents(session.provider)
        let maxed = !on && session.config.effort == "max"
        VStack(spacing: 0) {
            ZStack {
                VStack(spacing: 0) {
                    Text(Persistent.word(session))
                        .font(.system(size: 16, weight: .medium)).lineLimit(1)
                        .foregroundStyle(on ? PickColors.persistent : maxed || (agents && session.provider == .codex) ? PickColors.max : PickColors.accent)
                        .frame(height: 22.857)
                    HStack(spacing: 4) {
                        Text(name + (on ? level : "")).font(.system(size: 12)).foregroundStyle(PickColors.secondary).lineLimit(1)
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(PickColors.tertiary)
                            .rotationEffect(.degrees(models ? 90 : 0))
                    }
                    .frame(height: 16)
                }
                .padding(.vertical, 4).frame(width: on ? 190 : 106 + 40, height: 51)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hoverPick ? Theme.hover : .clear))
                .contentShape(Rectangle())
                .onHover { hoverPick = $0 }
                .onTapGesture { withAnimation(.snappy(duration: 0.15)) { models.toggle() } }
                .help(models ? "Fold the models away" : "Choose the model")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(Persistent.word(session)), \(name)\(on ? level : "")")
                .accessibilityAddTraits(.isButton)
                HStack {
                    if has {
                        BotsIcon()
                            .foregroundStyle(agents ? (on ? PickColors.persistent : PickColors.iconOn) : PickColors.tertiary)
                            .frame(width: 26, height: 32)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hoverIcon ? Theme.hover : .clear))
                            .contentShape(Rectangle())
                            .onHover { hoverIcon = $0 }
                            .onTapGesture { Persistent.setAgents(session, !agents) }
                            .help(agentsHelp(agents))
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Agents")
                            .accessibilityValue(agents ? "On" : "Off")
                            .accessibilityAddTraits(agents ? [.isButton, .isSelected] : .isButton)
                            .frame(maxHeight: .infinity, alignment: .top)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 3)
            }
            .frame(height: 51)
            slider(on: on).padding(.vertical, 4).padding(.horizontal, 8).frame(height: 40)
        }
    }

    private var name: String { aim?.name ?? ModelChip.name(session) }

    private func agentsHelp(_ on: Bool) -> String {
        let what = session.provider == .codex ? "Agents: Codex's Ultra level, which splits the work among agents" : "Agents: every message may split the work across parallel agents (ultracode), at the effort you choose"
        return what + (on ? ". On, click to turn off." : ". Click to turn on.")
    }

    // MARK: the slider

    private func slider(on: Bool) -> some View {
        let stops = Persistent.stops(session.provider)
        let at: Int? = on ? stops.count : stops.firstIndex { $0.value == session.config.effort }
        return GeometryReader { g in
            let track = max(60, g.size.width - 36)
            let x = { (i: Int) -> CGFloat in i >= stops.count ? track + 22 : 13 + (track - 26) * CGFloat(i) / CGFloat(max(1, stops.count - 1)) }
            let knob = dragX ?? at.map(x)
            // On ∞ the fill ends at the effort it thinks at, with a small dot there; on Auto it is all of the track.
            let level = on && dragX == nil ? stops.firstIndex { $0.value == session.config.effort }.map(x) : nil
            let fill = on && dragX == nil ? level.map { min(track, $0 + 13) } ?? track : knob.map { min(track, max(24, $0)) }
            ZStack(alignment: .topLeading) {
                // The track, its fill to the knob's middle (the knob covers its end) and a dot per effort.
                ZStack(alignment: .leading) {
                    Capsule().fill(PickColors.track)
                    if on && dragX == nil {
                        Capsule().fill(LinearGradient(stops: [.init(color: PickColors.lavender, location: 0), .init(color: PickColors.deep, location: 0.24),
                                                              .init(color: PickColors.deep, location: 0.76), .init(color: PickColors.lavender, location: 1)],
                                                      startPoint: .leading, endPoint: .trailing)).frame(width: fill)
                    } else if let fill {
                        Capsule().fill(PickColors.fill).frame(width: fill)
                    }
                    ForEach(stops.indices, id: \.self) { i in
                        Circle().fill((level ?? knob).map { x(i) < $0 } ?? false ? Color.white.opacity(0.3) : PickColors.tickOff)
                            .frame(width: 4, height: 4).position(x: x(i), y: 12)
                    }
                    if let level { Circle().fill(.white).frame(width: 8, height: 8).position(x: level, y: 12) }
                }
                .frame(width: track, height: 24)
                .overlay(Capsule().strokeBorder(PickColors.ring, lineWidth: 0.5))
                .clipShape(Capsule())
                .offset(y: 2)
                // ∞, the last stop: a white disc, its loops purple while it is on.
                ZStack {
                    Circle().fill(.white)
                    LoopIcon().foregroundStyle(on && dragX == nil ? PickColors.infOn : Color.black.opacity(0.6))
                }
                .frame(width: 28, height: 28)
                .overlay(Circle().strokeBorder(PickColors.ring, lineWidth: 0.5))
                .overlay(Circle().stroke(PickColors.persistent.opacity(on && dragX == nil ? 0.45 : 0), lineWidth: 2))
                .shadow(color: .black.opacity(0.1), radius: 1)
                .offset(x: track + 8)
                .help(on ? "Persistent: goes on until it is done, thinking at \(effortName). Slide back to answer once." : "Persistent: slide here to go on until it is done, at the same effort")
                // The knob: on ∞ the disc is the knob; on Auto there is none until you choose.
                if let knob, !(on && dragX == nil) {
                    Circle().fill(.white)
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.59))
                        .shadow(color: .black.opacity(0.12), radius: 1.5, y: 1)
                        .frame(width: 28, height: 28)
                        .offset(x: knob - 14)
                        .allowsHitTesting(false)
                }
            }
            .animation(dragX == nil ? .snappy(duration: 0.18 * Self.pace) : nil, value: [knob, level])
            // The whole row, ∞ too: offsets move what is drawn, not the ZStack's own frame, which would end at the track.
            .frame(width: g.size.width, height: 28, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in dragX = min(x(stops.count), max(x(0), v.location.x)) }
                .onEnded { v in
                    let px = min(x(stops.count), max(x(0), v.location.x))
                    let best = (0...stops.count).min { abs(x($0) - px) < abs(x($1) - px) } ?? 0
                    dragX = nil
                    Persistent.land(session, at: best)
                })
        }
        .frame(height: 28)
        .accessibilityElement()
        .accessibilityLabel("Effort")
        .accessibilityValue(Persistent.word(session))
        .accessibilityAdjustableAction { d in
            let now = at ?? 0
            switch d {
            case .increment: Persistent.land(session, at: min(stops.count, now + 1))
            case .decrement: Persistent.land(session, at: max(0, now - 1))
            @unknown default: break
            }
        }
    }

    /// Persistent controls how long the chat goes on. Always show its thinking level as well.
    private var level: String { " · " + Persistent.level(session) }

    private var effortName: String {
        session.config.effort.isEmpty ? "the account's default level" : Persistent.level(session)
    }
}
