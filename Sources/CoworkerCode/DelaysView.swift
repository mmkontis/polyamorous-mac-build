import Charts
import SwiftUI

// Analytics › Delays: what is slow now, how much time went where, when it was, and every entry (Delays.swift, DelayWatch.swift).

enum DelayWords {
    /// "40 s", "12 min", "3h 5m".
    static func time(_ s: Double) -> String { s < 1 ? "" : s < 60 ? "\(Int(s.rounded())) s" : s < 3600 ? "\(Int((s / 60).rounded())) min" : Dates.duration(s) }
    static func when(_ d: Date, now: Date = Date()) -> String {
        let cal = Calendar.current, h = d.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        return cal.isDate(d, inSameDayAs: now) ? h : d.formatted(.dateTime.day().month(.abbreviated)) + " " + h
    }
    static func many(_ n: Int, _ one: String) -> String { "\(UsageWords.count(n)) \(one)\(n == 1 ? "" : "s")" }
    /// The gray words after the title: the chat, what the Mac had, how much.
    static func note(_ e: DelayEvent, now: Bool = false) -> String {
        [e.chat != nil ? e.chatTitle : nil, e.detail, e.chat == nil ? e.chatTitle.map { "most: " + $0 } : nil, e.cause.map(DelayRules.words).map { now ? present($0) : $0 }].compactMap { $0 }.joined(separator: " · ")
    }
    /// What goes on now, said as such. A chat's own words stay as they are.
    static func title(_ e: DelayEvent, now: Bool) -> String { now && e.on != .step && e.on != .work ? present(e.title) : e.title }
    static func present(_ s: String) -> String {
        [("Waited ", "Waiting "), (" was ", " is "), (" had too", " has too"), (" ran out", " has run out")].reduce(s) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
    static func usual(_ e: DelayEvent) -> String? {
        guard let u = e.usual, u > 0 else { return nil }
        let x = e.seconds / u
        return "\(x < 10 ? String(format: "%.1f", x).replacingOccurrences(of: ".0", with: "") : "\(Int(x))")× as long as usual"
    }
}

struct DelaysView: View {
    let range: UsageRange
    @ObservedObject private var watch = DelayWatch.shared
    @State private var report: DelayReport?
    @State private var beat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DelayNow(events: watch.now).padding(.top, 14)
            if let r = report {
                DelayFigures(report: r).padding(.top, 14)
                if !r.events.isEmpty { DelayTimeline(report: r, hours: range == .today).padding(.top, 26) }
                if !r.causes.isEmpty { DelayCauses(report: r).padding(.top, 26) }
                DelayList(report: r, open: Set(watch.now.map(\.id)), today: range == .today).padding(.top, 28)
                Text(foot).font(.caption).foregroundStyle(Theme.text3).fixedSize(horizontal: false, vertical: true).padding(.top, 18)
            }
        }
        .task(id: "\(range.rawValue) \(watch.past.count) \(watch.past.last?.until.timeIntervalSince1970 ?? 0) \(watch.now.map(\.id)) \(beat)") {
            let now = Date(), past = watch.past, open = watch.now.map { e in var e = e; e.until = now; e.seconds = now.timeIntervalSince(e.at); return e }
            let from = range.from(now, first: past.map(\.at).min())
            let r = await Task.detached(priority: .userInitiated) { DelayReport(past + open, from: from, to: now) }.value
            if !Task.isCancelled { report = r }
        }
        .task { while !Task.isCancelled { try? await Task.sleep(nanoseconds: 15_000_000_000); beat += 1 } }
    }

    private var foot: String {
        let since = DelayWatch.since.map { "Waits, errors and the Mac's troubles are watched since \($0.formatted(.dateTime.day().month(.abbreviated))). " } ?? ""
        return since + "Freezes, crashes and commands ended for their memory come from the app's log. A step counts as slow when it takes twice as long as usual, and a minute more."
    }
}

// MARK: - Now

struct DelayNow: View {
    let events: [DelayEvent]
    @State private var all = false

    var body: some View {
        if events.isEmpty {
            HStack(spacing: 7) {
                Circle().fill(Theme.done).frame(width: 6, height: 6)
                Text("Nothing is slow right now").font(.system(size: 13)).foregroundStyle(Theme.text2)
            }
            .accessibilityElement(children: .combine)
        } else {
            TimelineView(.periodic(from: .now, by: 5)) { t in
                ListBox {
                    ForEach(Array(events.prefix(all ? 40 : 6).enumerated()), id: \.element.id) { i, e in
                        if i > 0 { Divider() }
                        DelayRow(event: e, now: t.date)
                    }
                    if events.count > 6 {
                        Divider()
                        Button(all ? "Show Less" : "Show \(events.count - 6) More") { all.toggle() }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.text2)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 7)
                    }
                }
            }
        }
    }
}

/// One entry on one line. With `now` it still goes on, and its time counts.
struct DelayRow: View {
    let event: DelayEvent
    var now: Date?
    /// All of it is of today: the time without the day.
    var today = false
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var sessions: SessionStore
    @Environment(\.narrowPage) private var narrow
    @State private var hovering = false

    static func tint(_ k: DelayEvent.Kind) -> Color { k == .crash || k == .error ? Theme.failed : k == .wait || k == .sleep ? Theme.text3 : Theme.needsYou }

    var body: some View {
        var e = event
        if let now { e.seconds = max(0, now.timeIntervalSince(e.at)) }
        let title = DelayWords.title(e, now: now != nil), note = now == nil ? DelayWords.note(e) : DelayWords.note(e, now: true), slow = DelayWords.usual(e), chat = e.chat.flatMap { sessions.session($0) }
        return Button { if let chat { model.selection = .session(chat.id) } } label: {
            HStack(spacing: 10) {
                if now == nil { Text(DelayWords.when(e.at)).foregroundStyle(Theme.text3).frame(width: today ? 38 : 84, alignment: .leading) }
                Image(systemName: e.kind.symbol).font(.system(size: 12)).foregroundStyle(Self.tint(e.kind)).frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title + (e.count > 1 && e.kind == .error ? " ×\(e.count)" : "")).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text1).lineLimit(1)
                    // What is slow now says who it is, and a crash why, also where there is no room beside it.
                    if narrow, now != nil || e.kind == .crash, !note.isEmpty { Text(note).font(.caption).foregroundStyle(Theme.text3).lineLimit(1) }
                }
                .layoutPriority(1)
                if !narrow, !note.isEmpty { Text(note).foregroundStyle(Theme.text3).lineLimit(1).frame(minWidth: 120, alignment: .leading) }
                Spacer(minLength: 0)
                if let slow {
                    Text(slow).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.needsYou).lineLimit(1).fixedSize()
                        .padding(.horizontal, 7).frame(height: 18).background(Capsule().fill(Theme.needsYou.opacity(0.14))).layoutPriority(2)
                }
                Text(DelayWords.time(e.seconds)).fontWeight(.medium).foregroundStyle(Theme.text1).frame(width: 58, alignment: .trailing).layoutPriority(2)
            }
            .font(.system(size: 12.5).monospacedDigit())
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(hovering && chat != nil ? Theme.hover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).allowsHitTesting(true)
        .onHover { hovering = $0 }
        .help([title, note, chat != nil ? "Click to open the chat" : ""].filter { !$0.isEmpty }.joined(separator: "\n"))
    }
}

// MARK: - The figures

struct DelayFigures: View {
    let report: DelayReport
    @Environment(\.narrowPage) private var narrow

    var body: some View {
        let r = report, faults = r.crashes + r.errors, none = Self.none(from: r.from, since: DelayWatch.since)
        let cells: [AnyView] = [
            cell("Chats waited", r.waited > 0 ? DelayWords.time(r.waited) : "0 min", r.waits == 0 ? none ?? "no long wait" : "\(DelayWords.many(r.waits, "wait")) in \(DelayWords.many(r.chats, "chat"))", "The time of all chats together. Two waits of one chat at once count once"),
            cell("Slower than usual", "\(r.slow)", r.slow == 0 ? none ?? "no step" : "\(DelayWords.time(r.extra)) lost by \(r.slow == 1 ? "it" : "them")", "Commands that took twice as long as they do as a rule, and a minute more"),
            cell("Memory full", r.full > 0 ? DelayWords.time(r.full) : r.stopped > 0 ? DelayWords.many(r.stopped, "time") : "0 min", r.stopped == 0 ? "no command ended for it" : r.full > 0 ? "\(DelayWords.many(r.stopped, "command")) ended for it" : "a command was ended for it", "How long macOS was short of memory. The app ends the biggest command of the chats before the Mac runs out"),
            cell("Crashes and errors", UsageWords.count(faults), r.froze == 0 ? "and no freeze" : "and \(DelayWords.many(r.froze, "freeze")), \(DelayWords.time(r.frozen)) in all", "Crashes of the app and turns that ended with an error. A freeze: this window stood still for more than two and a half seconds"),
        ]
        ListBox {
            if narrow {
                HStack(spacing: 0) { cells[0]; Hairline(vertical: true); cells[1] }.fixedSize(horizontal: false, vertical: true)
                Hairline()
                HStack(spacing: 0) { cells[2]; Hairline(vertical: true); cells[3] }.fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 0) { ForEach(0..<4, id: \.self) { i in if i > 0 { Hairline(vertical: true) }; cells[i] } }.fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Nothing in days it didn't watch yet is not nothing.
    static func none(from: Date, since: Date?) -> String? {
        guard let since else { return "not counted yet" }
        return Calendar.current.startOfDay(for: since) > from ? "counted since \(since.formatted(.dateTime.day().month(.abbreviated)))" : nil
    }

    private func cell(_ title: String, _ value: String, _ below: String, _ help: String) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.text2)
            Text(value).font(.system(size: 24, weight: .semibold)).foregroundStyle(Theme.text1).lineLimit(1).minimumScaleFactor(0.7).contentTransition(.numericText())
            Text(below).font(.system(size: 11.5)).foregroundStyle(Theme.text3).lineLimit(1)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(help).accessibilityElement(children: .combine))
    }
}

// MARK: - When it was

/// One lane for each kind, so a wait stands under what the Mac had at that time.
struct DelayTimeline: View {
    let report: DelayReport, hours: Bool
    @State private var over: DelayEvent?

    static func lanes(_ e: [DelayEvent]) -> [DelayEvent.Kind] { DelayEvent.Kind.allCases.filter { k in e.contains { $0.kind == k } } }

    static let lane: CGFloat = 24

    var body: some View {
        let r = report, lanes = Self.lanes(r.events), n = Double(lanes.count)
        let end = Calendar.current.dateInterval(of: .day, for: r.to)?.end ?? r.to, whole = end.timeIntervalSince(r.from)
        // The first lane is at the top, and a chart counts from below.
        func y(_ k: DelayEvent.Kind) -> Double { n - Double(lanes.firstIndex(of: k) ?? 0) - 1 }
        return VStack(alignment: .leading, spacing: 10) {
            Text("When it was").font(.headline)
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(lanes, id: \.self) { k in Text(k.name).font(.system(size: 11.5)).foregroundStyle(Theme.text2).lineLimit(1).frame(height: Self.lane) }
                }
                .frame(width: 62, alignment: .leading)
                Chart {
                    ForEach(0...lanes.count, id: \.self) { i in RuleMark(y: .value("Lane", Double(i))).foregroundStyle(Theme.line).lineStyle(StrokeStyle(lineWidth: 1)) }
                    ForEach(r.events) { e in
                        // A moment is still a mark one can see and point at.
                        let from = max(e.at, r.from), to = max(min(e.until, end), from.addingTimeInterval(whole / 260))
                        RectangleMark(xStart: .value("From", from), xEnd: .value("To", min(to, end)), yStart: .value("Lane", y(e.kind) + 0.3), yEnd: .value("Lane", y(e.kind) + 0.7))
                            .cornerRadius(3)
                            .foregroundStyle(e.kind == .wait || e.kind == .sleep ? Theme.text2 : DelayRow.tint(e.kind))
                            .opacity(over == nil || over?.id == e.id ? 0.9 : 0.4)
                    }
                }
                .chartXScale(domain: r.from...end).chartYScale(domain: 0...n).chartYAxis(.hidden)
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 8)) { v in AxisValueLabel(centered: false) { if let d = v.as(Date.self) { Text(UsageBars.label(d, hours)).font(.system(size: 11)).foregroundStyle(Theme.text3) } } } }
                .chartPlotStyle { $0.frame(height: CGFloat(lanes.count) * Self.lane) }
                .chartOverlay { c in
                    GeometryReader { g in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { h in
                                guard case .active(let p) = h, let f = c.plotFrame, let d: Date = c.value(atX: p.x - g[f].minX) else { over = nil; return }
                                let i = Int((p.y - g[f].minY) / Self.lane)
                                guard p.y >= g[f].minY, lanes.indices.contains(i) else { over = nil; return }
                                // The nearest one of the lane, a few points off is near enough.
                                let one = r.events.filter { $0.kind == lanes[i] }.map { ($0, max(0, $0.at.timeIntervalSince(d), d.timeIntervalSince($0.until))) }.min { $0.1 < $1.1 }
                                over = one.flatMap { $0.1 <= whole / 120 ? $0.0 : nil }
                            }
                        if let e = over, let f = c.plotFrame, let x = c.position(forX: max(e.at, r.from)) {
                            let top = g[f].minY + CGFloat(lanes.firstIndex(of: e.kind) ?? 0) * Self.lane
                            tip(e).fixedSize().alignmentGuide(.leading) { d in -min(max(0, g[f].minX + x), g.size.width - d.width) }
                                .alignmentGuide(.top) { d in top > d.height + 4 ? d.height - top + 4 : -(top + Self.lane) }
                                .frame(width: g.size.width, height: g.size.height, alignment: .topLeading).allowsHitTesting(false)
                        }
                    }
                }
                .accessibilityLabel("When it was, by kind. The list below has every entry")
            }
        }
    }

    private func tip(_ e: DelayEvent) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 12) {
                Text(DelayWords.when(e.at)).foregroundStyle(Theme.text2)
                Spacer(minLength: 0)
                Text(DelayWords.time(e.seconds)).fontWeight(.semibold).foregroundStyle(Theme.text1)
            }
            Text(e.title.clipped(60)).foregroundStyle(Theme.text1)
            let n = DelayWords.note(e)
            if !n.isEmpty { Text(n.clipped(70)).foregroundStyle(Theme.text3) }
        }
        .font(.system(size: 12).monospacedDigit())
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.canvas).shadow(color: .black.opacity(0.18), radius: 8, y: 2))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.stroke))
    }
}

// MARK: - Where the time went

struct DelayCauses: View {
    let report: DelayReport
    @Environment(\.narrowPage) private var narrow

    var body: some View {
        let most = report.causes.first?.seconds ?? 1
        VStack(alignment: .leading, spacing: 10) {
            Text("What chats waited for").font(.headline)
            ListBox {
                ForEach(Array(report.causes.prefix(8).enumerated()), id: \.element.id) { i, c in
                    if i > 0 { Divider() }
                    HStack(spacing: 14) {
                        Text(c.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text1).lineLimit(1)
                        if !narrow, let m = c.mac { Text("mostly while " + DelayRules.words(m)).foregroundStyle(Theme.text3).lineLimit(1) }
                        Spacer(minLength: 0)
                        Text(DelayWords.many(c.chats, "chat")).foregroundStyle(Theme.text3).lineLimit(1).fixedSize()
                        Capsule().fill(Theme.text2).frame(width: max(2, 90 * c.seconds / max(most, 1)), height: 4).frame(width: 90, alignment: .leading)
                        Text(DelayWords.time(c.seconds)).fontWeight(.medium).foregroundStyle(Theme.text1).frame(width: 64, alignment: .trailing)
                    }
                    .font(.system(size: 12.5).monospacedDigit())
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

// MARK: - Every entry

struct DelayList: View {
    let report: DelayReport
    /// What goes on now stands at the top of the page.
    let open: Set<String>, today: Bool
    @AppStorage("delaysKind") private var saved = ""
    @State private var most = 12

    var body: some View {
        let all = report.events.filter { !open.contains($0.id) }, kinds = DelayTimeline.lanes(all), on = DelayEvent.Kind(rawValue: saved).flatMap { kinds.contains($0) ? $0 : nil }
        let rows = on == nil ? all : all.filter { $0.kind == on }
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    pill("All", all.count, on == nil) { saved = "" }
                    ForEach(kinds, id: \.self) { k in pill(k.name, all.filter { $0.kind == k }.count, on == k) { saved = k.rawValue } }
                }
            }
            .padding(.leading, -10)
            if rows.isEmpty {
                Text("Nothing in this time.").font(.system(size: 13)).foregroundStyle(Theme.text3).padding(.vertical, 6)
            } else {
                ListBox { ForEach(Array(rows.prefix(most).enumerated()), id: \.element.id) { i, e in if i > 0 { Divider() }; DelayRow(event: e, today: today) } }
                HStack(spacing: 14) {
                    if rows.count > most { Button("Show \(min(40, rows.count - most)) More") { most += 40 } }
                    if most > 12 { Button("Show Less") { most = 12 } }
                }
                .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.text2)
            }
        }
    }

    private func pill(_ name: String, _ n: Int, _ on: Bool, _ act: @escaping () -> Void) -> some View {
        Button { act(); most = 12 } label: {
            HStack(spacing: 5) {
                Text(name).foregroundStyle(on ? Theme.text1 : Theme.text2)
                Text(UsageWords.count(n)).foregroundStyle(Theme.text3)
            }
            .font(.system(size: 12.5, weight: .medium).monospacedDigit())
            .padding(.horizontal, 10).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(on ? Theme.rowSelected : .clear)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}
