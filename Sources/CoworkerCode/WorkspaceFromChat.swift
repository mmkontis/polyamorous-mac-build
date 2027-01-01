import AppKit
import Foundation

/// Turn into Workspace… in a chat's menu (Minas, 11 Dec 2026).
///   - A chat whose folder is no project yet (under Other folders): that folder becomes a workspace, and the chat
///     moves into it as it is.
///   - A chat in a project or the Assistant: a new folder ~/Projects/<name> becomes a workspace, and a new chat there
///     carries the work on from a recap of this one. This chat stays where it is, with a note saying where it went.
@MainActor
enum WorkspaceFromChat {
    static func turn(_ s: AgentSession) {
        let model = AppModel.shared, store = model.workspaces
        let fm = FileManager.default
        if store.workspace(for: s.cwd) == nil, fm.fileExists(atPath: s.cwd), !WorkspaceStore.isScratch(s.cwd) {
            guard let name = ask(title: "Turn “\(short(s.title))” into a project",
                                 info: "Its folder, \(Paths.tilde(s.cwd)), becomes a project in the sidebar, with this chat in it.",
                                 name: (s.cwd as NSString).lastPathComponent, button: "Make Project") else { return }
            _ = store.add(s.cwd, name: name)
            SidebarOrder.shared.noteActivity()
            return
        }
        guard let name = ask(title: "Turn “\(short(s.title))” into a project",
                             info: "A new folder in ~/Projects becomes a project, and a new chat there carries this work on from a recap of this chat. This chat stays where it is.",
                             name: short(s.title), button: "Make Project") else { return }
        let path = freeFolder(Paths.home + "/Projects", folderName(name))
        guard (try? fm.createDirectory(atPath: path, withIntermediateDirectories: true)) != nil else {
            s.append(.note("Couldn't make \(Paths.tilde(path)) for the new project"))
            return
        }
        let from = store.workspace(for: s.cwd)
        let w = store.add(path, name: name)
        let n = model.sessions.create(provider: s.provider, cwd: path, title: name)
        let said = carry(s, into: n)
        s.append(.note("Continued in the new project \(w.name) (\(Paths.tilde(path)))"))
        model.sessions.save()
        model.selection = .session(n.id)
        let prompt = """
        This work now has a workspace of its own, \(w.name), in \(Paths.tilde(path)). It started in the chat “\(s.title)”\(from.map { " in \($0.isAssistant ? "the Assistant" : $0.name)" } ?? ""). Here is that chat, oldest first:

        \(said)

        Carry it on from here, in this folder. First say in a few lines where things stand and what is next.
        """
        Task { await model.sessions.send(n, prompt) }
    }

    /// The chat's settings for the new one, and its words. One that something outside started passes on its limits: some of
    /// those words are a stranger's.
    static func carry(_ s: AgentSession, into n: AgentSession) -> String {
        let said = s.recapText(limit: 12000)
        guard s.config.outside != nil else {
            (n.config.model, n.config.effort) = (s.config.model, s.config.effort)
            return said
        }
        n.config = s.config
        // The job's apps stay with the job: their file goes when it does.
        n.config.mcpConfig = JobTrigger.none
        return JobTrigger.unnamed(said)
    }

    /// A name for a folder: no slashes or colons, no spaces at the ends.
    nonisolated static func folderName(_ name: String) -> String {
        let cleaned = name.map { $0 == "/" || $0 == ":" ? " " : $0 }
        let s = String(cleaned).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? "New Project" : s
    }

    /// `base/name`, or `base/name 2`, `base/name 3`... when a folder with things in it already has that name.
    nonisolated static func freeFolder(_ base: String, _ name: String) -> String {
        let fm = FileManager.default
        func used(_ p: String) -> Bool { fm.fileExists(atPath: p) && !((try? fm.contentsOfDirectory(atPath: p))?.isEmpty ?? true) }
        var p = base + "/" + name, k = 2
        while used(p) { p = base + "/\(name) \(k)"; k += 1 }
        return p
    }

    static func short(_ t: String) -> String { t.count > 60 ? String(t.prefix(57)) + "…" : t }

    static func ask(title: String, info: String, name: String, button: String) -> String? {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        let field = NSTextField(string: name)
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        a.accessoryView = field
        a.addButton(withTitle: button)
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let v = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }
}
