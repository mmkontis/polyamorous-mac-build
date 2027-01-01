import AppKit
import SwiftUI

// Whether a project is in the cloud, at a glance (31 Dec 2026). Its main chat was sent there, and nothing said that three of the four chats
// at work still ran on this Mac: the project had no sign at all, and the word under the text box was Cloud in both cases.
//
// - Beside the project's name a small cloud with "1 of 4": of its chats at work, how many work there. Only "Cloud" when all of them do, or
//   when none works and the project's chats go there. Nothing for a project that has nothing to do with the cloud.
// - A click has the chats by name, in two parts: In the cloud, On this Mac. And Send All, Bring All Back.
// - Before the title of each chat at work a cloud or, in such a project, a laptop. One that stands still has none.

/// How a project's chats at work are divided.
struct ProjectCloud: Equatable {
    var there: [UUID] = []
    /// On this Mac, those on their way there or back too.
    var here: [UUID] = []
    /// Send All Chats to Cloud was picked on it.
    var all = false

    /// Nothing where there is nothing to say.
    var word: String? {
        if there.isEmpty && here.isEmpty { return all ? "Cloud" : nil }
        return here.isEmpty ? "Cloud" : "\(there.count) of \(there.count + here.count)"
    }
    var symbol: String { there.isEmpty ? "cloud" : "cloud.fill" }

    var help: String {
        func some(_ n: Int) -> String { n == 1 ? "1 chat works" : "\(n) chats work" }
        if there.isEmpty && here.isEmpty { return "Its chats run in the cloud from their next message" }
        if here.isEmpty { return some(there.count) + " in the cloud, none on this Mac" }
        if there.isEmpty { return some(here.count) + " on this Mac, none in the cloud yet" }
        return some(there.count) + " in the cloud, \(here.count) on this Mac. Click to see which"
    }
}

extension CloudHandoff {
    /// It works there now, not on its way back.
    func isThere(_ s: AgentSession) -> Bool {
        if AppModel.shared.accounts.account(s.accountId)?.host != nil { return Self.atWork(s) }
        return records[s.id].map { $0.recalled != true } ?? false
    }

    /// The project has something to do with the cloud: it was sent there, or a chat of it is there, on its way, or goes with its next message
    /// and works here until then. One that was sent there once and stands still says nothing about the others.
    func inPlay(_ w: Workspace) -> Bool {
        if nexts.contains(w.id) { return true }
        let model = AppModel.shared
        return Set(records.keys).union(leaving).union(asking).union(nexts).contains { id in
            guard let s = model.sessions.session(id), s.archivedAt == nil, model.project(of: s)?.id == w.id else { return false }
            return inCloud(s) || asking.contains(id) || Self.atWork(s)
        }
    }

    /// Side chats aren't counted: they have no row.
    func split(_ w: Workspace) -> ProjectCloud? {
        guard !w.isAssistant, inPlay(w) else { return nil }
        let list = ProjectRuns.running(in: w).filter { !$0.side && !$0.quiet && $0.archivedAt == nil }
        return ProjectCloud(there: list.filter(isThere).map(\.id), here: list.filter { !isThere($0) }.map(\.id), all: nexts.contains(w.id))
    }

    /// The sign before a chat's title in the list.
    func sign(_ s: AgentSession) -> CloudSign.At? {
        if let p = place(s) {
            switch p {
            case .cloud: return records[s.id] == nil ? .going : .there
            case .back: return .coming
            case .readying: return .going
            // Its turn has just begun and goes in a moment.
            case .next: return nil
            case .mac, .here: break
            }
        } else if works(s) { return .there }
        guard Self.atWork(s), !s.side, let w = AppModel.shared.project(of: s), !w.isAssistant, inPlay(w) else { return nil }
        return .here
    }

    /// A chat went or came back: the others at work in its project get their laptop, or lose it.
    func tellBeside(_ ids: Set<UUID>) {
        let model = AppModel.shared
        let projects = Set(ids.compactMap { model.sessions.session($0).flatMap { model.project(of: $0)?.id } })
        guard !projects.isEmpty else { return }
        for s in model.sessions.workingSessions where !ids.contains(s.id) {
            if let w = model.project(of: s)?.id, projects.contains(w) { s.objectWillChange.send() }
        }
    }

    /// Behind the pill: which chat works where, then what can be done with all of them.
    func whereMenu(_ w: Workspace) -> [MenuEntry] {
        guard let now = split(w) else { return menu(w) }
        func rows(_ ids: [UUID], _ symbol: String) -> [MenuEntry] {
            let list = ids.compactMap { AppModel.shared.sessions.session($0) }
            var out = list.prefix(ProjectRuns.most).map { s in
                MenuEntry.item(s.title.replacingOccurrences(of: "\n", with: " ").clipped(38), symbol) { AppModel.shared.selection = .session(s.id) }
            }
            if list.count > ProjectRuns.most { out.append(.item("\(list.count - ProjectRuns.most) more", "ellipsis", disabled: true) {}) }
            return out
        }
        var out: [MenuEntry] = []
        if !now.there.isEmpty { out.append(.section("In the cloud", rows(now.there, "cloud.fill"))) }
        if !now.here.isEmpty { out.append(.section("On this Mac", rows(now.here, "laptopcomputer"))) }
        if !out.isEmpty { out.append(.divider) }
        return out + menu(w)
    }
}

/// Before the title of a chat at work: where it works.
struct CloudSign: View {
    enum At: Equatable, CaseIterable { case there, going, coming, here }
    var at = At.there

    static func symbol(_ a: At) -> String {
        switch a {
        case .there: return "cloud.fill"
        case .going: return "icloud.and.arrow.up"
        case .coming: return "icloud.and.arrow.down"
        case .here: return "laptopcomputer"
        }
    }
    static func words(_ a: At) -> String {
        switch a {
        case .there: return "Works in the cloud"
        case .going: return "On its way to the cloud"
        case .coming: return "Coming back to this Mac"
        case .here: return "Works on this Mac"
        }
    }

    var body: some View {
        Image(systemName: Self.symbol(at)).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.text2).frame(width: 16)
            .help(Self.words(at)).accessibilityLabel(Self.words(at))
    }
}

/// Beside a project's name. `plain`: over its chats in the list of all projects, without a ground of its own.
struct ProjectCloudPill: View {
    let project: Workspace
    var plain = false
    @ObservedObject private var order = SidebarOrder.shared
    @State private var hovering = false

    var body: some View {
        if let now = CloudHandoff.shared.split(project), let word = now.word {
            Button { FloatingMenu.shared.showAtPointer(CloudHandoff.shared.whereMenu(project)) } label: {
                // The project's name comes first: with little room only the cloud stands there.
                ViewThatFits(in: .horizontal) { face(now.symbol, word); face(now.symbol, nil) }
                    .foregroundStyle(hovering ? Theme.text1 : Theme.text2)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(now.help).accessibilityLabel(now.help)
        }
    }

    private func face(_ symbol: String, _ word: String?) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 9.5, weight: .medium))
            if let word { Text(word).font(.system(size: 11, weight: .medium).monospacedDigit()) }
        }
        .fixedSize()
        .padding(.horizontal, plain ? 2 : 7).frame(height: plain ? 18 : 20)
        .background { if !plain { Capsule().fill(Theme.hover) } }
    }
}

@MainActor
enum ProjectCloudTests {
    /// `one` and `two` are quiet chats of `w`, `other` is one of another project; nothing is sent anywhere.
    static func unitChecks(_ check: (String, Bool, String) -> Void, _ w: Workspace, _ one: AgentSession, _ two: AgentSession, _ other: AgentSession) {
        let cloud = CloudHandoff.shared
        func run(_ s: AgentSession, recalled: Bool? = nil) { cloud.putForTests(s.id, CloudHandoff.Record(session: s.id, sid: "s", machine: "m", epoch: 1, cwd: s.cwd, transcript: "/tmp/none.jsonl", git: nil, started: Date(), recalled: recalled)) }
        func titles(_ e: MenuEntry?) -> [String] { if case .section(_, let l)? = e { return l.compactMap { if case .item(let t, _, _, _, _) = $0 { return t } else { return nil } } }; return [] }
        defer {
            for s in [one, two] { cloud.putForTests(s.id, nil); cloud.mark(s.id, false); cloud.stay(s.id, false); s.state = .idle; s.background = 0 }
            other.state = .idle; cloud.mark(w.id, false); cloud.here = []; cloud.hereOnce = []; cloud.asking = []
        }
        (one.state, two.state, other.state) = (.running, .running, .running)
        check("project cloud: one that has nothing to do with it says nothing", cloud.split(w) == nil && cloud.sign(one) == nil, "")
        run(one)
        let half = cloud.split(w)
        check("project cloud: it says how many of its chats at work are there", half?.word == "1 of 2" && half?.symbol == "cloud.fill" && half?.there == [one.id] && half?.here == [two.id], "\(half?.word ?? "-")")
        check("project cloud: each at work has its sign, and none in another project", cloud.sign(one) == .there && cloud.sign(two) == .here && cloud.sign(other) == nil, "")
        let menu = cloud.whereMenu(w)
        check("project cloud: a click has them by name, and both ways for all", titles(menu.first) == [one.title] && titles(menu[safe: 1]) == [two.title]
              && menu.contains { $0.id == "i:Send All Chats to Cloud" } && menu.contains { $0.id == "i:Bring All Back to This Mac" }, "\(menu.map(\.id))")
        run(two)
        check("project cloud: all of them there is one word", cloud.split(w)?.word == "Cloud" && cloud.split(w)?.here.isEmpty == true, "")
        run(two, recalled: true)
        check("project cloud: one on its way back isn't there any more", cloud.split(w)?.word == "1 of 2" && cloud.sign(two) == .coming, "")
        for s in [one, two] { cloud.putForTests(s.id, nil) }
        cloud.asking = [one.id]
        check("project cloud: one on its way there isn't there yet", cloud.split(w)?.word == "0 of 2" && cloud.split(w)?.symbol == "cloud" && cloud.sign(one) == .going, "")
        cloud.asking = []

        // Back for one turn: that one is on this Mac, whatever is set.
        cloud.mark(one.id, true)
        check("cloud here: a turn that is about to go has no sign yet", cloud.place(one) == .next && cloud.sign(one) == nil, "")
        cloud.hereOnce.insert(one.id)
        cloud.turnBegan(one)
        check("cloud here: what came back in the middle says that it works on this Mac", cloud.place(one) == .here && cloud.sign(one) == .here && CloudPlace.word(.here) == "This Mac, then cloud", "\(cloud.place(one).map { "\($0)" } ?? "-")")
        cloud.turnEnded(one)
        one.state = .idle
        check("cloud here: and its next message goes there", cloud.place(one) == .next && cloud.here.isEmpty, "")
        two.state = .idle
        check("project cloud: a chat that was sent once and stands still says nothing about its project", cloud.split(w) == nil, "")
        cloud.mark(w.id, true)
        check("project cloud: a project that was sent says so, also with nothing at work", cloud.split(w)?.word == "Cloud" && cloud.split(w)?.symbol == "cloud" && cloud.sign(two) == nil, "")
        check("project cloud: every sign is there", CloudSign.At.allCases.allSatisfy { NSImage(systemSymbolName: CloudSign.symbol($0), accessibilityDescription: nil) != nil }, "")
    }
}
