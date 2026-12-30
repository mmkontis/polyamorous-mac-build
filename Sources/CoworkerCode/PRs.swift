import SwiftUI
import AppKit

// Pull requests in the sidebar, as in the Claude app: a session whose folder is on a branch with a pull request gets
// its icon at the end of the row: green while open, purple once merged, red if closed, gray as a draft. A click
// opens it on GitHub. Read with `gh pr list --head <branch>` for each folder the sessions work in (forks, sub-sessions
// and fan-out copies in their own worktrees each have their own branch, so their own pull request), every 5 minutes,
// when the app comes to the front, and right after a turn ends (agents open pull requests during turns).

struct PRInfo: Codable, Equatable {
    var number: Int
    var state: String        // OPEN, MERGED, CLOSED
    var isDraft: Bool
    var url: String
    var title: String

    enum Look { case open, draft, merged, closed }

    var look: Look {
        switch state.uppercased() {
        case "MERGED": return .merged
        case "CLOSED": return .closed
        default: return isDraft ? .draft : .open
        }
    }

    var symbol: String { look == .merged ? "arrow.triangle.merge" : "arrow.triangle.pull" }

    var color: Color {
        switch look {
        case .open: return Color(red: 0.25, green: 0.73, blue: 0.31)
        case .merged: return Color(red: 0.64, green: 0.44, blue: 0.97)
        case .closed: return Color(red: 0.97, green: 0.32, blue: 0.29)
        case .draft: return .secondary
        }
    }

    var stateWord: String {
        switch look {
        case .open: return "open"
        case .merged: return "merged"
        case .closed: return "closed"
        case .draft: return "draft"
        }
    }

    /// `gh pr list --json number,state,isDraft,url,title` output: the newest pull request of the branch.
    static func parse(_ json: String) -> PRInfo? {
        guard let data = json.data(using: .utf8), let list = try? JSONDecoder().decode([PRInfo].self, from: data) else { return nil }
        return list.first
    }
}

@MainActor
final class PRStore: ObservableObject {
    static let shared = PRStore()

    /// Folder → its branch's pull request.
    @Published private(set) var byFolder: [String: PRInfo] = [:]
    private var lastRead: [String: Date] = [:]
    private var wasBusy: Set<UUID> = []
    private var reading = false
    private var timer: Timer?

    func info(_ s: AgentSession) -> PRInfo? { byFolder[s.cwd] }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick(stale: 60) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.tick(stale: 0) }
    }

    /// Reads folders not read for `stale` seconds, and at once the folders of sessions whose turn just ended.
    func tick(stale: TimeInterval = 300) {
        PRReviews.tick()
        let sessions = AppModel.shared.sessions.sessions
        var due: [String] = []
        let busy = Set(AppModel.shared.sessions.workingSessions.filter(\.state.busy).map(\.id))
        for id in wasBusy.subtracting(busy) { if let s = AppModel.shared.sessions.session(id) { due.append(s.cwd) } }
        wasBusy = busy
        let now = Date()
        // Every folder a chat ever worked in was asked about every 5 minutes, with three processes each, for as long
        // as the app was open. Now: the folders of chats used in the last two days, and of the open one, while the app
        // is in front; the others when one of their chats works or is opened.
        guard NSApp.isActive || !due.isEmpty else { return }
        let open = AppModel.shared.selectedSession?.cwd
        for f in Set(sessions.filter { now.timeIntervalSince($0.lastWorked) < 2 * 86_400 }.map(\.cwd) + (open.map { [$0] } ?? []))
        where now.timeIntervalSince(lastRead[f] ?? .distantPast) > stale { due.append(f) }
        read(Array(Set(due)))
    }

    func read(_ folders: [String]) {
        guard !reading, !folders.isEmpty, let gh = Shell.which("gh") else { return }
        reading = true
        Task {
            var byBranch: [String: PRInfo?] = [:]
            for f in folders {
                lastRead[f] = Date()
                // Only a real change is published: every row of the sidebar listens.
                guard let branch = await Self.branch(of: f) else { if byFolder[f] != nil { byFolder[f] = nil }; continue }
                let key = branch.root + "\n" + branch.name
                if byBranch[key] == nil { byBranch[key] = .some(await Self.lookup(gh: gh, folder: f, branch: branch.name)) }
                let pr = byBranch[key] ?? nil
                if byFolder[f] != pr { byFolder[f] = pr }
            }
            reading = false
        }
    }

    /// The folder's repo and branch, or nil when it is not a repo, is detached, or is on the default branch.
    static func branch(of folder: String) async -> (root: String, name: String)? {
        guard FileManager.default.fileExists(atPath: folder) else { return nil }
        let r = await Git.run(["rev-parse", "--show-toplevel", "--abbrev-ref", "HEAD"], in: folder, timeout: 15)
        let lines = r.out.split(separator: "\n").map(String.init)
        guard r.ok, lines.count >= 2 else { return nil }
        let name = lines[1].trimmed
        guard !name.isEmpty, name != "HEAD" else { return nil }
        let d = await Git.run(["symbolic-ref", "--short", "refs/remotes/origin/HEAD"], in: folder, timeout: 15)
        let main = d.ok ? String(d.out.trimmed.split(separator: "/").dropFirst().joined(separator: "/")) : ""
        if name == main || (main.isEmpty && (name == "main" || name == "master")) { return nil }
        return (lines[0], name)
    }

    static func lookup(gh: String, folder: String, branch: String) async -> PRInfo? {
        var env = Shell.baseEnv()
        env["GH_PROMPT_DISABLED"] = "1"
        env["NO_COLOR"] = "1"
        let r = await Shell.run(gh, ["pr", "list", "--head", branch, "--state", "all", "--limit", "1", "--json", "number,state,isDraft,url,title"],
                                env: env, cwd: folder, timeout: 20)
        return r.ok ? PRInfo.parse(r.out) : nil
    }

    /// For screenshots.
    func show(_ pr: PRInfo?, for folder: String) { byFolder[folder] = pr }
}

/// The icon at the end of a session row; a click opens the pull request.
struct PRBadge: View {
    let pr: PRInfo

    var body: some View {
        Button { if let u = URL(string: pr.url) { Browsers.open(u) } } label: {
            PRGlyph(merged: pr.look == .merged).stroke(pr.color, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                .frame(width: 12, height: 12)
                .frame(width: 16, height: 16).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Pull request #\(pr.number), \(pr.stateWord): \(pr.title)")
    }
}

/// GitHub's pull request mark (two branches, the right one bending back with an arrow) or its merge mark (a branch
/// joining the line), drawn in a 16 by 16 grid.
struct PRGlyph: Shape {
    var merged: Bool

    func path(in rect: CGRect) -> Path {
        let k = min(rect.width, rect.height) / 16
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * k, y: rect.minY + y * k) }
        func ring(_ p: inout Path, _ x: CGFloat, _ y: CGFloat) {
            p.addEllipse(in: CGRect(x: rect.minX + (x - 2) * k, y: rect.minY + (y - 2) * k, width: 4 * k, height: 4 * k))
        }
        var p = Path()
        ring(&p, 4, 3)
        ring(&p, 4, 13)
        p.move(to: pt(4, 5)); p.addLine(to: pt(4, 11))
        if merged {
            ring(&p, 12, 10)
            // The branch leaves the line under the top ring and curves into the ring on the right.
            p.move(to: pt(4, 5.5)); p.addQuadCurve(to: pt(10, 10), control: pt(4.6, 10))
        } else {
            ring(&p, 12, 13)
            // The right branch rises, bends left at the top and ends in an arrow pointing back at the line.
            p.move(to: pt(12, 11)); p.addLine(to: pt(12, 6))
            p.addQuadCurve(to: pt(9.5, 3), control: pt(12, 3))
            p.addLine(to: pt(7.5, 3))
            p.move(to: pt(9.3, 1.2)); p.addLine(to: pt(7.5, 3)); p.addLine(to: pt(9.3, 4.8))
        }
        return p
    }
}
