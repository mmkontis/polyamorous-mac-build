import AppKit
import SwiftUI

/// What runs in a project, first in its right-click menu (30 Dec 2026): a spinner and "9 Chats Running". Its second level stops them all at
/// once, or opens one. Two steps on purpose: one click too many beside New Chat would have ended the work of nine.
@MainActor
enum ProjectRuns {
    /// Every chat at work in it: a turn, work a finished turn left running, a turn in the cloud. Whichever agent it is, side chats and jobs too.
    static func running(in w: Workspace) -> [AgentSession] {
        let model = AppModel.shared, cloud = CloudHandoff.shared
        let there = cloud.records.keys.compactMap { model.sessions.session($0) }.filter { !CloudHandoff.atWork($0) }
        let all: [AgentSession] = model.sessions.workingSessions + there
        func began(_ s: AgentSession) -> Date { s.turnStart ?? s.lastWorked }
        return all.filter { model.project(of: $0)?.id == w.id }.sorted { began($0) > began($1) }
    }

    /// As the chat's own Stop, and what a finished turn left running ends too. A goal waits until you say go on.
    static func stop(_ list: [AgentSession]) {
        let cloud = CloudHandoff.shared
        for s in list {
            KeptServers.shared.stop(s)
            if s.state.busy || cloud.inCloud(s) { AppModel.shared.sessions.stop(s) }
            else if s.background > 0 { Goals.stopped(s); ActivityMonitor.shared.stop(s) }
        }
    }

    static func words(_ n: Int) -> String { n == 1 ? "1 Chat Running" : "\(n) Chats Running" }

    /// As many by name as fit beside the menu.
    static let most = 12

    static func entries(_ w: Workspace) -> [MenuEntry] {
        let list = running(in: w)
        guard !list.isEmpty else { return [] }
        // Those that still run when it is clicked: one may have ended, or begun, while the menu stood open.
        var inner: [MenuEntry] = [.item(list.count == 1 ? "Stop" : "Stop All \(list.count)", "stop.fill", destructive: true) { stop(running(in: w)) }, .divider]
        for s in list.prefix(most) {
            let id = s.id, name = s.title.replacingOccurrences(of: "\n", with: " ").clipped(38)
            inner.append(.item(name, "bubble.left") { AppModel.shared.selection = .session(id) })
        }
        if list.count > most { inner.append(.item("\(list.count - most) more", "ellipsis", disabled: true) {}) }
        return [.submenu(words(list.count), FloatingMenuRow.spins, inner), .divider]
    }
}
