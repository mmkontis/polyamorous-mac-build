import AppKit

/// --chat-shots DIR: a chat's questions, goals and tool pictures, on made-up chats, light and dark. The chats stay in the
/// data folder, so it takes an empty one (COWORKER_CODE_SUPPORT).
@MainActor
enum ChatShots {
    static func run(dir: String) async {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let model = AppModel.shared, store = model.sessions
        try? await Task.sleep(for: .seconds(2))
        guard let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width > 600 }) else { print("no window"); exit(1) }
        func chat(_ title: String, _ p: Provider = .claude, _ f: (AgentSession) -> Void) -> AgentSession {
            let s = store.create(provider: p, cwd: Paths.home + "/Projects/Parser", accountId: "", title: title)
            s.append(TItem(kind: .user, text: "Fix the parser so that every file in fixtures/ reads without an error, then write the release notes."))
            f(s)
            return s
        }
        func tool(_ s: AgentSession, _ name: String, _ input: String, _ out: String, _ f: (inout TItem) -> Void = { _ in }) {
            var t = TItem(kind: .tool)
            t.toolName = name; t.toolInput = input; t.toolOutput = out; t.status = "done"
            f(&t)
            s.append(t)
        }
        func ask(_ s: AgentSession, _ form: AskForm, later: Bool = false, from: String? = nil) {
            var q = TItem(id: UUID().uuidString, kind: .permission)
            q.status = "pending"
            q.toolName = from
            q.meta["ask"] = form.text
            if later { q.meta["later"] = "1" }
            s.append(q)
        }
        let picture = dir + "/screen.png"
        if let img = Shots.windowImage(w) { try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: picture)) }

        let one = AskForm(fields: [AskForm.Field(id: "a", title: "Format", question: "Which date format should the notes use?", kind: .one,
                                                 options: [.init(label: "23 December 2026", detail: "As in the last three releases"), .init(label: "2026-12-23", detail: "Sorts by itself")], other: true)])
        let many = AskForm(message: "Before the deploy", fields: [
            AskForm.Field(id: "a", title: "Region", question: "Where should it run?", kind: .one, options: [.init(label: "Frankfurt"), .init(label: "Virginia")], other: true),
            AskForm.Field(id: "b", title: "Checks", question: "What should run first?", kind: .many, options: [.init(label: "Unit tests"), .init(label: "Type check"), .init(label: "Smoke test")]),
            AskForm.Field(id: "c", title: "Tell the team", question: "Posts in the release channel", kind: .yesNo, start: ["true"]),
            AskForm.Field(id: "d", title: "Workers", kind: .whole, required: false),
        ])
        var pages: [(String, AgentSession, () -> Void)] = []
        pages.append(("goal-working", chat("Parser fixes") { s in
            s.append(TItem(kind: .assistant, text: "Three of the forty files fail on dates written as **31/2**. I'm fixing the date rule first."))
            tool(s, "Bash", #"{"command":"npm test -- fixtures"}"#, "37 passed, 3 failed")
            s.append({ var n = TItem.note("Keeps going"); n.meta["goal"] = "1"; return n }())
            tool(s, "mcp__computer__screenshot", "{}", "The parser's page") { $0.meta["images"] = picture }
            s.append(TItem(kind: .assistant, text: "The page shows the three files in red. Two are left."))
            s.goal = Goal(text: "Every file in fixtures/ reads without an error, and the release notes are written", word: "38 of 40 read, next: the two dates", turns: 3)
            s.turnStart = Date().addingTimeInterval(-75)
            s.state = .running
        }, {}))
        pages.append(("question", chat("Release notes") { s in
            s.append(TItem(kind: .assistant, text: "The notes are ready but for the dates."))
            ask(s, one)
            s.goal = Goal(text: "The release notes are written", word: "", turns: 0)
            s.state = .waiting
        }, {}))
        pages.append(("questions", chat("Deploy") { s in ask(s, many, from: "release"); s.state = .waiting }, {}))
        pages.append(("later", chat("Palette", .codex) { s in
            s.append(TItem(kind: .assistant, text: "I'm drawing both while you decide."))
            ask(s, AskForm.later([["title": "Which accent colour do you want?", "options": ["Blue", "Green"]]])!, later: true)
            tool(s, "Shell", "node draw.mjs --accent blue,green", "2 files")
            s.goal = Goal(text: "The palette page shows both accents", state: .blocked, word: "the password for the design server, which only you have", turns: 5)
        }, {}))
        pages.append(("goal-waiting", chat("Build") { s in
            s.append(TItem(kind: .assistant, text: "The build takes about twenty minutes."))
            s.append(TItem(kind: .result))
            s.goal = Goal(text: "The app builds and its tests pass", state: .waiting, word: "the build on the server", nextAt: Date().addingTimeInterval(1200), turns: 2)
        }, {}))
        pages.append(("goal-reached", chat("Cleanup") { s in
            s.append(TItem(kind: .assistant, text: "All forty files read, and the notes are in `NOTES.md`."))
            s.append(TItem(kind: .result))
            s.goal = Goal(text: "Every file reads and the notes are written", state: .reached, word: "ran all 40 files again, opened the notes", ended: Date(), turns: 6)
        }, {}))
        let long = chat("Long draft") { s in s.append(TItem(kind: .assistant, text: "Tell me what to change.")); s.append(TItem(kind: .result)) }
        DraftStore.shared.set(long.id, text: String(repeating: "A long message typed in a narrow text box has to stay readable while it is written, whatever the width of the window is. ", count: 4), quotes: [], images: [])
        pages.append(("long-draft-narrow", long, { model.openDock(.info) }))

        for (mode, name) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
            NSApp.appearance = NSAppearance(named: name)
            for (label, s, then) in pages {
                model.showDock = false
                model.selection = .session(s.id)
                then()
                w.setContentSize(NSSize(width: 1180, height: 800))
                try? await Task.sleep(for: .milliseconds(900))
                Shots.capture(w, "\(dir)/\(mode)-\(label).png")
            }
        }
        exit(0)
    }
}
