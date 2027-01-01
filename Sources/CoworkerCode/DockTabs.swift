import SwiftUI
import AppKit
import Combine

// The side panel's tabs: words at its top, with no box and no line around them. The whole height of the top line and the
// room around a word belong to its tab, so a press between two words still finds one. Pulled sideways a tab follows the
// pointer, the others slide aside and it snaps into its new place, as the projects do on their column (RailProjects).

/// Where the tabs stand, worked out from how wide their names are.
enum TabRow {
    /// A tab: `lead` before its word, then `field` with the × in its middle. The four usual tabs fit the panel as it comes.
    static let lead: CGFloat = 8, field: CGFloat = 26
    static var around: CGFloat { lead + field }
    /// The words' size. The open tab's are a little stronger, and every tab is as wide as if it were the open one.
    static let size: CGFloat = 14
    /// The button after the last tab, and what the panel's own button takes behind it.
    static let plus: CGFloat = 26
    static var end: CGFloat { SidePanelButton.room - 6 }

    /// The sign in front of a name, where a tab has one, with the gap after it.
    static let sign: CGFloat = 19

    static func name(_ title: String) -> CGFloat { SessionHeader.wide(title, size, .medium) }

    /// How wide each tab is. A sign takes its room from its own name where there isn't enough for all, not from the other tabs.
    static func widths(_ names: [CGFloat], signs: [Bool], room: CGFloat) -> [CGFloat] {
        self.names(zip(names, signs).map { $0 + ($1 ? sign : 0) }, room: room - around * CGFloat(names.count)).map { $0 + around }
    }

    /// How wide each name may be: in full when there is room for all, else the longest give way first, none below `least`.
    static func names(_ wants: [CGFloat], room: CGFloat, least: CGFloat = 72, most: CGFloat = 240) -> [CGFloat] {
        let wants = wants.map { min($0, most) }
        var over = wants.reduce(0, +) - room, cap = wants.max() ?? 0
        guard over > 0 else { return wants }
        let long = wants.sorted(by: >)
        for (i, _) in long.enumerated() where cap > least && over > 0 {
            // Down to the next longest one, all the longer ones together.
            let next = max(i + 1 < long.count ? long[i + 1] : 0, least), n = CGFloat(i + 1)
            let step = min(cap - next, over / n)
            cap -= step
            over -= step * n
        }
        return wants.map { min($0, max(cap, least).rounded(.down)) }
    }

    /// The place a tab pulled `dx` sideways takes when it is let go: past a neighbor once its edge is over that one's middle.
    static func landing(_ widths: [CGFloat], from: Int, dx: CGFloat) -> Int {
        guard widths.indices.contains(from) else { return from }
        let x = widths[..<from].reduce(0, +)
        var place = from, at = x
        if dx < 0 {
            for i in stride(from: from - 1, through: 0, by: -1) {
                at -= widths[i]
                if x + dx < at + widths[i] / 2 { place = i }
            }
        } else {
            for i in from..<widths.count {
                if i > from, x + widths[from] + dx > at + widths[i] / 2 { place = i }
                at += widths[i]
            }
        }
        return place
    }

    /// How far tab `i` stands from its own place while `from` is pulled: that one follows the pointer, a little past the
    /// first and the last place at most, and the ones it passes make room.
    static func shift(_ i: Int, _ widths: [CGFloat], from: Int, to: Int, dx: CGFloat) -> CGFloat {
        guard widths.indices.contains(from) else { return 0 }
        if i == from {
            let before = widths[..<from].reduce(0, +), after = widths[(from + 1)...].reduce(0, +)
            return min(max(dx, -before - 8), after + 8)
        }
        if from < to, i > from, i <= to { return -widths[from] }
        if from > to, i >= to, i < from { return widths[from] }
        return 0
    }
}

/// Behind the tabs of a row that scrolls: each new `turn` brings `middle`, a place in the row, to the middle of what can be seen. Not
/// SwiftUI's animated `scrollTo`: that one holds on to its goal for a while, and put the row back under a tab pulled right after.
struct RowGlide: NSViewRepresentable {
    let middle: CGFloat
    let turn: Int

    final class V: NSView {
        /// The one under way. A press on a tab stops it.
        static weak var going: V?
        var turn = 0
        private var timer: Timer?

        func stop() { timer?.invalidate(); timer = nil }

        func go(_ middle: CGFloat) {
            stop()
            guard let sv = enclosingScrollView else { return }
            let clip = sv.contentView, from = clip.bounds.minX, began = ProcessInfo.processInfo.systemUptime
            let calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self, weak sv] _ in
                MainActor.assumeIsolated {
                    guard let self, let sv, let row = sv.documentView else { return }
                    // Where it goes is asked each time: a new tab makes the row longer a moment later.
                    let part = calm ? 1 : min(1, (ProcessInfo.processInfo.systemUptime - began) / 0.2), clip = sv.contentView
                    let goal = min(max(middle - clip.bounds.width / 2, 0), max(0, row.frame.width - clip.bounds.width))
                    clip.scroll(to: NSPoint(x: from + (goal - from) * (1 - pow(1 - part, 3)), y: clip.bounds.minY))
                    sv.reflectScrolledClipView(clip)
                    if part == 1 { self.stop() }
                }
            }
            RunLoop.main.add(t, forMode: .common)
            (timer, Self.going) = (t, self)
        }

        override func hitTest(_ p: NSPoint) -> NSView? { nil }
        override func viewWillMove(toWindow w: NSWindow?) { if w == nil { stop() } }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.turn = turn; return v }
    func updateNSView(_ v: V, context: Context) { if v.turn != turn { v.turn = turn; v.go(middle) } }
}

/// A side chat's name and whether it is working: the chat itself says when they change, not the store it is in. So the row listens
/// to the chats it has.
@MainActor
final class TabChats: ObservableObject {
    private var heard: [UUID: AnyCancellable] = [:]

    func follow(_ chats: [AgentSession]) {
        let ids = Set(chats.map(\.id))
        heard = heard.filter { ids.contains($0.key) }
        for s in chats where heard[s.id] == nil {
            heard[s.id] = s.$title.removeDuplicates().combineLatest(s.$state.map(\.busy).removeDuplicates()).dropFirst()
                // A moment later, when the chat has the new value.
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in MainActor.assumeIsolated { self?.objectWillChange.send() } }
        }
    }
}

/// The panel's top line: its tabs, + after the last. The window's own button at the end of the line hides the panel (its
/// tabs stay for next time).
struct DockTabStrip: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var sessions: SessionStore
    /// The tab being pulled to a new place, and how far.
    @State private var pulled: DockTab? = WindowShots.on("pull") ? .files : nil
    @State private var dx: CGFloat = WindowShots.on("pull") ? 58 : 0
    /// How far a row that doesn't fit is scrolled.
    @State private var scrolled: CGFloat = 0
    /// The tab to bring to the middle, as a place in the row.
    @State private var glide = (middle: CGFloat(0), turn: 0)
    @StateObject private var heard = TabChats()

    private func chat(_ t: DockTab) -> AgentSession? {
        if case .chat(let id) = t { return sessions.session(id) }
        return nil
    }

    var body: some View {
        let chats = model.dockTabs.compactMap(chat)
        GeometryReader { g in
            // On its home with no tab open there is nothing to switch to, and the page itself is what + opens.
            if !model.dockTabs.isEmpty {
                let tabs = model.dockTabs, titles = tabs.map(title), plus = model.dockTab != .empty
                let room = g.size.width - (plus ? TabRow.plus : 0)
                let widths = TabRow.widths(titles.map(TabRow.name), signs: tabs.map { sign($0) != nil }, room: room)
                let all = widths.reduce(0, +), more = max(0, all - room), fits = more == 0
                HStack(spacing: 0) {
                    // More than fit: they scroll, and fade out at an end where the row goes on. When all fit it is the same row,
                    // only held still: another one in its place would drop the tab being pulled.
                    ScrollViewReader { p in
                        ScrollView(.horizontal, showsIndicators: false) {
                            row(tabs, titles, widths).background(RowGlide(middle: glide.middle, turn: glide.turn)).onGeometryChange(for: CGFloat.self) { -$0.frame(in: .named(Self.space)).minX } action: { scrolled = $0 }
                        }
                            .scrollDisabled(fits).scrollClipDisabled(fits)
                            .frame(width: min(all, room))
                            .coordinateSpace(name: Self.space)
                            .mask(HStack(spacing: 0) { Self.fade(.trailing, 28, gone: 4, part: fits ? 0 : scrolled / 20); Color.black; Self.fade(.leading, 28, gone: 4, part: (more - scrolled) / 20) }
                                // A pulled one may hang a little past the first and the last place.
                                .padding(.horizontal, fits ? -12 : 0))
                            .background(OwnPulls())
                            .onAppear { if !fits, let t = model.dockTab { p.scrollTo(t, anchor: .center) } }
                            .onChange(of: model.dockTab) { _, t in
                                // One in full sight stays under the pointer, any other comes to the middle.
                                guard !fits, let t, let i = tabs.firstIndex(of: t) else { return }
                                let x = widths[..<i].reduce(0, +)
                                if x < scrolled + 20 || x + widths[i] > scrolled + room - 20 { glide = (x + widths[i] / 2, glide.turn + 1) }
                            }
                    }
                    if plus { add }
                }
            }
        }
        .frame(height: Theme.topLine)
        .padding(.leading, PanelInset.edge - TabRow.lead).padding(.trailing, TabRow.end + (model.pageCloses ? SidePanelButton.cross : 0))
        // Closed, opened or another chat's while one is pulled: nothing is left hanging.
        .onChange(of: model.dockTabs) { (pulled, dx) = (nil, 0) }
        .onChange(of: chats.map(\.id), initial: true) { heard.follow(chats) }
    }

    private static let space = "tabs"

    /// Black on the side it starts from, gone at the other and for its last `gone` points; `part` of the way there only.
    static func fade(_ from: UnitPoint, _ width: CGFloat, gone: CGFloat = 0, part: CGFloat = 1) -> some View {
        LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black.opacity(1 - min(1, max(0, part))), location: 1 - gone / width)],
                       startPoint: from, endPoint: from == .leading ? .trailing : .leading).frame(width: width)
    }

    private func row(_ tabs: [DockTab], _ titles: [String], _ widths: [CGFloat]) -> some View {
        let from = pulled.flatMap(tabs.firstIndex(of:)), to = from.map { TabRow.landing(widths, from: $0, dx: dx) }
        return HStack(spacing: 0) {
            ForEach(Array(tabs.enumerated()), id: \.element) { i, t in
                let lifted = pulled == t
                DockTabChip(title: titles[i], sign: sign(t), what: what(t), width: widths[i], on: model.dockTab == t, busy: busy(t), lifted: lifted, quiet: pulled != nil,
                            open: { if t == .terminal { TerminalStore.show() } else { model.dockTab = t } },
                            close: { model.closeDockTab(t) },
                            pull: { x in if pulled == nil { withAnimation(RailProjects.snap) { pulled = t } }; dx = x },
                            drop: { x in
                                withAnimation(RailProjects.snap) {
                                    model.moveDockTab(t, to: TabRow.landing(widths, from: i, dx: x))
                                    (pulled, dx) = (nil, 0)
                                }
                            })
                    // Pulled over the others it hides them, so that two words never run through each other.
                    .background {
                        if lifted { PanelFill().mask(HStack(spacing: 0) { Self.fade(.trailing, 12); Color.black; Self.fade(.leading, 12) }).padding(.horizontal, -8) }
                    }
                    .rightClickMenu { entries(t) }
                    .accessibilityActions {
                        if i > 0 { Button("Move Left") { model.moveDockTab(t, to: i - 1) } }
                        if i + 1 < tabs.count { Button("Move Right") { model.moveDockTab(t, to: i + 1) } }
                    }
                    .offset(x: from.map { TabRow.shift(i, widths, from: $0, to: to ?? $0, dx: dx) } ?? 0)
                    .zIndex(lifted ? 1 : 0)
                    // The others slide aside when the place it would land in changes; the pulled one stays under the pointer.
                    .animation(lifted ? nil : RailProjects.slide, value: to)
                    .id(t)
            }
        }
    }

    /// A new empty tab: its page offers what it can become; right-click for the list.
    private var add: some View {
        QuietIcon(symbol: "plus", size: 13, help: "New tab") { withAnimation(.snappy(duration: 0.15)) { model.openDock(.empty) } }
            .rightClickMenu { plusEntries() }
            .modifier(TopLine())
            .frame(width: TabRow.plus)
    }

    func title(_ t: DockTab) -> String {
        switch t {
        case .chat:
            guard let s = chat(t) else { return "Chat" }
            return s.title.hasPrefix("btw: ") ? String(s.title.dropFirst(5)) : s.title
        case .browser: return "Browser"
        case .info: return "Chat settings"
        case .skills: return "Skills"
        case .files: return "Files"
        case .tasks: return "Tasks"
        case .terminal: return "Terminal"
        case .activity: return "Activity"
        case .machines: return "Machines"
        case .roadmap: return "Roadmap"
        case .artifact: return model.dockArtifact?.name ?? "Widget"
        case .agent(let id, let call): return sessions.session(id).flatMap { AgentRun.find(call, in: $0) }.map(AgentRun.name) ?? "Agent"
        case .empty: return "New tab"
        }
    }

    private func busy(_ t: DockTab) -> Bool { chat(t)?.state.busy ?? false }

    /// What a tab is, where its name doesn't say so: a chat, a page and a picture all go by names of their own (Minas, 25 Dec 2026:
    /// "the ones with chat should show chat icon"). Browser, Files, Tasks and the like are their own sign, and so is "Side chat",
    /// the name of one you haven't asked anything yet.
    func sign(_ t: DockTab) -> String? {
        switch t {
        case .chat: return title(t) == "Side chat" ? nil : "bubble.left"
        case .artifact: return model.dockArtifact?.tabSign ?? "doc"
        case .agent: return DockTab.agent(UUID(), "").symbol
        default: return nil
        }
    }

    private func what(_ t: DockTab) -> String {
        switch t {
        case .chat: return sign(t) == nil ? "" : "Side chat"
        case .agent: return "Agent"
        default: return ""
        }
    }

    private func entries(_ t: DockTab) -> [MenuEntry] {
        let m = model, others = m.dockTabs.filter { $0 != t }
        var e: [MenuEntry] = [.item("Close", "xmark") { m.closeDockTab(t) }]
        if !others.isEmpty { e.append(.item("Close Others", "xmark.square") { m.dockTab = t; others.forEach(m.closeDockTab) }) }
        if let s = chat(t) {
            e += [.divider, .item("Open as a Chat", "arrow.up.left.and.arrow.down.right") { m.makeChat(s) }]
        }
        return e
    }
}

/// One tab: its name, in ink while it is open, and an ×, always there on the open tab and under the pointer on the others.
struct DockTabChip: View {
    let title: String
    /// What it is, as a small sign before its name and in words.
    var sign: String? = nil
    var what = ""
    let width: CGFloat
    let on: Bool
    let busy: Bool
    /// It is the one being pulled; one of them is.
    let lifted: Bool
    let quiet: Bool
    let open: () -> Void
    let close: () -> Void
    let pull: (CGFloat) -> Void
    let drop: (CGFloat) -> Void
    @State private var hovering = false
    @State private var closing = false

    var body: some View {
        let over = hovering && !quiet, name = width - TabRow.around - (sign == nil ? 0 : TabRow.sign), cut = TabRow.name(title) > name
        let spins = busy && !over, x = !spins && (on || over || lifted || WindowShots.on("tab"))
        HStack(spacing: 0) {
            Text(title).font(.system(size: TabRow.size, weight: on ? .medium : .regular)).lineLimit(1).fixedSize()
                .foregroundStyle(on || over || lifted ? Theme.text1 : Theme.text2)
                .frame(width: name, alignment: .leading)
                // A name that goes on fades out.
                .mask(HStack(spacing: 0) { Color.black; if cut { DockTabStrip.fade(.leading, 20) } })
                .padding(.leading, sign == nil ? 0 : TabRow.sign)
                .overlay(alignment: .leading) {
                    if let sign { Image(systemName: sign).font(.system(size: 11.5)).foregroundStyle(on || over || lifted ? Theme.text2 : Theme.text3).frame(width: 14) }
                }
                .padding(.leading, TabRow.lead)
                .modifier(TopLine())
                .contentShape(Rectangle())
                .overlay(RailPress(across: true, click: open, changed: pull, ended: drop))
                .help(cut ? title : "")
                .accessibilityElement()
                .accessibilityLabel(what.isEmpty ? title : what + ": " + title)
                .accessibilityValue(busy ? "Working" : "")
                .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { open() }
                .accessibilityAction(named: "Close") { close() }
                // With Keyboard navigation on in System Settings the Tab key comes by here, as it does at a button.
                .focusable(interactions: .activate).onKeyPress(keys: [.space, .return]) { _ in open(); return .handled }
            Group {
                if spins {
                    ProgressView().controlSize(.mini).modifier(TopLine())
                } else if x {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(closing ? Theme.text1 : Theme.text2)
                        .modifier(TopLine())
                } else { Color.clear }
            }
            .frame(width: TabRow.field, height: Theme.topLine)
            .contentShape(Rectangle())
            // It takes a pull as the name does. Only a press that stays on it closes the tab.
            .overlay(RailPress(across: true, click: x ? close : open, changed: pull, ended: drop))
            .onHover { closing = $0 }
            .help(x ? "Close the tab" : "")
            .accessibilityHidden(true)
        }
        .scaleEffect(lifted ? 1.03 : 1)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}
