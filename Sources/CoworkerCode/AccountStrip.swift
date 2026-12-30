import SwiftUI
import AppKit

// The row at the sidebar's foot, in the column and under the full list: the CLI you use, how much its accounts have left and
// in how many hours they get room back, all of it there without a click (Minas, 25 Dec 2026). The small button changes
// between the 5-hour and the weekly limit, the logos bring the next CLI forward, and a click on the rest opens the Accounts page
// in the main area (it was the settings window; Minas, 26 Dec 2026). Nothing floats over it.

// MARK: - What it shows

/// What one CLI's accounts have left, together.
struct CLIRoom: Equatable, Identifiable {
    /// One of the two kinds of limit: five hours, or the week.
    struct Side: Equatable {
        /// 0...1, averaged over the accounts, in whole percents.
        var left = 1.0
        /// When the next of them gets room back, to the minute.
        var next: Date?
        /// None of them has any: `next` is when the first is back.
        var out = false
    }
    let provider: Provider
    var ready = 0, count = 0
    /// nil: its plans don't have this one, or nothing has been read yet.
    var five: Side?, week: Side?
    /// None can run now, and when the first is back.
    var out = false, back: Date?
    var id: Provider { provider }

    /// The one asked for, else the one there is.
    func side(_ limit: StripLimit) -> (limit: StripLimit, side: Side)? {
        switch limit {
        case .five: return five.map { (.five, $0) } ?? week.map { (.week, $0) }
        case .week: return week.map { (.week, $0) } ?? five.map { (.five, $0) }
        }
    }

    /// The tightest of an account's limits of one kind. One whose reset has passed counts as unused.
    static func window(_ o: Outlook, _ limit: StripLimit, now: Date = Date()) -> LimitWindow? {
        (o.snapshot?.windows ?? []).filter { $0.isShort == (limit == .five) }.map { w in
            guard let r = w.resetsAt, r <= now else { return w }
            var w = w
            w.used = 0; w.resetsAt = nil
            return w
        }.max { $0.used < $1.used }
    }

    /// Every CLI in it, from the accounts the router looks at (without a second profile of one and those signed out).
    static func all(_ mine: [Outlook], reserve: Double = Router.params.reserve, now: Date = Date()) -> [CLIRoom] {
        Provider.allCases.compactMap { p in
            let here = mine.filter { $0.account.provider == p }
            guard !here.isEmpty else { return nil }
            // An account you turned off takes no chats by itself: it counts only where there is no other.
            let on = here.filter { $0.state != .off }, list = on.isEmpty ? here : on

            func left(_ o: Outlook, _ limit: StripLimit) -> Double {
                let left = window(o, limit, now: now)?.left ?? 100
                guard o.state == .limited else { return left }
                // At a limit it can't run, whichever that is: nothing is left of its five hours. Its week keeps what it
                // has, unless the week is what ran out.
                if limit == .five || left < Router.none { return 0 }
                return o.snapshot?.limitedUntil.map { $0.timeIntervalSince(now) > 5.5 * 3600 } == true ? 0 : left
            }
            func side(_ limit: StripLimit) -> Side? {
                guard list.contains(where: { window($0, limit, now: now) != nil }) else { return nil }
                let lefts = list.map { left($0, limit) }
                // An unused limit gives nothing back when it resets, a hardly used one next to nothing.
                let gains = zip(list, lefts).compactMap { o, left -> (at: Date, used: Double)? in
                    let w = window(o, limit, now: now)
                    guard let at = left == 0 ? o.freesAt ?? w?.resetsAt : w?.resetsAt, at > now else { return nil }
                    return (at, left == 0 ? 100 : w?.used ?? 0)
                }
                let next = gains.filter { $0.used >= 10 }.map(\.at).min() ?? gains.filter { $0.used >= 0.5 }.map(\.at).min()
                return Side(left: (lefts.reduce(0, +) / Double(lefts.count)).rounded() / 100, next: next?.nearestMinute, out: lefts.allSatisfy { $0 == 0 })
            }
            var r = CLIRoom(provider: p, ready: here.filter { [.best, .ready, .low].contains($0.state) }.count, count: here.count, five: side(.five), week: side(.week))
            r.out = list.allSatisfy { $0.state == .limited }
            r.back = r.out ? list.compactMap(\.freesAt).min()?.nearestMinute : nil
            // Its only kind of limit says the same as the CLI, which can tell of a limit no reading shows.
            if r.out, r.five == nil, r.week != nil { r.week = Side(left: 0, next: r.back, out: true) }
            return r
        }
    }
}

/// The limit the row shows.
enum StripLimit: String {
    case five, week
    var title: String { self == .five ? "5h" : "Week" }
    var words: String { self == .five ? "5-hour limit" : "weekly limit" }
    var other: StripLimit { self == .five ? .week : .five }
}

/// The row's words, for the room it has: the most, the least that still says the name, and the numbers alone.
struct StripWords: Equatable {
    var note = "", percent = "", long: String?, short: String?, time: String?

    init(_ r: CLIRoom, _ side: CLIRoom.Side?, now: Date = Date()) {
        let left = r.out && side == nil ? 0 : side?.left
        let next = side?.next ?? (r.out ? r.back : nil), out = side?.out ?? r.out
        guard let left else {
            // Nothing read yet.
            note = "\(r.ready) of \(r.count) ready"
            percent = "\(r.ready) of \(r.count)"
            return
        }
        percent = "\(Int((left * 100).rounded()))%"
        note = percent + " left"
        time = next.map { Self.until($0, now) }
        long = time.map { out ? "back in \($0)" : r.count > 1 ? "next reset in \($0)" : "resets in \($0)" }
        short = out ? long ?? percent : time.map { "\(percent) · \($0)" } ?? percent
    }

    /// "2h 10m", never less than a minute. The row and the settings count to the same minute.
    static func until(_ d: Date, _ now: Date) -> String { Dates.duration(max(60, d.nearestMinute.timeIntervalSince(now))) }
}

// MARK: - The row

struct AccountStrip: View {
    /// The chat that is open: the row shows its CLI, until the logos are clicked.
    var chat: AgentSession? = nil
    @ObservedObject private var room = AccountRoom.shared
    @AppStorage(Self.cliKey) private var cli = Provider.claude.rawValue
    @AppStorage(Self.limitKey) private var limit = StripLimit.five
    @State private var hovering = false
    @State private var onSwitch = false
    @Environment(\.colorScheme) private var scheme

    static let cliKey = "stripProvider", limitKey = "stripLimit"
    /// `word`: the room "Week" takes at the row's top right. `past`: how far the ground under it goes beyond the word.
    static let height: CGFloat = 36, word: CGFloat = 30, past: CGFloat = 6
    /// The CLI of the chat shown last. Only another one moves the row, so the one you clicked stays while you go through a CLI's chats.
    private static var followed: Provider?

    var body: some View {
        let rooms = room.shown.rooms, all = rooms.map(\.provider)
        let r = rooms.first { $0.provider.rawValue == cli } ?? rooms.first
        let now = r?.side(limit)
        HStack(spacing: 8) {
            Button {
                guard let r, let k = all.firstIndex(of: r.provider), all.count > 1 else { return Self.openAccounts() }
                withAnimation(.snappy(duration: 0.25)) { cli = all[(k + 1) % all.count].rawValue }
            } label: { logos(all, r?.provider) }
                .buttonStyle(.plain)
                .help(all.count > 1 ? "Show the next CLI" : "")
                .accessibilityLabel("Show the next CLI").accessibilityHidden(all.count < 2)
            Button { Self.openAccounts() } label: {
                Group {
                    if let r { TimelineView(.everyMinute) { t in text(r, now?.side, StripWords(r, now?.side, now: t.date)) } }
                    else { Text(room.shown.known ? "No account yet" : "Accounts").font(.system(size: Slim.font)).foregroundStyle(Theme.text1).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(r.map(more) ?? "Accounts")
            .accessibilityLabel("Open the accounts").accessibilityValue(r.map { said($0, now) } ?? "")
            .overlay(alignment: .topTrailing) { if let r, let now { button(r, now.limit).offset(x: Self.past) } }
        }
        .padding(.leading, 6).padding(.trailing, 8)
        .frame(height: Self.height)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hovering ? Theme.hover : .clear))
        .onHover { hovering = $0 }
        .background { if let chat { Color.clear.onReceive(chat.$provider) { follow($0) }.id(chat.id) } }
    }

    /// The page with every account, in the main window.
    static func openAccounts() {
        UserDefaults.standard.set(AccountsTab.subscriptions.rawValue, forKey: "accountsTab")
        AppModel.shared.selection = .accounts
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(Onboarding.mainWindowId) == true }?.makeKeyAndOrderFront(nil)
    }

    /// The tooltip: what the row has no room for.
    private func more(_ r: CLIRoom) -> String {
        (["\(r.ready) of \(r.count) ready", AccountLimits.outlook(r.provider)] as [String?]).compactMap { $0 }.joined(separator: "\n")
    }

    private func follow(_ p: Provider) {
        guard p != Self.followed else { return }
        Self.followed = p
        if cli != p.rawValue { withAnimation(.snappy(duration: 0.25)) { cli = p.rawValue } }
    }

    /// The CLI shown stands in front, the others behind it.
    private func logos(_ all: [Provider], _ shown: Provider?) -> some View {
        ZStack(alignment: .leading) {
            ForEach(Array(all.filter { $0 != shown }.enumerated().reversed()), id: \.element) { n, p in
                ProviderLogo(provider: p, size: 11)
                    .padding(2.5)
                    .background(Circle().fill(scheme == .dark ? Color(white: 0.2) : Color(white: 0.94)))
                    .scaleEffect(0.85)
                    .offset(x: 3 + CGFloat(n + 1) * 7)
                    .opacity(0.75)
            }
            if let shown {
                ProviderLogo(provider: shown, size: 14)
                    .padding(3)
                    .background(Circle().fill(scheme == .dark ? Color(white: 0.24) : Color.white))
                    .transition(.scale.combined(with: .opacity))
                    .id(shown)
            } else {
                Image(systemName: "person.2").font(.system(size: 13)).foregroundStyle(Theme.text2)
            }
        }
        .frame(width: 20 + CGFloat(max(0, all.count - 1)) * 7, height: Self.height, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func text(_ r: CLIRoom, _ side: CLIRoom.Side?, _ w: StripWords) -> some View {
        ViewThatFits(in: .horizontal) {
            lines(r, side, name: r.provider.name, note: w.note, time: w.long, bar: 64)
            lines(r, side, name: r.provider.name, note: side == nil && !r.out ? w.percent : nil, time: w.short, bar: 30)
            lines(r, side, name: nil, note: w.percent, time: w.time, bar: 24)
        }
    }

    private func lines(_ r: CLIRoom, _ side: CLIRoom.Side?, name: String?, note: String?, time: String?, bar: CGFloat) -> some View {
        let out = side?.out ?? r.out, tone = out ? Theme.failed : (side?.left ?? 1) < 0.2 ? Theme.needsYou : Theme.text2
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                if let name { Text(name).font(.system(size: Slim.font)).foregroundStyle(Theme.text1) }
                if let note { Text(note).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(tone).padding(.leading, name == nil ? 0 : 7) }
                // Up to where the small button stands.
                Spacer(minLength: side == nil ? 0 : Self.word + Self.past + 2)
            }
            .lineLimit(1)
            HStack(spacing: 8) {
                StripBar(left: side?.left ?? (r.out ? 0 : 1), out: out, tint: r.provider.tint.opacity(side == nil ? 0.35 : 0.85))
                    .frame(minWidth: bar, idealWidth: bar, maxWidth: .infinity)
                // Without the number beside the name, the color it would have is here.
                if let time { Text(time).font(.system(size: 11).monospacedDigit()).foregroundStyle(note == nil ? tone : Theme.text2).lineLimit(1).fixedSize() }
            }
            .frame(height: 13)
        }
    }

    /// Which limit it is, and the way to the other one. A CLI with one kind only says which. The word ends where the time
    /// under it ends; its ground, there only under the pointer (Minas, 25 Dec 2026), goes a little past it.
    @ViewBuilder private func button(_ r: CLIRoom, _ shown: StripLimit) -> some View {
        let label = Text(shown.title).font(.system(size: 10.5, weight: .medium)).padding(.horizontal, Self.past).frame(height: 17)
        // Easier to hit than the word is large.
        let around = EdgeInsets(top: 2, leading: 10, bottom: 3, trailing: 0)
        if r.five != nil, r.week != nil {
            Button { limit = shown.other } label: {
                label.foregroundStyle(onSwitch ? Theme.text1 : Theme.text2)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.text1.opacity(onSwitch ? 0.16 : 0)))
                    .padding(around).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { onSwitch = $0 }
            .help("The \(shown.words). Click for the \(shown.other.words)")
            .accessibilityLabel("Show the \(shown.other.words)")
        } else {
            label.foregroundStyle(Theme.text3).padding(around).allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private func said(_ r: CLIRoom, _ now: (limit: StripLimit, side: CLIRoom.Side)?) -> String {
        let w = StripWords(r, now?.side)
        return ([r.provider.name + (now.map { ", " + $0.limit.words } ?? "") + ": " + w.note, w.long, now == nil ? nil : "\(r.ready) of \(r.count) ready"] as [String?]).compactMap { $0 }.joined(separator: ", ")
    }
}

/// The room left, from the left: full and red when there is none.
struct StripBar: View {
    var left: Double
    var out = false
    var tint: Color

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.text1.opacity(0.12))
                Capsule().fill(out ? Theme.failed : tint).frame(width: out ? g.size.width : left <= 0 ? 0 : max(3, g.size.width * min(1, left)))
            }
        }
        .frame(height: 3)
    }
}

// MARK: - Every account, in the settings

/// At the head of the settings: each CLI's accounts with both limits, in the order they are used. The Accounts page has the same, and
/// changes the order.
struct AccountLimits: View {
    @ObservedObject private var room = AccountRoom.shared
    static let gap: CGFloat = 8
    /// The weekly limit's time can be longer ("20h 53m") than the 5-hour one's.
    static func width(_ l: StripLimit) -> CGFloat { l == .five ? 128 : 136 }

    var body: some View {
        let _ = room.shown
        let all = AccountRoom.mine(Router.outlooks(provider: nil))
        Section("Accounts") {
            ForEach(Provider.allCases.filter { p in all.contains { $0.account.provider == p } }) { p in
                TimelineView(.everyMinute) { t in group(p, AccountOrder.shown(all.filter { $0.account.provider == p }, p), t.date) }
            }
            HStack {
                Text(all.isEmpty ? "No account yet" : "").foregroundStyle(Theme.text2)
                Spacer()
                Button(all.isEmpty ? "Add Account…" : "Order and Accounts…") { AccountStrip.openAccounts() }
            }
        }
    }

    private func group(_ p: Provider, _ list: [Outlook], _ now: Date) -> some View {
        let ready = list.filter { [.best, .ready, .low].contains($0.state) }.count
        let limits = [StripLimit.five, .week].filter { l in list.contains { CLIRoom.window($0, l, now: now) != nil } }
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: Self.gap) {
                ProviderLogo(provider: p, size: 14)
                Text(p.name).fixedSize()
                Text("\(ready) of \(list.count) ready").font(.system(size: 11).monospacedDigit()).foregroundStyle(ready == 0 ? Theme.failed : Theme.text2).fixedSize()
                Spacer(minLength: 0)
                ForEach(limits, id: \.self) { l in
                    Text(l == .five ? "5 hours" : "Week").font(.system(size: 10.5)).foregroundStyle(Theme.text3).frame(width: Self.width(l), alignment: .leading)
                }
            }
            ForEach(list) { o in
                HStack(spacing: Self.gap) {
                    Text(o.account.label).font(.system(size: 11.5)).foregroundStyle(o.usable ? Theme.text1 : Theme.text2).lineLimit(1).truncationMode(.middle)
                    if let note = Self.note(o, now) { Text(note).font(.system(size: 10.5)).foregroundStyle(Theme.text3).fixedSize() }
                    FreeResets(o.snapshot, now: now)
                    Spacer(minLength: 0)
                    if limits.isEmpty || limits.allSatisfy({ CLIRoom.window(o, $0, now: now) == nil }) {
                        Text(o.state == .limited ? o.freesAt.map { "Back in " + StripWords.until($0, now) } ?? "At its limit" : "Nothing read yet")
                            .font(.system(size: 11)).foregroundStyle(o.state == .limited ? Theme.failed : Theme.text3)
                            .frame(width: (limits.isEmpty ? [.week] : limits).map(Self.width).reduce(0, +) + CGFloat(max(0, limits.count - 1)) * Self.gap, alignment: .leading)
                    } else {
                        ForEach(limits, id: \.self) { l in LimitCell(o, l, now: now, bar: 32, size: 11).frame(width: Self.width(l), alignment: .leading) }
                    }
                }
            }
            if let line = Self.outlook(p) { Text(line).font(.system(size: 11)).foregroundStyle(Theme.text2) }
        }
        .padding(.vertical, 2)
    }

    /// Beside an account's name: it is turned off, or its numbers are old (its sign-in ran out, and is renewed by its next chat).
    static func note(_ o: Outlook, _ now: Date) -> String? {
        if o.state == .off { return "off" }
        guard let at = o.snapshot?.at, now.timeIntervalSince(at) > 86_400 else { return nil }
        return "read \(Int(now.timeIntervalSince(at) / 86_400))d ago"
    }

    /// When all of a CLI's accounts together run out, at the pace of the last hours.
    static func outlook(_ p: Provider) -> String? {
        guard let r = Router.runOut(p), !r.idle else { return nil }
        if r.allLimited { return r.freesAt.map { "Free again " + (Calendar.current.isDateInToday($0) ? "at " : "") + Dates.clock($0) } }
        return r.text + " at the pace of the last " + (r.hours == 1 ? "hour" : "\(r.hours) hours")
    }
}

// MARK: - Checks

@MainActor
enum StripTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        // A whole minute, so that the words are the same in every second.
        let now = Date().nearestMinute, hour = 3600.0, day = 86_400.0
        func window(_ used: Double, _ resets: Double?, _ minutes: Int) -> LimitWindow {
            LimitWindow(key: "\(minutes)", label: WindowNames.label(minutes: minutes), used: used, resetsAt: resets.map { now.addingTimeInterval($0) }, minutes: minutes)
        }
        func five(_ used: Double, _ resets: Double? = nil) -> LimitWindow { window(used, resets, 300) }
        func week(_ used: Double, _ resets: Double? = nil) -> LimitWindow { window(used, resets, 10080) }
        /// As the router judges it.
        func look(_ id: String, _ w: [LimitWindow], _ p: Provider = .claude, on: Bool = true, until: Double? = nil) -> Outlook {
            var a = Account(id: id, provider: p, home: "/tmp/" + id, name: id, email: id + "@example.com")
            a.routing = on
            let read = LimitSnapshot(at: now, windows: w, plan: nil, status: nil, error: nil, source: "", limitedUntil: until.map { now.addingTimeInterval($0) })
            return Router.outlook(a, signedIn: true, snap: w.isEmpty && until == nil ? nil : read, usage: AppModel.shared.usage, p: Router.Params(), now: now)
        }
        func room(_ l: [Outlook]) -> CLIRoom { CLIRoom.all(l, reserve: 1, now: now).first ?? CLIRoom(provider: .claude) }
        func at(_ d: Date?, _ s: Double) -> Bool { d.map { abs($0.timeIntervalSince(now) - s) < 1 } == true }

        let two = room([look("a", [five(38, 2.2 * hour), week(59, 3.2 * day)]), look("b", [five(12, 4.4 * hour), week(29, 5.6 * day)])])
        check("strip: the room left in both limits, averaged over the CLI's accounts, and the next reset",
              two.five?.left == 0.75 && at(two.five?.next, 2.2 * hour) && two.week?.left == 0.56 && at(two.week?.next, 3.2 * day) && two.count == 2 && two.ready == 2 && !two.out, "\(two)")
        let spent = room([look("a", [five(20, hour), week(100, 2 * day)]), look("b", [five(40, 3 * hour), week(10, 6 * day)])])
        check("strip: an account whose week is spent has no five hours either, and their reset brings nothing",
              spent.five?.left == 0.3 && at(spent.five?.next, 3 * hour) && spent.week?.left == 0.45 && at(spent.week?.next, 2 * day) && spent.ready == 1, "\(spent)")
        let short = room([look("a", [five(99.5, hour), week(30, 4 * day)]), look("b", [five(0), week(0)])])
        check("strip: one that waits for its five hours keeps what its week has", short.five?.left == 0.5 && at(short.five?.next, hour) && short.week?.left == 0.85 && at(short.week?.next, 4 * day), "\(short)")
        let out = room([look("a", [five(100, 0.9 * hour), week(50, 3 * day)]), look("b", [five(20, 2 * hour), week(100, 2 * day)])])
        check("strip: none can run: out until the first is back, while the week says its own",
              out.out && at(out.back, 0.9 * hour) && out.five?.out == true && at(out.five?.next, 0.9 * hour) && out.week?.left == 0.25 && out.week?.out == false, "\(out)")
        let codex = room([look("a", [week(100, 2 * day)], .codex), look("b", [week(100, day)], .codex)])
        check("strip: a CLI with one kind of limit shows that one", codex.five == nil && codex.side(.five)?.limit == .week && codex.side(.five)?.side.out == true && at(codex.week?.next, day), "\(codex)")
        check("strip: a limit that has reset counts as unused", room([look("a", [five(100, -60), week(20, day)])]).five == .init(left: 1), "")
        check("strip: a hardly used limit doesn't say when room comes back, if another does",
              at(room([look("a", [five(2, hour)]), look("b", [five(50, 4 * hour)])]).five?.next, 4 * hour) && at(room([look("a", [five(2, hour)])]).five?.next, hour), "")
        check("strip: an account you turned off counts only where there is no other",
              room([look("a", [five(50, hour)]), look("b", [five(0)], on: false)]).five?.left == 0.5 && room([look("b", [five(30, hour)], on: false)]).five?.left == 0.7, "")
        let told = room([look("a", [week(40, 3 * day)], .codex, until: hour)]), long = room([look("a", [five(10, 2 * hour), week(40, 3 * day)], until: 2 * day)])
        check("strip: a limit the CLI told of counts before a reading shows it", told.week?.out == true && at(told.week?.next, hour) && long.week?.out == true && at(long.five?.next, 2 * day), "\(told) \(long)")

        func words(_ r: CLIRoom, _ l: StripLimit = .five) -> StripWords { StripWords(r, r.side(l)?.side, now: now) }
        let w = words(two), one = words(room([look("a", [five(38, 2.2 * hour)])])), none = words(out)
        check("strip: in words, for a wide list and a narrow one", w.note == "75% left" && w.long == "next reset in 2h 12m" && w.short == "75% · 2h 12m" && w.percent == "75%" && w.time == "2h 12m" && one.long == "resets in 2h 12m", "\(w) \(one)")
        check("strip: in words, when none can run", none.note == "0% left" && none.long == "back in 54m" && none.short == "back in 54m", "\(none)")
        check("strip: an unused limit has no reset to wait for", words(room([look("a", [five(0), week(0)])])).short == "100%" && words(room([look("a", [five(0)])])).long == nil, "")
        var new = look("a", [])
        new.state = .best
        check("strip: before the first reading it says how many are ready", words(room([new])).note == "1 of 1 ready" && room([new]).side(.five) == nil && words(room([new])).long == nil, "\(words(room([new])))")
        var old = look("a", [five(0)])
        let day3 = LimitSnapshot(at: now.addingTimeInterval(-3.5 * day), windows: [five(0)], plan: nil, status: nil, error: nil, source: "")
        let was = AccountLimits.note(old, now)
        old = Router.outlook(old.account, signedIn: true, snap: day3, usage: AppModel.shared.usage, p: Router.Params(), now: now)
        check("settings: they say when an account's numbers are old", was == nil && AccountLimits.note(old, now) == "read 3d ago" && AccountLimits.note(look("b", [five(0)], on: false), now) == "off", "")
        func free(_ n: Int?, _ days: Double?, after: Double = 0) -> FreeResets? {
            var read = LimitSnapshot(at: now, windows: [week(40, day)], plan: nil, status: nil, error: nil, source: "")
            (read.freeResets, read.freeResetsExpire) = (n, days.map { now.addingTimeInterval($0 * day) })
            return FreeResets(read, now: now.addingTimeInterval(after * day))
        }
        let single = free(1, 3), several = free(2, 3)
        check("accounts: free resets show with how many and until when", single?.count == 1 && single?.words.hasPrefix("1 free reset for these limits, until ") == true
              && several?.count == 2 && several?.words.hasPrefix("2 free resets for these limits, the first until ") == true && free(1, nil)?.words == "1 free reset for these limits", "\(single?.words ?? "none") \(several?.words ?? "none")")
        check("accounts: none shows nothing, and one whose day has passed is gone", free(nil, nil) == nil && free(0, nil) == nil && free(1, 3, after: 4) == nil && free(2, 3, after: 4)?.words == "1 free reset for these limits", "")
        check("strip: each CLI by itself, in one order", AccountRoom.work([look("c", [week(10, day)], .codex), look("a", [five(10, hour)]), look("g", [five(0)], .antigravity)]).rooms.map(\.provider) == [.claude, .codex, .antigravity], "")

        // The icon made without AppKit, which would put the MCP helper in the Dock (CoworkerMCP.swift).
        let c = CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        let png = NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:]) ?? Data()
        let icon = ProjectIcons.iconPNG(png).flatMap(NSBitmapImageRep.init(data:)), dot = icon?.colorAt(x: 128, y: 128)?.usingColorSpace(.sRGB)
        check("project icon: made of a file's bytes at 256 pixels", icon?.pixelsWide == 256 && icon?.pixelsHigh == 256 && (dot?.redComponent ?? 0) > 0.9 && (dot?.blueComponent ?? 1) < 0.2, "\(String(describing: icon?.size)) \(String(describing: dot))")
        check("project icon: what is no picture is none", ProjectIcons.iconPNG(Data("no picture".utf8)) == nil && ProjectIcons.iconPNG(Data()) == nil, "")
    }
}
