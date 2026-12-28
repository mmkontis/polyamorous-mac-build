import SwiftUI
import AppKit

// Deploys, releases and pull requests in a reply, as one small table in place of sentences: what changed, its state, how long it took and
// what it cost (Minas, 28 Dec 2026: "inside a widget element, showing the cost, and no redundant text"). An agent writes one tag for each,
// `<artifact kind="deploy" title="…" url="…" state="merged" time="2m 30s" cost="$0.014"/>`; tags under one another are one widget. A pull
// request that is still open is read from GitHub while it is on screen, and a deploy that was running takes its end from a later reply.
// One that another chat did has that chat behind its title, with its agent's sign: a click opens it (Minas, 28 Dec 2026: "visible agents, mentions
// of agents or of sessions").

struct DeployRow: Equatable, Identifiable {
    enum State: String, CaseIterable {
        case building, live, failed, undone, open, draft, merged, closed

        /// As agents write it.
        static func of(_ raw: String?) -> State? {
            let w = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let s = State(rawValue: w) { return s }
            switch w {
            case "deploying", "running", "pending", "queued", "in progress", "in_progress", "checking", "started", "waiting": return .building
            case "deployed", "done", "success", "succeeded", "ready", "published", "released", "passed", "shipped", "out": return .live
            case "error", "failure", "broken", "red": return .failed
            case "rolled back", "rolledback", "rollback", "reverted", "cancelled", "canceled", "stopped": return .undone
            default: return nil
            }
        }

        var word: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
        /// Nothing comes after it.
        var ends: Bool { ![.building, .open, .draft].contains(self) }
    }

    enum Checks: String, Codable { case none, running, passed, failed }

    var title: String
    var url: String
    var state: State?
    var time = ""
    var cost = ""
    var checks = Checks.none
    /// Who did it, when it wasn't this chat: a chat's id, or the name of an agent.
    var by = ""

    /// The chat `by` means.
    var chat: UUID? { UUID(uuidString: (by.lowercased().hasPrefix("chat:") ? String(by.dropFirst(5)) : by).trimmingCharacters(in: .whitespaces)) }
    /// An agent without a chat of its own, by its name.
    var agent: String { chat == nil && !by.lowercased().hasPrefix("chat:") ? by : "" }

    /// The same deploy or pull request in another reply.
    var key: String { url.isEmpty ? title.lowercased() : url.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
    var id: String { key }
    var link: URL? { URL(string: url).flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil } }
    /// The number, when the address is a pull request's on GitHub.
    var pull: Int? { Self.pull(url) }

    /// What the state column says.
    var word: String {
        guard state == .open || state == .draft else { return state?.word ?? "" }
        switch checks {
        case .failed: return "Checks failed"
        case .running: return "Checking"
        case .none, .passed: return state?.word ?? ""
        }
    }

    /// In a copy of the reply, where there is no widget: "Faster type check: merged, 2m 30s, $0.014, https://…"
    var line: String {
        let facts = [word.lowercased(), time, cost, agent.isEmpty ? "" : "by " + agent, url].filter { !$0.isEmpty }
        return facts.isEmpty ? title : title + ": " + facts.joined(separator: ", ")
    }

    static func pull(_ url: String) -> Int? {
        guard let r = url.range(of: #"^https?://github\.com/[^/\s]+/[^/\s]+/pull/\d+"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return Int(url[r].split(separator: "/").last ?? "")
    }

    init?(_ a: [String: String]) {
        func at(_ names: String...) -> String { names.lazy.compactMap { a[$0]?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? "" }
        url = at("url", "href", "link")
        state = State.of(a["state"] ?? a["status"])
        let n = Self.pull(url)
        if n != nil, state == nil || state == .live || state == .building { state = state == .live ? .merged : .open }
        title = at("title", "name")
        if title.isEmpty { title = n.map { "Pull request #\($0)" } ?? URL(string: url)?.host ?? "" }
        guard !title.isEmpty else { return nil }
        time = Self.time(at("time", "duration", "took"))
        cost = Self.cost(at("cost", "price"))
        // A tag as in a text, [@Title](chat:ID), is its id.
        let who = at("by", "chat", "agent", "session")
        by = who.range(of: #"chat:[0-9A-Fa-f-]{36}"#, options: .regularExpression).map { String(who[$0]) } ?? who.replacingOccurrences(of: "@", with: "").clipped(40)
    }

    /// Seconds alone are a time too: 102 is 1m 42s.
    static func time(_ raw: String) -> String {
        let t = raw.replacingOccurrences(of: "about ", with: "~")
        guard let s = Double(t.hasSuffix("s") ? String(t.dropLast()).trimmingCharacters(in: .whitespaces) : t), s >= 0, s < 1e7 else { return t.clipped(12) }
        return time(seconds: s)
    }
    static func time(seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return s < 60 ? "\(s)s" : s < 3600 ? "\(s / 60)m" + (s % 60 == 0 ? "" : " \(s % 60)s") : "\(s / 3600)h" + (s / 60 % 60 == 0 ? "" : " \(s / 60 % 60)m")
    }
    static func cost(_ raw: String) -> String {
        let t = raw.replacingOccurrences(of: "about ", with: "~").replacingOccurrences(of: " USD", with: "")
        if let n = Double(t.replacingOccurrences(of: "$", with: "")) { return n == 0 ? "Free" : t.hasPrefix("$") ? t : "$" + t }
        return t.lowercased() == "free" ? "Free" : t.clipped(14)
    }

    /// The rows of a widget: one for each tag, the same thing once, as it was said last.
    static func rows(_ ref: ArtifactRef) -> [DeployRow] {
        var out: [DeployRow] = []
        for part in ref.source.components(separatedBy: between) {
            guard let r = DeployRow(Artifacts.attributes(part)) else { continue }
            if let i = out.firstIndex(where: { $0.key == r.key }) { out[i] = r } else { out.append(r) }
        }
        return out
    }
    /// Stands between the tags of one widget (ArtifactRef.source).
    static let between = "\u{1E}"

    /// What later replies say of something that was still going on here: its end if there is one, else the newest word.
    static func later(_ row: DeployRow, in replies: [String]) -> DeployRow? {
        var newest: DeployRow?
        for t in replies where t.contains("<artifact") && t.contains("deploy") {
            for r in Artifacts.split(t).refs where r.widget == .deploy {
                guard var same = rows(r).first(where: { $0.key == row.key }) else { continue }
                if same.by.isEmpty { same.by = row.by }
                if same.state?.ends == true { return same }
                newest = same
            }
        }
        return newest
    }
}

// MARK: - What GitHub says now

/// Pull requests of rows on screen, read with the user's own `gh`: only while one is open, or when its tag leaves out the title.
@MainActor
final class DeployHub: ObservableObject {
    static let shared = DeployHub()

    struct Seen: Equatable { var pr: PRInfo; var checks: DeployRow.Checks; var time: String }
    @Published private(set) var seen: [String: Seen] = [:]
    private var asked: [String: Date] = [:]

    /// The row with what is known now. What the agent measured itself stays.
    func now(_ row: DeployRow) -> DeployRow { seen[row.key].map { Self.with(row, $0) } ?? row }

    nonisolated static func with(_ row: DeployRow, _ s: Seen) -> DeployRow {
        var r = row
        switch s.pr.look {
        case .open: r.state = .open
        case .draft: r.state = .draft
        case .merged: r.state = .merged
        case .closed: r.state = .closed
        }
        r.checks = s.checks
        if row.pull.map({ row.title == "Pull request #\($0)" }) == true, !s.pr.title.isEmpty { r.title = s.pr.title }
        if row.time.isEmpty { r.time = s.time }
        return r
    }

    nonisolated static func asks(_ row: DeployRow) -> Bool {
        guard let n = row.pull else { return false }
        return row.state?.ends != true || row.title == "Pull request #\(n)"
    }

    /// Asks about those that can still change; false when none is left.
    func look(_ rows: [DeployRow]) async -> Bool {
        guard !LookShots.offline, let gh = Shell.which("gh") else { return false }
        for r in rows where Self.asks(now(r)) && Date().timeIntervalSince(asked[r.key] ?? .distantPast) > 50 {
            guard NSApp.isActive || seen[r.key] == nil else { continue }
            asked[r.key] = Date()
            var env = Shell.baseEnv()
            env["GH_PROMPT_DISABLED"] = "1"
            env["NO_COLOR"] = "1"
            let out = await Shell.run(gh, ["pr", "view", r.url, "--json", "number,title,state,isDraft,url,statusCheckRollup"], env: env, cwd: Paths.home, timeout: 20)
            if out.ok, let s = Self.parse(out.out), seen[r.key] != s { seen[r.key] = s }
        }
        return rows.contains { Self.asks(now($0)) }
    }

    /// `gh pr view --json …` output. The time is from the first check's start to the last one's end, once all have ended.
    nonisolated static func parse(_ json: String) -> Seen? {
        guard let data = json.data(using: .utf8), let pr = try? JSONDecoder().decode(PRInfo.self, from: data) else { return nil }
        let list = (JSONText.decode(json)?.a("statusCheckRollup") ?? []).compactMap { $0 as? JSON }
        var bad = false, going = false, from: Date?, to: Date?
        let iso = ISO8601DateFormatter()
        for c in list {
            if c.s("__typename") == "StatusContext" {
                switch c.s("state") ?? "" {
                case "FAILURE", "ERROR": bad = true
                case "PENDING", "EXPECTED": going = true
                default: break
                }
                continue
            }
            guard c.s("status") == "COMPLETED" else { going = true; continue }
            if ["FAILURE", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED"].contains(c.s("conclusion") ?? "") { bad = true }
            guard c.s("conclusion") != "SKIPPED", let a = c.s("startedAt").flatMap(iso.date(from:)), let b = c.s("completedAt").flatMap(iso.date(from:)), b > a else { continue }
            from = min(from ?? a, a)
            to = max(to ?? b, b)
        }
        let took = going ? nil : from.flatMap { a in to.map { $0.timeIntervalSince(a) } }
        return Seen(pr: pr, checks: bad ? .failed : going ? .running : list.isEmpty ? .none : .passed, time: took.map(DeployRow.time(seconds:)) ?? "")
    }
}

// MARK: - Who did it

/// The chat or agent behind a row's title.
@MainActor
enum DeployWho {
    case chat(AgentSession), agent(String)

    /// The chat the tag names; else, for a pull request, the one whose branch it is (PRs.swift). Never the chat it stands in: that one is clear.
    static func of(_ row: DeployRow, in own: UUID?) -> DeployWho? {
        let store = AppModel.shared.sessions
        if row.chat != nil || !row.agent.isEmpty {
            if let id = row.chat { return ChatTags.chat(ChatTags.url(id)).flatMap { $0.id == own ? nil : .chat($0) } }
            return .agent(row.agent)
        }
        guard row.pull != nil else { return nil }
        let folders = Set(PRStore.shared.byFolder.filter { $0.value.url.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/")) == row.key }.keys)
        guard !folders.isEmpty else { return nil }
        let there = store.sessions.filter { folders.contains($0.cwd) && !$0.isDraft && !$0.side }
        return there.contains { $0.id == own } ? nil : there.max { $0.updated < $1.updated }.map { .chat($0) }
    }
}

/// The agent's sign and the chat's name, small; in a narrow chat the sign alone. A click opens the chat.
struct DeployWhoPill: View {
    let who: DeployWho
    let named: Bool
    @State private var hovering = false

    var body: some View {
        switch who {
        case .chat(let s):
            Button { ChatTags.open(s) } label: {
                pill(ChatTags.name(s.asked)) { ProviderLogo(provider: s.provider, size: 11) }
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help("\(ChatTags.name(s.asked)) did it, a chat in \(ChatTags.place(s)) with \(s.provider.name), \(s.modelLabel). Click to open it")
            .accessibilityLabel("By the chat \(ChatTags.name(s.asked)), \(s.provider.name)")
        case .agent(let n):
            pill(n) { Image(systemName: "person.fill").font(.system(size: 9)).foregroundStyle(Theme.text3) }.help("\(n), an agent of this chat, did it")
        }
    }

    private func pill(_ name: String, @ViewBuilder _ sign: () -> some View) -> some View {
        HStack(spacing: 5) {
            sign()
            if named { Text(name).font(.system(size: 11.5)).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.tail) }
        }
        .padding(.horizontal, named ? 7 : 5).frame(height: 20)
        .background(Capsule().fill(hovering ? Theme.hover : Theme.soft))
        .contentShape(Capsule())
    }
}

// MARK: - The widget

struct DeployWidget: View {
    let ref: ArtifactRef
    /// On the chat's page it draws its own edge; a card has one.
    var quiet = false
    @ObservedObject private var hub = DeployHub.shared
    @ObservedObject private var prs = PRStore.shared
    @Environment(\.widgetPlace) private var place
    @Environment(\.readingWidth) private var width
    @State private var later: [String: DeployRow] = [:]

    var body: some View {
        let rows = DeployRow.rows(ref).map { hub.now(later[$0.key] ?? $0) }
        let columns = DeployColumns(rows, in: width)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { r in
                if r.id != rows.first?.id { Hairline() }
                DeployLine(row: r, columns: columns, who: DeployWho.of(r, in: place?.chat), named: width <= 0 || width >= 560)
            }
        }
        .overlay { if quiet { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line) } }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .task(id: ref.id) { await follow() }
    }

    /// While it is on screen and something in it can still change.
    private func follow() async {
        while !Task.isCancelled {
            let rows = DeployRow.rows(ref)
            let open = rows.filter { ($0.state.map { !$0.ends } ?? false) && later[$0.key]?.state?.ends != true }
            if !open.isEmpty, let chat = place?.chat, let s = AppModel.shared.sessions.session(chat), let at = s.items.lastIndex(where: { $0.id == place?.item }) {
                let after = s.items[(at + 1)...].filter { $0.kind == .assistant }.map(\.text)
                for r in open { if let l = DeployRow.later(r, in: after), later[r.key] != l { later[r.key] = l } }
            }
            let asks = await hub.look(rows.map { later[$0.key] ?? $0 })
            guard asks || rows.contains(where: { (later[$0.key] ?? $0).state == .building }) else { return }
            try? await Task.sleep(for: .seconds(60))
        }
    }
}

/// The same places for state, time and cost in every row; one that no row has takes no room. In a narrow chat the state goes first
/// (the sign's color has it), then the time: the cost stays.
struct DeployColumns: Equatable {
    var state: CGFloat = 0, time: CGFloat = 0, cost: CGFloat = 0

    init(_ rows: [DeployRow], in width: CGFloat) {
        func wide(_ l: [String]) -> CGFloat {
            let f = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            return l.map { ($0 as NSString).size(withAttributes: [.font: f]).width.rounded(.up) }.max().map { $0 > 0 ? $0 + 1 : 0 } ?? 0
        }
        (state, time, cost) = (wide(rows.map(\.word)), wide(rows.map(\.time)), wide(rows.map(\.cost)))
        if width > 0, width < 460 { state = 0 }
        if width > 0, width < 340 { time = 0 }
    }
}

struct DeployLine: View {
    let row: DeployRow
    let columns: DeployColumns
    var who: DeployWho? = nil
    /// The name of who did it has room.
    var named = true
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            sign.frame(width: 14, height: 14).padding(.trailing, 10)
            Text(row.title).font(.system(size: 13)).foregroundStyle(Theme.text1).lineLimit(1).truncationMode(.tail).layoutPriority(1)
            if let n = row.pull, row.title != "Pull request #\(n)" {
                Text(verbatim: "#\(n)").font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.text3).fixedSize().padding(.leading, 7)
            }
            if let who { DeployWhoPill(who: who, named: named).frame(minWidth: named ? 96 : 21, maxWidth: named ? 190 : 21, alignment: .leading).padding(.leading, 9) }
            Spacer(minLength: 12)
            fact(row.word, columns.state, row.state == .failed || row.checks == .failed ? Theme.failed : Theme.text3, .leading)
            fact(row.time, columns.time, Theme.text3, .trailing)
            fact(row.cost, columns.cost, Theme.text1, .trailing)
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(hovering && row.link != nil ? Theme.hover : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { open() }
        .help(row.link == nil ? row.line : row.line + "\nClick to open it")
        .contextMenu {
            if let u = row.link {
                Button("Open") { Browsers.open(u) }
                Button("Copy Link") { copy(row.url) }
            }
            Button("Copy") { copy(row.line) }
        }
        .accessibilityElement(children: who == nil ? .ignore : .contain)
        .accessibilityLabel([row.title, row.word, row.time, row.cost].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(row.link == nil ? [] : .isLink)
        .accessibilityAction { open() }
    }

    @ViewBuilder private func fact(_ t: String, _ w: CGFloat, _ c: Color, _ side: Alignment) -> some View {
        if w > 0 { Text(t).font(.system(size: 12).monospacedDigit()).foregroundStyle(c).lineLimit(1).fixedSize().frame(width: w, alignment: side).padding(.leading, 16) }
    }

    @ViewBuilder private var sign: some View {
        if row.pull != nil {
            PRGlyph(merged: row.state == .merged).stroke(tint, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)).frame(width: 13, height: 13)
        } else if row.state == .building {
            ZStack {
                Circle().strokeBorder(Theme.text3, lineWidth: 1.2)
                Circle().trim(from: 0, to: 0.5).fill(Theme.text3).rotationEffect(.degrees(-90)).padding(3)
            }
        } else {
            Image(systemName: row.state == .failed ? "xmark.circle.fill" : row.state == .undone || row.state == .closed ? "arrow.uturn.backward.circle.fill" : "arrow.up.circle.fill")
                .font(.system(size: 13.5)).foregroundStyle(tint)
        }
    }

    private var tint: Color {
        if row.checks == .failed, row.state == .open || row.state == .draft { return Theme.failed }
        switch row.state {
        case .live?: return Theme.done
        case .failed?: return Theme.failed
        case .merged?: return PRInfo(number: 0, state: "MERGED", isDraft: false, url: "", title: "").color
        case .open?: return PRInfo(number: 0, state: "OPEN", isDraft: false, url: "", title: "").color
        case .closed? where row.pull != nil: return PRInfo(number: 0, state: "CLOSED", isDraft: false, url: "", title: "").color
        default: return Theme.text3
        }
    }

    private func open() { if let u = row.link { Browsers.open(u) } }
    private func copy(_ s: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) }
}
