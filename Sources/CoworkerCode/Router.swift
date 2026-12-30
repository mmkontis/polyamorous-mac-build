import Foundation

enum OutlookState: String {
    case best, ready, low, limited, signedOut, off, unknown

    var title: String {
        switch self {
        case .best: return "Next up"
        case .ready: return "Ready"
        case .low: return "Low"
        case .limited: return "Limited"
        case .signedOut: return "Signed out"
        case .off: return "Not routed"
        case .unknown: return "No data"
        }
    }
}

/// How one account looks for routing right now.
struct Outlook: Identifiable {
    var id: String { account.id }
    let account: Account
    let snapshot: LimitSnapshot?
    var state: OutlookState
    let usable: Bool
    let ok: Bool               // room for one more chat beside those at work on it
    let headroom: Double       // least percent left across windows
    let binding: LimitWindow?
    let burn: Double?          // percent per hour on the binding window
    let runsOutAt: Date?
    let freesAt: Date?
    let rank: Double           // lower goes first (Router.rank)
    let reason: String
    var room = 0.0             // what is left, in percent of a 5-hour window (Router.points)
    var chats = 0              // at work on it, or on their way to it
    var ends: Date?            // its week ends within a day with something left: that goes first
}

/// Picks which account a session runs on. What is left of a week when it resets is lost, so (since 26 Dec 2026):
///
///   1. An account whose week resets within 24 hours and has anything left goes first, the soonest one before the others.
///   2. After those, the one with the most of its week left per hour until its reset.
///   3. A chat goes only where every chat at work has 20 % of a 5-hour window, itself included. Where all are that busy, it
///      goes to the one with the most room for each chat.
///   4. A week is used to its end, five hours up to the reserve in the settings.
///   5. Between turns a chat moves off a full account at once, and to a better one only once its prompt cache is gone (an
///      hour), when it reads its whole conversation again wherever it is.
///
/// The winner of bench/expiry_sim.py (results-expiry.md: 9 accounts and 3, five loads, 16 seeds each, measured numbers of this
/// Mac). Always taking the soonest reset without 3. was worse than what it replaced: every chat went to one account, filled it
/// in minutes, and all of them moved and read their conversations again. The order before it (used share of the week against
/// its elapsed share) put an account with 5 % left for tomorrow last, for it was "ahead of its pace".
/// With an order of your own (AccountOrder.swift) 1. and 2. are yours: the first account in it where no chat is at work, or with room
/// for one more. Without 3. every chat went to the first one, and all of them waited 14 % longer.
enum Router {
    struct Params {
        var reserve = 1.0              // percent of the 5 hours left at which an account counts as limited
        var lowAt = 20.0
        var soon: TimeInterval = 24 * 3600 // a week that ends within this goes first
        var perChat = 20.0             // percent of a 5-hour window each chat at work should have
        var coldAfter: TimeInterval = 3600 // Claude Code's prompt cache lasts up to an hour
        var switchEvery: TimeInterval = 30 * 60
    }
    /// Under this a limit is used up (the numbers come in whole percents).
    static let none = 0.5
    /// One percent of a week is about ten percent of a 5-hour window (8.6 to 11.2 on seven accounts, 26 Dec 2026).
    static let weekInFives = 10.0

    static var params: Params {
        var p = Params()
        let r = UserDefaults.standard.double(forKey: Prefs.reserve)
        if r > 0 { p.reserve = r }
        return p
    }

    /// Nothing more goes on this limit: five hours down to the reserve, a week that has nothing left at all.
    static func spent(_ w: LimitWindow, _ p: Params = params) -> Bool { w.left <= (w.isShort ? max(none, p.reserve) : none) || w.left < none }

    /// What is left of a limit, in percent of a 5-hour window.
    static func points(_ w: LimitWindow) -> Double { w.isShort ? w.left : w.left * weekInFives }

    /// Its place among the others: hours until its week ends when that is within a day, else what is left of the week per hour.
    static func rank(_ windows: [LimitWindow], _ p: Params = params, now: Date = Date()) -> (rank: Double, ends: Date?) {
        guard let w = windows.filter({ !$0.isShort }).min(by: { $0.left < $1.left }) ?? windows.min(by: { $0.left < $1.left }) else { return (0, nil) }
        // Never used: its week starts with its first message.
        let left = w.resetsAt.map { max(300, $0.timeIntervalSince(now)) } ?? Double(w.minutes) * 60
        if let end = w.resetsAt, !w.isShort, left <= p.soon, w.left >= none { return (-1000 + left / 3600, end) }
        return (-w.left / (left / 3600), nil)
    }

    // MARK: who is at work where

    /// Chats sent to an account that don't stand there yet: a move takes seconds, and of sixteen chats at one limit each would
    /// have gone to the same "best" account.
    private(set) static var coming: [UUID: (account: String, at: Date)] = [:]
    @MainActor static func sent(_ s: AgentSession, to account: String, now: Date = Date()) {
        coming = coming.filter { now.timeIntervalSince($0.value.at) < 60 }
        coming[s.id] = (account, now)
    }
    static func forgetComing() { coming = [:] }

    @MainActor
    static func atWork(now: Date = Date()) -> [String: Int] {
        var n: [String: Int] = [:], counted: Set<UUID> = []
        for (id, c) in coming where now.timeIntervalSince(c.at) < 60 { n[c.account, default: 0] += 1; counted.insert(id) }
        for s in AppModel.shared.sessions.workingSessions where s.state.busy && !s.accountId.isEmpty && !counted.contains(s.id) { n[s.accountId, default: 0] += 1 }
        return n
    }

    /// Every account, the one the next chat takes first. Those that can't run stand at the end, the first one back before the others.
    @MainActor
    static func outlooks(provider: Provider?, now: Date = Date()) -> [Outlook] {
        let model = AppModel.shared
        let p = params, busy = atWork(now: now)
        var list: [Outlook] = []
        var seen: [String: String] = [:]   // identity -> first account name
        for a in model.accounts.accounts where provider == nil || a.provider == provider {
            let signedIn = model.accounts.isSignedIn(a.id)
            let place = AccountOrder.place(a)
            var o = outlook(a, signedIn: signedIn, snap: model.usage.snapshots[a.id], usage: model.usage, p: p, chats: busy[a.id] ?? 0, place: place, now: now)
            // A second profile of the same account adds no capacity: route through the first one only.
            if signedIn, a.email != nil {
                if let first = seen[a.identity], o.state != .signedOut {
                    o = Outlook(account: a, snapshot: o.snapshot, state: .off, usable: false, ok: false, headroom: o.headroom,
                                binding: o.binding, burn: o.burn, runsOutAt: o.runsOutAt, freesAt: o.freesAt, rank: o.rank,
                                reason: "Same account as \(first), so it shares those limits")
                } else {
                    seen[a.identity] = a.label
                }
            }
            list.append(o)
        }
        list.sort(by: before)
        for kind in Provider.allCases {
            if let i = list.firstIndex(where: { $0.account.provider == kind && $0.usable }) {
                if list[i].state == .ready || list[i].state == .unknown { list[i].state = .best }
            }
        }
        return list
    }

    static func before(_ l: Outlook, _ r: Outlook) -> Bool {
        if l.usable != r.usable { return l.usable }
        guard l.usable else { return (l.freesAt ?? .distantFuture) < (r.freesAt ?? .distantFuture) }
        if l.ok != r.ok { return l.ok }
        if !l.ok {
            let a = l.room / Double(l.chats + 1), b = r.room / Double(r.chats + 1)
            if a != b { return a > b }
        }
        return l.rank < r.rank
    }

    /// `place`: where it stands in your own order, nil while the order is made here.
    @MainActor
    static func outlook(_ a: Account, signedIn: Bool, snap: LimitSnapshot?, usage: UsageMonitor, p: Params, chats: Int = 0, place: Int? = nil, now: Date) -> Outlook {
        func make(_ state: OutlookState, usable: Bool, ok: Bool = false, headroom: Double = 0, binding: LimitWindow? = nil,
                  burn: Double? = nil, runsOut: Date? = nil, frees: Date? = nil, rank: Double = 0, reason: String, room: Double = 0, ends: Date? = nil) -> Outlook {
            Outlook(account: a, snapshot: snap, state: state, usable: usable, ok: ok, headroom: headroom, binding: binding, burn: burn,
                    runsOutAt: runsOut, freesAt: frees, rank: rank, reason: reason, room: room, chats: chats, ends: ends)
        }
        guard signedIn else { return make(.signedOut, usable: false, reason: "Not signed in to the \(a.provider.short) CLI") }
        // A sign-in the provider rejects (revoked or expired) counts as signed out, even with an older reading kept.
        if let e = snap?.error, e.contains("401") || e.localizedCaseInsensitiveContains("unauthorized") {
            return make(.signedOut, usable: false, reason: "The saved sign-in was rejected. Sign in again.")
        }
        guard a.routing else { return make(.off, usable: false, reason: "Turned off for auto-routing") }
        // The CLI said it hit its limit: out until the reset it named, whatever the last reading shows.
        if let until = snap?.limitedUntil, until > now {
            return make(.limited, usable: false, frees: until, reason: "Hit its limit, resets \(Dates.clock(until))")
        }
        // Windows that already reset count as empty and closed.
        let windows = (snap?.windows ?? []).map { w -> LimitWindow in
            var w = w
            if let r = w.resetsAt, r <= now { w.used = 0; w.resetsAt = nil }
            return w
        }
        guard !windows.isEmpty else {
            // No reading yet: usable, but after accounts whose room is known.
            return make(.unknown, usable: true, ok: true, headroom: 100, rank: place.map(Double.init) ?? 0, reason: "Signed in, no usage reading yet", room: 100)
        }
        let blocking = windows.filter { spent($0, p) }
        let rejectedRecently = snap?.status == "rejected" && snap.map { now.timeIntervalSince($0.at) < 1800 } == true
        if !blocking.isEmpty || rejectedRecently {
            let frees = blocking.compactMap(\.resetsAt).max()
            let why = blocking.first.map { "\($0.label) window full" } ?? "Rejected by the provider"
            return make(.limited, usable: false, binding: blocking.first, frees: frees,
                        reason: frees.map { "\(why), resets \(Dates.clock($0))" } ?? why)
        }
        let binding = windows.min { points($0) < points($1) }!
        let headroom = windows.map(\.left).min()!, room = points(binding)
        let (own, ends) = rank(windows, p, now: now)
        // What you put first gets a chat with whatever it has left, as long as none is at work there.
        let ok = room / Double(chats + 1) >= p.perChat || place != nil && chats == 0

        let burn = usage.burnRate(a.id, binding.key, lookback: binding.isShort ? 2 * 3600 : 24 * 3600, now: now)
        var runsOut: Date?
        if let burn, burn > 0.5 {
            let t = now.addingTimeInterval(binding.left / burn * 3600)
            if binding.resetsAt == nil || t < binding.resetsAt! { runsOut = t }
        }
        var reason = "\(Int(headroom.rounded()))% left in \(windows.min { $0.left < $1.left }!.label)"
        if let place { reason += ", number \(place + 1) in your order" }
        else if let ends { reason += ", lost when its week ends in \(Dates.duration(ends.timeIntervalSince(now))), so it goes first" }
        if !ok { reason += chats == 0 ? ", little room for a long turn" : ", and \(chats) chat\(chats == 1 ? " is" : "s are") at work on it" }
        return make(headroom <= p.lowAt ? .low : .ready, usable: true, ok: ok, headroom: headroom, binding: binding,
                    burn: burn, runsOut: runsOut, rank: place.map(Double.init) ?? own, reason: reason, room: room, ends: ends)
    }

    @MainActor
    static func pick(_ provider: Provider, excluding: Set<String> = []) -> Outlook? {
        let list = outlooks(provider: provider).filter { $0.usable && !excluding.contains($0.account.id) }
        return list.first { $0.ok } ?? list.first
    }

    /// The accounts a chat can't run on: a job that something outside starts stays on this Mac (JobTriggers.swift), for on
    /// another machine nothing asks you.
    @MainActor
    static func away(_ s: AgentSession) -> Set<String> {
        s.config.outside == nil ? [] : Set(AppModel.shared.accounts.accounts.filter { $0.host != nil }.map(\.id))
    }
    static let onlyHere = "A job that something outside starts runs on this Mac only. Sign in to an account here."

    /// Whether a session should move before its next turn, and where.
    @MainActor
    static func shouldMove(_ s: AgentSession, lastMove: Date?, now: Date = Date()) -> (Outlook, String)? {
        let away = away(s), list = outlooks(provider: s.provider, now: now).filter { !away.contains($0.account.id) }
        guard let cur = list.first(where: { $0.account.id == s.accountId }) else { return nil }
        let alts = list.filter { $0.usable && $0.ok && $0.account.id != s.accountId }
        // Off a full account, any account with room beats staying.
        if !cur.usable, let any = alts.first ?? list.first(where: { $0.usable && $0.account.id != s.accountId }) {
            return (any, "\(cur.account.label) is limited")
        }
        guard let best = alts.first, best.rank < cur.rank else { return nil }
        let p = params
        if let last = lastMove, now.timeIntervalSince(last) < p.switchEvery { return nil }
        // While its cache is warm a move costs about 1 % of a 5-hour window (a chat holds 261,000 tokens, median). Once the
        // cache is gone the chat reads everything again anyway, here or there.
        guard now.timeIntervalSince(s.updated) > p.coldAfter else { return nil }
        let why = AccountOrder.ids(s.provider) != nil ? "\(best.account.label) comes before \(cur.account.label) in your order"
            : best.ends != nil ? "\(best.account.label)'s week ends sooner, so what is left of it goes first" : "\(best.account.label) has more left for the time until its reset"
        return (best, why + " (cache already cold)")
    }

    /// When every account of a provider runs out together, at the pace all of them used over the last hour (the last
    /// 3 hours when the last hour has too few readings or no use). Limits that reset before then count as full again.
    struct RunOut {
        let provider: Provider
        let minutes: Double?        // nil: idle, all limited, or more than a day away
        let idle: Bool
        let allLimited: Bool
        let freesAt: Date?
        let hours: Int              // 1 or 3: the pace it is based on
        let percentPerHour: Double

        var urgent: Bool { allLimited || (minutes ?? .infinity) < 60 }

        var text: String {
            if allLimited { return freesAt.map { "All limited · free \(Dates.clock($0))" } ?? "All limited" }
            if idle { return "No use in the last \(hours == 1 ? "hour" : "3 hours")" }
            guard let m = minutes else { return "Lasts over a day" }
            if m < 60 { return "Runs out in ≈ \(Int(m)) min" }
            let h = Int(m / 60), rest = Int(m.truncatingRemainder(dividingBy: 60) / 5) * 5
            return "Runs out in ≈ \(h)h" + (rest > 0 ? " \(rest)m" : "")
        }

        /// Where the pace comes from, shown faintly at the end of the line.
        var pace: String? { allLimited || idle ? nil : (hours == 1 ? "last 1h" : "last 3h") }

        var detail: String {
            if allLimited { return "Every \(provider.short) account is limited." + (freesAt.map { " The first one is free at \(Dates.clock($0))." } ?? "") }
            let based = "Based on what all \(provider.short) accounts used together over the last \(hours == 1 ? "hour" : "3 hours")"
            if idle { return based + ": nothing, so no estimate." }
            return based + String(format: " (%.0f%% of a limit per hour). Limits that reset before then count as full again.", percentPerHour)
        }
    }

    @MainActor
    static func runOut(_ provider: Provider, now: Date = Date()) -> RunOut? {
        let list = outlooks(provider: provider).filter { $0.state != .signedOut && !$0.reason.hasPrefix("Same account") }
        guard !list.isEmpty else { return nil }
        let usable = list.filter(\.usable)
        let nextFree = list.filter { $0.state == .limited }.compactMap(\.freesAt).min()
        guard !usable.isEmpty else {
            return RunOut(provider: provider, minutes: nil, idle: false, allLimited: true, freesAt: nextFree, hours: 1, percentPerHour: 0)
        }
        let usage = AppModel.shared.usage
        // Percent of a 5-hour window per hour, summed over the accounts. Those without that limit are counted by their week.
        func pace(_ lookback: TimeInterval) -> Double? {
            var total = 0.0, any = false
            for o in list {
                let w = o.snapshot?.windows ?? []
                guard let b = w.first(where: \.isShort) ?? w.min(by: { $0.left < $1.left }), let r = usage.burnRate(o.account.id, b.key, lookback: lookback, now: now) else { continue }
                total += b.isShort ? r : r * weekInFives
                any = true
            }
            return any ? total : nil
        }
        var hours = 1
        var rate = pace(3600) ?? 0
        if rate < 0.5, let three = pace(3 * 3600), three >= 0.5 { rate = three; hours = 3 }
        if rate < 0.5 {
            return RunOut(provider: provider, minutes: nil, idle: true, allLimited: false, freesAt: nextFree, hours: pace(3600) == nil ? 3 : 1, percentPerHour: 0)
        }
        // Step forward until what is used catches up with the room left, counting limits that reset as full.
        var t = 0.0
        while t < 24 * 60 {
            t += t < 120 ? 5 : 15
            let at = now.addingTimeInterval(t * 60)
            var room = 0.0
            for o in list where o.state != .off {
                // One at its limit has nothing until it is back.
                if !o.usable, (o.freesAt ?? .distantFuture) > at { continue }
                let lefts = (o.snapshot?.windows ?? []).map { w -> Double in
                    if let r = w.resetsAt, r <= at { return w.isShort ? 100 : 100 * weekInFives }
                    return points(w)
                }
                room += lefts.min() ?? 100
            }
            if rate / 60 * t >= room {
                return RunOut(provider: provider, minutes: t, idle: false, allLimited: false, freesAt: nextFree, hours: hours, percentPerHour: rate)
            }
        }
        return RunOut(provider: provider, minutes: nil, idle: false, allLimited: false, freesAt: nextFree, hours: hours, percentPerHour: rate)
    }

    /// Advice for a session's account, if it is about to run out or already has.
    @MainActor
    static func advice(for accountId: String, provider: Provider) -> (text: String, switchTo: Outlook?)? {
        let list = outlooks(provider: provider)
        guard let cur = list.first(where: { $0.account.id == accountId }) else { return nil }
        let alt = list.first { $0.usable && $0.ok && $0.account.id != accountId }
        if !cur.usable && cur.state == .limited {
            let alts = alt.map { " Continue on \($0.account.label) (\(Int($0.headroom))% left)." } ?? ""
            return ("\(cur.account.label) is limited. \(cur.reason).\(alts)", alt)
        }
        if let out = cur.runsOutAt, out.timeIntervalSinceNow < 45 * 60, let alt {
            return ("\(cur.account.label) runs out around \(Dates.clock(out)) at this pace. \(alt.account.label) has \(Int(alt.headroom))% left.", alt)
        }
        return nil
    }
}
