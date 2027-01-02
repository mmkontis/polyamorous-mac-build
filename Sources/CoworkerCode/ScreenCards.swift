import SwiftUI
import AppKit

// Several screens at once, beside each other: one for each helper that works in a browser, each chat under this one, and each tab its own
// agent goes to and fro between (ScreenLanes.swift). Every one is live. Under it stand its name, how long it has been at it and what it
// does; a click on that opens its work beside the chat. A click on the picture makes it as wide as the text, above the others, which stay.

/// Which of a chat's screens is the large one.
@MainActor
final class ScreenStage: ObservableObject {
    private static var all: [UUID: ScreenStage] = [:]
    static func of(_ chat: UUID) -> ScreenStage {
        if let s = all[chat] { return s }
        let s = ScreenStage()
        all[chat] = s
        return s
    }
    @Published var large: String?
}

struct ScreenCards: View {
    let lanes: [ScreenLane]
    let session: AgentSession
    @ObservedObject private var stage: ScreenStage
    @Environment(\.readingWidth) private var width

    init(lanes: [ScreenLane], session: AgentSession) { self.lanes = lanes; self.session = session; _stage = ObservedObject(wrappedValue: .of(session.id)) }

    static let gap: CGFloat = 12, widest: CGFloat = 270

    var body: some View {
        let shown = Array(lanes.prefix(ScreenAtWork.shown)), small = Self.small(width, shown.count), more = lanes.count - shown.count
        // The large one is the first of them, and goes back to its place.
        let order: [ScreenLane] = shown.filter { $0.id == stage.large } + shown.filter { $0.id != stage.large }
        VStack(alignment: .leading, spacing: 8) {
            FlowLayout(spacing: Self.gap, lineSpacing: 14) {
                ForEach(order) { l in
                    ScreenCard(lane: l, watch: .of(session.id, l), width: width, small: small, large: l.id == stage.large, beside: beside(l, shown), asks: session.config.outside == nil,
                               work: work(l), turned: { if l.asks, l.seen.place == .panel { ScreenWatch.of(session.id, l).show(l.seen) } else { turn(l) } })
                }
            }
            if more > 0 { Text(more == 1 ? "1 more is at work" : "\(more) more are at work").font(.system(size: 12)).foregroundStyle(Theme.text3) }
        }
        // One that was large already stays so when the others come.
        .onAppear { if stage.large == nil || !lanes.contains(where: { $0.id == stage.large }), let l = lanes.first(where: { ScreenWatch.of(session.id, $0).open }) { stage.large = l.id } }
        // So does one that was made large while its page was only being opened: now it goes by its tab.
        .onChange(of: lanes.map(\.id)) { _, now in if let old = stage.large, !now.contains(old), let l = lanes.first(where: { $0.from == old }) { stage.large = l.id } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(lanes.count) screens at work")
    }

    private func turn(_ l: ScreenLane) {
        stage.large = stage.large == l.id ? nil : l.id
        // The last one left alone stays as it was (ScreenLine).
        for o in lanes { ScreenWatch.of(session.id, o).open = o.id == stage.large }
    }

    /// Others are in the same window of Safari, or in the same Chrome.
    private func beside(_ l: ScreenLane, _ all: [ScreenLane]) -> Bool { all.contains { $0.id != l.id && $0.seen.place == l.seen.place && ($0.seen.window == l.seen.window || $0.seen.window == 0) } }

    /// What a click on its name opens: its work, or for a tab of the chat's own agent, whose work is this chat, the page in the side panel.
    private func work(_ l: ScreenLane) -> (() -> Void)? {
        if let c = l.chat { return { AppModel.shared.openDock(.chat(c)) } }
        if let t = AgentRun.find(l.id, in: session) { return { AgentRun.open(t, session) } }
        return l.seen.place == .panel ? { ScreenWatch.of(session.id, l).show(l.seen) } : nil
    }

    /// As many in a row as have room, and in rows of about the same length: five are three and two.
    static func small(_ width: CGFloat, _ n: Int) -> CGSize {
        let least: CGFloat = width > 560 ? 180 : 140, most = max(1, Int((width + gap) / (least + gap))), rows = max(1, (n + most - 1) / most), each = max(1, (n + rows - 1) / rows)
        let w = max(120, min(widest, ((width - gap * CGFloat(each - 1)) / CGFloat(each)).rounded(.down)))
        return CGSize(width: w, height: (w * 0.58).rounded() + ScreenFrame.named)
    }
}

/// One of them: the page in its frame, and two lines.
private struct ScreenCard: View {
    let lane: ScreenLane
    @ObservedObject var watch: ScreenWatch
    let width: CGFloat
    let small: CGSize
    let large: Bool
    let beside: Bool
    /// Its site may be asked for its icon.
    let asks: Bool
    let work: (() -> Void)?
    let turned: () -> Void
    @State private var hovering = false

    var body: some View {
        let size = large ? ScreenLine<EmptyView>.large(width, shape: ScreenFrame.shape(lane.seen, watch)) : small, over = lane.ended != nil
        VStack(alignment: .leading, spacing: 7) {
            ScreenFrame(seen: lane.seen, watch: watch, size: size, open: large, still: over || lane.asks, site: lane.at, icon: asks && !lane.site.isEmpty, turned: turned, asks: lane.asks)
                .opacity(over ? 0.6 : 1)
            if let work {
                Button(action: work) { words.contentShape(Rectangle()) }.buttonStyle(.plain)
                    .help(lane.since == nil ? "Click to open it beside the chat" : lane.name + (lane.name.isEmpty ? "" : ". ") + "Click to see its work beside the chat")
            } else { words }
        }
        .frame(width: size.width, alignment: .leading)
        .task(id: Look(key: lane.seen.key, step: lane.seen.step, large: large, over: over)) {
            watch.came(); defer { watch.left() }
            // A helper that is over is looked at once more, when its page isn't here yet, and stays as it is. A tab that was closed has none.
            if over, watch.image == nil, lane.since != nil { _ = await watch.look(lane.seen, pixels: pixels(size), beside: beside) }
            while over, !Task.isCancelled { try? await Task.sleep(for: .seconds(600)) }
            while !Task.isCancelled {
                let took = await watch.look(lane.seen, pixels: pixels(size), beside: beside)
                try? await Task.sleep(for: .seconds(watch.rest(lane.seen, after: took)))
            }
        }
    }

    private struct Look: Hashable { var key: String, step: String, large: Bool, over: Bool }
    private func pixels(_ s: CGSize) -> Int { large ? 1648 : max(408, Int(s.width * 2)) }

    private var words: some View {
        VStack(alignment: .leading, spacing: 1) {
            // A narrow one leaves out the time before it cuts the name.
            ViewThatFits(in: .horizontal) { top(timed: true); top(timed: false) }.frame(height: 18)
            HStack(spacing: 5) {
                if lane.asks { Circle().fill(Theme.live).frame(width: 6, height: 6) }
                // A space keeps the line's height: nothing moves when the first words come.
                Text(lane.words.isEmpty ? " " : lane.words).font(.system(size: 12)).foregroundStyle(lane.asks || hovering && work != nil ? Theme.text1 : Theme.text2).lineLimit(1).truncationMode(.tail)
            }
            .frame(height: 16)
        }
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lane.name.nilIfEmpty ?? lane.title)
        .accessibilityValue([lane.words, lane.site].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    private func top(timed: Bool) -> some View {
        HStack(spacing: 6) {
            if lane.since != nil { AgentSquares(states: [lane.ended ?? .working], side: 7).frame(width: 7, height: 16) }
            Text(lane.title).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text1).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            if timed {
                if let t = lane.took { Text(AgentRun.clock(t)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.text3).fixedSize() }
                else if lane.ended == nil, let s = lane.since { AgentClock(since: s, tight: true) }
            }
        }
    }
}

/// The screens of the chats under a chat that itself has nothing to do now. Nothing stands there while they rest.
struct ScreensBelow: View {
    let session: AgentSession

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { t in
            let lanes = ScreenAtWork.all(session, now: t.date)
            if !lanes.isEmpty { ScreenCards(lanes: lanes, session: session).padding(.top, 2) }
        }
        .task(id: session.id) { await ScreenScripts.follow(session) }
    }
}
