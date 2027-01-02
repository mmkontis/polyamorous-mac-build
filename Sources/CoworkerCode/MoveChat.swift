import SwiftUI

// A chat listed in the wrong project goes to the right one (Minas, 25 Dec 2026: "CLI auto upgrade" stood in Humanlike): dragged
// onto the project, on the rail or anywhere in its part of the list, or by telling an agent (move_session). Only where it is listed
// changes, with the chats under it. Its folder, its conversation and what it is doing stay.

extension WorkspaceStore {
    /// The project for the work itself, including cloud settings. Its folder can differ from its parent's.
    func workspace(of s: AgentSession, _ sessions: SessionStore? = nil) -> Workspace? {
        var at: AgentSession? = s, up = 0
        while let c = at, up < 40 {
            if let p = c.project, let w = workspaces.first(where: { $0.id == p }) { return w }
            guard let over = c.parentId else { break }
            at = (sessions ?? AppModel.shared.sessions).session(over)
            up += 1
        }
        return workspace(for: s.cwd)
    }

    /// SidebarLines puts a whole branch under its first row. Pinned and archived rows start their own lists.
    func sidebarProject(of s: AgentSession, _ sessions: SessionStore? = nil) -> Workspace? {
        var root = s, hops = 0
        while !root.pinned, root.archivedAt == nil, hops < 64, let id = root.parentId,
              let parent = (sessions ?? AppModel.shared.sessions).session(id) {
            root = parent
            hops += 1
        }
        return workspace(of: root, sessions)
    }

    /// A question belongs to its chat in the list. Only one from outside the app needs a folder lookup.
    func workspace(asked id: UUID, in cwd: String) -> Workspace? {
        guard let s = AppModel.shared.sessions.session(id) else { return workspace(for: cwd) }
        return sidebarProject(of: s)
    }
}

extension AppModel {
    func project(of s: AgentSession) -> Workspace? { workspaces.workspace(of: s, sessions) }

    /// Why it can't go there, in words an agent can pass on; nil when it can.
    func cantMove(_ s: AgentSession, to w: Workspace) -> String? {
        if s.side { return "“\(s.asked)” is a side chat. It goes where the chat it was asked on goes." }
        if let over = sessions.session(s.parentId) { return "“\(s.title)” sits under “\(over.title)” and goes with it. Move that one." }
        if w.isAssistant || s.id == assistantThread?.id { return "The Assistant's chat and the projects' chats stay apart." }
        if project(of: s)?.id == w.id { return "“\(s.title)” is in \(w.name) already." }
        return nil
    }

    @discardableResult func move(_ s: AgentSession, to w: Workspace) -> Bool {
        guard cantMove(s, to: w) == nil else { return false }
        // Back to its folder's own project it is as if it had never been moved.
        s.project = workspaces.workspace(for: s.cwd)?.id == w.id ? nil : w.id
        sessions.save()
        SidebarOrder.shared.noteActivity()
        return true
    }
}

extension SessionDrag {
    /// Whether the chat on the pointer can go to this project.
    func fits(_ w: Workspace) -> Bool { chat.flatMap { AppModel.shared.sessions.session($0) }.map { AppModel.shared.cantMove($0, to: w) == nil } ?? false }

    /// Let go on a project, or among its chats.
    @discardableResult func drop(on w: Workspace) -> Bool {
        defer { over = nil; spot = nil; dragging = nil; chat = nil }
        guard let s = chat.flatMap({ AppModel.shared.sessions.session($0) }) else { return false }
        return withAnimation(.snappy(duration: 0.2)) { AppModel.shared.move(s, to: w) }
    }

    /// The project a list's key means ("w:<id>").
    func project(_ key: String) -> Workspace? {
        guard key.hasPrefix("w:"), let id = UUID(uuidString: String(key.dropFirst(2))) else { return nil }
        return AppModel.shared.workspaces.workspaces.first { $0.id == id }
    }
}

/// Drops on a row of a project's part of the list that is no chat (New employee, Show more): a chat of another project moves in.
@MainActor
struct ChatToProject: DropDelegate {
    let project: Workspace

    func validateDrop(info: DropInfo) -> Bool { SessionDrag.shared.fits(project) }
    func dropEntered(info: DropInfo) { SessionDrag.shared.over = project.id }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func dropExited(info: DropInfo) { if SessionDrag.shared.over == project.id { SessionDrag.shared.over = nil } }
    func performDrop(info: DropInfo) -> Bool { SessionDrag.shared.drop(on: project) }
}
