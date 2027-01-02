import AppKit

/// Checks of what goes to and comes back from the agents' CLIs (run with --units): no CLI starts here. The messages are
/// the ones codex-cli 0.165.0 and Claude Code 2.1.325 send, recorded on 23 Dec 2026.
@MainActor
enum EngineTests {
    static func unitChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { report(name, ok, detail) }
        forms(check)
        models(check)
        pictures(check)
        pipes(check)
        deleted(check)
        codexAsks(check)
        codexWarnings(check)
        codexTurns(check)
        codexLeft(check)
        codexModels(check)
        claudeAsks(check)
        claudeTurns(check)
        claudeAside(check)
        order(check)
        modes(check)
        codexItself(check)
        paused(check)
        costs(check)
        below(check)
        transcripts(check)
    }

    typealias Check = (String, Bool, String) -> Void

    // MARK: questions

    private static func forms(_ check: Check) {
        let c = AskForm.claude(["questions": [
            ["question": "Which colour?", "header": "Colour", "multiSelect": false, "options": [["label": "Red", "description": "Warm"], ["label": "Blue", "description": ""]]],
            ["question": "Which sizes?", "header": "Sizes", "multiSelect": true, "options": [["label": "S", "description": ""], ["label": "L", "description": ""]]],
        ] as [JSON]])
        check("ask: Claude's questions are read, one pick and several", c?.fields.map(\.kind) == [.one, .many] && c?.fields[0].options.map(\.label) == ["Red", "Blue"]
              && c?.fields[0].options[0].detail == "Warm" && c?.oneClick == false, "\(String(describing: c))")
        let said = c?.byQuestion(["Which colour?": ["Blue"], "Which sizes?": ["S", "L"]])
        check("ask: its answers go back by the question's words", said == ["Which colour?": "Blue", "Which sizes?": "S, L"], "\(String(describing: said))")
        check("ask: it is complete once every question has an answer", c?.complete(["Which colour?": ["Blue"]]) == false
              && c?.complete(["Which colour?": ["Blue"], "Which sizes?": ["S"]]) == true, "")

        let x = AskForm.codex(["questions": [["id": "a", "header": "Region", "question": "Where?", "isOther": false, "options": [["label": "EU", "description": "Frankfurt"]]],
                                             ["id": "b", "header": "Key", "question": "The key?", "isSecret": true]] as [JSON]])
        check("ask: Codex's questions, a secret one too", x?.fields.map(\.kind) == [.one, .secret] && x?.fields[0].other == false, "\(String(describing: x))")
        check("ask: a secret is never written in the chat", x?.summary(["a": ["EU"], "b": ["sk-123"]]) == "Region: EU", x?.summary(["a": ["EU"], "b": ["sk-123"]]) ?? "")
        let k = AskForm.codex(["questions": [["id": "k", "header": "Key", "question": "Which key?", "isSecret": true, "options": [["label": "The saved one", "description": ""]]]] as [JSON]])
        check("ask: nor one typed instead of a choice", k?.fields[0].kind == .one && k?.fields[0].hidden == true && k?.summary(["k": ["sk-123"]]) == "",
              "\(String(describing: k)) \(k?.summary(["k": ["sk-123"]]) ?? "-")")

        let s = AskForm.schema(["type": "object", "required": ["name", "n"], "properties": [
            "name": ["type": "string", "title": "Your name"], "n": ["type": "integer"], "price": ["type": "number"], "news": ["type": "boolean", "default": true],
            "tier": ["type": "string", "oneOf": [["const": "p", "title": "Pro"], ["const": "f", "title": "Free"]]],
            "old": ["type": "string", "enum": ["x", "y"], "enumNames": ["Ex", "Why"]],
            "tags": ["type": "array", "items": ["enum": ["a", "b"]]] ] as JSON], message: "Sign up", order: ["tier", "name"])
        check("ask: an MCP form keeps the server's order, then what must be filled in", s.fields.map(\.id) == ["tier", "name", "n", "news", "old", "price", "tags"], "\(s.fields.map(\.id))")
        let v = s.typed(["name": ["Ada"], "n": ["7"], "price": ["1.5"], "tier": ["p"], "tags": ["a", "b"], "old": ["y"]])
        check("ask: its answers have the types the server named", v.s("name") == "Ada" && v["n"] as? Int == 7 && v["price"] as? Double == 1.5 && v["news"] as? Bool == true
              && v.s("tier") == "p" && v["tags"] as? [String] == ["a", "b"] && v.s("old") == "y", "\(v)")
        check("ask: a number has to be one", !s.complete(["name": ["Ada"], "n": ["seven"]]) && s.complete(["name": ["Ada"], "n": ["7"]]), "")
        check("ask: names are shown, values are sent", s.summary(["tier": ["p"], "old": ["y"]]) == "tier: Pro · old: Why", s.summary(["tier": ["p"], "old": ["y"]]))
        var row = TItem(kind: .permission)
        row.meta["ask"] = s.text
        check("ask: a question survives its row", AskForm.read(row) == s, "")
    }

    // MARK: models

    private static func models(_ check: Check) {
        let list = CodexModels.parse([["model": "gpt-6.3-astra", "displayName": "GPT-6.3-Astra", "isDefault": true, "supportedReasoningEfforts": [["reasoningEffort": "low"], ["reasoningEffort": "xhigh"], ["reasoningEffort": "max"], ["reasoningEffort": "persistent"]]],
                                      ["id": "gpt-6-astra", "displayName": "gpt-6-astra"], ["model": "old", "hidden": true]])
        check("codex models: OpenAI's list, its hidden ones left out", list.map(\.id) == ["gpt-6.3-astra", "gpt-6-astra"] && list[0].isDefault, "\(list)")
        check("codex models: named as the app writes them", list.map(\.name) == ["GPT-6.3 Astra", "GPT-6 Astra"], "\(list.map(\.name))")
        let full = CodexModels.parse(["gpt-6.3-astra", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6.1-sol", "gpt-6-astra", "gpt-6-sol", "gpt-6-luna", "gpt-5.6-luna"].map { ["model": $0] })
        check("codex models: superseded GPT models are hidden once newer ones are offered", CodexModels.active(full).map(\.id) == ["gpt-6.3-astra", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna"], "\(CodexModels.active(full).map(\.id))")
        let older = CodexModels.parse(["gpt-6.1-terra", "gpt-6.1-sol", "gpt-6-astra", "gpt-6-sol", "gpt-6-luna", "gpt-5.6-luna"].map { ["model": $0] })
        check("codex models: older GPT models stay when no newer replacement is offered", CodexModels.active(older).map(\.id) == ["gpt-6.1-terra", "gpt-6.1-sol", "gpt-6-astra", "gpt-6-luna"], "\(CodexModels.active(older).map(\.id))")
        check("codex models: an effort it lacks becomes the nearest below, else above", CodexModels.clamp("ultra", to: ["low", "high", "max"]) == "max"
              && CodexModels.clamp("persistent", to: ["low", "high", "ultra"]) == "ultra"
              && CodexModels.clamp("minimal", to: ["low", "high"]) == "low" && CodexModels.clamp("medium", to: ["low", "high"]) == "low"
              && CodexModels.clamp("high", to: []) == "high" && CodexModels.clamp("high", to: ["high"]) == "high", "")
        check("models: Claude's and OpenAI's newest are in the picker's first list", ModelCatalog.claudeMain.first?.id == ModelCatalog.opus
              && ModelCatalog.claudeMain.contains { $0.id == "claude-opus-5-5" } && Set(ModelCatalog.claudeMain.map(\.id)).isDisjoint(with: ModelCatalog.moreClaude.map(\.id))
              && ModelCatalog.codexGuess.prefix(3).map(\.id) == ["gpt-6.3-astra", "gpt-6.2-astra", "gpt-6.2-sol"]
              && ModelCatalog.name("gpt-6-astra") == "GPT-6 Astra" && ModelCatalog.name("gpt-5.6-luna") == "GPT-5.6 Luna", "")
        let new = AppModel.shared.sessions.create(provider: .claude, cwd: "/tmp", title: "New")
        check("models: a new Claude chat starts on the newest Opus, at XHigh", new.config.model == ModelCatalog.opus && new.config.effort == "xhigh", "\(new.config.model) \(new.config.effort)")
        AppModel.shared.sessions.delete(new)
    }

    // MARK: pictures and pipes

    static func png(_ w: Int = 40, _ h: Int = 30) -> String {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<w { for y in 0..<h { rep.setColor(NSColor(deviceRed: CGFloat(x) / CGFloat(w), green: CGFloat(y) / CGFloat(h), blue: 0.4, alpha: 1), atX: x, y: y) } }
        return rep.representation(using: .png, properties: [:])!.base64EncodedString()
    }

    private static func pictures(_ check: Check) {
        let pic = png()
        let claude = ToolImages.lift(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t", "content": [["type": "text", "text": "Took it"], ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": pic]]]]]]])
        let blocks = ((claude.d("message")?.a("content") as? [JSON])?.first?["content"])
        let (text, images) = ToolImages.read(blocks)
        check("pictures: Claude Code's become files, its words stay", text == "Took it" && images.count == 1 && NSImage(contentsOfFile: images.first ?? "") != nil, "\(text) \(images.count)")
        let codex = ToolImages.lift(["params": ["item": ["type": "mcpToolCall", "result": ["content": [["type": "image", "data": pic, "mimeType": "image/png"]]]]]])
        let r = codex.d("params")?.d("item")?.d("result")
        check("pictures: an MCP server's (and so Codex's) too", ToolImages.read(r?["content"]).images.count == 1 && !JSONText.encode(codex).contains(pic), "")
        check("pictures: one that can't be read says so", ToolImages.read([["type": "image"]] as [JSON]).text.contains("couldn't be read"), "")
        // Read again, it is the file that is there already; gone meanwhile, a new one.
        let again = ToolImages.read(r?["content"]).images
        check("pictures: the same one read again is kept once", again == images && ToolImages.save(pic) == images.first && ToolImages.save(png(41, 30)) != images.first, "\(images) \(again)")
        for p in images + [ToolImages.save(png(41, 30))].compactMap({ $0 }) { try? FileManager.default.removeItem(atPath: p) }
        let anew = ToolImages.save(pic)
        check("pictures: one that was tidied away is kept anew", anew != nil && anew != images.first && FileManager.default.fileExists(atPath: anew ?? ""), anew ?? "-")
        anew.map { try? FileManager.default.removeItem(atPath: $0) }
        room(check)
    }

    /// How much of the disk they may take.
    private static func room(_ check: Check) {
        let fm = FileManager.default, dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cc-pictures-" + UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let now = Date()
        /// Ten pictures of a megabyte, one for each of these ages in hours.
        func fill(_ hours: [Double]) {
            try? fm.removeItem(at: dir)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for (i, h) in hours.enumerated() {
                let u = dir.appendingPathComponent("\(i).jpg")
                try? Data(repeating: 7, count: 1_000_000).write(to: u)
                try? fm.setAttributes([.modificationDate: now.addingTimeInterval(-h * 3600)], ofItemAtPath: u.path)
            }
        }
        func left() -> [String] { ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() }
        let ages: [Double] = [900, 90, 80, 70, 60, 50, 40, 30, 20, 10], plenty: Int64 = 90_000_000_000
        fill(ages)
        ToolImages.tidy(in: dir, free: plenty, now: now)
        check("pictures: those over a month old go", left() == (1...9).map { "\($0).jpg" }, "\(left())")
        fill(ages)
        ToolImages.tidy(most: 5_100_000, tight: 2_100_000, in: dir, free: plenty, now: now)
        check("pictures: over what they may take, the oldest go", left() == ["5.jpg", "6.jpg", "7.jpg", "8.jpg", "9.jpg"], "\(left())")
        fill(ages)
        ToolImages.tidy(most: 5_100_000, tight: 2_100_000, in: dir, free: 1_000_000_000, now: now)
        check("pictures: fewer stay on a disk that is nearly full", left() == ["8.jpg", "9.jpg"], "\(left())")
        fill([0.1, 0.5, 0.9, 5])
        ToolImages.tidy(most: 1_100_000, tight: 1_100_000, in: dir, free: 1_000_000_000, now: now)
        check("pictures: none of the last hour goes", left() == ["0.jpg", "1.jpg", "2.jpg"], "\(left())")
    }

    private static func pipes(_ check: Check) {
        // However the CLI's output is cut into pieces, the same lines come out of it.
        let all = Data("{\"a\":1}\n\n{\"b\":\"δύο\"}\r\n{\"c\":3}\nrest".utf8)
        let want = LineProcess.lines(in: all, from: 0)
        var ok = want.lines.count == 4 && String(decoding: want.rest, as: UTF8.self) == "rest"
        for size in 1...all.count {
            var buffer = Data(), searched = 0, got: [Data] = [], at = 0
            while at < all.count {
                buffer.append(all[at..<min(at + size, all.count)])
                let (l, rest) = LineProcess.lines(in: buffer, from: searched)
                if !l.isEmpty { buffer = rest; got += l }
                searched = buffer.count
                at += size
            }
            if got != want.lines || buffer != want.rest { ok = false }
        }
        check("pipes: lines come out the same however they arrive", ok, "\(want.lines.count)")
    }

    /// A chat deleted while its agent still answers: what comes in after that must not end the app.
    private static func deleted(_ check: Check) {
        weak var left: AgentSession?
        func engines() -> (CodexEngine, ClaudeEngine) {
            let (s, e, _) = codex(), c = AgentSession(provider: .claude, title: "Claude", accountId: "", cwd: "/tmp")
            left = s
            return (e, ClaudeEngine(session: c))
        }
        let (e, c) = autoreleasepool { engines() }
        check("deleted chat: it is really gone", left == nil, "")
        e.replay("item/agentMessage/delta", ["threadId": "main", "turnId": "t0", "itemId": "a", "delta": "late"])
        e.replay("turn/completed", ["threadId": "main", "turn": ["id": "t0", "status": "completed"]])
        e.replay(exit: 9)
        c.replay(#"{"type":"result","subtype":"success","result":"late"}"#)
        c.replay(exit: 1)
        check("deleted chat: a late answer goes nowhere, and the app goes on", !AppModel.shared.sessions.sessions.contains { $0 === AgentSession.gone }, "")
    }

    // MARK: Codex

    /// A chat whose turn `turn` has begun (nil: its message is still on the way).
    private static func codex(_ approval: String = "on-request", agent: Bool = false, turn: String? = "t0") -> (AgentSession, CodexEngine, Sent) {
        let s = AgentSession(provider: .codex, title: "Codex", accountId: "", cwd: "/tmp")
        s.config.approval = approval
        s.startedByAgent = agent
        let e = CodexEngine(session: s), sent = Sent()
        s.engine = e
        e.attachForTests(CodexRPC.forTests { sent.all.append($0) }, thread: "main")
        s.state = .running
        if let turn { e.replay("turn/started", ["threadId": "main", "turn": ["id": turn]]) }
        return (s, e, sent)
    }

    @MainActor final class Sent { var all: [JSON] = []; var last: JSON { all.last?.d("result") ?? [:] } }

    private static func codexAsks(_ check: Check) {
        // A command, answered three ways.
        var (s, e, sent) = codex()
        for (i, (allow, always, want)) in [(true, false, "accept"), (true, true, "acceptForSession"), (false, false, "decline")].enumerated() {
            e.replay(ask: "item/commandExecution/requestApproval", ["threadId": "main", "command": "rm -rf build", "cwd": "/tmp"], id: 10 + i)
            let waited = s.state == .waiting && s.items.last?.status == "pending"
            e.respond(permission: s.items.last!.id, allow: allow, always: always)
            check("codex: a command you \(want) is answered so", waited && sent.last.s("decision") == want && sent.all.last?["id"] as? Int == 10 + i && s.state == .running, "\(sent.last)")
        }
        // Computer use, and any MCP call while you are asked before acting.
        let tool: JSON = ["threadId": "main", "serverName": "computer", "mode": "form", "message": "Allow Codex to use TextEdit?", "requestedSchema": ["type": "object", "properties": [String: Any]()],
                          "_meta": ["codex_approval_kind": "mcp_tool_call", "persist": ["session", "always"], "tool_params": ["app": "TextEdit"]]]
        e.replay(ask: "mcpServer/elicitation/request", tool, id: 20)
        let card = s.items.last!
        check("codex: a tool's request to act shows as one, with Always", card.toolName == "computer" && card.text.contains("TextEdit") && card.meta["canAlways"] == "1" && card.meta["ask"] == nil
              && card.toolInput?.contains("TextEdit") == true, "\(card)")
        e.respond(permission: card.id, allow: true, always: true)
        check("codex: allowed for the session, the tool runs (it used to be refused every time)", sent.last.s("action") == "accept" && sent.last.d("content")?.isEmpty == true
              && sent.last.d("_meta")?.s("persist") == "session", "\(sent.last)")
        e.replay(ask: "mcpServer/elicitation/request", tool, id: 21)
        e.respond(permission: s.items.last!.id, allow: false, always: false)
        check("codex: declined, it hears so", sent.last.s("action") == "decline" && sent.last["content"] is NSNull, "\(sent.last)")
        // A form and a page.
        e.replay(ask: "mcpServer/elicitation/request", ["threadId": "main", "serverName": "shop", "mode": "form", "message": "Colour?",
                 "requestedSchema": ["type": "object", "required": ["c"], "properties": ["c": ["type": "string", "enum": ["red", "blue"]]]]], id: 22)
        e.answer(s.items.last!.id, ["c": ["blue"]])
        check("codex: a tool's form goes back filled in", sent.last.s("action") == "accept" && sent.last.d("content")?.s("c") == "blue" && s.items.last?.status == "answered" && s.items.last?.text == "blue", "\(sent.last)")
        e.replay(ask: "mcpServer/elicitation/request", ["threadId": "main", "serverName": "mail", "mode": "url", "message": "Sign in", "url": "https://example.com/in", "elicitationId": "e"], id: 23)
        check("codex: a sign-in page is a link to open", AskForm.read(s.items.last!)?.link == "https://example.com/in", "")
        e.answer(s.items.last!.id, [:])
        check("codex: done there, it goes on", sent.last.s("action") == "accept" && s.state == .running, "\(sent.last)")
        // Its own question.
        let q: JSON = ["threadId": "main", "questions": [["id": "r", "header": "Region", "question": "Where?", "options": [["label": "EU", "description": ""], ["label": "US", "description": ""]]]]]
        e.replay(ask: "item/tool/requestUserInput", q, id: 24)
        e.answer(s.items.last!.id, ["r": ["EU"]])
        check("codex: its question is answered", (sent.last.d("answers")?.d("r")?.a("answers") as? [String]) == ["EU"], "\(sent.last)")
        e.replay(ask: "item/tool/requestUserInput", q, id: 25)
        e.answer(s.items.last!.id, nil)
        check("codex: skipped, it is told to go on by itself", (sent.last.d("answers")?.d("r")?.a("answers") as? [String]) == [AskForm.skipped] && s.items.last?.status == "denied", "\(sent.last)")
        e.replay(ask: "item/tool/requestUserInput", q, id: 250)
        s.mutate(s.items.last!.id) { $0.meta["unanswered"] = "1" }
        e.answer(s.items.last!.id, nil)
        check("codex: left alone, it hears that nobody answered yet, not that you skipped it", (sent.last.d("answers")?.d("r")?.a("answers") as? [String]) == [AskForm.unanswered], "\(sent.last)")
        e.replay(ask: "item/tool/requestUserInput", q, id: 251)
        s.wroteInstead()
        check("codex: you write instead of picking: it hears that, and goes on to your words", (sent.last.d("answers")?.d("r")?.a("answers") as? [String]) == [AskForm.wrote] && s.items.last?.status == "denied" && s.items.last?.text.hasPrefix("You wrote instead") == true && s.state == .running, "\(sent.last)")
        // Withdrawn.
        e.replay(ask: "item/tool/requestUserInput", q, id: 26)
        e.replay("serverRequest/resolved", ["threadId": "main", "requestId": 26])
        check("codex: a question no longer asked closes", s.items.last?.status == "stopped" && s.state == .running, "\(s.items.last?.status ?? "")")
        // More access.
        e.replay(ask: "item/permissions/requestApproval", ["threadId": "main", "reason": "To install", "permissions": ["network": ["enabled": true], "fileSystem": ["read": ["/a"], "write": ["/b"]]]], id: 27)
        check("codex: more access is said in words", s.items.last?.toolInput == "The network\nRead /a\nWrite to /b", s.items.last?.toolInput ?? "")
        e.respond(permission: s.items.last!.id, allow: true, always: false)
        check("codex: and granted as asked, for the turn", sent.last.d("permissions")?.d("network")?.b("enabled") == true && sent.last.s("scope") == "turn", "\(sent.last)")
        // A question it doesn't stop for (the GPT-6.1 models').
        let later: JSON = ["threadId": "main", "item": ["id": "call_1", "type": "agentMessage", "text": "Which color?\n- Red\n- Blue", "delivery": "async", "questions": [["title": "Which color?", "options": ["Red", "Blue"]]]]]
        e.replay("item/started", later)
        e.replay("item/completed", later)
        let open = s.items.last!
        check("codex: a question it doesn't stop for is asked once, and the chat isn't left waiting", s.items.filter { $0.meta["later"] != nil }.count == 1 && AskForm.read(open)?.fields.first?.options.map(\.label) == ["Red", "Blue"]
              && s.state == .running && s.asksLater == [open.id] && !s.items.contains { $0.text.contains("- Red") }, "\(s.state)")
        check("codex: it is among what needs you while the chat works", NeedsYouScan.entries(s, isJob: false).map(\.need) == ["Which color?"], "\(NeedsYouScan.entries(s, isJob: false).map(\.need))")
        s.settleRows()
        check("codex: it stays open when the turn ends, and when the chat is read again", s.items.last?.status == "pending" && AgentSession.settled(s.items).last?.status == "pending" && Outline(s.items).recent.contains { $0.asksLater }, "")
        check("codex: its answer is a message of yours", AskForm.read(open)?.spoken(["q0": ["Blue"]]) == "Which color?\nBlue", "")
        s.reply(open, nil)
        check("codex: skipped, it closes", s.items.last?.status == "denied" && s.asksLater.isEmpty, "")
        // Something this app doesn't know is refused, not left hanging.
        e.replay(ask: "attestation/generate", [:], id: 28)
        check("codex: what the app can't do is answered with an error", sent.all.last?.d("error") != nil && sent.all.last?["id"] as? Int == 28, "")
        // Bypass turned on while the turn runs.
        s.config.approval = "never"
        e.replay(ask: "mcpServer/elicitation/request", tool, id: 29)
        check("codex: with Bypass on nothing waits for you", sent.last.s("action") == "accept" && s.items.last?.meta["auto"] == "1" && s.state == .running, "\(sent.last)")
        // Nobody there.
        (s, e, sent) = codex(agent: true)
        e.replay(ask: "item/tool/requestUserInput", q, id: 30)
        check("codex: a sub-session's question never waits: it decides itself", (sent.last.d("answers")?.d("r")?.a("answers") as? [String]) == [AskForm.nobody] && s.state == .running
              && s.items.last?.status == "denied", "\(sent.last)")
    }

    static let chronicleWarning = "Under-development features enabled: chronicle. Under-development features are incomplete and may behave unpredictably. To suppress this warning, set `suppress_unstable_features_warning = true` in config.toml."

    private static func codexWarnings(_ check: Check) {
        let (s, e, _) = codex()
        let saved = TItem.note(chronicleWarning)
        let brief = "Chronicle is experimental."
        check("codex: a saved Chronicle note and Find show only the short wording", saved.transcriptText == brief &&
              FindInChat.matches(saved, brief) && !FindInChat.matches(saved, "config.toml"), saved.transcriptText)
        s.append(TItem(kind: .user, text: chronicleWarning))
        e.replay("warning", ["message": chronicleWarning])
        e.replay("configWarning", ["summary": chronicleWarning])
        let notes = s.items.filter { $0.kind == .note }
        check("codex: the notice appears once, even when the user has quoted it", notes.count == 1 && notes.first?.transcriptText == brief &&
              notes.first?.text == chronicleWarning && s.items.first?.transcriptText == chronicleWarning, "\(notes)")
        let mixed = "Under-development features enabled: chronicle, another."
        e.replay("configWarning", ["summary": mixed])
        check("codex: other warnings and errors keep their details", s.items.last?.transcriptText == mixed &&
              TItem.error(chronicleWarning).transcriptText == chronicleWarning, s.items.last?.text ?? "")
    }

    private static func codexTurns(_ check: Check) {
        // A subagent works in a thread of its own; its end is not the chat's.
        var (s, e, sent) = codex()
        e.replay("turn/started", ["threadId": "main", "turn": ["id": "t1"]])
        e.replay("item/started", ["threadId": "main", "item": ["id": "c1", "type": "collabAgentToolCall", "tool": "spawnAgent", "prompt": "Count the files", "status": "inProgress", "receiverThreadIds": [String]()]])
        e.replay("turn/started", ["threadId": "kid", "turn": ["id": "k1"]])
        e.replay("item/completed", ["threadId": "main", "item": ["id": "c1", "type": "collabAgentToolCall", "tool": "spawnAgent", "prompt": "Count the files", "status": "completed", "receiverThreadIds": ["kid"]]])
        e.replay("item/completed", ["threadId": "kid", "item": ["id": "k-sh", "type": "commandExecution", "command": "ls", "status": "completed", "exitCode": 0, "aggregatedOutput": "a\nb"]])
        e.replay("item/completed", ["threadId": "kid", "item": ["id": "k-say", "type": "agentMessage", "text": "Two files"]])
        let running = s.items.first { $0.id == "c1" }?.status
        e.replay("turn/completed", ["threadId": "kid", "turn": ["id": "k1", "status": "completed"]])
        let call = s.items.first { $0.id == "c1" }
        check("codex agents: their work goes under the call that started them", s.items.first { $0.id == "k-sh" }?.parent == "c1" && s.items.first { $0.id == "k-say" }?.parent == "c1", "")
        check("codex agents: the call runs until its agent ends, and gives back its last words", running == "running" && call?.status == "done" && call?.toolOutput == "Two files", "\(running ?? "") \(call?.status ?? "")")
        check("codex agents: one of them finishing doesn't end the chat's turn", s.state == .running && !s.items.contains { $0.kind == .result }, "\(s.state)")
        e.replay("turn/completed", ["threadId": "main", "turn": ["id": "t1", "status": "completed", "durationMs": 4000]])
        check("codex: the turn's own end does", s.state == .idle && s.items.last?.kind == .result && s.items.last?.meta["turn"] == "t1", "\(s.state)")

        // The same with the GPT-6.1 models' agents, and their long waits.
        (s, e, sent) = codex()
        e.replay("turn/started", ["threadId": "main", "turn": ["id": "t1"]])
        for m in ["item/started", "item/completed"] { e.replay(m, ["threadId": "main", "item": ["id": "sp", "type": "subAgentActivity", "kind": "started", "model": "gpt-6.1-sol", "agentThreadId": "kid", "agentPath": "/root/count_files"]]) }
        e.replay("turn/started", ["threadId": "kid", "turn": ["id": "k"]])
        e.replay("item/completed", ["threadId": "kid", "item": ["id": "k-say", "type": "agentMessage", "text": "Two files"]])
        e.replay("turn/completed", ["threadId": "kid", "turn": ["id": "k", "status": "completed"]])
        e.replay("item/completed", ["threadId": "main", "item": ["id": "sp-done", "type": "subAgentActivity", "kind": "completed", "agentThreadId": "kid", "agentPath": "/root/count_files"]])
        let sp = s.items.filter { $0.toolName == "Agent" }
        check("codex agents: the newer kind too, by the name it was given", sp.count == 1 && sp[0].text == "count files" && sp[0].status == "done" && sp[0].toolOutput == "Two files" && s.items.contains { $0.parent == "sp" } && s.state == .running, "\(sp)")
        e.replay("item/started", ["threadId": "main", "item": ["id": "z", "type": "sleep", "durationMs": 600_000]])
        check("codex: a long wait is said", s.items.last?.text == "Waits 10 minutes" && { e.replay("item/started", ["threadId": "main", "item": ["id": "z2", "type": "sleep", "durationMs": 300]]); return s.items.last?.id == "z" }(), s.items.last?.text ?? "")
        check("codex: a command is shown as it was written", CodexEngine.plain("/bin/zsh -lc 'echo hi-$((20+3))'") == "echo hi-$((20+3))" && CodexEngine.plain("/bin/bash -lc \"echo \\\"a\\\" \\$HOME\"") == "echo \"a\" $HOME"
              && CodexEngine.plain("bash -c 'it'\\''s'") == "it's" && CodexEngine.plain("git status") == "git status" && CodexEngine.plain("bash -lc ls") == "ls" && CodexEngine.plain("bash -lc 'a' 'b'") == "bash -lc 'a' 'b'", "\(CodexEngine.plain("bash -c 'it'\\''s'"))")
        let pieces = "/bin/zsh -lc \"cd /a && grep 'x|y' b; if \"'! lsof -i; then exec node serve.mjs; fi'"
        check("codex: and one written in pieces is put together", CodexEngine.plain(pieces) == "cd /a && grep 'x|y' b; if ! lsof -i; then exec node serve.mjs; fi" && CodexEngine.plain("zsh -lc \"\"'$P -m x'") == "$P -m x" && CodexEngine.plain("zsh -lc 'a\"") == "zsh -lc 'a\"", CodexEngine.plain(pieces))

        // Stop pressed before the turn has its id.
        (s, e, sent) = codex(turn: nil)
        e.interrupt()
        check("codex stop: nothing to stop yet, nothing is sent", sent.all.isEmpty, "")
        e.replay("turn/started", ["threadId": "main", "turn": ["id": "t9"]])
        drain()
        check("codex stop: it is stopped as soon as it begins", sent.all.last?.s("method") == "turn/interrupt" && sent.all.last?.d("params")?.s("turnId") == "t9", "\(sent.all)")

        // What a message carries.
        (s, e, sent) = codex()
        s.config.sandbox = "workspace-write"
        s.config.effort = "high"
        e.send("Hi", images: ["/tmp/a.png"])
        drain()
        let p = sent.all.last?.d("params") ?? [:]
        check("codex: a message carries the sandbox and approvals of now", sent.all.last?.s("method") == "turn/start" && p.d("sandboxPolicy")?.s("type") == "workspaceWrite" && p.s("approvalPolicy") == "on-request"
              && p.s("effort") == "high" && (p.a("input") as? [JSON])?.last?.s("type") == "localImage", "\(p)")
        check("codex: Bypass takes the sandbox off", CodexEngine.sandbox("danger-full-access", cwd: "/").s("type") == "dangerFullAccess", "")
        check("codex: in the folder's sandbox there is no network without asking", p.d("sandboxPolicy")?.b("networkAccess") == false && p.d("sandboxPolicy")?.a("writableRoots") as? [String] == ["/tmp"], "\(p.d("sandboxPolicy") ?? [:])")
        let own = CodexEngine.sandbox("workspace-write", cwd: "/w", own: ["network_access": true, "writable_roots": ["/x"], "exclude_slash_tmp": true])
        check("codex: unless the profile's own settings allow it", own.b("networkAccess") == true && own.a("writableRoots") as? [String] == ["/w", "/x"] && own.b("excludeSlashTmp") == true && own.b("excludeTmpdirEnvVar") == false, "\(own)")

        // The connection comes and goes: one line.
        for i in 1...4 { e.replay("error", ["threadId": "main", "willRetry": true, "error": ["message": "Reconnecting... \(i)/5"]]) }
        check("codex: a run of reconnects is one line", s.items.filter { $0.text.contains("Reconnecting") }.count == 1 && s.items.last?.text.contains("try 4/5") == true, s.items.last?.text ?? "")
        // Its plan: one line, ticked off in place.
        for st in ["pending", "completed"] { e.replay("turn/plan/updated", ["threadId": "main", "turnId": "t", "plan": [["step": "Read", "status": st], ["step": "Write", "status": "inProgress"]]]) }
        check("codex: its plan is one line kept current", s.items.filter { $0.text.hasPrefix("Plan:") }.map(\.text) == ["Plan: ✓ Read · ▸ Write"], "\(s.items.map(\.text))")
        // A picture an MCP tool gave back (computer use).
        e.replay("item/completed", ToolImages.lift(["threadId": "main", "item": ["id": "shot", "type": "mcpToolCall", "server": "computer", "tool": "screenshot", "status": "completed",
                 "arguments": [String: Any](), "result": ["content": [["type": "text", "text": "TextEdit"], ["type": "image", "data": png(), "mimeType": "image/png"]]]]]))
        let shot = s.items.last
        check("codex: a tool's picture is a picture", shot?.toolOutput == "TextEdit" && shot.map(Attachments.paths)?.count == 1, "\(shot?.toolOutput ?? "")")
        shot.map(Attachments.paths)?.forEach { try? FileManager.default.removeItem(atPath: $0) }
    }

    /// What goes on after the chat's own turn has ended: its subagents, what they ask, and the commands Codex keeps.
    private static func codexLeft(_ check: Check) {
        func asked(_ sent: Sent, _ method: String) -> [JSON] { sent.all.filter { $0.s("method") == method }.compactMap { $0.d("params") } }
        func cmd(_ id: String, _ status: String, thread: String = "main") -> JSON { ["threadId": thread, "item": ["id": id, "type": "commandExecution", "command": "npm run dev", "cwd": "/work/shop", "status": status]] }
        func spawn(_ e: CodexEngine) {
            e.replay("item/started", ["threadId": "main", "item": ["id": "sp", "type": "subAgentActivity", "kind": "started", "agentThreadId": "kid", "agentPath": "/root/run_tests"]])
            e.replay("turn/started", ["threadId": "kid", "turn": ["id": "k1"]])
        }
        let over: JSON = ["threadId": "main", "turn": ["id": "t0", "status": "completed", "durationMs": 1000]]
        func row(_ s: AgentSession, _ id: String) -> TItem? { s.items.first { $0.id == id } }

        // A server it started, and a command that ended with the turn.
        var (s, e, sent) = codex("never")
        e.replay("item/started", cmd("dev", "inProgress"))
        e.replay("item/started", cmd("ls", "inProgress")); e.replay("item/completed", cmd("ls", "completed"))
        check("codex background: a command of the turn that runs isn't background work yet", s.background == 0, "\(s.background)")
        e.replay("turn/completed", over)
        check("codex background: one that outlives its turn goes on, and the chat says so", s.state == .idle && s.background == 1 && row(s, "dev")?.status == "running" && row(s, "dev")?.meta["background"] == "1"
              && Activity.describe(s, elapsed: 5).verb == "Working in the background" && row(s, "ls")?.status == "done", "\(s.state) \(s.background) \(row(s, "dev")?.status ?? "")")
        check("codex background: its CLI isn't one with nothing to do", !SessionStore.idle(s), "")
        let kept = row(s, "dev").flatMap { KeptServers.call($0, chat: "/c") }
        check("codex background: its row knows the command and where it was typed", kept?.command == "npm run dev" && kept?.folder == "/work/shop", "\(String(describing: kept))")
        drain()
        let list = sent.all.last { $0.s("method") == "thread/backgroundTerminals/list" }
        e.rpcForTests?.replay(["id": list?["id"] ?? 0, "result": ["data": [["itemId": "dev"]]]])
        drain()
        check("codex background: Codex is asked what still runs", list?.d("params")?.s("threadId") == "main" && s.background == 1, "\(sent.all.map { $0.s("method") ?? "" })")
        e.replay("item/completed", ["threadId": "main", "item": ["id": "dev", "type": "commandExecution", "command": "npm run dev", "status": "failed", "exitCode": -1, "aggregatedOutput": "bye"]])
        check("codex background: until it says that it ended", s.background == 0 && row(s, "dev")?.status == "failed" && s.state == .idle && SessionStore.idle(s), "\(s.background)")
        // Stopped by sleep before it had read what the app sent it, and once it had.
        func slept(read: Bool) -> AgentSession {
            (s, e, sent) = codex("never")
            e.replay("turn/completed", over)
            (s.turnPrompt, s.nextMessageUUID, s.state) = ("Read the mail: invoice 7", "j", .running)
            s.carried = ["j": QueuedMessage(text: s.turnPrompt!)]
            e.send(s.turnPrompt!, images: [])
            e.replay("turn/started", ["threadId": "main", "turn": ["id": "t1"]])
            if read { e.replay("item/started", ["threadId": "main", "item": ["id": "u", "type": "userMessage", "clientId": "j"]]) }
            SleepGuard.shared.markPaused(s)
            e.interrupt()
            e.replay("turn/completed", ["threadId": "main", "turn": ["id": "t1", "status": "interrupted"]])
            _ = SleepGuard.shared.takePaused(s.id)
            return s
        }
        let never = slept(read: false), half = slept(read: true)
        check("codex stop: what it never read is kept for when the Mac wakes, and only that", never.unbegun && never.unsaid?.text == "Read the mail: invoice 7" && !half.unbegun && half.unsaid == nil, "\(never.unbegun) \(never.unsaid?.text ?? "-") \(half.unbegun)")
        // One that was cut off with its turn: nobody says that it ended.
        (s, e, sent) = codex("never")
        e.replay("item/started", cmd("cut", "inProgress"))
        e.replay("turn/completed", ["threadId": "main", "turn": ["id": "t0", "status": "interrupted"]])
        drain()
        e.rpcForTests?.replay(["id": sent.all.last { $0.s("method") == "thread/backgroundTerminals/list" }?["id"] ?? 0, "result": ["data": [JSON]()]])
        drain()
        check("codex background: one that was cut off isn't waited for", s.background == 0 && row(s, "cut")?.status == "stopped", "\(s.background) \(row(s, "cut")?.status ?? "")")

        // A subagent works on after the chat's turn.
        (s, e, sent) = codex("never")
        spawn(e)
        e.replay("item/started", ["threadId": "kid", "item": ["id": "k-sh", "type": "commandExecution", "command": "npm test", "status": "inProgress"]])
        e.replay("turn/completed", over)
        check("codex agents: one that outlives the chat's turn goes on, with its steps", s.state == .idle && s.background == 1 && row(s, "sp")?.status == "running" && row(s, "k-sh")?.status == "running", "\(s.background) \(row(s, "sp")?.status ?? "")")
        e.interrupt()
        drain()
        check("codex stop: it reaches a subagent even then", asked(sent, "turn/interrupt").map { "\($0.s("threadId") ?? "")/\($0.s("turnId") ?? "")" } == ["kid/k1"], "\(asked(sent, "turn/interrupt"))")
        e.replay("item/completed", ["threadId": "kid", "item": ["id": "k-sh", "type": "commandExecution", "command": "npm test", "status": "failed", "exitCode": 130]])
        e.replay("turn/completed", ["threadId": "kid", "turn": ["id": "k1", "status": "interrupted"]])
        check("codex stop: and its row says it was stopped", row(s, "sp")?.status == "stopped" && s.background == 0 && s.state == .idle, "\(row(s, "sp")?.status ?? "") \(s.background)")
        (s, e, sent) = codex("never")
        spawn(e)
        e.interrupt()
        drain()
        check("codex stop: the chat's turn and its subagents', each by its own", Set(asked(sent, "turn/interrupt").compactMap { $0.s("turnId") }) == ["t0", "k1"], "\(asked(sent, "turn/interrupt"))")
        e.replay("turn/started", ["threadId": "far", "turn": ["id": "f1"]])
        e.replay("thread/status/changed", ["threadId": "kid", "status": ["type": "systemError"]])
        e.replay("turn/completed", over)
        check("codex agents: one that died without an end isn't waited for", s.background == 1, "\(s.background)")

        // What a subagent asks.
        let may: JSON = ["threadId": "kid", "command": "npm install", "cwd": "/tmp"]
        (s, e, sent) = codex()
        spawn(e)
        e.replay("turn/completed", over)
        e.replay(ask: "item/commandExecution/requestApproval", may, id: 5)
        let card = s.items.last!.id
        let waits = s.state == .waiting
        e.respond(permission: card, allow: true, always: false)
        check("codex agents: allowed after the chat's turn has ended, the chat is at rest again", waits && s.state == .idle && sent.last.s("decision") == "accept", "\(s.state)")
        (s, e, sent) = codex()
        spawn(e)
        e.replay(ask: "item/commandExecution/requestApproval", may, id: 6)
        e.replay(ask: "item/commandExecution/requestApproval", ["threadId": "main", "command": "ls", "cwd": "/tmp"], id: 7)
        let kids = s.items.filter { $0.kind == .permission }.map(\.id)
        e.replay("turn/completed", over)
        check("codex agents: the end of the chat's turn leaves its card open, and closes the chat's own", row(s, kids[0])?.status == "pending" && row(s, kids[1])?.status == "stopped" && s.state == .waiting, "\(s.items.filter { $0.kind == .permission }.map { $0.status ?? "" }) \(s.state)")
        e.respond(permission: kids[0], allow: false, always: false)
        check("codex agents: so the answer reaches it", sent.all.last?["id"] as? Int == 6 && sent.last.s("decision") == "decline" && s.state == .idle, "\(sent.all.last ?? [:])")
        (s, e, sent) = codex()
        spawn(e)
        e.replay("turn/completed", over)
        e.replay(ask: "item/commandExecution/requestApproval", may, id: 8)
        e.replay("serverRequest/resolved", ["threadId": "kid", "requestId": 8])
        check("codex agents: a card it no longer needs closes", s.items.last { $0.kind == .permission }?.status == "stopped" && s.state == .idle, "\(s.state)")
        e.replay(ask: "item/commandExecution/requestApproval", may, id: 9)
        e.replay("turn/completed", ["threadId": "kid", "turn": ["id": "k1", "status": "completed"]])
        check("codex agents: and with the agent's own turn", s.items.last { $0.kind == .permission }?.status == "stopped" && s.state == .idle, "\(s.state)")
    }

    private static func codexModels(_ check: Check) {
        let old = CodexEngine.unsupported
        defer { CodexEngine.unsupported = old; CodexModels.forget("codex-units") }
        CodexEngine.unsupported = ["gpt-a", "gpt-still-gone"]
        CodexModels.note([["model": "gpt-a", "displayName": "A"], ["model": "gpt-b", "displayName": "B", "isDefault": true]], account: "codex-units")
        check("codex models: a model offered again leaves the unsupported list", !CodexEngine.unsupported.contains("gpt-a") && CodexEngine.unsupported.contains("gpt-still-gone"), "\(CodexEngine.unsupported)")
        func model(_ sent: Sent) -> String? { drain(); return sent.all.last { $0.s("method") == "turn/start" }?.d("params")?.s("model") }
        func chat(_ model: String) -> (AgentSession, CodexEngine, Sent) {
            let c = codex("never")
            c.0.accountId = "codex-units"
            c.0.config.model = model
            return c
        }
        var (s, e, sent) = chat("gpt-gone")
        e.send("Hi", images: [])
        let first = model(sent)
        e.replay("error", ["threadId": "main", "willRetry": false, "error": ["message": "The 'gpt-gone' model is not supported when using Codex with a ChatGPT account."]])
        e.replay("turn/completed", ["threadId": "main", "turn": ["id": "t0", "status": "failed", "error": ["message": "The 'gpt-gone' model is not supported when using Codex with a ChatGPT account."]]])
        e.send("Hi", images: [])
        check("codex models: a refused one is replaced by the plan's own, by name", first == "gpt-gone" && s.config.model.isEmpty && model(sent) == "gpt-b" && !s.items.contains { $0.kind == .error }, "\(first ?? "-") \(model(sent) ?? "-") \(s.items.map(\.text))")
        // "Default" picked on a chat that ran on a model by name: Codex keeps the last one named.
        (s, e, sent) = chat("gpt-a")
        e.ownForTests("gpt-b")
        e.send("Hi", images: [])
        s.config.model = ""
        e.send("Hi", images: [])
        let went = model(sent)
        e.send("Hi", images: [])
        check("codex models: Default means the account's own model again", went == "gpt-b" && model(sent) == nil, "\(went ?? "-") \(model(sent) ?? "-")")
        (s, e, sent) = chat("")
        e.send("Hi", images: [])
        check("codex models: a chat that never named one names none", model(sent) == nil, model(sent) ?? "")

        // A click that crossed providers used to drop the level before Codex saw the first turn.
        let draft = AgentSession(provider: .claude, title: "Switch", accountId: "", cwd: "/tmp")
        draft.config.effort = "xhigh"
        AppModel.shared.sessions.chooseModel(ModelCatalog.codexGuess[0], for: draft)
        let engine = CodexEngine(session: draft), turns = Sent()
        draft.engine = engine
        engine.attachForTests(CodexRPC.forTests { turns.all.append($0) }, thread: "main")
        engine.send("Hi", images: [])
        let picked = model(turns)
        let effort = turns.all.last { $0.s("method") == "turn/start" }?.d("params")?.s("effort")
        check("codex models: switching to Astra sends XHigh on the turn", picked == "gpt-6.3-astra" && effort == "xhigh", "\(picked ?? "-") \(effort ?? "-")")
    }

    // MARK: what a chat cost, and what is told to the ones below it

    /// Claude Code tells what the whole conversation cost so far with every turn, and some of its starts begin at zero again.
    private static func costs(_ check: Check) {
        let (s, e, _) = claude()
        for total in [10, 12, 3] {
            s.state = .running
            e.replay(#"{"type":"result","subtype":"success","result":"ok","num_turns":1,"total_cost_usd":\#(total)}"#)
        }
        let each = s.items.filter { $0.kind == .result }.compactMap { $0.meta["cost"] }
        check("cost: each turn adds what it cost", s.cost == 15 && each == ["10.00", "2.00", "3.00"], "\(s.cost) \(each)")
        var saved = s.record
        let back = AgentSession(record: saved)
        saved.costSeen = nil
        check("cost: what was counted is saved, and a chat saved before that counts on from there", back.cost == 15 && back.costSeen == 3 && AgentSession(record: saved).costSeen == 15, "\(back.costSeen ?? -1)")
        // Opened again, Claude Code counts on from the last total it wrote into the conversation, a little under what was heard.
        let file = NSTemporaryDirectory() + "cc-cost-\(UUID().uuidString).jsonl", far = String(repeating: "{\"type\":\"user\",\"text\":\"cost-state\"}\n", count: 150_000)
        func lines(_ t: String) -> Double? { try? t.write(toFile: file, atomically: true, encoding: .utf8); return SessionStore.startingCost(file) }
        let two = lines("{\"type\":\"cost-state\",\"totalCostUSD\":3.5}\n{\"type\":\"user\"}\n{\"type\":\"cost-state\",\"totalCostUSD\":523.3}\n" + far), none = lines("{\"type\":\"user\"}\n")
        try? FileManager.default.removeItem(atPath: file)
        check("cost: a chat opened again goes on from what the CLI wrote last, however far up, and from zero without it", two == 523.3 && none == 0 && SessionStore.startingCost(file) == nil
              && abs(ClaudeEngine.spent(523.91, seen: two) - 0.61) < 0.001, "\(two ?? -1) \(none ?? -1)")
        let count = SessionStore.countsFrom
        check("cost: opened again it counts on from the lower of the two, and a copy from its chat's total", count(523.3, 523.91, false) == 523.3 && count(545, 540, false) == 540 && count(3, nil, false) == 0 && count(545, 540, true) == 545, "")
        let store = AppModel.shared.sessions, a = store.create(provider: .claude, cwd: "/tmp", accountId: "", title: "unit: cost")
        (a.cost, a.costSeen) = (40, 40)
        let copy = store.fork(a, title: "unit: copy"), side = store.sideChat(a)
        check("cost: a copy or a side chat doesn't cost what its chat had cost", copy.costSeen == 40 && copy.cost == 0 && side.costSeen == 40 && side.cost == 0 && ClaudeEngine.spent(41, seen: copy.costSeen) == 1, "\(copy.cost) \(side.cost)")
        store.delete(a)
    }

    /// A chat made from a sub-session, and one that gets its name though its row stood there first.
    private static func below(_ check: Check) {
        let store = AppModel.shared.sessions, a = store.create(provider: .claude, cwd: "/tmp", accountId: "", title: "unit: a sub-session")
        // As an older build wrote it, and once more in today's words.
        a.config.appendSystemPrompt = "Be kind.\n\nYou are a sub-session that another agent in Coworker Code started for one task. Keep the report under 200 words.\n\n" + AgentPrompts.subSession
        a.items = [TItem(kind: .user, text: "Compare them")]
        let k = store.create(provider: .claude, parent: a, kind: .sub, title: "unit: below"), side = store.sideChat(a), at = store.forkAt(a, at: a.items[0].id, kind: .sub, title: "unit: copy", side: false)
        check("sub-sessions: what is made from one isn't told that nobody watches it", [k, side, at].allSatisfy { $0.config.appendSystemPrompt == "Be kind." }, [k, side, at].map(\.config.appendSystemPrompt).joined(separator: " | "))
        check("sub-sessions: one that an agent starts under it is told once", ([k.config.appendSystemPrompt, AgentPrompts.subSession].joined(separator: "\n\n")).components(separatedBy: "You are a sub-session").count == 2
              && AgentPrompts.withoutSub("Say it in the sub-session.\n\nShort.") == "Say it in the sub-session.\n\nShort.", "")
        check("sub-chats: they report to you", SessionStore.subNote.contains("The user reads this themselves") && SessionStore.sideNote.contains("The user reads this themselves"), "")
        // Its chat is in the middle of a command, runs one on a cloud computer and waits for your yes.
        var long = ChecklistTests.call("Bash", #"{"command":"python3 sizes.py","description":"Try different piece sizes"}"#), far = ChecklistTests.call("mcp__heavy__heavy_run", #"{"command":"npx vitest run","folder":"/demo"}"#, out: "The Mac is 60 % busy, above 40 %: runs on Cloudflare."), yes = TItem(kind: .permission)
        (long.status, long.meta["background"], yes.status) = ("running", "1", "pending")
        far.at = Date()
        a.items += [far, yes, long]
        a.state = .running
        let asked = store.sideChat(a), copied = store.fork(a, title: "unit: copied"), chat = Activity.describe(a, elapsed: 5).words
        for c in [asked, copied] { c.items.append(TItem(kind: .user, text: "Can you explain that?")); c.state = .running }
        check("side chats: its line says what it does itself, not what runs in its chat", chat == "Try different piece sizes" && [asked, copied].allSatisfy { Activity.describe($0, elapsed: 5).words == "Working" }, "\(chat) \([asked, copied].map { Activity.describe($0, elapsed: 5).words })")
        check("side chats: nothing of its chat runs or waits for you in it, and its chat goes on", [asked, copied].allSatisfy { c in !c.items.contains { $0.status == "running" || $0.blocks } && CloudComputer.calls(c).isEmpty }
              && a.items.contains { $0.status == "running" } && a.items.contains(where: \.blocks) && CloudComputer.calls(a).count == 1, "")
        var own = ChecklistTests.call("Read", #"{"file_path":"/a/notes.md"}"#)
        own.status = "running"
        asked.items.append(own)
        check("side chats: and its own command shows", Activity.describe(asked, elapsed: 5).words == "Reading notes.md", Activity.describe(asked, elapsed: 5).words)
        for c in [a, asked, copied] { c.state = .idle }
        for c in [asked, copied] { store.delete(c) }
        a.items.removeLast(3)
        // With no account no agent starts.
        let accounts = AppModel.shared.accounts, saved = accounts.setForTests([])
        var named: [AgentSession] = []
        SessionNamer.hook = { named.append($0) }
        ChatFilesTests.wait { await store.spinOff(a, task: "Compare the two voices and tell me which one is warmer", open: false) }
        SessionNamer.hook = nil
        accounts.restoreForTests(saved)
        check("sub-chats: one gets a short name, not your whole first line", named.count == 1 && named.first?.parentId == a.id && named.first?.side == false, "\(named.map(\.title))")
        store.delete(a)
    }

    // MARK: a conversation goes to another account

    private static func transcripts(_ check: Check) {
        let fm = FileManager.default, root = Git.realPath(NSTemporaryDirectory()) + "/cc-transcripts-" + UUID().uuidString
        defer { try? fm.removeItem(atPath: root) }
        let a = root + "/a", b = root + "/b", cwd = root + "/work", dir = "/projects/" + SessionStore.projectFolder(cwd) + "/", id = UUID().uuidString.lowercased()
        var clock = Date().addingTimeInterval(-9000)
        func write(_ home: String, _ text: String, _ name: String? = nil) {
            let p = home + dir + (name ?? id + ".jsonl")
            try? fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            fm.createFile(atPath: p, contents: Data(text.utf8))
            clock += 10
            try? fm.setAttributes([.modificationDate: clock], ofItemAtPath: p)
        }
        func read(_ home: String, _ name: String? = nil) -> String { (try? String(contentsOfFile: home + dir + (name ?? id + ".jsonl"), encoding: .utf8)) ?? "-" }
        func inode() -> Int { (try? fm.attributesOfItem(atPath: b + dir + id + ".jsonl"))?[.systemFileNumber] as? Int ?? 0 }
        func m(_ n: Int) -> String { #"{"type":"user","message":{"content":"message \#(n)"},"uuid":"00000000-0000-4000-8000-\#(String(format: "%012d", n))"}"# + "\n" }
        func move() -> Bool { Transcripts.bring(id, from: [a], to: b, fromCwd: cwd) }

        write(a, m(1) + m(2))
        write(a, "agent", id + "/subagents/agent-1.jsonl")
        write(b, "its own", id + "/subagents/agent-2.jsonl")
        check("moves: the whole conversation is there, with its agents' and what was there", move() && read(b) == m(1) + m(2) && read(b, id + "/subagents/agent-1.jsonl") == "agent" && read(b, id + "/subagents/agent-2.jsonl") == "its own", read(b))
        let was = inode()
        check("moves: unchanged, it isn't copied again", move() && inode() == was && was != 0, "")
        write(a, m(1) + m(2) + m(3))
        check("moves: grown since, the newer one takes its place", move() && inode() != was && read(b) == m(1) + m(2) + m(3), read(b))
        // It went on there too (a move whose copy back failed): nothing of either is lost, and the chat's own last message stays last.
        write(b, m(1) + m(2) + m(31) + m(32))
        check("moves: when both went on, the messages of both are kept", move() && read(b) == m(1) + m(2) + m(31) + m(32) + m(3) && read(a) == m(1) + m(2) + m(3), read(b))
        write(a, m(1) + m(2) + m(3) + m(4))
        check("moves: and once each, however often", move() && read(b) == m(1) + m(2) + m(31) + m(32) + m(3) + m(4), read(b))
        write(b, m(1) + m(2) + m(3) + m(4) + m(5))
        check("moves: one that is further than this one stays", move() && read(b) == m(1) + m(2) + m(3) + m(4) + m(5), read(b))
        write(b, m(1) + m(2) + #"{"type":"user","mess"#)
        check("moves: half a line that was never written to its end isn't kept", move() && read(b) == m(1) + m(2) + m(3) + m(4), read(b))
        check("moves: one that is nowhere can't", !Transcripts.bring(UUID().uuidString, from: [a, b], to: b, fromCwd: cwd) && !Transcripts.bring(id, from: [root + "/none"], to: b, fromCwd: cwd), "")
        // Found under another folder's name only: it goes where this chat's agent looks.
        let c = root + "/c"
        check("moves: into the folder of the chat", Transcripts.bring(id, from: [root + "/none", b], to: c, fromCwd: root + "/none", toCwd: cwd) && read(c) == read(b) && Transcripts.file(id, homes: [root + "/none", c], cwd: cwd) == c + dir + id + ".jsonl", "")

        // What a quit in the middle leaves behind, and what is only named like it.
        write(b, "half", "." + id + "." + UUID().uuidString + ".tmp")
        write(b, "mine", ".notes.tmp")
        func hidden() -> Int { ((try? fm.contentsOfDirectory(atPath: b + dir)) ?? []).filter { $0.hasPrefix(".") }.count }
        // The old copies of the moves above go when nobody waits.
        let end = Date().addingTimeInterval(10)
        while hidden() != 2, Date() < end { ChatFilesTests.settle(0.02) }
        let before = hidden()
        Transcripts.sweep([a, b])
        let young = hidden()
        Transcripts.sweep([a, b], now: Date().addingTimeInterval(7200))
        check("moves: a copy cut off by a quit is cleared away, an hour later", before == 2 && young == 2 && hidden() == 1 && read(b, ".notes.tmp") == "mine", "\(before) \(young) \(hidden())")
        var main = true
        ChatFilesTests.wait { main = await Transcripts.offMain { Thread.isMainThread } }
        check("moves: never on the main thread", !main, "")
    }

    // MARK: Claude Code

    private static func claude(_ mode: String = "default", agent: Bool = false) -> (AgentSession, ClaudeEngine, Sent) {
        let s = AgentSession(provider: .claude, title: "Claude", accountId: "", cwd: "/tmp")
        s.config.permissionMode = mode
        s.startedByAgent = agent
        let e = ClaudeEngine(session: s), sent = Sent()
        s.engine = e
        e.attachForTests { sent.all.append($0) }
        s.state = .running
        return (s, e, sent)
    }

    /// Stop, and the turns nobody sent: recorded from Claude Code 2.1.325 and 2.1.357 with a scripted model behind them.
    private static func claudeTurns(_ check: Check) {
        check("claude: a server in the background may run for hours, and one that hangs doesn't", ClaudeEngine.longRuns.count == 1 && ["BASH_MAX_TIMEOUT_MS"].allSatisfy { (ClaudeEngine.longRuns[$0].flatMap(Double.init) ?? 0) == 8 * 3_600_000 }
              && AgentPrompts.background.contains("stop it once nobody needs it"), "\(ClaudeEngine.longRuns)")
        check("claude: a server that is down holds up no chat for 30 s, the user's the least", ClaudeEngine.serverPatience(unattended: false) == "5000" && ClaudeEngine.serverPatience(unattended: true) == "10000", "")
        let start = #"{"type":"system","subtype":"init","session_id":"s1","tools":[]}"#, end = #"{"type":"result","subtype":"success","result":"ok"}"#
        let cut = #"{"type":"result","subtype":"error_during_execution","is_error":true}"#
        /// Answers the interrupt it was sent: these messages were taken back.
        func taken(_ e: ClaudeEngine, _ sent: Sent, _ ids: [String]) {
            let id = sent.all.last { $0.d("request")?.s("subtype") == "interrupt" }?.s("request_id") ?? "none"
            e.replay(JSONText.encode(["type": "control_response", "response": ["subtype": "success", "request_id": id, "response": ["still_queued": [String](), "cancelled": ids] as JSON] as JSON]))
        }
        func say(_ s: AgentSession, _ e: ClaudeEngine, _ text: String, _ id: String, queued: Bool = false) {
            var it = TItem(kind: .user, text: text)
            it.meta["msg"] = id
            if queued { it.meta["queued"] = "1" }
            s.append(it)
            s.sends += 1
            s.nextMessageUUID = id
            s.state = .running
            e.send(text, images: [])
        }

        // Stop with a message it hasn't read.
        var (s, e, sent) = claude()
        say(s, e, "Build it", "a")
        e.replay(start)
        e.replay(#"{"type":"user","uuid":"a","message":{"role":"user","content":[{"type":"text","text":"Build it"}]}}"#)
        say(s, e, "And the docs", "b", queued: true)
        AppModel.shared.sessions.stop(s)
        check("claude stop: what it hasn't read yet is taken back with the turn", sent.all.last?.d("request")?.s("subtype") == "interrupt" && sent.all.last?.d("request")?.b("cancel_queued") == true, "\(sent.all.last ?? [:])")
        taken(e, sent, ["b"])
        e.replay(cut)
        check("claude stop: and waits over the text box, for you", s.upNext.map(\.text) == ["And the docs"] && s.upNextPaused && !s.items.contains { $0.text == "And the docs" } && s.items.contains { $0.text == "Build it" }
              && s.state == .idle && !s.items.contains { $0.kind == .error }, "\(s.upNext.map(\.text)) \(s.upNextPaused) \(s.state)")
        // Stopped for the Mac's sleep instead: it goes out by itself once the chat goes on.
        (s, e, sent) = claude()
        say(s, e, "Build it", "a")
        e.replay(start)
        say(s, e, "And the docs", "b", queued: true)
        e.interrupt()
        taken(e, sent, ["b"])
        check("claude stop: for the Mac's sleep, it isn't held back", s.upNext.map(\.text) == ["And the docs"] && !s.upNextPaused, "\(s.upNextPaused)")
        // For the Mac's sleep, before it had read a word of what the app sent it (a job's run): that has no row to go back to.
        (s, e, sent) = claude()
        s.append(TItem(kind: .user, text: "Read the mail."))
        (s.turnPrompt, s.nextMessageUUID) = ("Read the mail.\n\nThe mail: invoice 7", "j")
        s.carried = ["j": QueuedMessage(text: s.turnPrompt!)]
        e.send(s.turnPrompt!, images: [])
        SleepGuard.shared.markPaused(s, note: "The Mac is going to sleep: stopped here.")
        e.interrupt()
        taken(e, sent, ["j"])
        check("claude stop: what a job's run was told is kept for when the Mac wakes", s.state == .idle && s.unsaid?.text.hasSuffix("invoice 7") == true && AgentSession(record: s.record).unsaid?.text == s.unsaid?.text && AgentSession(record: s.record).unbegun
              && s.items.last?.text == "The Mac is going to sleep: stopped here.", "\(s.unsaid?.text ?? "-") \(s.items.last?.text ?? "-")")
        s.netPaused = false
        check("claude stop: and only for that long", SleepGuard.shared.takePaused(s.id) && s.unsaid == nil, "\(s.unsaid?.text ?? "-")")
        // The same on the way to the cloud, where the chat isn't marked yet. Of a message of yours only the queue holds it.
        (s, e, sent) = claude()
        s.engineId = "s1"
        CloudHandoff.shared.leaving.insert(s.id)
        say(s, e, "Build it", "k")
        e.interrupt()
        taken(e, sent, ["k"])
        CloudHandoff.shared.leaving.remove(s.id)
        check("claude stop: on the way to the cloud too, it is known that nothing had begun", s.unbegun && s.unsaid == nil && s.upNext.map(\.text) == ["Build it"], "\(s.unbegun) \(s.upNext.map(\.text))")
        // In the middle of a turn there is something to continue.
        (s, e, sent) = claude()
        say(s, e, "Build it", "a")
        e.replay(start)
        SleepGuard.shared.markPaused(s)
        say(s, e, "And the docs", "b", queued: true)
        SleepGuard.shared.markPaused(s)
        e.interrupt()
        taken(e, sent, ["b"])
        check("claude stop: a turn that had begun is one to continue", !s.unbegun && s.upNext.count == 1, "\(s.unbegun)")
        _ = SleepGuard.shared.takePaused(s.id)
        // Stop before it had read even the first one: no result follows.
        (s, e, sent) = claude()
        say(s, e, "Build it", "a")
        AppModel.shared.sessions.stop(s)
        taken(e, sent, ["a"])
        check("claude stop: before it had read anything, the chat is at rest", s.state == .idle && s.upNext.map(\.text) == ["Build it"], "\(s.state)")
        check("claude stop: and a new chat is not an empty one, though its only message was taken back", s.rowCount == 0 && s.engineId == nil && !s.isDraft, "\(s.rowCount)")
        // The same for a chat that went on by itself after a quit: that Stop still holds at the next launch.
        (s, e, sent) = claude()
        (s.engineId, s.wasInterrupted, s.resuming) = ("s1", true, true)
        s.sends += 1
        s.nextMessageUUID = "r"
        e.send(SessionStore.resumePrompt, images: [])
        AppModel.shared.sessions.stop(s)
        taken(e, sent, ["r"])
        check("claude stop: a chat stopped as it went on after a quit doesn't start again at the next launch", s.state == .idle && !AgentSession(record: s.record).wasInterrupted, "\(s.state) \(s.wasInterrupted)")
        // Going on after a quit that ended its background work: the CLI (2.1.358) first closes an empty turn about that work.
        (s, e, sent) = claude()
        (s.engineId, s.wasInterrupted, s.resuming) = ("s1", true, true)
        s.sends += 1
        s.sending(OnItsWay(id: "r", text: SessionStore.leftPrompt, opens: true))
        s.state = .running
        s.nextMessageUUID = "r"
        e.send(SessionStore.leftPrompt, images: [])
        let empty = #"{"type":"result","subtype":"success","is_error":false,"num_turns":0,"result":"","stop_reason":null,"origin":{"kind":"task-notification"}}"#
        e.replay(empty)
        check("claude: an empty turn about work that a quit ended is not the end of the one it was asked for", s.state == .running && s.resuming && s.onItsWay.map(\.id) == ["r"] && !s.items.contains { $0.kind == .result }, "\(s.state) \(s.onItsWay.count)")
        e.replay(#"{"type":"user","uuid":"r","isReplay":true,"message":{"role":"user","content":"go on"}}"#)
        e.replay(#"{"type":"result","subtype":"success","is_error":false,"num_turns":1,"result":"Done"}"#)
        check("claude: that one ends as ever", s.state == .idle && !s.resuming && !s.wasInterrupted && s.onItsWay.isEmpty && s.items.filter { $0.kind == .result }.count == 1, "\(s.state)")
        s.state = .running
        e.replay(empty)
        check("claude: with nothing on its way, an empty turn is an end like any other", s.state == .idle, "\(s.state)")
        // Written after the Stop: that one is on its way.
        (s, e, sent) = claude()
        say(s, e, "Build it", "a")
        AppModel.shared.sessions.stop(s)
        say(s, e, "No, test it", "c")
        taken(e, sent, ["a"])
        e.replay(#"{"type":"system","subtype":"session_state_changed","state":"idle"}"#)
        check("claude stop: what you write next is not stopped with it", s.state == .running && s.items.last?.text == "No, test it" && s.upNext.map(\.text) == ["Build it"], "\(s.state)")

        // Turns it starts itself.
        (s, e, sent) = claude()
        e.replay(start); e.replay(end)
        let rested = s.state == .idle
        e.replay(start)
        check("claude: a turn it starts by itself shows as one, with its Stop", rested && s.state == .running && s.turnStart.map { Date().timeIntervalSince($0) < 5 } == true, "\(s.state)")
        e.replay(end)
        check("claude: and ends like one", s.state == .idle, "\(s.state)")
        e.replay(start)
        e.replay(#"{"type":"system","subtype":"session_state_changed","state":"idle"}"#)
        check("claude: it is over when Claude Code says it has nothing left to do", s.state == .idle, "\(s.state)")
        s.state = .running
        s.nextMessageUUID = "z"
        e.send("Hi", images: [])
        e.replay(#"{"type":"system","subtype":"session_state_changed","state":"idle"}"#)
        check("claude: said of the turn before, it doesn't end the next one", s.state == .running, "\(s.state)")

        // Alarms.
        func call(_ e: ClaudeEngine, _ id: String, _ name: String, _ input: String, _ out: String = "ok") {
            e.replay(#"{"type":"assistant","message":{"id":"m\#(id)","content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]}}"#)
            e.replay(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"\#(out)"}]}}"#)
        }
        (s, e, sent) = claude()
        call(e, "1", "Monitor", #"{"command":"tail -f log"}"#)
        check("claude alarms: a watch is background work, not an alarm that stays for ever", !e.expectsWake && e.wakesAt == nil, "")
        call(e, "2", "ScheduleWakeup", #"{"delaySeconds":600}"#)
        let in10 = e.wakesAt?.timeIntervalSinceNow ?? 0
        check("claude alarms: a wake-up is one until it has gone off", in10 > 600 && in10 < 720 && e.expectsWake, "\(in10)")
        call(e, "3", "ScheduleWakeup", #"{"delaySeconds":3000}"#)
        check("claude alarms: one that is far off keeps the CLI, and the goal goes on meanwhile", e.wakesAt != nil && !e.expectsWake, "")
        call(e, "4", "ScheduleWakeup", #"{"stop":true}"#)
        check("claude alarms: called off, there is none", e.wakesAt == nil, "")
        call(e, "5", "CronCreate", #"{"cron":"7 9 * * *","prompt":"look"}"#, "Scheduled recurring job cf0ebb12 (Every day at 9:07 AM). Next run: Dec 24 9:37am. Session-only (not written to disk, dies when Claude exits).")
        let daily = e.wakesAt != nil && !e.expectsWake
        call(e, "6", "CronDelete", #"{"id":"cf0ebb12"}"#, "Cancelled job cf0ebb12.")
        check("claude alarms: a schedule lasts until it is dropped", daily && e.wakesAt == nil, "")
        let soon = DateFormatter()
        soon.locale = Locale(identifier: "en_US_POSIX")
        soon.dateFormat = "MMM d h:mma"
        func once(_ d: Date) -> String { "Scheduled one-shot task 87df39af (26 0 24 12 *). Next run: \(soon.string(from: d).replacingOccurrences(of: "AM", with: "am").replacingOccurrences(of: "PM", with: "pm")). Session-only." }
        call(e, "7", "CronCreate", #"{"cron":"26 0 24 12 *","prompt":"look","recurring":false}"#, once(Date().addingTimeInterval(900)))
        let one = e.wakesAt?.timeIntervalSinceNow ?? 0
        check("claude alarms: a schedule for one time is over after it", one > 780 && one < 1080, "\(one)")
        let now = ISO8601DateFormatter().date(from: "2026-12-31T21:00:00Z")!
        check("claude alarms: its time is read, the turn of the year too", ClaudeEngine.nextRun("Next run: Jan 1 12:26am.", now: now).map { $0 > now && $0.timeIntervalSince(now) < 86_400 } == true && ClaudeEngine.nextRun("no time here", now: now) == nil, "")
    }

    private static func claudeAsks(_ check: Check) {
        func chat(_ mode: String = "default", agent: Bool = false) -> (AgentSession, ClaudeEngine, Sent) { claude(mode, agent: agent) }
        func reply(_ sent: Sent) -> JSON { sent.all.last?.d("response")?.d("response") ?? [:] }
        let ask = #"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"AskUserQuestion","input":{"questions":[{"question":"Which colour?","header":"Colour","multiSelect":false,"options":[{"label":"Red","description":""},{"label":"Blue","description":""}]}]}}}"#

        var (s, e, sent) = chat("bypassPermissions")
        e.replay(ask)
        check("claude: its question waits for you, Bypass or not", s.state == .waiting && s.items.last.flatMap(AskForm.read)?.oneClick == true && sent.all.isEmpty, "\(s.state)")
        e.answer(s.items.last!.id, ["Which colour?": ["Blue"]])
        let r = reply(sent)
        check("claude: the answer goes back in its own shape", r.s("behavior") == "allow" && r.d("updatedInput")?.d("answers")?.s("Which colour?") == "Blue"
              && (r.d("updatedInput")?.a("questions") as? [JSON])?.count == 1 && s.state == .running && s.items.last?.text == "Blue", "\(r)")
        e.replay(ask.replacingOccurrences(of: "r1", with: "r2"))
        e.answer(s.items.last!.id, nil)
        check("claude: skipped, it goes on by itself", reply(sent).s("behavior") == "deny" && reply(sent).s("message") == AskForm.skipped, "\(reply(sent))")
        e.replay(ask.replacingOccurrences(of: "r1", with: "r2b"))
        s.mutate(s.items.last!.id) { $0.meta["unanswered"] = "1" }
        e.answer(s.items.last!.id, nil)
        check("claude: left alone, it hears that nobody answered yet, not that you skipped it", reply(sent).s("message") == AskForm.unanswered, "\(reply(sent))")
        e.replay(ask.replacingOccurrences(of: "r1", with: "r3"))
        e.replay(#"{"type":"control_cancel_request","request_id":"r3"}"#)
        check("claude: a question it withdrew closes, and the chat isn't left waiting", s.items.last?.status == "stopped" && s.state == .running, "\(s.state)")

        e.replay(#"{"type":"control_request","request_id":"r4","request":{"subtype":"elicitation","mcp_server_name":"shop","display_name":"Shop","message":"Colour?","mode":"form","requested_schema":{"type":"object","required":["n"],"properties":{"n":{"type":"integer"}}}}}"#)
        e.answer(s.items.last!.id, ["n": ["3"]])
        check("claude: what an MCP server asks is answered with its types", reply(sent).s("action") == "accept" && reply(sent).d("content")?["n"] as? Int == 3 && s.items.last?.toolName == "Shop", "\(reply(sent))")
        e.replay(#"{"type":"control_request","request_id":"r5","request":{"subtype":"elicitation","mcp_server_name":"computer","message":"Allow Claude to use TextEdit?"}}"#)
        check("claude: a yes is given with Bypass on", reply(sent).s("action") == "accept" && s.state == .running, "\(reply(sent))")

        (s, e, sent) = chat()
        e.replay(#"{"type":"control_request","request_id":"r5","request":{"subtype":"elicitation","mcp_server_name":"computer","message":"Allow Claude to use TextEdit?"}}"#)
        check("claude: and asked for without it", sent.all.isEmpty && s.items.last.flatMap(AskForm.read)?.fields.first?.options.map(\.label) == ["Allow"] && s.state == .waiting, "")
        e.answer(s.items.last!.id, ["ok": ["allow"]])
        check("claude: a tool allowed that way hears yes", reply(sent).s("action") == "accept" && reply(sent).d("content")?.isEmpty == true, "\(reply(sent))")
        e.replay(#"{"type":"control_request","request_id":"r6","request":{"subtype":"can_use_tool","tool_name":"ExitPlanMode","input":{"plan":"1. Read\n2. Write"}}}"#)
        check("claude: a plan is shown as a plan", s.items.last?.meta["plan"] == "1. Read\n2. Write" && s.items.last?.toolInput == nil, "")
        e.respond(permission: s.items.last!.id, allow: true, always: false)
        check("claude: approved, it goes back whole", reply(sent).s("behavior") == "allow" && reply(sent).d("updatedInput")?.s("plan") == "1. Read\n2. Write", "\(reply(sent))")
        e.replay(#"{"type":"control_request","request_id":"r7","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"ls"},"permission_suggestions":[{"type":"addRules"}]}}"#)
        check("claude: a command still asks before it runs", s.state == .waiting && s.items.last?.meta["canAlways"] == "1" && s.items.last?.toolName == "Bash", "")

        (s, e, sent) = chat(agent: true)
        e.replay(ask)
        check("claude: a sub-session's question never waits: it decides itself", reply(sent).s("message") == AskForm.nobody && s.state == .running && s.items.last?.status == "denied", "\(reply(sent))")
        s.madeYours()
        e.replay(ask.replacingOccurrences(of: "r1", with: "r8"))
        check("claude: once you wrote in it, its question waits for you", s.state == .waiting && s.items.last?.status == "pending", "\(s.state)")

        // A picture from a tool, and the alarm it sets itself.
        (s, e, sent) = chat()
        e.replay(#"{"type":"assistant","message":{"id":"m","content":[{"type":"tool_use","id":"tu","name":"mcp__computer__screenshot","input":{}}]}}"#)
        check("claude: a plain tool needs no waking", !e.expectsWake, "")
        let lifted = ToolImages.lift(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "tu", "content": [["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": png()]]]]]]])
        e.replay(JSONText.encode(lifted))
        let shot = s.items.last
        check("claude: a tool's picture is a picture", shot.map(Attachments.paths)?.count == 1 && shot?.status == "done", "")
        shot.map(Attachments.paths)?.forEach { try? FileManager.default.removeItem(atPath: $0) }
        e.replay(#"{"type":"assistant","message":{"id":"m2","content":[{"type":"tool_use","id":"tw","name":"ScheduleWakeup","input":{"delaySeconds":600}}]}}"#)
        check("claude: a chat with an alarm set is not put to sleep", e.expectsWake, "")
    }

    /// What waits for you, or takes long, holds the chat up no longer. Recorded from Claude Code 2.1.358 on 1 Jan 2027.
    private static func claudeAside(_ check: Check) {
        let store = AppModel.shared.sessions
        let start = #"{"type":"system","subtype":"init","session_id":"s1","tools":[]}"#, end = #"{"type":"result","subtype":"success","result":"ok"}"#
        func use(_ id: String, _ name: String, _ input: JSON, parent: String? = nil) -> String {
            var m: JSON = ["type": "assistant", "message": ["id": "m-" + id, "content": [["type": "tool_use", "id": id, "name": name, "input": input] as JSON]] as JSON]
            if let parent { m["parent_tool_use_id"] = parent }
            return JSONText.encode(m)
        }
        func task(_ word: String, _ id: String, _ more: JSON = [:]) -> String {
            JSONText.encode((["type": "system", "subtype": "task_" + word, "task_id": "t-" + id, "tool_use_id": id] as JSON).merging(more) { $1 })
        }
        func gave(_ id: String, _ text: String) -> String {
            JSONText.encode(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "content": text] as JSON]] as JSON] as JSON)
        }
        func read(_ id: String) -> String { #"{"type":"user","uuid":""# + id + #"","message":{"role":"user","content":[{"type":"text","text":"done"}]}}"# }
        func say(_ s: AgentSession, _ e: ClaudeEngine, _ id: String, byProgram: Bool? = nil) {
            var it = TItem(kind: .user, text: "done")
            (it.meta["msg"], it.meta["queued"]) = (id, "1")
            s.append(it)
            s.nextMessageUUID = id
            e.send("done", images: [])
            store.readNow(s, id, [QueuedMessage(text: "done", byProgram: byProgram)])
        }
        /// The calls it was told to go on without.
        func moved(_ sent: Sent) -> [String] { sent.all.compactMap { $0.d("request") }.filter { $0.s("subtype") == "background_tasks" }.map { $0.s("tool_use_id") ?? "all" } }
        func row(_ s: AgentSession, _ id: String) -> TItem? { s.items.first { $0.id == id } }

        check("meanwhile: what waits for somebody goes on beside the chat, and the agent knows it", ClaudeEngine.aside == ["CLAUDE_AUTO_BACKGROUND_TASKS": "1"] && AgentPrompts.background.contains("What waits for the user"), "")

        // A password window.
        func asked() -> (AgentSession, ClaudeEngine, Sent) {
            let c = claude()
            c.1.replay(start)
            c.1.replay(use("pw", "mcp__driver__fill_password", ["label": "Shop, ada@shop.example"]))
            c.1.replay(task("started", "pw", ["task_type": "mcp_task", "description": "driver/fill_password", "is_backgrounded": true]))
            c.1.replay(gave("pw", "MCP tool fill_password started server-side task 7. It was moved to the background as task t-pw."))
            c.1.replay(task("progress", "pw", ["description": "driver/fill_password", "summary": "Waiting for the user: password for Shop"]))
            return c
        }
        let words = "Waits for your password: Shop, ada@shop.example"
        var (s, e, sent) = asked()
        check("meanwhile: a password window stands open and the chat works on", s.state == .running && row(s, "pw")?.wantsPassword == true && row(s, "pw")?.toolOutput == nil && row(s, "pw")?.meta["progress"] == "Waiting for the user: password for Shop",
              "\(s.state) \(row(s, "pw")?.toolOutput ?? "-") \(row(s, "pw")?.meta ?? [:])")
        check("meanwhile: you see that it asks you, and whose password", s.hasOpenQuestion && NeedsYouScan.entries(s, isJob: false).map(\.need) == [words], "\(NeedsYouScan.entries(s, isJob: false).map(\.need))")
        e.replay(end)
        check("meanwhile: its turn over, it still waits for you, and its agent isn't put to sleep", s.state == .idle && s.hasOpenQuestion && !SessionStore.idle(s) && Activity.describe(s, elapsed: 0).words == words, Activity.describe(s, elapsed: 0).words)
        s.closeLater()
        check("meanwhile: what you write doesn't close the window", s.hasOpenQuestion && row(s, "pw")?.status == "running", "")
        e.replay(task("progress", "pw", ["description": "driver/fill_password", "summary": "Filled in and sent."]))
        e.replay(task("updated", "pw", ["patch": ["status": "completed"]]))
        e.replay(task("notification", "pw", ["status": "completed", "summary": "driver/fill_password completed"]))
        check("meanwhile: typed, its row says how it ended and nothing asks any more", row(s, "pw")?.status == "done" && row(s, "pw")?.toolOutput == "Filled in and sent." && !s.hasOpenQuestion && s.background == 0 && NeedsYouScan.entries(s, isJob: false).isEmpty,
              "\(row(s, "pw")?.status ?? "-") \(row(s, "pw")?.toolOutput ?? "-")")
        (s, e, sent) = asked()
        e.replay(task("updated", "pw", ["patch": ["status": "failed"]]))
        e.replay(task("notification", "pw", ["status": "failed", "summary": "The page was closed."]))
        check("meanwhile: failed, it says why", row(s, "pw")?.status == "failed" && row(s, "pw")?.toolOutput == "The page was closed." && !s.hasOpenQuestion, "\(row(s, "pw")?.toolOutput ?? "-")")
        (s, e, sent) = asked()
        e.replay(exit: 0)
        check("meanwhile: the window is gone with its agent", row(s, "pw")?.status == "stopped" && !s.hasOpenQuestion, "\(row(s, "pw")?.status ?? "-")")

        // What you write while a command runs.
        ClaudeEngine.patience = 0.02
        defer { ClaudeEngine.patience = 2 }
        func runs(own: Bool = true) -> (AgentSession, ClaudeEngine, Sent) {
            let c = claude()
            c.1.replay(start)
            c.1.replay(use("b1", "Bash", ["command": "sleep 600"]))
            c.1.replay(task("started", "b1", ["task_type": "local_bash", "is_backgrounded": false, "owned_by_subagent": !own]))
            return c
        }
        (s, e, sent) = runs()
        say(s, e, "m1"); ChatFilesTests.settle(0.06)
        check("meanwhile: what you write is read at once, the command goes on in the background", moved(sent) == ["b1"], "\(moved(sent))")
        e.replay(task("updated", "b1", ["patch": ["is_backgrounded": true]]))
        e.replay(gave("b1", "Command was manually backgrounded by user with ID: t-b1. Output is being written to: /tmp/t-b1.output"))
        e.replay(read("m1"))
        check("meanwhile: and its row runs on", row(s, "b1")?.status == "running" && s.background == 1 && s.items.last { $0.kind == .user }?.meta["queued"] == nil, "\(row(s, "b1")?.status ?? "-") \(s.background)")
        say(s, e, "m2"); ChatFilesTests.settle(0.06)
        check("meanwhile: once in the background it is left alone", moved(sent) == ["b1"], "\(moved(sent))")
        (s, e, sent) = runs()
        say(s, e, "m1", byProgram: true); ChatFilesTests.settle(0.06)
        check("meanwhile: what a program writes waits for the command", moved(sent).isEmpty, "\(moved(sent))")
        (s, e, sent) = runs()
        say(s, e, "m1")
        // As Claude Code says it: first that it is over, then what it gave.
        e.replay(task("notification", "b1", ["status": "completed", "summary": "Sleeps"]))
        e.replay(gave("b1", "ok")); e.replay(read("m1")); ChatFilesTests.settle(0.06)
        check("meanwhile: over in a moment, nothing is moved", moved(sent).isEmpty && row(s, "b1")?.status == "done" && row(s, "b1")?.toolOutput == "ok" && s.background == 0,
              "\(moved(sent)) \(row(s, "b1")?.status ?? "-") \(row(s, "b1")?.toolOutput ?? "-") \(s.background)")
        (s, e, sent) = runs(own: false)
        say(s, e, "m1"); ChatFilesTests.settle(0.06)
        check("meanwhile: what an agent of its own runs isn't touched", moved(sent).isEmpty, "\(moved(sent))")
        // Claude Code says that a command runs only after some seconds.
        (s, e, sent) = claude()
        e.replay(start)
        e.replay(use("b2", "Bash", ["command": "sleep 600"]))
        say(s, e, "m1"); ChatFilesTests.settle(0.06)
        let early = moved(sent)
        e.replay(task("started", "b2", ["task_type": "local_bash", "is_backgrounded": false])); ChatFilesTests.settle(0.4)
        check("meanwhile: written just as it began, too", early.isEmpty && moved(sent) == ["b2"], "\(early) \(moved(sent))")

        // A question of its own that nobody answers.
        ClaudeEngine.standsStill = 0.05
        defer { ClaudeEngine.standsStill = 30 }
        let ask = #"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"AskUserQuestion","input":{"questions":[{"question":"Which colour?","header":"Colour","multiSelect":false,"options":[{"label":"Red","description":""},{"label":"Blue","description":""}]}]}}}"#
        (s, e, sent) = claude()
        e.replay(start); e.replay(ask)
        let card = s.items.last!, waited = s.state == .waiting && sent.all.isEmpty
        ChatFilesTests.settle(0.1)
        let r = sent.all.last?.d("response")?.d("response") ?? [:]
        let heard = r.s("behavior") == "deny" && r.s("message") == AskForm.meanwhile, needs: [String] = NeedsYouScan.entries(s, isJob: false).map(\.need)
        check("meanwhile: nobody answers its question: it goes on, and the question stays open", waited && heard && s.state == .running && s.items.last?.asksLater == true && s.hasOpenQuestion && needs == ["Which colour?"],
              "\(waited) \(s.state) \(needs) \(r)")
        s.reply(card, ["Which colour?": ["Blue"]])
        check("meanwhile: your answer counts, also from a card drawn before that", s.items.last?.status == "answered" && s.items.last?.text == "Blue" && !s.hasOpenQuestion && sent.all.count == 1, "\(s.items.last?.status ?? "-") \(sent.all.count)")
        // You write instead of picking.
        ClaudeEngine.standsStill = 30
        func open(_ request: String) { (s, e, sent) = claude(); e.replay(start); e.replay(request) }
        func question() -> TItem? { s.items.first { $0.kind == .permission } }
        open(ask); say(s, e, "m1")
        let hears = sent.all.last?.d("response")?.d("response") ?? [:]
        check("meanwhile: you write instead of picking: it reads that at once, and its question closes", hears.s("behavior") == "deny" && hears.s("message") == AskForm.wrote && question()?.status == "denied" && question()?.text.hasPrefix("You wrote instead") == true
              && s.state == .running && !s.hasOpenQuestion && NeedsYouScan.entries(s, isJob: false).isEmpty, "\(s.state) \(question()?.status ?? "-") \(hears)")
        open(ask); say(s, e, "m1", byProgram: true)
        let program = question()?.blocks == true
        store.readNow(s, "m1", [QueuedMessage(text: "done")], answers: true)
        check("meanwhile: what a program writes, or your answer to another question, leaves it open", program && question()?.blocks == true && s.state == .waiting, "\(program) \(s.state)")
        open(#"{"type":"control_request","request_id":"r5","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"ls"}}}"#); say(s, e, "m1")
        let yes = question()?.blocks == true && s.state == .waiting
        open(#"{"type":"control_request","request_id":"r6","request":{"subtype":"elicitation","mcp_server_name":"shop","message":"Colour?","mode":"form","requested_schema":{"type":"object","properties":{"n":{"type":"integer"}}}}}"#); say(s, e, "m1")
        check("meanwhile: what needs your yes, and what a server asks, isn't answered by a message", yes && question()?.blocks == true && s.state == .waiting, "\(yes) \(s.state)")
        ClaudeEngine.standsStill = 0.05

        // While you read it, or are half through your answer, it stands still.
        let model = AppModel.shared, front = model.isFront, picked = model.selection
        defer { model.isFront = front; model.selection = picked }
        (s, e, sent) = claude()
        e.replay(start); e.replay(ask)
        let it = s.items.last!.id
        s.mutate(it) { $0.at = Date().addingTimeInterval(60) }
        model.isFront = { true }; model.selection = .session(s.id); ChatFilesTests.settle(0.15)
        let reads = sent.all.isEmpty && s.state == .waiting
        model.isFront = { false }; s.answering = Date().addingTimeInterval(60); ChatFilesTests.settle(0.15)
        let types = sent.all.isEmpty && s.state == .waiting
        s.answering = nil; ChatFilesTests.settle(0.15)
        check("meanwhile: in front of you, or while you answer, it stands still; then it goes on", reads && types && sent.all.count == 1 && s.hasOpenQuestion, "\(reads) \(types) \(sent.all.count)")
        e.replay(#"{"type":"assistant","message":{"id":"m9","content":[{"type":"text","text":"The rest is done. I wait for the colour."}]}}"#)
        let under = s.items.last?.kind == .assistant
        e.replay(end)
        check("meanwhile: its turn over, the open question stands last, where you see it", under && s.items.last?.id == it && s.items.last?.asksLater == true && s.items.filter { $0.id == it }.count == 1 && s.state == .idle, "\(s.items.map(\.kind))")
        (s, e, sent) = claude()
        e.replay(start); e.replay(ask)
        e.answer(s.items.last!.id, ["Which colour?": ["Red"]]); ChatFilesTests.settle(0.1)
        check("meanwhile: answered in time, it hears only the answer", sent.all.count == 1 && s.items.last?.status == "answered" && !s.hasOpenQuestion, "\(sent.all.count)")
        (s, e, sent) = claude()
        e.replay(#"{"type":"control_request","request_id":"r4","request":{"subtype":"elicitation","mcp_server_name":"shop","message":"Colour?","mode":"form","requested_schema":{"type":"object","properties":{"n":{"type":"integer"}}}}}"#); ChatFilesTests.settle(0.1)
        check("meanwhile: what a server asks waits for you, for it can't go on without", sent.all.isEmpty && s.state == .waiting, "\(sent.all.count)")
    }

    // MARK: the chat and its agent

    /// Messages written while the agent starts: the chat's gate is held here, as a start holds it.
    private static func order(_ check: Check) {
        let store = AppModel.shared.sessions, home = NSTemporaryDirectory() + "cc-order-units"
        let a = Account(id: "antigravity:" + home, provider: .antigravity, home: home, host: nil, name: "g", email: "g@test.example")
        let saved = AppModel.shared.accounts.setForTests([a])
        var made: [AgentSession] = []
        defer { for s in made { store.delete(s) }; AppModel.shared.accounts.restoreForTests(saved) }
        func chat() -> (AgentSession, GoalTests.Paper) {
            let s = store.create(provider: .antigravity, cwd: "/tmp", accountId: a.id, title: "Order"), e = GoalTests.Paper()
            s.engine = e
            s.engineId = "x"
            s.persistent = false
            made.append(s)
            return (s, e)
        }
        func write(_ s: AgentSession, _ t: String) { Task { await store.send(s, t) }; drain() }

        var (s, e) = chat()
        s.persistent = true
        ChatFilesTests.wait { await s.gate.enter() }
        for t in ["one", "two", "three"] { write(s, t) }
        let held = e.sent.isEmpty && s.state == .starting && s.items.map(\.text) == ["one", "two", "three"]
        s.gate.leave(); drain()
        check("order: what you write while the agent starts reaches it, in order", held && e.sent.map { String($0.prefix(5)).trimmed } == ["one", "two", "three"] && s.state == .running, "\(held) \(e.sent.map { $0.prefix(5) })")
        check("order: the first one carries how goals work", e.sent.first?.contains("<goal>") == true && e.sent.last == "three", "")

        (s, e) = chat()
        ChatFilesTests.wait { await s.gate.enter() }
        write(s, "wrong")
        store.stop(s)
        let stopped = s.state == .idle && s.items.last?.text.hasPrefix("Stopped before the message") == true
        write(s, "right")
        s.gate.leave(); drain()
        check("order: Stop while it starts takes back what was sent, not what you write next", stopped && e.sent == ["right"] && s.state == .running, "\(stopped) \(e.sent)")

        (s, e) = chat()
        ChatFilesTests.wait { await s.gate.enter() }
        write(s, "one"); write(s, "two")
        s.state = .failed("no sign-in")
        s.gate.leave(); drain()
        check("order: a start that failed failed for each message that waited for it", e.sent.isEmpty && s.state.isFailed, "\(e.sent) \(s.state)")
        write(s, "again")
        check("order: and the next one gets a try of its own", e.sent == ["again"], "\(e.sent)")

        // Taken back before it was read: how goals work was in it, so the next one says it.
        (s, e) = chat()
        s.persistent = true
        /// What the CLI does with the last message when it hadn't read it.
        func takeBack(_ s: AgentSession) {
            if let id = s.items.last?.id { s.mutate(id) { $0.meta["msg"] = "last" } }
            store.stop(s)
            store.handBack(s, ["last"])
            s.state = .idle
        }
        write(s, "Build it")
        let told = e.sent.last?.contains("<goal>") == true && s.briefed
        takeBack(s)
        write(s, "Build it, with tests")
        check("order: a message taken back takes nothing with it that the agent has to know", told && e.sent.count == 2 && e.sent.last?.contains("<goal>") == true, "\(told) \(e.sent.map { $0.prefix(30) })")
        // The first message of a new chat, taken back: the chat stays, on disk too.
        (s, e) = chat()
        s.engineId = nil
        write(s, "Only this")
        takeBack(s)
        store.saveNow(all: true); store.flushSaves()
        let kept = SessionStore().session(s.id)
        check("order: a new chat whose only message was taken back is kept, with the message", s.rowCount == 0 && !s.isDraft && kept?.upNext.map(\.text) == ["Only this"], "\(kept?.upNext.map(\.text) ?? [])")

        // An approval is open, and you write instead of clicking: it still waits for you.
        (s, e) = chat()
        var card = TItem(id: "perm-w", kind: .permission)
        card.toolName = "Bash"
        card.status = "pending"
        s.append(card)
        s.state = .waiting
        write(s, "use pnpm")
        check("order: a message written over an open approval leaves the chat waiting for you", e.sent == ["use pnpm"] && s.state == .waiting && NeedsYouScan.entries(s, isJob: false).map(\.kind) == [.permission], "\(s.state)")
        s.mutate(card.id) { $0.status = "allowed" }
        write(s, "and npm")
        check("order: once it is answered, the chat works", s.state == .running, "\(s.state)")

        // Two questions left open: answering one leaves the other.
        (s, e) = chat()
        for i in 1...2 {
            var q = TItem(id: "later-\(i)", kind: .permission)
            q.meta["ask"] = AskForm(fields: [AskForm.Field(id: "q0", question: "Question \(i)?", kind: .one, options: [AskForm.Option(label: "Yes")])]).text
            q.meta["later"] = "1"
            q.status = "pending"
            s.append(q)
            s.asksLater.insert(q.id)
        }
        s.reply(s.items[0], ["q0": ["Yes"]]); drain()
        check("ask: answering one open question leaves the other", e.sent == ["Question 1?\nYes"] && s.items[0].status == "answered" && s.items[1].status == "pending" && s.asksLater == ["later-2"], "\(s.items.map { $0.status ?? "" })")
        s.state = .idle
        write(s, "never mind")
        check("ask: any other message closes it", s.items[1].status == "stopped" && s.asksLater.isEmpty, "\(s.items[1].status ?? "")")

        // The MCPs page reads the servers' states from chats out of use as well.
        var info = InitInfo()
        info.mcp = ["mail": "needs-auth", "shop": "failed"]
        info.tools = ["a", "b"]
        check("a chat out of use keeps what its MCP servers said, without their tools", info.slim.mcp == info.mcp && info.slim.tools.isEmpty, "")
    }

    /// What an agent may do without asking goes along when its work goes to another provider.
    private static func modes(_ check: Check) {
        func config(_ p: Provider, _ mode: String, _ sandbox: String = "workspace-write") -> SessionConfig {
            var c = SessionConfig()
            if p == .codex { c.approval = mode; c.sandbox = sandbox } else { c.permissionMode = mode }
            return c
        }
        func moved(_ from: Provider, _ mode: String, _ sandbox: String = "workspace-write", to: Provider) -> String {
            var c = SessionConfig()
            PermissionModes.carry(config(from, mode, sandbox), from: from, into: &c, for: to)
            return to == .codex ? c.approval + "/" + c.sandbox : c.permissionMode
        }
        check("modes: Claude Code's go to Codex", moved(.claude, "default", to: .codex) == "on-request/workspace-write" && moved(.claude, "acceptEdits", to: .codex) == "on-request/workspace-write"
              && moved(.claude, "plan", to: .codex) == "on-request/read-only" && moved(.claude, "bypassPermissions", to: .codex) == "never/danger-full-access", "")
        check("modes: and Codex's to Claude Code", moved(.codex, "on-request", to: .claude) == "default" && moved(.codex, "untrusted", to: .claude) == "default" && moved(.codex, "never", to: .claude) == "default"
              && moved(.codex, "on-request", "read-only", to: .claude) == "plan" && moved(.codex, "never", "danger-full-access", to: .claude) == "bypassPermissions", "")
        check("modes: Antigravity's names aren't Claude Code's", moved(.antigravity, "accept-edits", to: .claude) == "acceptEdits" && moved(.antigravity, "auto", to: .claude) == "acceptEdits"
              && moved(.claude, "acceptEdits", to: .antigravity) == "accept-edits" && moved(.antigravity, "plan", to: .codex) == "on-request/read-only", "")
        let all: [(Provider, String)] = [(.claude, "default"), (.claude, "plan"), (.claude, "acceptEdits"), (.antigravity, "auto"), (.antigravity, "default"), (.codex, "untrusted"), (.codex, "on-request")]
        check("modes: none that asks becomes one that doesn't", all.allSatisfy { from, mode in Provider.allCases.allSatisfy { to in
            var c = SessionConfig()
            PermissionModes.carry(config(from, mode), from: from, into: &c, for: to)
            return PermissionModes.kind(c, to) != .bypass && (to == .codex || PermissionModes.list(to).contains { $0.id == c.permissionMode })
        } }, "")

        // A program may ask for less than a new chat would have had, never for more.
        func held(_ p: Provider, _ mode: String, _ sandbox: String = "workspace-write", to word: String) -> String {
            var c = config(p, mode, sandbox)
            PermissionModes.hold(&c, to: word, for: p)
            return p == .codex ? c.approval + "/" + c.sandbox : c.permissionMode
        }
        let free = ["edits", "ask", "plan"].map { held(.claude, "bypassPermissions", to: $0) }, asks = ["edits", "ask", "plan"].map { held(.claude, "default", to: $0) }
        check("modes: a request makes a free chat stricter", free == ["acceptEdits", "default", "plan"], "\(free)")
        check("modes: and never one that asks or only plans freer", asks == ["default", "default", "plan"] && ["edits", "ask", "plan"].allSatisfy { held(.claude, "plan", to: $0) == "plan" }, "\(asks)")
        check("modes: a word it doesn't know means ask", held(.claude, "bypassPermissions", to: "bypassPermissions") == "default" && held(.claude, "acceptEdits", to: "") == "default" && held(.claude, "plan", to: "free") == "plan", "")
        check("modes: the same on the other providers", held(.codex, "never", "danger-full-access", to: "edits") == "on-request/workspace-write" && held(.codex, "never", "danger-full-access", to: "plan") == "on-request/read-only"
              && held(.codex, "untrusted", to: "edits") == "untrusted/workspace-write" && held(.antigravity, "auto", to: "edits") == "auto" && held(.antigravity, "auto", to: "ask") == "default", "")

        // The ways work gets to the other provider.
        let store = AppModel.shared.sessions
        var made: [AgentSession] = []
        defer { for s in made { store.delete(s) } }
        let s = store.create(provider: .claude, cwd: "/tmp", title: "Asks")
        made.append(s)
        s.config.permissionMode = "default"
        s.append(TItem(kind: .user, text: "Hi"))
        let kid = store.create(provider: .codex, parent: s, kind: .sub, title: "Kid")
        check("modes: a sub-session on the other provider asks like its parent", PermissionModes.current(kid).short == "Ask" && kid.config.sandbox == "workspace-write", "\(kid.config.approval) \(kid.config.sandbox)")
        let id = UUID()
        AppModel.shared.subs.apply(SessionRequest(op: "start", id: id, parent: s.id, title: "Opened", provider: .codex, cwd: "/tmp", root: true, open: false))
        let opened = store.session(id)
        opened.map { made.append($0) }
        check("modes: so does a chat its agent opens", opened.map { PermissionModes.current($0).short } == "Ask", "\(opened?.config.approval ?? "-")")
        store.switchProvider(s, to: .codex, model: "gpt-6-astra")
        check("modes: a chat that asks still does with a model of the other provider, and says so", s.config.approval == "on-request" && s.config.sandbox == "workspace-write" && s.items.last?.text.hasSuffix("Permissions: Ask.") == true, "\(s.config.approval) \(s.items.last?.text ?? "")")
        store.switchProvider(s, to: .claude, model: "claude-opus-5-5")
        check("modes: and back again", s.config.permissionMode == "default", s.config.permissionMode)
    }

    /// Codex is started without npm's Node program in front of it, where it lies as npm puts it; else as it was found.
    private static func codexItself(_ check: Check) {
        let fm = FileManager.default, base = fm.temporaryDirectory.appendingPathComponent("cc-codex-\(UUID().uuidString.prefix(6))").path
        defer { try? fm.removeItem(atPath: base) }
        func file(_ path: String) {
            try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            fm.createFile(atPath: path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        }
        /// `bin/codex`, a link to the package's codex.js, with the programs of both kinds of Mac under `beside`.
        func install(_ name: String, programs beside: String) -> (link: String, root: String) {
            let modules = "\(base)/\(name)/lib/node_modules/@openai", link = "\(base)/\(name)/bin/codex"
            file(modules + "/codex/bin/codex.js")
            for (p, t) in [("codex-darwin-arm64", "aarch64-apple-darwin"), ("codex-darwin-x64", "x86_64-apple-darwin")] { file("\(modules)\(beside)/\(p)/vendor/\(t)/bin/codex") }
            try? fm.createDirectory(atPath: "\(base)/\(name)/bin", withIntermediateDirectories: true)
            try? fm.createSymbolicLink(atPath: link, withDestinationPath: "../lib/node_modules/@openai/codex/bin/codex.js")
            return (link, modules + "/codex")
        }
        let npm = install("npm", programs: "/codex/node_modules/@openai"), flat = install("flat", programs: "")
        let own = Launcher.codexProgram(npm.link), real = URL(fileURLWithPath: npm.root).resolvingSymlinksInPath().path
        let told = ["CODEX_MANAGED_BY_NPM": "1", "CODEX_MANAGED_PACKAGE_ROOT": real]
        check("codex: npm's is started itself, with what npm's Node program would tell it", own.exe.hasPrefix(real + "/node_modules/@openai/codex-darwin-") && own.exe.hasSuffix("/bin/codex")
              && fm.isExecutableFile(atPath: own.exe) && own.env == told, "\(own)")
        let beside = Launcher.codexProgram(flat.link)
        try? fm.removeItem(atPath: npm.root + "/node_modules")
        let gone = Launcher.codexProgram(npm.link)
        let alone = base + "/own/codex"
        file(alone)
        let other = Launcher.codexProgram(alone)
        check("codex: one laid out another way, or no npm package at all, is started as it was found", [beside.exe, gone.exe, other.exe] == [flat.link, npm.link, alone]
              && beside.env.isEmpty && gone.env.isEmpty && other.env.isEmpty, "\(beside) \(gone) \(other)")
    }

    /// A CLI that was paused (SIGSTOP), with the program it started: it hears nothing until both go on.
    private static func paused(_ check: Check) {
        func program() -> CodexRPC? {
            // Like codex.js: a program that starts the real one and passes on what ends it.
            let r = CodexRPC(Launch(exe: "/bin/sh", args: ["-c", "sleep 60 & c=$!; trap 'kill $c; exit 0' TERM; wait $c"], env: [:], cwd: nil))
            guard (try? r.start()) != nil, let pid = r.pid else { return nil }
            Thread.sleep(forTimeInterval: 0.3)
            ProcStats.signalTree(pid, SIGSTOP)
            Thread.sleep(forTimeInterval: 0.1)
            return r
        }
        func stopped(_ tree: [Int32]) -> Bool { let t = ProcStats.Table.read(); return tree.allSatisfy { t.infos[$0]?.stopped == true } }
        func gone(_ tree: [Int32]) -> Bool {
            let until = Date().addingTimeInterval(3)
            while Date() < until, tree.contains(where: { ProcStats.info($0) != nil }) { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            return !tree.contains { ProcStats.info($0) != nil }
        }
        guard let r = program(), let pid = r.pid else { check("paused: start a test program", false, ""); return }
        let tree = ProcStats.Table.read().tree(pid)
        let s = AgentSession(provider: .codex, title: "Paused", accountId: "", cwd: "/tmp"), e = CodexEngine(session: s)
        s.engine = e
        e.attachForTests(r, thread: "main")
        let was = stopped(tree)
        PausedAgents.add(pid)
        e.send("Hi", images: [])
        Thread.sleep(forTimeInterval: 0.1)
        let t = ProcStats.Table.read()
        check("paused: a message sets a paused Codex going, the real one too", tree.count >= 2 && was && tree.allSatisfy { t.infos[$0]?.stopped == false } && !PausedAgents.all.contains(pid), "\(tree.count) \(was)")
        // Idle for a while, and paused by something else than this app.
        ProcStats.signalTree(pid, SIGSTOP)
        Thread.sleep(forTimeInterval: 0.1)
        s.state = .idle
        s.engineId = "main"
        let store = AppModel.shared.sessions
        store.sessions.append(s)
        defer { store.delete(s) }
        store.endIdleAgents(now: Date().addingTimeInterval(7200), minutes: 10)
        check("paused: one that is ended for lack of work really ends", s.engine == nil && gone(tree), "\(tree.filter { ProcStats.info($0) != nil })")

        // "Always Allow" lives in the process.
        guard let r2 = program(), let pid2 = r2.pid else { return }
        let e2 = CodexEngine(session: s)
        s.engine = e2
        e2.attachForTests(r2, thread: "main")
        s.config.approval = "on-request"
        e2.replay(ask: "item/commandExecution/requestApproval", ["threadId": "main", "command": "ls", "cwd": "/tmp"], id: 1)
        e2.respond(permission: s.items.last!.id, allow: true, always: true)
        s.state = .idle
        store.endIdleAgents(now: Date().addingTimeInterval(7200), minutes: 10)
        check("idle: an agent that was told Always Allow is kept, or it would ask again", s.engine != nil && e2.holdsGrants, "")
        ProcStats.signalTree(pid2, SIGCONT)
        ProcStats.signalTree(pid2, SIGKILL)
    }

    /// Lets what was put on the main queue run.
    /// Not 0.05 s and no more: on a busy Mac what was started had not run by then, and the whole suite ran a second time for it.
    private static func drain() { ChatFilesTests.settle(0.05) }
}
