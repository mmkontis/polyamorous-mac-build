import Charts
import SwiftUI

// Analytics: what the agents used, at the API's prices, as a part of the weekly limits, and that part in the money the
// subscriptions cost. All of it from the ledger (UsageLedger.swift), and it moves while they work.

enum UsageWords {
    static func money(_ v: Double) -> String {
        let a = abs(v)
        if a > 0, a < 0.01 { return "<$0.01" }
        return "$" + (a >= 1000 ? v.formatted(.number.precision(.fractionLength(0)).locale(en)) : v.formatted(.number.precision(.fractionLength(a >= 100 ? 0 : 2)).locale(en)))
    }
    static func tokens(_ n: Int) -> String {
        let v = Double(n)
        func f(_ x: Double, _ u: String) -> String { x.formatted(.number.precision(.fractionLength(x < 10 ? 1 : 0)).locale(en)) + " " + u }
        return n >= 1_000_000_000 ? f(v / 1e9, "billion") : n >= 1_000_000 ? f(v / 1e6, "million") : n >= 1000 ? f(v / 1e3, "thousand") : "\(n)"
    }
    static func count(_ n: Int) -> String { n.formatted(.number.locale(en)) }
    static func percent(_ v: Double) -> String { v > 0 && v < 1 ? "<1%" : "\(Int(v.rounded()))%" }
    static func times(_ v: Double) -> String { "$" + v.formatted(.number.precision(.fractionLength(v < 10 ? 2 : 0)).locale(en)) }
    private static let en = Locale(identifier: "en_US")

    /// "claude-opus-5-6" as people say it.
    static func model(_ id: String) -> String {
        let p = UsagePrices.plain(id).split(separator: "-").map(String.init)
        if p.first == "claude", p.count > 2 { return p[1].capitalized + " " + p[2...].joined(separator: ".") }
        if p.first == "gpt", p.count > 1 { return "GPT-" + p[1...].map { $0.first?.isNumber == true ? $0 : $0.capitalized }.joined(separator: " ") }
        return id
    }
}

/// The families the bars are colored by, each always in its own color, in the order they are stacked.
enum UsageFamily: String, CaseIterable {
    case opus = "Opus", sonnet = "Sonnet", fable = "Fable", haiku = "Haiku", gpt = "GPT", other = "Other"
    static func of(_ model: String) -> UsageFamily {
        if model.hasPrefix("gpt-") || model.hasPrefix("codex") { return .gpt }
        return allCases.first { model.contains($0.rawValue.lowercased()) } ?? .other
    }
    /// The first five of a palette checked for color blindness on both grounds.
    var color: Color {
        func c(_ l: UInt32, _ d: UInt32) -> Color { Theme.adaptive(light: Theme.hex(l), dark: Theme.hex(d)) }
        switch self {
        case .opus: return c(0x257DE0, 0x338CED)
        case .sonnet: return c(0xF47230, 0xE76624)
        case .fable: return c(0x00B894, 0x00A888)
        case .haiku: return c(0xF2A600, 0xD28E05)
        case .gpt: return c(0xEE7FAC, 0xE24D8B)
        case .other: return Theme.text3
        }
    }
}

struct UsageView: View {
    @ObservedObject private var rec = UsageRecorder.shared
    @EnvironmentObject var sessions: SessionStore
    @EnvironmentObject var model: AppModel
    @AppStorage(UsageRange.key) private var saved = UsageRange.week.rawValue
    @AppStorage("usageList") private var list = UsageList.Tab.chats.rawValue
    @AppStorage(UsageView.part) private var delays = false
    @ObservedObject private var watch = DelayWatch.shared
    /// Which part is open: what it costs, or what slows it down (DelaysView.swift).
    static let part = "analyticsDelays"
    @State private var report: UsageReport?
    @State private var shown: UsageRange?

    var body: some View {
        let range = UsageRange(rawValue: saved) ?? .week
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SettingsHead(tab: .analytics) { ranges(range) }
                parts.padding(.top, 12)
                if delays {
                    DelaysView(range: range)
                } else if let r = report, let shown {
                    UsageFigures(report: r, now: rec.now, range: shown).padding(.top, 18)
                    UsageBars(report: r, hours: shown == .today).padding(.top, 26)
                    UsageAccounts(report: r, range: shown) { reload(range) }.padding(.top, 28)
                    UsageList(report: r, now: rec.now, tab: $list).padding(.top, 28)
                    foot(r).padding(.top, 18)
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.top, 80)
                }
            }
            .pageBody()
        }
        .task(id: "\(saved) \(rec.tick)") { await load(range) }
        // What was spent in the last quarter of an hour gets less also when nothing new comes.
        .task { while !Task.isCancelled { try? await Task.sleep(nanoseconds: 20_000_000_000); rec.refresh() } }
    }

    private func load(_ range: UsageRange) async {
        // A range picked shows at once, new rows a moment later.
        if shown == range { try? await Task.sleep(nanoseconds: 300_000_000) }
        guard !Task.isCancelled, let r = await rec.report(range), !Task.isCancelled else { return }
        (report, shown) = (r, range)
    }
    private func reload(_ range: UsageRange) { Task { if let r = await rec.report(range) { report = r } } }

    private var parts: some View {
        HStack(spacing: 2) {
            ForEach([false, true], id: \.self) { d in
                Button { delays = d } label: {
                    HStack(spacing: 5) {
                        Text(d ? "Delays" : "Costs").font(.system(size: 13, weight: .medium)).foregroundStyle(delays == d ? Theme.text1 : Theme.text2)
                        if d, let slow = watch.slowNow { Circle().fill(Theme.needsYou).frame(width: 6, height: 6).help(slow).accessibilityLabel(slow) }
                    }
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(delays == d ? Theme.rowSelected : .clear)).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(delays == d ? .isSelected : [])
            }
            Spacer(minLength: 12)
            if !note.isEmpty { Text(note).font(.system(size: 12.5)).foregroundStyle(Theme.text3).lineLimit(1) }
        }
    }

    private var note: String {
        if delays { return watch.slowNow ?? "" }
        if let p = rec.reading { return "Reading your earlier chats, \(Int(p * 100))%" }
        return rec.now.last.map { "Last request " + Dates.ago($0) } ?? ""
    }

    private func ranges(_ on: UsageRange) -> some View {
        HStack(spacing: 2) {
            ForEach(UsageRange.allCases) { r in
                Button { saved = r.rawValue } label: {
                    Text(r.rawValue).font(.system(size: 12.5, weight: .medium)).foregroundStyle(on == r ? Theme.text1 : Theme.text2)
                        .padding(.horizontal, 10).frame(height: 26)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(on == r ? Theme.rowSelected : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(on == r ? .isSelected : [])
            }
        }
    }

    private func foot(_ r: UsageReport) -> some View {
        var words = ["API prices as listed on \(UsagePrices.read). A subscription isn't billed for them."]
        if r.guessed { words.append("~ Part of this time is from before the limit was first read, and is worked out from the dollars.") }
        if r.all.unpriced > 0 { words.append("\(UsageWords.count(r.all.unpriced)) requests went to models without a list price, and count as nothing.") }
        if r.others.usd > 0.5 { words.append("\(UsageWords.money(r.others.usd)) was used on accounts that aren't here any more.") }
        words.append("What you use on other devices counts in the percent, and not in the dollars.")
        return Text(words.joined(separator: " ")).font(.caption).foregroundStyle(Theme.text3).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - The four figures

struct UsageFigures: View {
    let report: UsageReport, now: UsageNow, range: UsageRange
    @Environment(\.narrowPage) private var narrow

    /// What the subscriptions cost for the days shown.
    static func price(_ r: UsageReport) -> Double {
        let days = max(1, (r.to.timeIntervalSince(r.from) / 86400).rounded(.up))
        return r.accounts.filter { $0.percent != nil }.compactMap(\.of.month).reduce(0, +) * days / (365.25 / 12)
    }

    var body: some View {
        let price = Self.price(report), about = report.guessed ? "~" : ""
        let cells: [AnyView] = [
            cell("At API prices", UsageWords.money(report.all.usd), "\(UsageWords.count(report.all.requests)) requests, \(UsageWords.tokens(report.all.tokens)) tokens",
                 "What these requests would cost on the API: \(UsageWords.tokens(report.fresh)) tokens sent anew, \(UsageWords.tokens(report.cached)) from the cache, \(UsageWords.tokens(report.output)) written"),
            cell("Subscription used", report.percentKnown ? about + UsageWords.money(report.paid) : "Not read yet",
                 price > 0 && report.percentKnown ? "\(UsageWords.percent(report.paid / price * 100)) of the \(UsageWords.money(price)) \(range == .today ? "a day costs" : "these days cost")" : "",
                 "The part of the weekly limits that was used, in what that part of the subscriptions costs"),
            cell("One dollar buys", report.worth.map { UsageWords.times($0) } ?? "n/a", "of API use, on your subscriptions", "API prices divided by the subscription money used"),
            AnyView(live),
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

    private func cell(_ title: String, _ value: String, _ below: String, _ help: String) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.text2)
            Text(value).font(.system(size: 24, weight: .semibold)).foregroundStyle(Theme.text1).lineLimit(1).minimumScaleFactor(0.7).contentTransition(.numericText())
            Text(below).font(.system(size: 11.5)).foregroundStyle(Theme.text3).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(help).accessibilityElement(children: .combine))
    }

    private var live: some View {
        let n = now.chats.count, top = max(now.minutes.max() ?? 0, 0.01)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text("Right now").font(.system(size: 12)).foregroundStyle(Theme.text2)
                if now.hourly > 0 { Circle().fill(Theme.done).frame(width: 6, height: 6) }
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(UsageWords.money(now.hourly)).font(.system(size: 24, weight: .semibold)).foregroundStyle(Theme.text1).lineLimit(1).minimumScaleFactor(0.7).contentTransition(.numericText())
                Text("an hour").font(.system(size: 12)).foregroundStyle(Theme.text3)
            }
            // The last 60 minutes, one bar each.
            HStack(alignment: .bottom, spacing: 1) {
                ForEach(Array(now.minutes.enumerated()), id: \.offset) { i, v in
                    RoundedRectangle(cornerRadius: 0.5).fill(i >= 45 ? Theme.text2 : Theme.text3.opacity(0.5)).frame(height: max(1, 16 * v / top)).frame(maxWidth: 3)
                }
            }
            .frame(height: 16, alignment: .bottom)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help("From the last 15 minutes, in \(n) chat\(n == 1 ? "" : "s"). The bars are the last 60 minutes. Today: \(UsageWords.money(now.today)).")
        .accessibilityElement(children: .ignore).accessibilityLabel("Right now \(UsageWords.money(now.hourly)) an hour, today \(UsageWords.money(now.today))")
    }
}

// MARK: - The bars

struct UsageBars: View {
    let report: UsageReport, hours: Bool
    @State private var over: Date?

    struct Part: Identifiable { var id: String { "\(at.timeIntervalSince1970) \(family.rawValue)" }; var at: Date, family: UsageFamily, usd: Double }
    static func parts(_ r: UsageReport) -> [Part] {
        var sums: [Date: [UsageFamily: Double]] = [:]
        for b in r.bars where b.usd > 0 { sums[b.at, default: [:]][.of(b.name), default: 0] += b.usd }
        return sums.keys.sorted().flatMap { at in UsageFamily.allCases.compactMap { f in sums[at]?[f].map { Part(at: at, family: f, usd: $0) } } }
    }

    var body: some View {
        let parts = Self.parts(report), unit: Calendar.Component = hours ? .hour : .day
        let families = UsageFamily.allCases.filter { f in parts.contains { $0.family == f } }
        let cal = Calendar.current, end = cal.dateInterval(of: hours ? .day : .day, for: report.to)?.end ?? report.to
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Text(hours ? "Dollars an hour" : "Dollars a day").font(.headline)
                Spacer()
                if families.count > 1 {
                    ForEach(families, id: \.self) { f in
                        HStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 2).fill(f.color).frame(width: 8, height: 8)
                            Text(f.rawValue).font(.system(size: 11.5)).foregroundStyle(Theme.text2)
                        }
                    }
                }
            }
            Chart {
                ForEach(parts) { p in
                    BarMark(x: .value(hours ? "Hour" : "Day", p.at, unit: unit), y: .value("Dollars", p.usd), width: .ratio(0.72))
                        .foregroundStyle(p.family.color)
                        .opacity(over == nil || over == p.at ? 1 : 0.45)
                }
            }
            .chartXScale(domain: report.from...end)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                    AxisGridLine().foregroundStyle(Theme.line)
                    AxisValueLabel { if let d = v.as(Double.self) { Text(d >= 1 || d == 0 ? "$" + UsageWords.count(Int(d)) : UsageWords.money(d)).font(.system(size: 11)).foregroundStyle(Theme.text3) } }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 8)) { v in
                    AxisValueLabel(centered: !hours) { if let d = v.as(Date.self) { Text(Self.label(d, hours)).font(.system(size: 11)).foregroundStyle(Theme.text3) } }
                }
            }
            .chartOverlay { c in
                GeometryReader { g in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { h in
                            guard case .active(let p) = h, let f = c.plotFrame, let d: Date = c.value(atX: p.x - g[f].minX) else { over = nil; return }
                            let at = cal.dateInterval(of: unit, for: d)?.start
                            over = parts.contains { $0.at == at } ? at : nil
                        }
                    if let over, let f = c.plotFrame, let x = c.position(forX: over) { tip(over, parts.filter { $0.at == over }).fixedSize().alignmentGuide(.leading) { d in
                        // Beside the bar, on the side that has room.
                        let left = g[f].minX + x + 26
                        return left + d.width > g.size.width ? d.width - (left - 40) : -left
                    }.frame(width: g.size.width, height: g.size.height, alignment: .topLeading).allowsHitTesting(false) }
                }
            }
            .frame(height: 180)
            .accessibilityLabel(hours ? "Dollars an hour at API prices" : "Dollars a day at API prices")
        }
    }

    static func label(_ d: Date, _ hours: Bool) -> String {
        hours ? d.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) : d.formatted(.dateTime.day().month(.abbreviated))
    }

    private func tip(_ at: Date, _ parts: [Part]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Text(hours ? Self.label(at, true) : at.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))).foregroundStyle(Theme.text2)
                Spacer(minLength: 0)
                Text(UsageWords.money(parts.map(\.usd).reduce(0, +))).fontWeight(.semibold).foregroundStyle(Theme.text1)
            }
            if parts.count > 1 {
                ForEach(parts.reversed()) { p in
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).fill(p.family.color).frame(width: 8, height: 8)
                        Text(p.family.rawValue).foregroundStyle(Theme.text2)
                        Spacer(minLength: 12)
                        Text(UsageWords.money(p.usd)).foregroundStyle(Theme.text1)
                    }
                }
            }
        }
        .font(.system(size: 12).monospacedDigit())
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.canvas).shadow(color: .black.opacity(0.18), radius: 8, y: 2))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.stroke))
    }
}

// MARK: - Accounts

struct UsageAccounts: View {
    let report: UsageReport, range: UsageRange
    var priced: () -> Void
    @Environment(\.narrowPage) private var narrow
    @State private var editing: String?

    static func words(_ r: UsageRange) -> String { switch r { case .today: return "Today"; case .week: return "In 7 days"; case .month: return "In 30 days"; case .all: return "In all" } }

    var body: some View {
        let rows = report.accounts.filter { $0.sum.requests > 0 || $0.of.used != nil }.sorted { ($0.sum.usd, $0.of.used ?? 0) > ($1.sum.usd, $1.of.used ?? 0) }
        VStack(alignment: .leading, spacing: 10) {
            Text("Accounts").font(.headline)
            ListBox {
                HStack(spacing: 14) {
                    Text("Account").frame(maxWidth: .infinity, alignment: .leading)
                    Text("This week").frame(width: 178, alignment: .leading)
                    if !narrow { Text("1% buys").frame(width: 66, alignment: .trailing) }
                    Text(Self.words(range)).frame(width: 82, alignment: .trailing)
                }
                .font(.caption).foregroundStyle(Theme.text3).padding(.horizontal, 14).padding(.vertical, 7)
                ForEach(rows) { a in Divider(); row(a) }
            }
        }
    }

    private func row(_ a: UsageReport.Account) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text(a.of.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Button { editing = a.id } label: {
                    Text([AccountLabel.plan(a.of.plan), a.of.month.map { UsageWords.money($0).replacingOccurrences(of: ".00", with: "") + " a month" } ?? "Set its price"].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Theme.text3).lineLimit(1)
                }
                .buttonStyle(.plain).help("Change what a month costs you")
                .popover(isPresented: Binding(get: { editing == a.id }, set: { if !$0 { editing = nil } }), arrowEdge: .bottom) { UsagePriceField(account: a.of) { editing = nil; priced() } }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            week(a).frame(width: 178, alignment: .leading)
            if !narrow { Text(a.perPercent.map { UsageWords.money($0) } ?? "n/a").foregroundStyle(Theme.text2).frame(width: 66, alignment: .trailing).help("API dollars that one percent of this account's week has bought") }
            Text(UsageWords.money(a.sum.usd)).fontWeight(.medium).frame(width: 82, alignment: .trailing)
                .help(a.paid.map { "\(a.guessed ? "About " : "")\(UsageWords.money($0)) of the subscription, \(UsageWords.percent(a.percent ?? 0)) of a week. " } ?? "" + "\(UsageWords.count(a.sum.requests)) requests")
        }
        .font(.system(size: 12.5).monospacedDigit())
        .padding(.horizontal, 14).padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func week(_ a: UsageReport.Account) -> some View {
        if let u = a.of.used {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(UsageWords.percent(u)).fontWeight(.medium).foregroundStyle(Theme.text1)
                    if let w = a.of.week { Text("\(UsageWords.money(w * u / 100)) of \(UsageWords.money(w))").foregroundStyle(Theme.text2) }
                    Spacer(minLength: 0)
                }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.text1.opacity(0.1))
                        Capsule().fill(u >= 99.5 ? Theme.failed : u >= 80 ? Theme.needsYou : Theme.text2).frame(width: max(3, g.size.width * min(1, u / 100)))
                    }
                }
                .frame(height: 4)
            }
            .help(a.of.resets.map { "Begins again in \(Dates.until($0))" } ?? "")
        } else { Text("Not read yet").foregroundStyle(Theme.text3) }
    }
}

struct UsagePriceField: View {
    let account: UsageAccount
    var done: () -> Void
    @State private var text = ""

    var body: some View {
        let list = UsagePrices.month(provider: account.provider, plan: account.plan)
        VStack(alignment: .leading, spacing: 8) {
            Text("What a month costs you").font(.system(size: 13, weight: .medium))
            HStack(spacing: 6) {
                Text("$").foregroundStyle(Theme.text2)
                TextField(list.map { String(Int($0)) } ?? "100", text: $text).textFieldStyle(.roundedBorder).frame(width: 90).onSubmit(save)
                Button("Save", action: save)
            }
            Text(UsagePrices.words(provider: account.provider, plan: account.plan))
                .font(.caption).foregroundStyle(Theme.text3).frame(width: 220, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .onAppear { text = UsagePlanPrice.of(account.key).map { $0.formatted(.number.grouping(.never).locale(Locale(identifier: "en_US"))) } ?? "" }
    }

    static func parse(_ s: String) -> Double? { Double(s.trimmed.replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: ".")).flatMap { $0 > 0 && $0 < 100_000 ? $0 : nil } }
    private func save() { UsagePlanPrice.set(account.key, Self.parse(text)); done() }
}

// MARK: - Chats, projects and models

struct UsageList: View {
    enum Tab: String, CaseIterable, Identifiable { case now = "Right now", chats = "Chats", projects = "Projects", models = "Models"; var id: String { rawValue } }
    struct Row: Identifiable { var id: String; var title: String, below: String, usd: Double, note: String; var open: UUID? }
    let report: UsageReport, now: UsageNow
    @Binding var tab: String
    @EnvironmentObject var sessions: SessionStore
    @EnvironmentObject var model: AppModel
    @State private var all = false

    var body: some View {
        let on = Tab(rawValue: tab) ?? .chats, rows = rows(on), most = rows.map(\.usd).max() ?? 1
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 2) {
                ForEach(Tab.allCases) { t in
                    Button { tab = t.rawValue; all = false } label: {
                        Text(t.rawValue).font(.system(size: 13, weight: .medium)).foregroundStyle(on == t ? Theme.text1 : Theme.text2)
                            .padding(.horizontal, 10).frame(height: 26)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(on == t ? Theme.rowSelected : .clear)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(on == t ? .isSelected : [])
                }
            }
            .padding(.leading, -10)
            if rows.isEmpty {
                Text(on == .now ? "Nothing in the last 15 minutes." : "Nothing in this time.").font(.system(size: 13)).foregroundStyle(Theme.text3).padding(.vertical, 6)
            } else {
                ListBox {
                    ForEach(Array(rows.prefix(all ? 40 : 10).enumerated()), id: \.element.id) { i, r in
                        if i > 0 { Divider() }
                        UsageRow(row: r, part: r.usd / max(most, 0.0001), hourly: on == .now) { if let id = r.open { model.selection = .session(id) } }
                    }
                }
                if rows.count > 10 { Button(all ? "Show Less" : "Show \(min(40, rows.count) - 10) More") { all.toggle() }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.text2) }
            }
        }
    }

    private func rows(_ t: Tab) -> [Row] {
        func chat(_ sid: String, _ cwd: String) -> (String, String, UUID?) {
            let s = sessions.sessions.first { $0.engineId == sid }
            let place = s.flatMap { model.project(of: $0)?.name } ?? Self.place(cwd)
            return (s?.title ?? "A chat in \(place)", s == nil ? "Not in the sidebar" : place, s?.id)
        }
        switch t {
        case .now: return now.chats.map { c in let k = chat(c.sid, c.cwd); return Row(id: c.sid, title: k.0, below: k.1, usd: c.usd, note: "\(c.requests) in 15 min", open: k.2) }
        case .chats: return report.chats.map { c in let k = chat(c.sid, c.cwd); return Row(id: c.sid, title: k.0, below: k.1, usd: c.sum.usd, note: UsageWords.count(c.sum.requests) + " requests", open: k.2) }
        case .projects:
            // Folders of one project, its worktrees too, are one row.
            var sums: [String: UsageReport.Sum] = [:]
            for p in report.projects { sums[project(p.name), default: .init()] += p.sum }
            return sums.sorted { $0.value.usd > $1.value.usd }.map { Row(id: $0.key, title: $0.key, below: "", usd: $0.value.usd, note: UsageWords.count($0.value.requests) + " requests") }
        case .models:
            return report.models.map { Row(id: $0.name, title: UsageWords.model($0.name), below: "", usd: $0.sum.usd, note: UsageWords.tokens($0.sum.tokens) + " tokens") }
        }
    }

    private func project(_ cwd: String) -> String {
        let w = model.workspaces.workspaces.filter { cwd == $0.path || cwd.hasPrefix($0.path + "/") }.max { $0.path.count < $1.path.count }
        return w?.name ?? Self.place(cwd)
    }
    static func place(_ cwd: String) -> String {
        if cwd.isEmpty { return "No folder" }
        if cwd.hasPrefix("/private/tmp") || cwd.hasPrefix("/tmp") { return "Temporary folders" }
        if cwd == Paths.home { return "Home folder" }
        // "…/HumanlikeAI/.claude/worktrees/x" is HumanlikeAI.
        let p = cwd.components(separatedBy: "/.claude/worktrees/")[0]
        return (p as NSString).lastPathComponent
    }
}

struct UsageRow: View {
    let row: UsageList.Row, part: Double, hourly: Bool
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).font(.callout.weight(.medium)).foregroundStyle(Theme.text1).lineLimit(1)
                    if !row.below.isEmpty { Text(row.below).font(.caption).foregroundStyle(Theme.text3).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(row.note).foregroundStyle(Theme.text3).lineLimit(1).fixedSize()
                Capsule().fill(Theme.text2).frame(width: max(2, 90 * part), height: 4).frame(width: 90, alignment: .leading)
                Text(UsageWords.money(row.usd) + (hourly ? "/h" : "")).fontWeight(.medium).foregroundStyle(Theme.text1).frame(width: 74, alignment: .trailing)
            }
            .font(.system(size: 12.5).monospacedDigit())
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(hovering && row.open != nil ? Theme.hover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(row.open == nil)
        .onHover { hovering = $0 }
        .help(row.open == nil ? "" : "Open this chat")
    }
}

/// Analytics in the menus, with what was used today.
@MainActor
enum UsageMenu {
    static var note: String { let r = UsageRecorder.shared; return r.running && r.now.today > 0 ? UsageWords.money(r.now.today) + " today" : "" }
    static func open() { AppModel.shared.selection = .analytics }
}
