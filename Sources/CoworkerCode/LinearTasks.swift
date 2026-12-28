import SwiftUI
import AppKit

// Linear in Coworker Code, through the Humanlike MCP (humanlike.co holds the Linear sign-in, Settings › Integrations):
//   - each workspace is linked to a Linear project (matched by name, changeable), the Assistant to your own tasks
//     with no project;
//   - the side panel's Tasks tab lists the open issues of the open chat's project as Now, Next and Later: one field
//     finds and adds, a click on a task opens it in place, a click on its circle marks it done (Undo for five
//     seconds), Start opens a chat that works on it and moves it to In Progress;
//   - bug reports go to the linked project.
// Answers are cached (linear.json) so the tab opens at once and refreshes behind.

struct LinearProject: Codable, Hashable, Identifiable {
    var id: String              // P-THE-3
    var name: String
    var url: String?
    var team: String?           // the team's key, for new issues
    var status: String?         // backlog, planned, started, paused, completed, canceled
}

struct LinearIssue: Codable, Hashable, Identifiable {
    var id: String              // THE-84
    var title: String
    var status: String
    var statusType: String      // triage, backlog, unstarted, started, completed, canceled
    var priority: Int           // 0 none, 1 urgent, 2 high, 3 medium, 4 low
    var url: String?
    var project: String?
    var parentId: String? = nil      // a sub-task's parent (THE-12)
    var labels: [String] = []
    var assignee: String? = nil
    var order = 0                    // as Linear sent it: most recently updated first

    var open: Bool { !["completed", "canceled", "duplicate"].contains(statusType) }
    /// Typed a moment ago, and Linear hasn't given it a number yet.
    static let unwritten = "new:"
    var written: Bool { !id.hasPrefix(Self.unwritten) }
    /// In progress first, then by priority (urgent first, none last).
    var rank: Int { (statusType == "started" ? 0 : 10) + (priority == 0 ? 5 : priority) }
}

@MainActor
final class LinearHub: ObservableObject {
    static let shared = LinearHub()
    static let personal = "personal"        // the Assistant's scope: your issues in no project
    /// Where Linear is connected to Humanlike.
    static let signIn = URL(string: "https://humanlike.co/app/settings?tab=integrations")!
    /// The task the Tasks tab opens with: a click on it in the panel's home.
    var toOpen: String?

    @Published private(set) var workspaceName: String?
    @Published private(set) var connected: Bool?
    @Published private(set) var projects: [LinearProject] = []
    @Published private(set) var teams: [String] = []          // team keys
    @Published private(set) var issues: [String: [LinearIssue]] = [:]
    @Published private(set) var loading: Set<String> = []
    @Published var error: String?

    private struct Cache: Codable {
        var workspaceName: String?
        var projects: [LinearProject]
        var teams: [String]
        var issues: [String: [LinearIssue]]
    }
    private let file = Paths.support.appendingPathComponent("linear.json")
    private var lastLoad: [String: Date] = [:]

    init() {
        if let d = try? Data(contentsOf: file), let c = try? JSONDecoder().decode(Cache.self, from: d) {
            workspaceName = c.workspaceName; projects = c.projects; teams = c.teams; issues = c.issues
            if c.workspaceName != nil { connected = true }
        }
        if Lifecycle.isPrimary {
            // Checked off just before the app went away: Linear is told now.
            untold = Self.savedUntold
            if !untold.isEmpty { Task { await tellUntold() } }
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.quitting() }
            }
        }
    }

    /// At launch: what was checked off and not told to Linear is told now, whether a list of tasks is shown or not.
    static func tellAtLaunch() { if Lifecycle.isPrimary, !savedUntold.isEmpty { _ = shared } }

    /// Made-up tasks for the pictures (LookShots): nothing is read from Linear or written there.
    func demo(projects p: [LinearProject], issues i: [String: [LinearIssue]], connected c: Bool = true) { (workspaceName, connected, projects, teams, issues) = ("Harbor", c, p, ["HAR"], i) }
    /// Answers in Linear's place, for the pictures and the checks.
    var stand: ((_ tool: String, _ args: JSON) throws -> JSON)?

    private func save() {
        guard !LookShots.offline else { return }
        // Not the ones Linear is still writing down: kept, they came back beside the real one at the next launch.
        let c = Cache(workspaceName: workspaceName, projects: projects, teams: teams, issues: Self.settled(issues))
        if let d = try? JSONEncoder().encode(c) { try? d.write(to: file, options: .atomic) }
    }

    nonisolated static func settled(_ all: [String: [LinearIssue]]) -> [String: [LinearIssue]] { all.mapValues { $0.filter(\.written) } }

    /// Issues by identifier, from any list already read or fetched one by one (the Linear widget in answers).
    @Published private(set) var byId: [String: LinearIssue] = [:]

    func issue(_ id: String) -> LinearIssue? {
        byId[id] ?? issues.values.lazy.flatMap { $0 }.first { $0.id == id }
    }

    /// Reads the issues not known yet (up to 25 at a time), as get_issue answers them.
    func fetch(_ ids: [String]) async {
        let missing = ids.filter { issue($0) == nil && !loading.contains("issue:" + $0) }.prefix(25)
        guard !missing.isEmpty else { return }
        for id in missing { loading.insert("issue:" + id) }
        await withTaskGroup(of: (String, LinearIssue?).self) { g in
            for id in missing {
                g.addTask { @MainActor in
                    let d = try? await self.linear("get_issue", ["id": id])
                    return (id, d.flatMap { Self.parseIssue($0.d("issue") ?? $0, project: nil) })
                }
            }
            for await (id, i) in g {
                loading.remove("issue:" + id)
                if let i { byId[id] = i }
            }
        }
    }

    /// Marks an issue done or started wherever it shows (a list, or the widget).
    func set(_ id: String, state: String) async {
        if var i = issue(id) {
            i.statusType = state; i.status = state == "completed" ? "Done" : state == "started" ? "In Progress" : state
            byId[id] = i
        }
        for (k, list) in issues {
            if state == "completed" { issues[k] = list.filter { $0.id != id } }
        }
        save()
        do { _ = try await linear("save_issue", ["id": id, "state": state]) } catch { self.error = error.localizedDescription }
    }

    private func linear(_ tool: String, _ args: JSON) async throws -> JSON {
        if let stand { return try stand(tool, args) }
        if LookShots.offline { return ["issue": ["id": "HAR-90", "title": args["title"] ?? "", "status": "Todo", "statusType": "unstarted"]] }
        let r = try await HumanlikeMCP.shared.call("linear_call_tool", ["tool": tool, "arguments": args])
        if r["success"] as? Bool == false { throw HumanlikeMCP.Failure(message: (r.s("error") ?? "Linear failed").clipped(240)) }
        return r.d("data") ?? r
    }

    /// Whether Linear is connected in Humanlike, and its projects and teams.
    func connect(force: Bool = false) async {
        guard !LookShots.offline else { return }
        if !force, connected == true, !projects.isEmpty, Date().timeIntervalSince(lastLoad["meta"] ?? .distantPast) < 600 { return }
        lastLoad["meta"] = Date()
        do {
            let w = try await HumanlikeMCP.shared.call("linear_list_workspaces")
            let list = (w.a("data") as? [JSON]) ?? []
            guard let first = list.first(where: { $0.b("needs_reauth") != true }) else {
                connected = false
                workspaceName = nil
                error = list.isEmpty ? nil : "Linear needs a new sign-in in Humanlike."
                return
            }
            workspaceName = first.s("workspace_name")
            let was = connected
            connected = true
            // Reports kept while Linear wasn't reachable go now.
            if was != true, !BugInbox.shared.unsent.isEmpty { Task { _ = await BugInbox.shared.sendUnsent() } }
            let t = try await linear("list_teams", ["limit": 50])
            teams = ((t.a("teams") as? [JSON]) ?? []).compactMap { $0.s("key") }
            let p = try await linear("list_projects", ["limit": 50, "fields": ["name", "status", "url", "teams"]])
            projects = ((p.a("projects") as? [JSON]) ?? []).compactMap { j in
                guard let id = j.s("id"), let name = j.s("name") else { return nil }
                return LinearProject(id: id, name: name, url: j.s("url"), team: (j.a("teams") as? [JSON])?.first?.s("key"),
                                     status: j.d("status")?.s("type"))
            }
            error = nil
            save()
        } catch {
            if connected == nil { connected = false }
            self.error = error.localizedDescription
        }
    }

    var liveProjects: [LinearProject] { projects.filter { !["completed", "canceled"].contains($0.status ?? "") } }

    /// The project a workspace is linked to: its saved link, else the project with the same name, else (the
    /// Assistant) your own tasks.
    func scope(for w: Workspace?) -> String? {
        guard let w else { return nil }
        if let l = w.linearProject { return l }
        if w.isAssistant { return Self.personal }
        return Self.match(w, in: liveProjects)?.id
    }

    nonisolated static func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    nonisolated static func match(_ w: Workspace, in projects: [LinearProject]) -> LinearProject? {
        let names = [norm(w.name), norm((w.path as NSString).lastPathComponent)]
        return projects.first { names.contains(norm($0.name)) }
    }

    func title(of scope: String?) -> String {
        guard let scope else { return "Link a project" }
        if scope == Self.personal { return "My tasks" }
        return projects.first { $0.id == scope }?.name ?? scope
    }

    static func parseIssue(_ j: JSON, project: String?) -> LinearIssue? {
        guard let id = j.s("id"), let title = j.s("title") else { return nil }
        let prio = (j["priority"] as? Int) ?? (j.d("priority")?["value"] as? Int) ?? 0
        let proj = j.s("project") ?? j.d("project")?.s("name")
        let labels = ((j["labels"] as? [Any]) ?? []).compactMap { ($0 as? String) ?? ($0 as? JSON)?.s("name") }
        let assignee = j.s("assignee") ?? j.d("assignee")?.s("name")
        return LinearIssue(id: id, title: title, status: j.s("status") ?? "", statusType: j.s("statusType") ?? "",
                           priority: prio, url: j.s("url"), project: proj ?? project,
                           parentId: j.s("parentId"), labels: labels, assignee: assignee)
    }

    func refresh(_ scope: String, force: Bool = false) async {
        guard !loading.contains(scope), !LookShots.offline else { return }
        if !force, Date().timeIntervalSince(lastLoad[scope] ?? .distantPast) < 60 { return }
        loading.insert(scope)
        defer { loading.remove(scope) }
        lastLoad[scope] = Date()
        var args: JSON = ["limit": 100, "orderBy": "updatedAt", "includeArchived": false,
                          "fields": ["id", "title", "status", "statusType", "priority", "url", "project", "parentId", "labels", "assignee"]]
        if scope == Self.personal { args["assignee"] = "me" } else { args["project"] = scope }
        do {
            // Every page (up to 500 issues): open ones can sit behind many recently closed ones.
            var raw: [JSON] = []
            for _ in 0..<5 {
                let d = try await linear("list_issues", args)
                raw += (d.a("issues") as? [JSON]) ?? []
                guard d["hasNextPage"] as? Bool == true, let c = d.s("cursor") else { break }
                args["cursor"] = c
            }
            var list = raw.compactMap { Self.parseIssue($0, project: nil) }
            for k in list.indices { list[k].order = k }
            if scope == Self.personal { list = list.filter { $0.project == nil } }
            issues[scope] = list.filter(\.open).sorted { $0.rank < $1.rank }
            error = nil
            if force { texts = [:] }
            save()
            await tellUntold()
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: a task's text

    /// The texts of tasks opened in place, read once each (again after Refresh).
    @Published private(set) var texts: [String: String] = [:]

    func readText(_ id: String) async {
        guard texts[id] == nil, !loading.contains("text:" + id) else { return }
        loading.insert("text:" + id)
        defer { loading.remove("text:" + id) }
        guard let d = try? await linear("get_issue", ["id": id]) else { return }
        texts[id] = (d.d("issue") ?? d).s("description") ?? ""
    }

    // MARK: checked off

    /// A task checked off: struck, out of the lists after a second, and told to Linear once Undo has gone.
    struct Closing: Codable, Equatable, Identifiable {
        var issue: LinearIssue
        var scope: String
        var gone = false
        var tries = 0
        var id: String { issue.id }
    }
    /// The ones Undo can still bring back, and the ones Linear has not confirmed yet.
    @Published private(set) var closing: [Closing] = []
    private(set) var untold: [Closing] = []
    /// How long Undo stays, and how long a struck task does.
    static let undoFor = 5.0, struckFor = 1.0
    private var tellWork: DispatchWorkItem?
    /// Task lists on screen: with none left nobody can press Undo, so Linear is told at once.
    private var lists = 0
    private var telling = 0

    /// A scope's tasks without the ones checked off.
    func tasks(_ scope: String) -> [LinearIssue] {
        let gone = Set(closing.filter(\.gone).map(\.id) + untold.map(\.id))
        return (issues[scope] ?? []).filter { !gone.contains($0.id) }
    }

    func finish(_ i: LinearIssue, scope: String) {
        guard !closing.contains(where: { $0.id == i.id }) else { return }
        closing.append(Closing(issue: i, scope: scope))
        keepUntold()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.struckFor) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let k = self.closing.firstIndex(where: { $0.id == i.id }) else { return }
                withAnimation(.snappy(duration: 0.2)) { self.closing[k].gone = true }
            }
        }
        // Another one checked off starts the five seconds again for all of them: Undo brings back what the line names.
        tellWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.tell() } }
        tellWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.undoFor, execute: w)
    }

    func undoFinish() {
        tellWork?.cancel()
        withAnimation(.snappy(duration: 0.2)) { closing = [] }
        keepUntold()
    }

    /// No more Undo: the tasks are done, here at once and in Linear behind.
    func tell() {
        tellWork?.cancel()
        guard !closing.isEmpty else { return }
        untold += closing.map { var c = $0; c.gone = true; return c }
        withAnimation(.snappy(duration: 0.2)) { closing = [] }
        keepUntold()
        Task { await tellUntold() }
    }

    /// A list of tasks came on screen or left it. Going from the panel's home to the tab, one comes as the other goes.
    func listShown(_ on: Bool) {
        lists += on ? 1 : -1
        guard !on else { return }
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { if let self, self.lists <= 0 { self.tell() } } }
    }

    /// Marks them done in Linear. What it can't be told now (no network, the app quitting) is told with the next refresh
    /// or launch, three times at most: then the task shows again, as it is open there.
    func tellUntold() async {
        guard telling == 0 else { return }
        telling += 1
        defer { telling -= 1 }
        while let c = untold.first(where: { $0.tries < 3 && !told.contains($0.id) }) {
            told.insert(c.id)
            do {
                _ = try await linear("save_issue", ["id": c.id, "state": "completed"])
                issues[c.scope]?.removeAll { $0.id == c.id }
                untold.removeAll { $0.id == c.id }
                save()
            } catch {
                self.error = "Linear wasn't told that \(c.id) is done: " + error.localizedDescription
                if let k = untold.firstIndex(where: { $0.id == c.id }) { untold[k].tries += 1 }
            }
            keepUntold()
        }
        told = []
        untold.removeAll { $0.tries >= 3 }
        keepUntold()
    }
    /// The ones tried in the round going on.
    private var told: Set<String> = []

    /// The app is quitting: Linear hears of what was just checked off before it does. The message only has to reach the
    /// Humanlike server, which ends once it has passed it on; two seconds at most.
    private func quitting() {
        tell()
        let end = Date().addingTimeInterval(2)
        while telling > 0 || untold.contains(where: { $0.tries == 0 }), Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
    }

    private static let untoldKey = "tasksDoneUntold"
    private static var savedUntold: [Closing] {
        UserDefaults.standard.data(forKey: untoldKey).flatMap { try? JSONDecoder().decode([Closing].self, from: $0) } ?? []
    }
    /// Kept across a quit or a crash, those Undo could still bring back too: they were checked off.
    private func keepUntold() {
        guard Lifecycle.isPrimary else { return }
        let all = untold + closing
        UserDefaults.standard.set(all.isEmpty ? nil : try? JSONEncoder().encode(all), forKey: Self.untoldKey)
    }

    // MARK: writing

    func team(for scope: String) -> String? {
        projects.first { $0.id == scope }?.team ?? teams.first
    }

    /// A task typed in the Tasks tab: in the list at once, under Next, while Linear writes it down.
    func addTask(_ title: String, scope: String, parent: String? = nil) async throws {
        let stand = LinearIssue(id: LinearIssue.unwritten + UUID().uuidString, title: title, status: "Todo", statusType: "unstarted", priority: 0, parentId: parent, order: -1)
        withAnimation(.snappy(duration: 0.15)) { issues[scope, default: []].insert(stand, at: 0) }
        defer { issues[scope]?.removeAll { $0.id == stand.id } }
        try await add(title, scope: scope, parent: parent, state: "unstarted")
    }

    /// A new issue in the scope, assigned to you.
    @discardableResult
    func add(_ title: String, scope: String, description: String? = nil, labels: [String] = [], parent: String? = nil, state: String? = nil) async throws -> LinearIssue {
        guard let team = team(for: scope) else { throw HumanlikeMCP.Failure(message: "No Linear team to put it in.") }
        var args: JSON = ["team": team, "title": title, "assignee": "me"]
        if let parent { args["parentId"] = parent }
        if let state { args["state"] = state }
        if scope != Self.personal { args["project"] = scope }
        if let description { args["description"] = description }
        if !labels.isEmpty { args["labels"] = labels }
        let d: JSON
        do { d = try await linear("save_issue", args) }
        catch let e where !labels.isEmpty && e.localizedDescription.localizedCaseInsensitiveContains("label") {
            // A label the team doesn't have: file it without.
            args["labels"] = nil
            d = try await linear("save_issue", args)
        }
        let j = d.d("issue") ?? d
        var issue = Self.parseIssue(j, project: nil)
            ?? LinearIssue(id: j.s("identifier") ?? j.s("id") ?? "new", title: title, status: "Backlog", statusType: "backlog",
                           priority: 0, url: j.s("url"), project: nil)
        if issue.parentId == nil { issue.parentId = parent }
        if issue.statusType.isEmpty { (issue.status, issue.statusType) = state == nil ? ("Backlog", "backlog") : ("Todo", "unstarted") }
        issue.order = -1
        issues[scope, default: []].removeAll { $0.id == issue.id }
        issues[scope, default: []].insert(issue, at: 0)
        save()
        return issue
    }

    /// A new project in the first team; returns its id (P-THE-8) once Linear has made it.
    func createProject(_ name: String) async throws -> String {
        var args: JSON = ["name": name]
        if let t = teams.first { args["setTeams"] = [t] }
        let d = try await linear("save_project", args)
        let j = d.d("project") ?? d
        guard let id = j.s("id") ?? j.s("identifier") else { throw HumanlikeMCP.Failure(message: "Linear didn't return the new project.") }
        projects.append(LinearProject(id: id, name: name, url: j.s("url"), team: teams.first, status: "backlog"))
        save()
        return id
    }

    func setState(_ issue: LinearIssue, _ state: String, scope: String) async {
        if state == "completed" { issues[scope]?.removeAll { $0.id == issue.id } }
        else if let i = issues[scope]?.firstIndex(where: { $0.id == issue.id }) {
            issues[scope]?[i].statusType = state; issues[scope]?[i].status = state == "started" ? "In Progress" : state
            issues[scope]?.sort { $0.rank < $1.rank }
        }
        save()
        do { _ = try await linear("save_issue", ["id": issue.id, "state": state]) }
        catch { self.error = error.localizedDescription; await refresh(scope, force: true) }
    }
}

// MARK: - The Tasks tab

/// How the tasks list is shown: grouped, sorted and filtered; saved views keep a combination under a name.
struct TaskView: Codable, Equatable {
    enum Group: String, Codable, CaseIterable { case focus = "Now, Next, Later", status = "Status", priority = "Priority", label = "Label", none = "None" }
    enum Sort: String, Codable, CaseIterable { case priority = "Priority", updated = "Last updated", title = "Title" }
    enum Show: String, Codable, CaseIterable { case all = "Everyone's", mine = "Mine", urgent = "Urgent and high" }
    var name = ""
    var group: Group = .focus
    var sort: Sort = .priority
    var show: Show = .all
    var subtasks = true          // sub-tasks under their parent

    static var saved: [TaskView] {
        get { (UserDefaults.standard.data(forKey: "taskViews")).flatMap { try? JSONDecoder().decode([TaskView].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "taskViews") }
    }
    static var current: TaskView {
        get {
            let v = (UserDefaults.standard.data(forKey: "taskView")).flatMap { try? JSONDecoder().decode(TaskView.self, from: $0) } ?? TaskView()
            return UserDefaults.standard.bool(forKey: "taskViewFocus") ? v : v.brought()
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "taskView")
            UserDefaults.standard.set(true, forKey: "taskViewFocus")
        }
    }

    /// A view kept from before 24 Dec 2026, when the list stood in groups by status unless you chose otherwise.
    func brought() -> TaskView {
        var v = self
        if group == .status, name.isEmpty { v.group = .focus }
        return v
    }

    /// The issues in their groups, each with its sub-tasks. Now is what is in progress, Next what is to do, Later the
    /// backlog and the rest.
    func groups(_ all: [LinearIssue], query: String = "") -> [TaskGroup] {
        var list = all
        switch show {
        case .all: break
        case .mine: list = list.filter { $0.assignee == nil || ($0.assignee ?? "").lowercased().contains("minas") }
        case .urgent: list = list.filter { $0.priority == 1 || $0.priority == 2 }
        }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty { list = list.filter { $0.title.lowercased().contains(q) || $0.id.lowercased().contains(q) || $0.labels.contains { $0.lowercased().contains(q) } } }
        func sorted(_ l: [LinearIssue]) -> [LinearIssue] {
            switch sort {
            case .priority: return l.sorted { ($0.rank, $0.order) < ($1.rank, $1.order) }
            case .updated: return l.sorted { $0.order < $1.order }
            case .title: return l.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            }
        }
        // Sub-tasks go under their parent when the parent is in the list; one in progress under a parent that isn't
        // stands on its own, or Now would not show it.
        let byId = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func under(_ i: LinearIssue) -> String? {
            guard subtasks, let p = i.parentId, let parent = byId[p] else { return nil }
            return group == .focus && i.statusType == "started" && parent.statusType != "started" ? nil : p
        }
        let tops = list.filter { under($0) == nil }
        let kids = Dictionary(grouping: list.filter { under($0) != nil }, by: { under($0)! })
        func withKids(_ l: [LinearIssue]) -> [TaskNode] { sorted(l).map { TaskNode(issue: $0, kids: sorted(kids[$0.id] ?? [])) } }
        switch group {
        case .focus:
            let now = tops.filter { $0.statusType == "started" }, next = tops.filter { $0.statusType == "unstarted" }
            let later = tops.filter { !["started", "unstarted"].contains($0.statusType) }
            return [TaskGroup(title: "Now", tasks: withKids(now)), TaskGroup(title: "Next", tasks: withKids(next)),
                    TaskGroup(title: "Later", tasks: withKids(later), folded: true)].filter { !$0.tasks.isEmpty }
        case .none: return tops.isEmpty ? [] : [TaskGroup(title: "", tasks: withKids(tops))]
        case .status:
            let order = ["started": 0, "unstarted": 1, "triage": 2, "backlog": 3]
            let g = Dictionary(grouping: tops, by: { $0.statusType })
            return g.keys.sorted { (order[$0] ?? 9) < (order[$1] ?? 9) }.map { k in
                TaskGroup(title: g[k]?.first?.status.isEmpty == false ? g[k]!.first!.status : k.capitalized, tasks: withKids(g[k] ?? []))
            }
        case .priority:
            let names = [1: "Urgent", 2: "High", 3: "Medium", 4: "Low", 0: "No priority"]
            let g = Dictionary(grouping: tops, by: { $0.priority })
            return g.keys.sorted { ($0 == 0 ? 9 : $0) < ($1 == 0 ? 9 : $1) }.map { TaskGroup(title: names[$0] ?? "", tasks: withKids(g[$0] ?? [])) }
        case .label:
            let g = Dictionary(grouping: tops, by: { $0.labels.first ?? "No label" })
            return g.keys.sorted { $0 == "No label" ? false : $1 == "No label" ? true : $0 < $1 }.map { TaskGroup(title: $0, tasks: withKids(g[$0] ?? [])) }
        }
    }
}

/// The Tasks tab: a field that finds and adds, then Now, Next and Later.
struct DockTasks: View {
    let workspace: Workspace?
    @EnvironmentObject var workspaces: WorkspaceStore
    @ObservedObject private var hub = LinearHub.shared
    /// A chat that starts or stops working: the spinner on its task.
    @ObservedObject private var order = SidebarOrder.shared
    @State private var text = WindowShots.typed
    @FocusState private var typing: Bool
    @State private var view = TaskView.current
    @AppStorage("tasksLaterOpen") private var laterOpen = false
    /// The task open in place, and the ones whose sub-tasks show.
    @State private var opened: String?
    @State private var unfolded: Set<String> = WindowShots.unfolded

    var body: some View {
        let scope = hub.scope(for: workspace)
        VStack(spacing: 0) {
            if hub.connected == false {
                notConnected
            } else if let scope {
                field(scope)
                list(scope)
                TaskUndo()
            } else {
                TaskBlank(line: "No Linear project for \(workspace.map { $0.isAssistant ? "the Assistant" : $0.name } ?? "this folder") yet.") {
                    projects(nil) { InkLabel(title: "Link a project") }
                }
            }
        }
        .task(id: scope) {
            await hub.connect()
            if let s = hub.scope(for: workspace) { await hub.refresh(s) }
        }
        .onAppear { if let id = hub.toOpen { opened = id; hub.toOpen = nil } }
    }

    // MARK: the field

    /// Typing finds, Return adds what was typed. The menu at its end has the rest.
    func field(_ scope: String) -> some View {
        HStack(spacing: 4) {
            TextField("Add or find a task", text: $text, prompt: Text(""))
                .textFieldStyle(.plain).font(.system(size: 13)).hint("Add or find a task", text.isEmpty)
                .focused($typing)
                .onSubmit { add(scope) }
                .onExitCommand { if text.isEmpty { typing = false } else { text = "" } }
            if !text.trimmed.isEmpty { QuietWord(title: "Add ↩", size: 12, help: "Add it to Linear (Return)") { add(scope) } }
            if hub.loading.contains(scope) { ProgressView().controlSize(.mini).padding(.horizontal, 3) }
            TaskMenu(scope: scope, workspace: workspace, view: $view, projects: projectItems(scope))
        }
        .padding(.leading, PanelInset.inner).padding(.trailing, 4).frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.soft))
        .padding(.horizontal, PanelInset.edge)
    }

    func add(_ scope: String) {
        let t = text.trimmed
        guard !t.isEmpty else { return }
        text = ""
        typing = true
        Task {
            // What Linear didn't take is back in the field.
            do { try await hub.addTask(t, scope: scope) } catch { hub.error = error.localizedDescription; if text.isEmpty { text = t } }
        }
    }

    // MARK: the list

    @ViewBuilder func list(_ scope: String) -> some View {
        let groups = view.groups(hub.tasks(scope), query: text)
        let chats = TaskChats.byIssue(AppModel.shared.sessions.sessions)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if groups.isEmpty, !hub.loading.contains(scope) || !text.isEmpty {
                    Text(text.trimmed.isEmpty ? "No open tasks." : "Nothing like it. Return adds it.")
                        .font(.system(size: 13)).foregroundStyle(Theme.text3).padding(.horizontal, PanelInset.inner).padding(.top, 14)
                }
                ForEach(groups) { g in
                    // Later is one line until it is opened; while you look for something nothing is folded.
                    let shut = g.folded && !laterOpen && text.trimmed.isEmpty
                    TaskHead(title: g.title, count: g.folded ? g.tasks.count : nil, open: g.folded && text.trimmed.isEmpty ? !shut : nil) {
                        withAnimation(.snappy(duration: 0.18)) { laterOpen.toggle() }
                    }
                    if !shut {
                        ForEach(g.tasks) { n in
                            row(n.issue, scope, kids: n.kids, chat: chats[n.id])
                            if unfolded.contains(n.id) || (opened == n.id && !n.kids.isEmpty) {
                                ForEach(n.kids) { k in row(k, scope, chat: chats[k.id], depth: 1) }
                            }
                        }
                    }
                }
                if let e = hub.error {
                    Text(e).font(.system(size: 12)).foregroundStyle(Theme.needsYou).padding(.horizontal, PanelInset.inner).padding(.top, 14).textSelection(.enabled)
                }
            }
            .padding(.horizontal, PanelInset.edge).padding(.top, 4).padding(.bottom, 16)
        }
        // Rows go out of sight under the field, not at a line.
        .overlay(alignment: .top) { TaskFade() }
    }

    func row(_ i: LinearIssue, _ scope: String, kids: [LinearIssue] = [], chat: AgentSession?, depth: Int = 0) -> some View {
        TaskRow(issue: i, kids: kids.count, unfolded: unfolded.contains(i.id), depth: depth,
                mark: TaskRow.mark(i, hub: hub, chat: chat, plain: view.group == .focus), chat: chat?.id,
                open: opened == i.id, text: opened == i.id ? hub.texts[i.id] : nil,
                actions: TaskActions(issue: i, scope: scope, workspace: workspace, chat: chat?.id,
                                     toggle: { toggle(i.id) },
                                     fold: { withAnimation(.snappy(duration: 0.18)) { if unfolded.remove(i.id) == nil { unfolded.insert(i.id) } } }))
            .equatable()
            .id(i.id)
    }

    func toggle(_ id: String) {
        withAnimation(.snappy(duration: 0.18)) { opened = opened == id ? nil : id }
    }

    // MARK: nothing to show yet

    /// Its sign-in is made on humanlike.co; back in the app it looks again by itself.
    @ViewBuilder var notConnected: some View {
        let signIn = hub.error == nil || hub.error?.contains("sign-in") == true
        TaskBlank(line: signIn ? "Linear isn't connected to Humanlike." : hub.error ?? "") {
            if signIn { InkButton(title: "Connect", help: "Opens Settings › Integrations on humanlike.co") { Browsers.open(LinearHub.signIn) } }
            else { InkButton(title: "Try again") { Task { await hub.connect(force: true) } } }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await hub.connect(force: true) } }
    }

    /// The Linear projects to link this workspace to, under any label.
    func projects<L: View>(_ scope: String?, @ViewBuilder label: () -> L) -> some View {
        Menu { projectItems(scope) } label: { label() }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    @ViewBuilder func projectItems(_ scope: String?) -> some View {
        if let w = workspace, !w.isAssistant {
            ForEach(hub.liveProjects) { p in
                Button((scope == p.id ? "✓ " : "") + p.name) { link(w, p.id) }
            }
            Divider()
            Button("New Linear Project…") { newProject(for: w) }
        }
        if let w = workspace {
            Button((scope == LinearHub.personal ? "✓ " : "") + "My Tasks (No Project)") { link(w, LinearHub.personal) }
        }
    }

    /// A new Linear project (named after the workspace by default), linked to this workspace.
    func newProject(for w: Workspace) {
        let a = NSAlert()
        a.messageText = "New Linear project"
        a.informativeText = "It's made in \(hub.workspaceName ?? "your Linear workspace") and linked to \(w.name)."
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24)); f.stringValue = w.name
        a.accessoryView = f
        a.addButton(withTitle: "Create"); a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn, !f.stringValue.trimmed.isEmpty else { return }
        let name = f.stringValue.trimmed
        Task {
            do {
                let id = try await hub.createProject(name)
                link(w, id)
            } catch { hub.error = error.localizedDescription }
        }
    }

    func link(_ w: Workspace, _ scope: String) {
        workspaces.update(w.id) { $0.linearProject = scope }
        Task { await hub.refresh(scope, force: true) }
    }
}

/// Now and Next on the panel's home: up to four tasks, and the way to all of them.
struct HomeTasks: View {
    let scope: String
    let workspace: Workspace?
    @ObservedObject private var hub = LinearHub.shared
    @ObservedObject private var order = SidebarOrder.shared

    var body: some View {
        var view = TaskView.current
        let _ = view.group = .focus
        let all = view.groups(hub.tasks(scope)), chats = TaskChats.byIssue(AppModel.shared.sessions.sessions)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(TaskGroup.soon(all)) { g in
                TaskHead(title: g.title)
                ForEach(g.tasks) { n in
                    TaskRow(issue: n.issue, mark: TaskRow.mark(n.issue, hub: hub, chat: chats[n.id], plain: true), chat: chats[n.id]?.id, lead: 22,
                            actions: TaskActions(issue: n.issue, scope: scope, workspace: workspace, chat: chats[n.id]?.id, toggle: { show(n.id) }))
                        .equatable()
                }
            }
            if TaskGroup.count(all) > 0 {
                QuietWord(title: "All \(TaskGroup.count(all))", help: "Every open task (⇧⌘T)") { show(nil) }.padding(.leading, PanelInset.inner + 22 + 10 - 7).padding(.top, 6)
            }
        }
        .task(id: scope) { await hub.connect(); await hub.refresh(scope) }
    }

    /// The Tasks tab, with this task open in it.
    private func show(_ id: String?) {
        let m = AppModel.shared
        hub.toOpen = id
        m.openDock(.tasks)
    }
}

/// What can be done with a task, from its row, its right-click and where it is open. Made anew with every drawing of the
/// list; TaskRow == compares what they act on, for a row that compares equal keeps the ones it had.
@MainActor
struct TaskActions {
    let issue: LinearIssue
    let scope: String
    let workspace: Workspace?
    /// The chat that works on it, if one was started.
    var chat: UUID? = nil
    var toggle: () -> Void = {}
    var fold: () -> Void = {}

    /// A click on the row: the chat at work on it, else the task opened in place.
    func click(working: Bool) { if working, let chat { AppModel.shared.selection = .session(chat) } else { toggle() } }

    func done() { LinearHub.shared.finish(issue, scope: scope) }

    /// Its chat if it has one, else a new one that works on it.
    func start() { if let chat { AppModel.shared.selection = .session(chat) } else { startNew() } }

    /// A session in this workspace that works on the issue, and the issue moves to In Progress.
    func startNew() {
        // Always a session of its own (the Assistant's thread is never reused for an issue).
        let model = AppModel.shared, i = issue
        let s = model.sessions.start(cwd: workspace?.path)
        if let w = workspace, !w.instructions.trimmed.isEmpty {
            s.config.appendSystemPrompt = [s.config.appendSystemPrompt, w.instructions].filter { !$0.trimmed.isEmpty }.joined(separator: "\n\n")
        }
        s.title = i.title.clipped(60)
        model.selection = .session(s.id)
        let prompt = TaskChats.ask + "\(i.id): \(i.title)\(i.url.map { "\n\($0)" } ?? "")\n\nRead the issue first (Linear tools in the Humanlike MCP: linear_call_tool get_issue), then do it. When it's done, end with what changed."
        Task {
            await model.sessions.send(s, prompt)
            if i.statusType != "started" { await LinearHub.shared.setState(i, "started", scope: scope) }
        }
    }

    func openInLinear() { if let u = issue.url.flatMap(URL.init(string:)) { Browsers.open(u) } }
    func copyId() { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(issue.id, forType: .string) }
}

/// One task on one line: a circle (a click: done), the title, how many sub-tasks it holds, and under the pointer its
/// number and Start. Open, it shows its whole title, its first lines and what can be done with it.
struct TaskRow: View, Equatable {
    enum Mark: Equatable { case ring, half, working, done, unwritten }
    let issue: LinearIssue
    var kids = 0
    var unfolded = false
    var depth = 0
    var mark: Mark = .ring
    var chat: UUID? = nil
    var open = false
    var text: String? = nil
    /// How wide the column of circles is: on the panel's home as the icons' over it.
    var lead: CGFloat = 14
    private var atHome: Bool { lead != 14 }
    let actions: TaskActions
    @State private var over: Bool
    @State private var onRing = false
    /// A sub-task being written.
    @State private var sub: String?
    @FocusState private var writing: Bool

    init(issue: LinearIssue, kids: Int = 0, unfolded: Bool = false, depth: Int = 0, mark: Mark = .ring, chat: UUID? = nil, open: Bool = false, text: String? = nil,
         lead: CGFloat = 14, actions: TaskActions) {
        (self.issue, self.kids, self.unfolded, self.depth, self.mark, self.chat, self.open, self.text, self.lead, self.actions) = (issue, kids, unfolded, depth, mark, chat, open, text, lead, actions)
        _over = State(initialValue: WindowShots.on(issue.id))
    }

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.issue == b.issue && a.kids == b.kids && a.unfolded == b.unfolded && a.depth == b.depth && a.mark == b.mark && a.chat == b.chat
            && a.open == b.open && a.text == b.text && a.lead == b.lead
            // What Start works on: two projects can show the same list, and a project's instructions can change under it.
            && a.actions.scope == b.actions.scope && a.actions.workspace == b.actions.workspace
    }

    /// A chat at work spins; one in progress is half full where its group doesn't say so already (`plain`).
    static func mark(_ i: LinearIssue, hub: LinearHub, chat: AgentSession?, plain: Bool) -> Mark {
        if hub.closing.contains(where: { $0.id == i.id }) { return .done }
        if !i.written { return .unwritten }
        if let chat, Working.isWorking(chat) { return .working }
        return i.statusType == "started" && !plain ? .half : .ring
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            line
            if open { opened.padding(.leading, lead + 10).padding(.trailing, 4).padding(.bottom, 10) }
        }
        .padding(.horizontal, PanelInset.inner)
        .background(RoundedRectangle(cornerRadius: open ? 9 : 7, style: .continuous).fill(open ? Theme.soft : over && mark != .done ? Theme.hover : .clear))
        .padding(.leading, CGFloat(depth) * 24)
        .padding(.vertical, open ? 3 : 0)
        .contentShape(Rectangle())
        .onHover { over = $0 }
        .contextMenu { if issue.written { menu } }
    }

    private var line: some View {
        HStack(alignment: .top, spacing: 0) {
            circle.frame(width: lead).frame(height: 30)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let d = dot { Circle().fill(d).frame(width: 6, height: 6).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1.5 } }
                Text(issue.title).font(.system(size: 13, weight: open ? .medium : .regular)).lineLimit(open ? nil : 1)
                    .strikethrough(mark == .done, color: Theme.text3)
                    .foregroundStyle(mark == .done || mark == .unwritten ? Theme.text3 : Theme.text1)
                Spacer(minLength: 4)
            }
            .padding(.leading, 10).padding(.vertical, 7)
            .contentShape(Rectangle())
            .onTapGesture { if issue.written, mark != .done { actions.click(working: mark == .working && !open) } }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { actions.click(working: mark == .working && !open) }
            .accessibilityHint(mark == .working ? "Opens the chat that works on it" : open ? "Closes it" : "Opens it here")
            if issue.written, mark != .done, over || open { Text(issue.id).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.text3).fixedSize().frame(height: 30) }
            if issue.written, mark != .done, over, !open {
                QuietWord(title: chat == nil ? "Start" : "Open chat", size: 12, strong: true, help: chat == nil ? "A chat that works on it" : "The chat that works on it", action: actions.start)
                    .frame(height: 30).padding(.leading, 3).padding(.trailing, kids > 0 ? 0 : -3)
            }
            if kids > 0 {
                Button(action: actions.fold) {
                    Text("\(kids)").font(.system(size: 11).monospacedDigit()).foregroundStyle(unfolded ? Theme.text1 : Theme.text3)
                        .frame(minWidth: 20).frame(height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(unfolded ? "Hide its sub-tasks" : kids == 1 ? "1 sub-task" : "\(kids) sub-tasks")
                .accessibilityLabel(unfolded ? "Hide sub-tasks" : "Show \(kids) sub-tasks")
                .padding(.trailing, -5)
            }
        }
    }

    /// Urgent and high, before the title. The circle stays gray.
    private var dot: Color? { mark == .done ? nil : issue.priority == 1 ? Theme.failed : issue.priority == 2 ? Theme.needsYou : nil }

    @ViewBuilder private var circle: some View {
        switch mark {
        case .working: SpinRing().frame(width: 14, height: 14).help("A chat is working on it").accessibilityLabel("A chat is working on it")
        case .unwritten: Circle().strokeBorder(Theme.text3.opacity(0.4), style: StrokeStyle(lineWidth: 1.2, dash: [2, 2])).frame(width: 14, height: 14)
        case .done:
            Circle().fill(Theme.done).frame(width: 14, height: 14)
                .overlay { Image(systemName: "checkmark").font(.system(size: 7.5, weight: .heavy)).foregroundStyle(.white) }
        case .ring, .half:
            Button(action: actions.done) {
                Circle().strokeBorder(onRing ? Theme.text2 : Theme.text3.opacity(0.85), lineWidth: 1.2).frame(width: 14, height: 14)
                    .background { if mark == .half { Circle().trim(from: 0.25, to: 0.75).fill(Theme.text3.opacity(0.85)).frame(width: 8, height: 8) } }
                    .overlay { if onRing { Image(systemName: "checkmark").font(.system(size: 7.5, weight: .bold)).foregroundStyle(Theme.text2) } }
                    .frame(width: 26, height: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { onRing = $0 }
            .help("Mark done")
            .accessibilityLabel("Mark done: \(issue.title)")
        }
    }

    /// Its first lines, then what can be done with it.
    private var opened: some View {
        VStack(alignment: .leading, spacing: 8) {
            let first = TaskText.opening(text ?? "")
            if !first.isEmpty {
                Text(first).font(.system(size: 12.5)).lineSpacing(2).foregroundStyle(Theme.text2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 2) {
                InkButton(title: chat == nil ? "Start" : "Open chat", help: chat == nil ? "A chat that works on it" : "The chat that works on it", action: actions.start).padding(.trailing, 4)
                if issue.url != nil { QuietWord(title: "Open in Linear") { actions.openInLinear() } }
                if depth == 0, sub == nil { QuietWord(title: "Add a sub-task") { sub = ""; writing = true } }
            }
            if sub != nil {
                TextField("Sub-task", text: Binding(get: { sub ?? "" }, set: { sub = $0 }), prompt: Text(""))
                    .textFieldStyle(.plain).font(.system(size: 13)).hint("Sub-task", sub?.isEmpty != false).focused($writing)
                    .padding(.horizontal, 9).frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.soft))
                    .onSubmit(addSub)
                    .onExitCommand { sub = nil }
            }
        }
        .task { await LinearHub.shared.readText(issue.id) }
    }

    /// Return adds it and leaves the field for the next one.
    private func addSub() {
        guard let t = sub?.trimmed, !t.isEmpty else { sub = nil; return }
        sub = ""
        writing = true
        let id = issue.id, scope = actions.scope
        Task {
            // What Linear didn't take is back in the field, unless you write another by now.
            do { try await LinearHub.shared.addTask(t, scope: scope, parent: id) } catch { LinearHub.shared.error = error.localizedDescription; if sub?.isEmpty != false { sub = t } }
        }
    }

    @ViewBuilder private var menu: some View {
        if chat != nil { Button("Open Its Chat", action: actions.start) }
        Button(chat == nil ? "Start a Chat on It" : "Start Another Chat on It", action: actions.startNew)
        Button("Mark Done", action: actions.done)
        // On the panel's home a task opens in the Tasks tab, not in its row.
        if !atHome {
            Button(open ? "Close It" : "Open It Here", action: actions.toggle)
            if depth == 0 { Button("Add a Sub-task") { if !open { actions.toggle() }; sub = ""; DispatchQueue.main.async { writing = true } } }
        }
        Divider()
        if issue.url != nil { Button("Open in Linear") { actions.openInLinear() } }
        Button("Copy \(issue.id)") { actions.copyId() }
    }
}

/// A group's name over its tasks. Later has its number and folds.
struct TaskHead: View {
    let title: String
    var count: Int? = nil
    /// nil: it doesn't fold.
    var open: Bool? = nil
    var toggle: () -> Void = {}
    @State private var hovering = false

    var body: some View {
        if !title.isEmpty {
            Button(action: toggle) {
                HStack(spacing: 5) {
                    Text(title)
                    if let count { Text("\(count)").monospacedDigit().foregroundStyle(Theme.text3) }
                    if let open {
                        Image(systemName: "chevron.right").font(.system(size: 7.5, weight: .bold)).foregroundStyle(Theme.text3).rotationEffect(.degrees(open ? 90 : 0))
                    }
                    Spacer(minLength: 0)
                }
                .font(.system(size: 11, weight: .medium)).foregroundStyle(hovering && open != nil ? Theme.text1 : Theme.text2)
                .padding(.leading, PanelInset.inner).frame(height: 20).padding(.top, 12).padding(.bottom, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(open != nil)
            .onHover { hovering = $0 }
            .accessibilityAddTraits(open == nil ? .isHeader : [])
            .accessibilityValue(open.map { $0 ? "Open" : "Folded" } ?? "")
        }
    }
}

/// The menu at the end of the field: the Linear project, how the list stands, saved views, refresh and Linear itself.
struct TaskMenu<Projects: View>: View {
    let scope: String
    let workspace: Workspace?
    @Binding var view: TaskView
    let projects: Projects
    @ObservedObject private var hub = LinearHub.shared
    @State private var hovering = false

    var body: some View {
        Menu {
            Menu("Project: \(hub.title(of: scope))") { projects }
            Divider()
            Picker("Group By", selection: bind(\.group)) { ForEach(TaskView.Group.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            Picker("Sort By", selection: bind(\.sort)) { ForEach(TaskView.Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            Picker("Show", selection: bind(\.show)) { ForEach(TaskView.Show.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            Toggle("Sub-tasks Under Their Parent", isOn: bind(\.subtasks))
            let saved = TaskView.saved
            Menu("Views") {
                ForEach(saved, id: \.name) { v in Button((v.name == view.name ? "✓ " : "") + v.name) { view = v; TaskView.current = v } }
                if !saved.isEmpty { Divider() }
                Button("Save This View…") { saveAs() }
                if !saved.isEmpty { Menu("Delete a View") { ForEach(saved, id: \.name) { v in Button(v.name) { TaskView.saved = saved.filter { $0.name != v.name } } } } }
            }
            Divider()
            Button("Refresh") { Task { await hub.refresh(scope, force: true) } }
            if let u = hub.projects.first(where: { $0.id == scope })?.url.flatMap(URL.init(string:)) { Button("Open in Linear") { Browsers.open(u) } }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 13)).frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Theme.hover : .clear))
                .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .foregroundStyle(hovering ? Theme.text1 : Theme.text2)
        .onHover { hovering = $0 }
        .help("Project, group, sort, refresh")
        .accessibilityLabel("Project, group, sort, refresh")
    }

    /// A choice in the menu, kept at once.
    private func bind<T>(_ path: WritableKeyPath<TaskView, T>) -> Binding<T> {
        Binding(get: { view[keyPath: path] }, set: { view[keyPath: path] = $0; TaskView.current = view })
    }

    func saveAs() {
        let a = NSAlert()
        a.messageText = "Save this view"
        a.informativeText = "Grouped by \(view.group.rawValue.lowercased()), sorted by \(view.sort.rawValue.lowercased()), showing \(view.show.rawValue.lowercased()) tasks."
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24)); f.placeholderString = "Name"
        a.accessoryView = f
        a.addButton(withTitle: "Save"); a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn, !f.stringValue.trimmed.isEmpty else { return }
        view.name = f.stringValue.trimmed
        TaskView.saved = TaskView.saved.filter { $0.name != view.name } + [view]
        TaskView.current = view
    }
}

/// At the foot for five seconds after a task was checked off: what is done, and Undo.
struct TaskUndo: View {
    @ObservedObject private var hub = LinearHub.shared

    var body: some View {
        ZStack {
            if let last = hub.closing.last {
                HStack(spacing: 6) {
                    Text(hub.closing.count == 1 ? "Done: \(last.issue.title)" : "\(hub.closing.count) tasks done").font(.system(size: 12.5)).foregroundStyle(Theme.text2).lineLimit(1)
                    Spacer(minLength: 4)
                    QuietWord(title: "Undo", strong: true) { hub.undoFinish() }
                }
                .padding(.leading, PanelInset.inner).padding(.trailing, 4).frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.soft))
                .padding(.horizontal, PanelInset.edge).padding(.bottom, PanelInset.edge)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: hub.closing.isEmpty)
        .onAppear { hub.listShown(true) }
        .onDisappear { hub.listShown(false) }
    }
}

/// Nothing to list: one line and one button, in the middle of the panel's upper half.
struct TaskBlank<Action: View>: View {
    let line: String
    @ViewBuilder var action: Action
    var body: some View {
        VStack(spacing: 12) {
            Text(line).font(.system(size: 13)).foregroundStyle(Theme.text2).multilineTextAlignment(.center)
            action
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 120)
    }
}

/// The page's main button as a menu's label.
struct InkLabel: View {
    let title: String
    var body: some View {
        Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.onInk).padding(.horizontal, 11).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.ink)).contentShape(Rectangle())
    }
}

/// The panel's color over the first points of a list under a field.
struct TaskFade: View {
    @ObservedObject private var look = Look.shared
    var body: some View {
        let c = look.divide == .tint ? Theme.side : Theme.canvas
        LinearGradient(colors: [c, c.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: 8).allowsHitTesting(false)
    }
}

/// A workspace's ⋯ menu: the Linear project its tasks and bug reports go to.
struct LinearLinkMenu: View {
    let workspace: Workspace
    @EnvironmentObject var workspaces: WorkspaceStore
    @ObservedObject private var hub = LinearHub.shared

    var body: some View {
        let scope = hub.scope(for: workspace)
        Menu("Linear Project" + (scope.map { ": " + hub.title(of: $0) } ?? "")) {
            if hub.connected != true {
                Button("Connect Linear to Humanlike, then try again") { Task { await hub.connect(force: true) } }
            }
            ForEach(hub.liveProjects) { p in
                Button((scope == p.id ? "✓ " : "") + p.name) { workspaces.update(workspace.id) { $0.linearProject = p.id } }
            }
            Divider()
            Button((scope == LinearHub.personal ? "✓ " : "") + "My Tasks (no project)") { workspaces.update(workspace.id) { $0.linearProject = LinearHub.personal } }
            if workspace.linearProject != nil {
                Button("Match by Name") { workspaces.update(workspace.id) { $0.linearProject = nil } }
            }
        }
        .task { await hub.connect() }
    }
}
