import Foundation

/// A chat moved to another project: listed there with what is under it, and nothing else about it changed.
enum MoveChatTests {
    @MainActor static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let m = AppModel.shared, store = m.sessions, fm = FileManager.default, dir = NSTemporaryDirectory() + "move-chat-\(ProcessInfo.processInfo.processIdentifier)"
        for n in ["Ship", "Tools"] { try? fm.createDirectory(atPath: dir + "/" + n, withIntermediateDirectories: true) }
        let ship = m.workspaces.add(dir + "/Ship"), tools = m.workspaces.add(dir + "/Tools")
        let s = store.create(provider: .claude, cwd: ship.path, accountId: "", title: "unit: tool upgrade by itself"), kid = store.create(provider: .claude, cwd: ship.path, accountId: "", parent: s, kind: .sub, title: "unit: under it")
        defer { store.delete(kid); store.delete(s); m.workspaces.remove(ship.id); m.workspaces.remove(tools.id); try? fm.removeItem(atPath: dir) }
        for c in [s, kid] { c.items = [TItem(kind: .user, text: "Upgrade the tools by themselves."), TItem(kind: .assistant, text: "They do now.")] }
        func at(_ c: AgentSession) -> String { m.project(of: c)?.name ?? "none" }

        let before = at(s) + at(kid), went = m.move(s, to: tools)
        check("move: a chat goes to another project, with the chats under it", before == "ShipShip" && went && at(s) == "Tools" && at(kid) == "Tools", "\(before) \(at(s)) \(at(kid))")
        check("move: its folder and conversation stay", s.cwd == ship.path && kid.cwd == ship.path && s.parentId == nil, s.cwd)
        let text = (try? JSONEncoder.iso.encode(s.record)) ?? Data(), again = (try? JSONDecoder.iso.decode(SessionRecord.self, from: text)).map { AgentSession(record: $0) }
        check("move: it is still there after a restart", again?.project == tools.id && (try? JSONDecoder.iso.decode(SessionRecord.self, from: JSONEncoder.iso.encode(kid.record)))?.project == nil, "\(String(describing: again?.project))")
        let counts = RailProjects.counts([ship, tools], sessions: [s, kid], workspaces: m.workspaces)
        check("move: the rail counts it in its new project", (counts[tools.id]?.last ?? .distantPast) > .distantPast && counts[ship.id] == nil, "\(counts)")
        let was = (m.selection, m.projectFocus, m.railPage, m.showSidebar, m.lastChat[ship.id.uuidString])
        m.lastChat[ship.id.uuidString] = s.id.uuidString
        m.selection = nil; m.projectFocus = nil
        RailProjects.pick(ship, model: m)
        check("move: a click on the project it left doesn't open it there", m.projectFocus == ship.id && m.selection != .session(s.id), "\(String(describing: m.selection))")
        (m.selection, m.projectFocus, m.railPage, m.showSidebar, m.lastChat[ship.id.uuidString]) = was
        check("move: a sub-chat goes with the chat over it, not alone; and nothing goes where it is", m.cantMove(kid, to: ship)?.contains("sits under") == true && m.cantMove(s, to: tools)?.contains("already") == true && !m.move(kid, to: ship), "")
        check("move: back in its folder's project it is as before", m.move(s, to: ship) && s.project == nil && at(s) == "Ship", at(s))

        // A branch of one project can work in a different project's folder.
        let saved = (m.selection, m.projectFocus, m.workspaces.currentId, m.lastChat)
        kid.cwd = tools.path
        m.projectFocus = ship.id
        m.pickChat(kid.id)
        check("sub-chat: opens under its parent and keeps its working folder",
              m.selection == .session(kid.id) && m.projectFocus == ship.id && m.workspaces.currentId == ship.id
              && m.lastChat[ship.id.uuidString] == kid.id.uuidString && at(kid) == "Tools" && kid.cwd == tools.path, at(kid))
        check("sub-chat: its question and the chat link name the parent's project",
              m.workspaces.workspace(asked: kid.id, in: kid.cwd)?.id == ship.id && ChatTags.place(kid) == ship.name, ChatTags.place(kid))
        m.selection = nil
        m.projectFocus = nil
        RailProjects.pick(ship, model: m)
        check("sub-chat: returning to the project reopens the same child", m.selection == .session(kid.id), "\(String(describing: m.selection))")
        kid.pinnedAt = Date()
        check("sub-chat: a separately pinned row still opens in the project listing it", m.workspaces.sidebarProject(of: kid)?.id == tools.id, "")
        kid.pinnedAt = nil
        kid.cwd = ship.path
        (m.selection, m.projectFocus, m.workspaces.currentId, m.lastChat) = saved

        // Dragged: what the project under the pointer asks, and the drop.
        let drag = SessionDrag.shared
        drag.begin(s.id, key: "w:" + ship.id.uuidString)
        let fits = (drag.fits(tools), drag.fits(ship)), dropped = drag.drop(on: tools)
        check("move: dragged onto another project it moves, its own doesn't take it", fits.0 && !fits.1 && dropped && at(s) == "Tools" && drag.chat == nil && drag.dragging == nil, "\(fits) \(dropped)")
        drag.begin(s.id, key: nil)
        check("move: a pinned one can be dragged there too", drag.fits(ship) && drag.project("w:" + ship.id.uuidString)?.id == ship.id && drag.project("p:" + s.id.uuidString) == nil && drag.drop(on: ship) && at(s) == "Ship", at(s))

        // Asked of an agent.
        func ask(_ title: String?, _ id: UUID, to path: String) -> [String: String] {
            let r = SessionRequest(op: "move", id: id, title: title, cwd: path), file = SubSessionBridge.replyDir.appendingPathComponent(r.req + ".json")
            defer { try? fm.removeItem(at: file) }
            AppModel.shared.subs.move(r)
            return (try? Data(contentsOf: file)).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: String] } ?? [:]
        }
        let told = ask("tool upgrade itself", UUID(), to: tools.path)
        check("move: an agent moves one by words of its title", told["why"] == nil && told["title"] == s.title && told["from"] == "Ship" && at(s) == "Tools", "\(told)")
        check("move: and is told when it can't", ask(nil, kid.id, to: ship.path)["why"] != nil && ask("no such chat 81723", UUID(), to: ship.path)["title"] == nil && ask(nil, s.id, to: "/nowhere")["why"] != nil && at(s) == "Tools", "")
        m.workspaces.remove(tools.id)
        check("move: its new project gone from the sidebar, it is back in its folder's", at(s) == "Ship", at(s))
    }
}
