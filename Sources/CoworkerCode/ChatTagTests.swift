import SwiftUI
import AppKit

/// Checks for chats named with @ (ChatTags.swift): --units for the finding and the words, `--tag-test [folder for pictures]` for the
/// list over the box and the links, typed and clicked in a real window.
@MainActor
enum ChatTagTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        // MARK: the "@" at the cursor
        func asked(_ s: String, _ caret: Int? = nil) -> String? { ChatTags.asked(s as NSString, caret: caret ?? (s as NSString).length).map { "\($0.at):\($0.words)" } }
        check("tags: @ at the start, after a space and after a bracket begins one", asked("@") == "0:" && asked("see @cal") == "4:cal" && asked("(@cal") == "1:cal", "\(asked("see @cal") ?? "nil")")
        check("tags: with more words, until the line ends", asked("see @new cal") == "4:new cal" && asked("@new\ncal") == nil && asked("@new  cal") == nil && asked("@ cal") == nil, "\(asked("see @new cal") ?? "nil")")
        check("tags: not in a mail address or a link", asked("alex@example.com") == nil && asked("a.b-@x") == nil && asked("https://x.y/@alex") == nil, "")
        check("tags: only what stands before the cursor", asked("see @cal later", 7) == "4:ca" && asked("see @cal later", 2) == nil, "\(asked("see @cal later", 7) ?? "nil")")

        // MARK: finding them in a text
        let a = UUID(), b = UUID(), ids = ["Fix login": a, "Fix login on iPad": b, "Ωρες": a]
        func found(_ s: String) -> [String] { ChatTags.find(s, ids).map { (s as NSString).substring(with: $0.range) + ($0.id == a ? "=a" : "=b") } }
        check("tags: the longest title counts", found("As in @Fix login on iPad, not @Fix login.") == ["@Fix login on iPad=b", "@Fix login=a"], "\(found("As in @Fix login on iPad, not @Fix login."))")
        check("tags: not the beginning of a longer word, nor a mail address", found("@Fix logins x@Fix login") == [] && found("(@Ωρες)") == ["@Ωρες=a"], "\(found("@Fix logins x@Fix login")) \(found("(@Ωρες)"))")

        // MARK: the tag
        let odd = ChatTags.tag("A [draft] of *it*\nnow", a), drawn = MarkdownText.inline("See \(odd) first.")
        let link = drawn.runs.compactMap(\.link).first
        check("tags: a title with brackets and stars is one link with its words", String(drawn.characters) == "See @A [draft] of *it* now first." && link == ChatTags.url(a), "\(String(drawn.characters)) \(String(describing: link))")

        // MARK: with real chats
        let store = AppModel.shared.sessions
        func chat(_ title: String, ago: Double, side: Bool = false) -> AgentSession {
            let s = store.create(provider: .claude, cwd: "/tmp", title: title)
            s.append(TItem(kind: .user, text: "Made up for the tags")); s.side = side
            s.updated = Date().addingTimeInterval(-ago)
            return s
        }
        let voice = chat("Zorblat voice samples", ago: 50), older = chat("Zorblat voice", ago: 500), aside = chat("btw: Zorblat aside", ago: 5, side: true), word = chat("Zorblatword", ago: 20)
        let me = chat("Asks about Zorblat", ago: 1)
        defer { for s in [voice, older, aside, word, me] { store.delete(s) }; ChatTags.picked = [] }
        func list(_ q: String) -> [String] { ChatTags.matches(q, besides: me.id).map(\.title) }
        check("tags: the list has the newest first, no side chats and not the chat itself", list("zorb") == ["Zorblatword", "Zorblat voice samples", "Zorblat voice"], "\(list("zorb"))")
        check("tags: every word begins one of the title, in any order and without accents", list("sam ZÓRB") == ["Zorblat voice samples"] && list("orblat").isEmpty && list("zorblat nothing").isEmpty, "\(list("sam ZÓRB"))")
        check("tags: with nothing typed yet, the latest chats", ChatTags.matches("", besides: me.id).count >= 3 && ChatTags.matches("", besides: me.id).count <= 7 && ChatTags.matches("#", besides: nil).isEmpty, "")

        // One word that wasn't picked is no tag, picked it is.
        let plain = ChatTags.find("As @Zorblatword says").count
        ChatTags.remember("Zorblatword", word.id)
        check("tags: a title of one word counts when you picked it", plain == 0 && ChatTags.find("As @Zorblatword says").map(\.id) == [word.id], "\(plain)")

        // Your message: a link that stays one when the chat gets another title.
        let text = "Take *these* from @Zorblat voice samples and @Zorblat voice."
        let row = SessionStore.userItem(text, images: [])
        voice.title = "Renamed since"
        let shown = UserBubble.blocks(row.text, tags: ChatTags.kept(row)), built = SelectableBlocks.build(shown, size: 15, asks: false).0
        var links: [String] = []
        built.enumerateAttribute(.link, in: NSRange(location: 0, length: built.length)) { v, r, _ in if let u = v as? URL { links.append((built.string as NSString).substring(with: r).withoutMarks + "=" + (ChatTags.chat(u)?.title ?? "none")) } }
        check("tags: in your message they stay links after a new title, the rest is as you typed it", links.joined(separator: "|") == "@Zorblat voice samples=Renamed since|@Zorblat voice=Zorblat voice"
              && built.string.withoutMarks == text, "\(links) \(built.string.withoutMarks)")

        // An answer: the link, a whole title, and a chat that is gone.
        let gone = SelectableBlocks.build([.para("In \(ChatTags.tag("Old one", UUID())) and [@Zorblat voice](chat:\(older.id.uuidString.lowercased())), then @Renamed since; `@Renamed since` is code.")], size: 15, asks: false).0
        var there: [String] = []
        gone.enumerateAttribute(.link, in: NSRange(location: 0, length: gone.length)) { v, r, _ in if let u = v as? URL { there.append((gone.string as NSString).substring(with: r).withoutMarks + "=" + (ChatTags.chat(u)?.title ?? "none")) } }
        check("tags: in an answer the link and a whole title open the chat, one that is gone is only words", there == ["@Zorblat voice=Zorblat voice", "@Renamed since=Renamed since"], "\(there)")
        voice.engineId = UUID().uuidString.lowercased()
        check("tags: the id the CLI gives a chat works too", ChatTags.chat(URL(string: "chat:" + voice.engineId!.uppercased())!) === voice && ChatTags.chat(URL(string: "chat:nothing")!) == nil, "")

        // What the agent hears: each chat with its id in its own place, in a command too, and what to know behind it.
        let out1 = ChatTags.outgoing("Look at @Zorblat voice and @Renamed since", in: me), note = out1.note ?? ""
        check("tags: the agent gets each chat's id in its place", out1.text == "Look at \(ChatTags.tag("Zorblat voice", older.id)) and \(ChatTags.tag("Renamed since", voice.id))" && note.contains(older.id.uuidString)
              && note.contains("not from the user") && ChatTags.outgoing("No chat @home", in: me).text == "No chat @home" && ChatTags.outgoing("No chat @home", in: me).note == nil, out1.text)
        check("tags: so does one in a command", ChatTags.outgoing("/review as in @Zorblat voice", in: me).text == "/review as in \(ChatTags.tag("Zorblat voice", older.id))", "")
        me.config.outside = Outside(may: .read)
        check("tags: strangers' words name none of your chats", ChatTags.outgoing("Look at @Zorblat voice", in: me).text == "Look at @Zorblat voice" && ChatTags.outgoing("Look at @Zorblat voice", in: me).note == nil, "")
        me.config.outside = nil

        // Two chats of one name, and a name that begins another.
        let twin = chat("Zorblat voice", ago: 10), third = chat("Renamed", ago: 400)
        defer { store.delete(twin); store.delete(third) }
        let names = [older, twin, third, voice].map(ChatTags.label), at = ChatTags.place(older)
        check("tags: a name that could mean two chats has its project, and a number when that isn't enough", names == ["Zorblat voice (\(at))", "Zorblat voice (\(at) 2)", "Renamed (\(at))", "Renamed since"], "\(names)")
        for (n, c) in zip(names, [older, twin, third, voice]) { ChatTags.remember(n, c.id) }
        let both = "Compare @\(names[0]) with @\(names[1]), then @Renamed (\(at)) since then"
        check("tags: both are found, each as itself", ChatTags.find(both).map(\.id) == [older.id, twin.id, third.id], "\(ChatTags.find(both).map(\.id))")
        // A draft, or a message that waits, is only its words: the picks are kept over a restart, and a row brings its own.
        let kept = (try? Data(contentsOf: Paths.support.appendingPathComponent("chat-tags.json"))).flatMap { try? JSONDecoder().decode([ChatTags.Tag].self, from: $0) } ?? []
        check("tags: what you picked is kept over a restart", kept == ChatTags.picked && kept.contains(ChatTags.Tag(title: names[1], id: twin.id)), "\(kept.count)")
        ChatTags.picked = []
        check("tags: a sent message's own tags count, whatever was picked since", ChatTags.outgoing("In @Zorblatword", known: [ChatTags.Tag(title: "Zorblatword", id: word.id)], in: me).text.contains(word.id.uuidString)
              && ChatTags.outgoing("In @Zorblatword", in: me).note == nil, "")

        // Sent as the app sends it, to an agent of paper: the row as you typed it, the id in what the agent reads. One that waited over a
        // restart is only its words, and the picks come back from the disk.
        func settle(_ x: Double = 0.1) { ChatFilesTests.settle(x) }
        let paper = GoalTests.Paper(), accounts = AppModel.shared.accounts.setForTests([Account(id: "tag-test", provider: .claude, home: "/tmp/tag-test", host: nil, name: "Tag test", email: "tag@test.example")])
        defer { AppModel.shared.accounts.restoreForTests(accounts) }
        (me.engine, me.accountId, me.autoAccount, me.engineId) = (paper, "tag-test", false, "tag-test")
        ChatTags.remember("Zorblatword", word.id)
        Task { await store.send(me, "Compare with @Zorblatword please") }; settle(0.3)
        let row1 = me.items.last { $0.kind == .user }
        check("tags: sent by the app, the agent reads the id and you see your own words", paper.sent.last?.contains("Compare with \(ChatTags.tag("Zorblatword", word.id)) please") == true && paper.sent.last?.contains("not from the user: the links with @") == true
              && row1?.text == "Compare with @Zorblatword please" && row1.map(ChatTags.kept)?.map(\.id) == [word.id], "\(paper.sent.last ?? "nothing sent") \(row1?.text ?? "")")
        me.state = .running
        store.enqueue(me, "And then @Zorblatword again", images: [])
        let disk = ChatTags.saved()
        ChatTags.picked = []; ChatTags.picked = disk
        me.state = .idle; store.sendNextQueued(me); settle(0.3)
        check("tags: one that waited over a restart still means the chat you picked", disk.contains { $0.id == word.id } && paper.sent.count == 2 && paper.sent.last?.contains("And then \(ChatTags.tag("Zorblatword", word.id)) again") == true, "\(paper.sent.count) \(paper.sent.last ?? "")")
        (me.engine, me.state) = (nil, .idle)

        // As many chats as a busy Mac has.
        let many = (0..<900).map { chat("Made up number \($0) of many", ago: 1000 + Double($0)) }
        func ms(_ f: () -> Void) -> Double { let t = CFAbsoluteTimeGetCurrent(); for _ in 0..<5 { f() }; return (CFAbsoluteTimeGetCurrent() - t) * 200 }
        let listed = ms { _ = ChatTags.matches("many 7", besides: nil) }, sought = ms { _ = ChatTags.find("A long answer about @Made up number 7 of many. " + String(repeating: "More words. ", count: 400)) }, named = ms { _ = ChatTags.label(many[7]) }
        check("tags: quick with 900 chats more", listed < 60 && sought < 60 && named < 60, String(format: "list %.1f ms, a text %.1f ms, a pick %.1f ms", listed, sought, named))
        for c in many { store.delete(c) }

        // Where nothing can be clicked, and where a table would take the title apart.
        let raw = "In \(ChatTags.tag("A [b] | c", a)) and \(ChatTags.tag("Two", b)); [a page](https://x.example)."
        check("tags: a copy, a card and a notification have the words", ChatTags.plain(raw) == "In @A [b] | c and @Two; [a page](https://x.example)." && DoneToasts.line(raw) == "In @A [b] | c and @Two; a page."
              && NeedsYouScan.asks("Done.\nNeeds you: a look at \(ChatTags.tag("Two", b))") == "a look at @Two", "\(ChatTags.plain(raw)) \(NeedsYouScan.asks("Needs you: a look at \(ChatTags.tag("Two", b))") ?? "nil")")
        let cells = MarkdownTable.cells("| 4 | \(ChatTags.tag("A | B", a)) | end |")
        check("tags: a title with a bar stays in its cell", cells.count == 3 && MarkdownText.inline(cells[1]).runs.contains { $0.link == ChatTags.url(a) } && String(MarkdownText.inline(cells[1]).characters) == "@A | B", "\(cells)")
        // A long chat's beginning is in a file of its own.
        try? "[]".write(to: SessionStore.files.olderWords(older.id), atomically: true, encoding: .utf8); try? "[]".write(to: SessionStore.files.words(older.id), atomically: true, encoding: .utf8)
        check("tags: the agent hears of both files of a long chat", ChatTags.said(older)?.contains(".older.json and then ") == true, ChatTags.said(older) ?? "nil")

        // list_sessions with words.
        let all = store.sessions.filter { $0.id != me.id }, hit = ChatSearch.Hit(sessionId: word.id, itemId: "1", fromUser: true, count: 1, snippet: "the third sample", highlight: 0..<3)
        let out = SubSessionBridge.found("zorblat voice", titled: SubSessionBridge.titled("voice zorblat", in: all), said: [hit], in: all)
        check("tags: list_sessions with words gives tags, titles first, then where it was said",
              { () -> Bool in
                  // Both of that title, the newest first, then the one where it was said.
                  let at = [twin, older, word].map { c in out.range(of: "- " + ChatTags.tag(c.title, c.id) + " in ")?.lowerBound }
                  return at.allSatisfy { $0 != nil } && at[0]! == out.startIndex && at[0]! < at[1]! && at[1]! < at[2]! && out.contains("“the third sample”")
              }(), out)
        described(check)
        staff(check, me: me)
        check("tags: every agent is told to look for a chat you describe", AgentPrompts.rules.contains("describes a chat instead of naming it"), "")
        check("tags: every agent is told to name chats so", AgentPrompts.rules.contains("(chat:ITS-ID)") && AgentPrompts.rules.contains("list_sessions"), "")
    }

    // MARK: a chat you describe

    private static func described(_ check: (String, Bool, String) -> Void) {
        check("described: the words that say something, without their endings", Described.words("the one where we tested the voices, and 4 of the samples") == ["test", "voic", "4", "sampl"]
              && Described.words("αυτό με τα δείγματα φωνής") == ["δειγμ", "φων"], "\(Described.words("the one where we tested the voices, and 4 of the samples")) \(Described.words("αυτό με τα δείγματα φωνής"))")
        check("described: a few words are a description, a sentence that goes on is none",
              Described.can("the voice samples") && !Described.can("the") && !Described.can("alex, look at this") && !Described.can("a b c d e f g h i voices"), "")
        func text(_ said: [(Bool, String)]) -> ChatText { ChatText(words: said.enumerated().map { ChatFiles.Word(i: "\($0.offset)", u: $0.element.0, t: $0.element.1) }) }
        let voice = UUID(), login = UUID(), both = UUID(), notes = UUID(), now = Date()
        let chats = [voice: text([(true, "3 in both. 4 and 5 sound a bit unnatural."), (false, "Sample 4 is slower now, and the voice is warmer.")]),
                     login: text([(true, "The login sheet is cut off on iPad."), (false, "Fixed. It works in landscape too.")]),
                     both: text([(true, "Make the page warmer."), (false, "The sound of the film is off by default. Everything else stays."), (false, "A sample of the text is in the file.")]),
                     notes: text([(false, "Γράφω τις σημειώσεις για το νέο ημερολόγιο.")])]
        let names = [voice: Described.Name(title: "Avatar", place: "Site", updated: now.addingTimeInterval(-900_000)), login: Described.Name(title: "iPad sheet", place: "Harbor", updated: now),
                     both: Described.Name(title: "Calmer page", place: "Site", updated: now), notes: Described.Name(title: "Ημερολόγιο", place: "Harbor", updated: now)]
        func best(_ q: String) -> [UUID] { Described.rank(q, chats: chats, names: names, now: now).map(\.sessionId) }
        check("described: words that stand together in a message count more than words here and there", best("the one where samples sounded unnatural").first == voice, "\(best("the one where samples sounded unnatural").count)")
        check("described: a title and other endings are found, words that are nowhere do no harm", best("fixing the sheets on the ipad zzqx").first == login && best("zzqx").isEmpty && best("the one that").isEmpty, "")
        check("described: Greek too, without accents and endings", best("εκείνη με τις σημειώσεις του ημερολογίου") == [notes], "\(best("εκείνη με τις σημειώσεις του ημερολογίου").count)")
        let line = Described.rank("unnatural samples", chats: chats, names: names, now: now).first?.snippet ?? ""
        check("described: with the line it was found by", line.contains("unnatural"), line)
        check("described: only where a word begins", ChatText(words: [ChatFiles.Word(i: "1", u: true, t: "an earring, “ring” and κρίνος νος")]).entries(Array("ring".utf8)) == [0] && !ChatText.begins(Array("ring".utf8), in: Array("earring".utf8))
              && !ChatText.begins(Array("νος".utf8), in: Array("κρινος".utf8)) && ChatText.begins(Array("νος".utf8), in: Array("“νος”".utf8)), "")
        check("described: one that is no longer wanted ends", Described.rank("unnatural samples", chats: chats, names: names, now: now) { true }.isEmpty, "")
    }

    // MARK: employees

    private static func staff(_ check: (String, Bool, String) -> Void, me: AgentSession) {
        let m = AppModel.shared, store = m.sessions, was = m.jobs.jobs, hands = m.jobs.hands
        m.jobs.hands = { _, _ in }
        func hire(_ title: String, _ cwd: String) -> AgentSession {
            let s = store.create(provider: .claude, cwd: cwd, title: title)
            s.append(TItem(kind: .user, text: "Keep an eye on it")); s.updated = Date().addingTimeInterval(-90_000)
            var j = Job(title: title, prompt: "The site.", cwd: cwd)
            j.employee = Employee(sites: [SiteWatch(url: "https://harbor.example")])
            m.jobs.hire(j, in: s)
            return s
        }
        let far = hire("Zorblat inbox", "/private/tmp"), near = hire("Zorblat watch", me.cwd)
        defer { m.jobs.jobs = was; m.jobs.hands = hands; store.delete(far); store.delete(near) }
        let first = ChatTags.matches("", besides: me.id).prefix(2).map(\.title), typed = ChatTags.matches("zorb", besides: me.id).map(\.title), all = ChatTags.matches("employ", besides: me.id).map(\.title)
        check("employees: first in the list, the ones of this project before the others", first == ["Zorblat watch", "Zorblat inbox"] && Array(typed.prefix(2)) == first && typed.count > 2, "\(first) \(typed)")
        check("employees: @employee lists them", all == ["Zorblat watch", "Zorblat inbox"], "\(all)")
        let note = ChatTags.outgoing("@Zorblat watch look why it was slow", in: me).note ?? "", plain = ChatTags.outgoing("As in @Zorblat voice samples", in: me).note ?? ""
        check("employees: the agent hears whom it is, and to pass on what is asked of them", note.contains("an employee.") && note.contains("pass it on to their chat") && !plain.contains("employee"), note)
    }

    // MARK: - in a window

    private static var bad = 0
    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        if !ok { bad += 1 }
        print((ok ? "PASS  " : "FAIL  ") + name + (ok || detail.isEmpty ? "" : ": " + detail))
    }
    private static func rest(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    static func run(dir: String?) {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task { @MainActor in
            LookShots.offline = true
            await rest(1.5)
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width > 600 }) else { print("no window"); exit(1) }
            LookDemo.make()
            let m = AppModel.shared
            (m.showSidebar, m.showRail, m.showDock, m.railPage, m.projectFocus) = (true, true, false, .chats, nil)
            w.setContentSize(NSSize(width: 1240, height: 720))
            await box(w, dir)
            await offered(w, dir)
            await links(w, dir)
            await tools()
            await elsewhere(w, dir)
            if ProcessInfo.processInfo.arguments.contains("--ask") { await ask(w, dir) }
            print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
            exit(bad == 0 ? 0 : 1)
        }
    }

    private static func views<T: NSView>(_ v: NSView, _: T.Type) -> [T] { (v as? T).map { [$0] } ?? v.subviews.flatMap { views($0, T.self) } }

    private static func key(_ w: NSWindow, _ code: UInt16, _ c: String) async {
        for t in [NSEvent.EventType.keyDown, .keyUp] {
            guard let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: code > 122 ? [.function, .numericPad] : [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                           context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code) else { continue }
            w.sendEvent(e)
        }
        await rest(0.15)
    }
    private static func type(_ w: NSWindow, _ s: String) async { for c in s { await key(w, 0, String(c)) } }

    private static func popup(_ w: NSWindow) -> NSWindow? { w.childWindows?.first { $0.isVisible && $0.contentView is ChatPickHost } }
    private static func list(_ w: NSWindow) -> ChatPick? { (popup(w)?.contentView as? ChatPickHost)?.rootView.pick }

    private static func box(_ w: NSWindow, _ dir: String?) async {
        let m = AppModel.shared, s = LookDemo.calendar!
        m.selection = .session(s.id)
        await rest(1.2)
        func words() -> NSTextView? { views(w.contentView!, NSTextView.self).first { $0.isEditable && !$0.isFieldEditor } }
        guard let v = words() else { return check("tags: the message box is there", false) }
        w.makeFirstResponder(v)
        await type(w, "As in @")
        let first = list(w)?.rows.map(\.title) ?? []
        check("tags: @ opens the list of chats over the box, without the chat it is typed in", first.count > 3 && !first.contains(s.title), "\(first)")
        let p = popup(w)?.frame ?? .zero, at = v.window!.convertToScreen(v.convert(v.bounds, to: nil))
        check("tags: the list stands over the words, inside the window", p.minY >= at.minY && p.minX >= w.frame.minX && p.maxX <= w.frame.maxX, "\(p) \(at)")
        picture(w, dir, "tags-list")
        await type(w, "lo")
        let some = list(w)?.rows.map(\.title) ?? []
        check("tags: typing on narrows it", some == ["Login on iPad"], "\(some)")
        await key(w, 36, "\r")
        check("tags: Return puts the chat's name in the box and sends nothing", v.string == "As in @Login on iPad " && popup(w) == nil && s.state == .idle, v.string.debugDescription)
        await type(w, "and ")
        check("tags: behind a picked one the list stays shut", popup(w) == nil, "\(list(w)?.rows.map(\.title) ?? [])")
        await type(w, "@")
        let three = list(w)?.rows ?? []
        await key(w, 125, "\u{F701}"); await key(w, 125, "\u{F701}"); await key(w, 126, "\u{F700}")
        check("tags: the arrows go up and down in it", list(w)?.index == 1, "\(list(w)?.index ?? -1)")
        await key(w, 48, "\t")
        check("tags: Tab picks too", three.count > 1 && v.string == "As in @Login on iPad and @\(three.count > 1 ? three[1].title : "") ", v.string.debugDescription)
        await type(w, "@em")
        let open = popup(w) != nil
        await key(w, 53, "\u{1B}")
        let shut = popup(w) == nil
        await type(w, "ail")
        check("tags: Esc shuts it, and these stay the words you typed", open && shut && popup(w) == nil && v.string.hasSuffix(" @email"), "\(open) \(shut) \(v.string.debugDescription)")
        v.undoManager?.undo()
        v.selectAll(nil); v.insertText("", replacementRange: v.selectedRange())
        await rest(0.3)
        await type(w, "@inv")
        // A click on a row, as the panel gets it.
        if let q = popup(w), let c = q.contentView {
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: t, location: NSPoint(x: c.bounds.midX, y: c.bounds.midY), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: q.windowNumber,
                                              context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseDown ? 1 : 0) { q.sendEvent(e) }
            }
        }
        await rest(0.3)
        check("tags: a click on a row picks it, the cursor stays in the box", v.string == "@Invoice export " && w.firstResponder === v, v.string.debugDescription)
        // Picked once, "Login on iPad" is in the way of no other name.
        v.selectAll(nil); v.insertText("", replacementRange: v.selectedRange()); await rest(0.2)
        await type(w, "@Login on i")
        check("tags: a longer name can be typed again after a pick", list(w)?.rows.map(\.title) == ["Login on iPad"], "\(list(w)?.rows.map(\.title) ?? [])")
        if let page = views(w.contentView!, FittingTextView.self).first { w.makeFirstResponder(page); page.setSelectedRange(NSRange(location: 0, length: 3)); await rest(0.3) }
        check("tags: words marked in the page put it away", popup(w) == nil, "")
        w.makeFirstResponder(v); v.selectAll(nil); v.insertText("", replacementRange: v.selectedRange()); await rest(0.2)
        await type(w, "@nothinglikeit")
        check("tags: words that are no chat open nothing", popup(w) == nil, "")
        await type(w, " @re")
        let had = popup(w) != nil
        m.selection = .session(LookDemo.files.id)
        await rest(0.6)
        check("tags: it goes when you go to another chat", had && popup(w) == nil, "\(had)")
        m.selection = .session(s.id)
        await rest(0.8)
        check("tags: what was typed comes back without the list", words()?.string.hasSuffix("@re") == true && popup(w) == nil, words()?.string.debugDescription ?? "nil")
        DraftStore.shared.set(s.id, text: "", quotes: [], images: [])
    }

    /// Employees first, and a chat that is only described.
    private static func offered(_ w: NSWindow, _ dir: String?) async {
        let m = AppModel.shared, s = LookDemo.calendar!
        m.jobs.hands = { _, _ in }
        let desk = m.sessions.create(provider: .claude, cwd: s.cwd, title: "Site watch")
        desk.items = [TItem(kind: .user, text: "Keep an eye on the booking site."), TItem(kind: .assistant, text: "Hired. I look at it every 5 minutes."), TItem(kind: .result)]
        desk.updated = Date().addingTimeInterval(-400_000)
        var j = Job(title: "Site watch", prompt: "The booking site.", cwd: s.cwd)
        j.employee = Employee(sites: [SiteWatch(url: "https://harbor.example")])
        m.jobs.hire(j, in: desk)
        m.selection = .session(s.id)
        await rest(1)
        guard let v = views(w.contentView!, NSTextView.self).first(where: { $0.isEditable && !$0.isFieldEditor }) else { return check("tags: the message box is there", false) }
        w.makeFirstResponder(v)
        v.selectAll(nil); v.insertText("", replacementRange: v.selectedRange()); await rest(0.2)
        await type(w, "@")
        check("employees: @ shows them first", list(w)?.rows.first === desk && (list(w)?.rows.count ?? 0) > 3, "\(list(w)?.rows.map(\.title) ?? [])")
        picture(w, dir, "tags-employees")
        await type(w, "the sheet cut off")
        for _ in 0..<30 where list(w)?.lines.isEmpty != false { await rest(0.1) }
        let found = list(w)
        check("described: what you describe is offered with the line it was found by", found?.rows.first?.title == "Login on iPad" && found?.lines.isEmpty == false, "\(found?.rows.map(\.title) ?? []) \(found?.lines.values.first ?? "")")
        check("described: Return still sends your own words, and only Tab or an arrow picks", found?.index == -1 && found?.takesReturn == false && found?.takesKeys == true, "\(found?.index ?? 9)")
        picture(w, dir, "tags-described")
        await key(w, 48, "\t")
        check("described: Tab picks the first", v.string == "@Login on iPad ", v.string.debugDescription)
        v.selectAll(nil); v.insertText("", replacementRange: v.selectedRange()); await rest(0.2)
        await type(w, "@qqzz wwxx"); await rest(0.6)
        check("described: words that fit nothing open nothing", popup(w) == nil, "\(list(w)?.rows.map(\.title) ?? [])")
        v.selectAll(nil); v.insertText("", replacementRange: v.selectedRange()); await rest(0.2)
        NSApp.appearance = NSAppearance(named: .aqua); await rest(0.4)
        await type(w, "@"); picture(w, dir, "tags-employees-light"); await key(w, 53, "\u{1B}")
        NSApp.appearance = nil
        v.selectAll(nil); v.insertText("", replacementRange: v.selectedRange()); await rest(0.2)
        m.jobs.jobs.removeAll { $0.id == j.id }; m.sessions.delete(desk)
    }

    /// `--described WORDS...`: the best chats for each description, on the data folder it is given (a copy).
    static func look(_ asked: [String]) {
        Task { @MainActor in
            await rest(2)
            for q in asked {
                let t = Date(), all = AppModel.shared.sessions.sessions.filter { !$0.isDraft }, fits = await ChatSearch.shared.described(q, in: all)
                print(String(format: "== %@  (%d fit of %d, %.2f s) %@", q, fits.count, all.count, -t.timeIntervalSinceNow, Described.words(q).joined(separator: " ")))
                for f in fits.prefix(4) { print(String(format: "  %5.1f  ", f.score) + (AppModel.shared.sessions.session(f.sessionId).map { "\($0.asked) [\(ChatTags.place($0))]" } ?? "?") + ": " + f.snippet) }
            }
            exit(0)
        }
    }

    private static func links(_ w: NSWindow, _ dir: String?) async {
        let m = AppModel.shared, store = m.sessions, s = LookDemo.calendar!
        guard let login = store.sessions.first(where: { $0.title == "Login on iPad" }), let tiles = store.sessions.first(where: { $0.title == "Offline tiles" }),
              let below = store.sessions.first(where: { $0.title == "Test on iPad mini" }) else { return check("tags: the demo's chats are there", false) }
        m.selection = .accounts
        await rest(0.3)
        s.items = [SessionStore.userItem("3 in both, please. 4 and 5 sound a bit unnatural. What's their session? The one like @Login on iPad", images: []),
                   TItem(kind: .assistant, text: "Both come from the same week:\n\n| Sample | Chat |\n|---|---|\n| 4 | \(ChatTags.tag(tiles.title, tiles.id)) |\n| 5 | \(ChatTags.tag(login.title, login.id)) |\n\n"
                         + "Sample 3 was made in \(ChatTags.tag(below.title, below.id)), which is under \(ChatTags.tag(login.title, login.id))."), TItem(kind: .result)]
        m.selection = .session(s.id)
        await rest(1.4)
        picture(w, dir, "tags-answer")
        /// Clicks the nth link that says `words`, as the mouse does.
        func click(_ words: String, own: Bool) async -> Bool {
            for v in views(w.contentView!, FittingTextView.self) {
                guard let ts = v.textStorage, let lm = v.layoutManager, let tc = v.textContainer else { continue }
                let r = (ts.string as NSString).range(of: "@" + words)
                guard r.location != NSNotFound, ts.string.contains("What's their") == own, ts.attribute(.link, at: r.location, effectiveRange: nil) != nil else { continue }
                let box = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: NSRange(location: r.location + 2, length: 3), actualCharacterRange: nil), in: tc)
                let p = v.convert(NSPoint(x: box.midX + v.textContainerOrigin.x, y: box.midY + v.textContainerOrigin.y), to: nil)
                func e(_ t: NSEvent.EventType) -> NSEvent? { NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseDown ? 1 : 0) }
                guard let d = e(.leftMouseDown), let u = e(.leftMouseUp) else { return false }
                NSApp.postEvent(u, atStart: true)
                v.mouseDown(with: d)
                await rest(0.8)
                return true
            }
            return false
        }
        var hit = await click("Login on iPad", own: true)
        check("tags: one click on a tag in your message opens that chat", hit && m.selection == .session(login.id), "\(hit) \(m.selection.map { "\($0)" } ?? "nil")")
        m.selection = .session(s.id); m.foldedSessions = [login.id]
        await rest(1)
        hit = await click("Test on iPad mini", own: false)
        check("tags: one click on a tag in an answer opens that chat, unfolded in the sidebar", hit && m.selection == .session(below.id) && !m.foldedSessions.contains(login.id), "\(hit) \(m.selection.map { "\($0)" } ?? "nil")")
        // In a table the cells are SwiftUI's own text, whose links come here.
        check("tags: a table's tag opens its chat", FileLinks.open(ChatTags.url(tiles.id)) && m.selection == .session(tiles.id), "\(m.selection.map { "\($0)" } ?? "nil")")
        await rest(0.5)
        picture(w, dir, "tags-opened")
    }

    /// The same in the side panel's New tab, in a side chat and in a chat's own window, in light colors too.
    private static func elsewhere(_ w: NSWindow, _ dir: String?) async {
        let m = AppModel.shared, store = m.sessions, s = LookDemo.calendar!
        guard let login = store.sessions.first(where: { $0.title == "Login on iPad" }), let notes = store.sessions.first(where: { $0.title == "Release notes" }) else { return check("tags: the demo's chats are there", false) }
        func boxes(_ w: NSWindow) -> [NSTextView] { views(w.contentView!, NSTextView.self).filter { $0.isEditable && !$0.isFieldEditor } }
        func right(_ v: NSTextView) -> Bool { v.convert(v.bounds, to: nil).minX > w.contentView!.bounds.width - 420 }
        UserDefaults.standard.set(400.0, forKey: "dockWidth")
        DraftStore.shared.set(s.id, text: "", quotes: [], images: [])
        m.selection = .session(s.id); m.dockTabs = []; m.showDock = true; m.openDock(.empty)
        await rest(1)
        if let v = boxes(w).first(where: right) {
            w.makeFirstResponder(v)
            await type(w, "@login")
            let p = popup(w)?.frame ?? .zero
            check("tags: the list opens in the side panel's New tab, on the screen", list(w)?.rows.map(\.title) == ["Login on iPad"] && NSScreen.screens.contains { $0.frame.intersects(p) } || !p.isEmpty && w.screen == nil, "\(p) \(w.frame)")
            await key(w, 36, "\r")
            check("tags: Return picks there too", v.string == "@Login on iPad ", v.string.debugDescription)
            v.selectAll(nil); v.insertText("", replacementRange: v.selectedRange())
        } else { check("tags: the New tab has its box", false) }
        let aside = store.create(provider: .claude, cwd: s.cwd, parent: s, kind: .sub, title: "btw: Which hour is it")
        aside.side = true; aside.engineId = "demo-side"
        aside.items = [SessionStore.userItem("Is it the hour of @Login on iPad", images: []), TItem(kind: .assistant, text: "No, of \(ChatTags.tag(notes.title, notes.id))."), TItem(kind: .result)]
        m.openSide(aside)
        await rest(1)
        if let v = boxes(w).first(where: right) {
            w.makeFirstResponder(v)
            await type(w, "@")
            let rows = list(w)?.rows ?? []
            check("tags: and in a side chat, which can name the chat beside it", rows.contains { $0 === s } && !rows.contains { $0 === aside }, "\(rows.map(\.title))")
            await key(w, 53, "\u{1B}")
            v.selectAll(nil); v.insertText("", replacementRange: v.selectedRange())
        } else { check("tags: the side chat has its box", false) }
        // Its tag, from another chat: beside its own chat, not on the page.
        m.selection = .session(login.id); await rest(0.4)
        _ = FileLinks.open(ChatTags.url(aside.id)); await rest(0.5)
        check("tags: a side chat's tag opens it beside its chat", m.selection == .session(s.id) && m.dockTabs.contains(.chat(aside.id)), "\(String(describing: m.selection))")
        // A chat with a window of its own comes forward in that.
        ChatWindows.shared.show(notes.id); await rest(0.6)
        let own = ChatWindows.shared.window(notes.id)
        _ = FileLinks.open(ChatTags.url(notes.id)); await rest(0.3)
        check("tags: one with a window of its own opens in that, the page stays", own != nil && ChatWindows.shared.window(notes.id) === own && m.selection == .session(s.id), "\(String(describing: m.selection))")
        if let own {
            // From here a click on another chat's tag goes to the main window, which is known by its name and not by its size.
            check("tags: the main window is found from a chat's own", NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(Onboarding.mainWindowId) == true } === w, "\(w.identifier?.rawValue ?? "nil")")
            let v = boxes(own).first
            if let v { own.makeFirstResponder(v); await type(own, "@inv") }
            check("tags: the list opens over a chat's own window", list(own)?.rows.map(\.title) == ["Invoice export"], "\(list(own)?.rows.map(\.title) ?? [])")
        }
        ChatWindows.shared.close(notes.id); await rest(0.4)
        check("tags: and goes with it", !NSApp.windows.contains { $0.isVisible && $0.contentView is ChatPickHost }, "")
        m.showDock = false
        // Greek, as its keyboard gives it: the accent waits for its letter.
        if let c = boxes(w).first {
            w.makeFirstResponder(c)
            await type(w, "@inv")
            c.setMarkedText("΄", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0)); await rest(0.2)
            let left = c.hasMarkedText() && list(w)?.takesKeys != true
            c.unmarkText(); c.selectAll(nil); c.insertText("", replacementRange: c.selectedRange()); await rest(0.2)
            check("tags: a letter that is still being put together has the keys, not the list", left, "\(c.string)")
            NSApp.appearance = NSAppearance(named: .aqua); await rest(0.6)
            await type(w, "As in @")
            picture(w, dir, "tags-list-light")
            await key(w, 53, "\u{1B}")
            NSApp.appearance = nil
            c.selectAll(nil); c.insertText("", replacementRange: c.selectedRange())
        }
        store.delete(aside)
    }

    /// What an agent's calls bring back, through the files they come and go in.
    private static func tools() async {
        let s = LookDemo.calendar!, store = AppModel.shared.sessions
        guard let tiles = store.sessions.first(where: { $0.title == "Offline tiles" }) else { return check("tags: the demo's chats are there", false) }
        func call(_ op: String, _ words: String) async -> [String: String] {
            let r = SessionRequest(op: op, id: s.id, title: words), file = SubSessionBridge.replyDir.appendingPathComponent(r.req + ".json")
            AppModel.shared.subs.apply(r)
            for _ in 0..<60 {
                if let d = try? Data(contentsOf: file), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: String] { try? FileManager.default.removeItem(at: file); return o }
                await rest(0.05)
            }
            return [:]
        }
        let said = await call("find", "last 200 tiles"), none = await call("find", "nothing like this anywhere"), look = await call("look", "Offline tiles")
        check("tags: an agent finds a chat by what was said there", said["list"]?.hasPrefix("- " + ChatTags.tag(tiles.title, tiles.id) + " in Atlas") == true && said["list"]?.contains("the last 200 tiles") == true, "\(said)")
        check("tags: and hears it when there is none", none["list"] == "", "\(none)")
        check("tags: get_session gives the tag ready made", look["tag"] == ChatTags.tag(tiles.title, tiles.id) && look["reply"]?.contains("200 tiles") == true, "\(look)")
    }

    /// `--ask`: a real Claude Code with the app's own tools and rules, on the made-up chats. It uses the account in CLAUDE_CONFIG_DIR.
    private static func ask(_ w: NSWindow, _ dir: String?) async {
        let s = LookDemo.calendar!, store = AppModel.shared.sessions
        func made(_ title: String, _ said: String) -> AgentSession {
            let c = store.create(provider: .claude, cwd: s.cwd, title: title)
            c.items = [TItem(kind: .user, text: "Make one more sample."), TItem(kind: .assistant, text: said), TItem(kind: .result)]
            store.save()
            return c
        }
        let four = made("Greek voice takes", "Saved it as sample-4.wav, slower than the one before."), five = made("Narration tests", "Saved it as sample-5.wav with the new voice.")
        guard let login = store.sessions.first(where: { $0.title == "Login on iPad" }), let tiles = store.sessions.first(where: { $0.title == "Offline tiles" }) else { return }
        let named = "Is @Offline tiles done? What did it say last?", sent = ChatTags.outgoing(named, in: s)
        let asks: [(String, [AgentSession])] = [("sample-4.wav and sample-5.wav sound a bit unnatural. whats their session?", [four, five]),
                                               ("in which chat did we fix the login sheet on ipad?", [login]),
                                               ("look at @the one where the voice got slower and tell me in one line what was saved there", [four]),
                                               (sent.text + "\n\n---\n" + (sent.note ?? "no note"), [tiles])]
        let answers = await withTaskGroup(of: (Int, String).self) { g in
            for (i, a) in asks.enumerated() {
                let args = ["-p", a.0, "--append-system-prompt", AgentPrompts.rules, "--strict-mcp-config", "--mcp-config", CoworkerMCP.claudeConfig(session: s), "--no-session-persistence",
                            "--allowedTools", "mcp__coworker-code__list_sessions,mcp__coworker-code__get_session"]
                let cwd = s.cwd
                g.addTask {
                    let out = FileManager.default.temporaryDirectory.appendingPathComponent("tag-ask-\(i)-\(UUID().uuidString).txt")
                    FileManager.default.createFile(atPath: out.path, contents: nil)
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: NSHomeDirectory() + "/.local/bin/claude"); p.arguments = args; p.currentDirectoryURL = URL(fileURLWithPath: cwd)
                    p.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("DYLD_") && !$0.key.hasPrefix("CLAUDE_CODE") && $0.key != "CLAUDECODE" }
                    p.standardOutput = try? FileHandle(forWritingTo: out); p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
                    await withCheckedContinuation { c in
                        p.terminationHandler = { _ in c.resume() }
                        do { try p.run() } catch { p.terminationHandler = nil; c.resume() }
                    }
                    defer { try? FileManager.default.removeItem(at: out) }
                    return (i, (try? String(contentsOf: out, encoding: .utf8)) ?? "")
                }
            }
            return await g.reduce(into: [Int: String]()) { $0[$1.0] = $1.1 }
        }
        for (i, a) in asks.enumerated() {
            let t = answers[i] ?? ""
            print("ANSWER \(i + 1): \(t)")
            check("tags: a real agent answers \(i + 1) with \(a.1.count == 1 ? "a tag" : "tags") to click", a.1.allSatisfy { t.contains("](chat:" + $0.id.uuidString + ")") }, t.clipped(300))
        }
        AppModel.shared.selection = .accounts
        await rest(0.3)
        s.items = [SessionStore.userItem(asks[0].0, images: []), TItem(kind: .assistant, text: answers[0] ?? ""), TItem(kind: .result),
                   SessionStore.userItem(asks[2].0, images: []), TItem(kind: .assistant, text: answers[2] ?? ""), TItem(kind: .result)]
        DraftStore.shared.set(s.id, text: "", quotes: [], images: [])
        AppModel.shared.selection = .session(s.id)
        await rest(1.4)
        picture(w, dir, "tags-real")
    }

    /// The window as it stands, with the list over it.
    private static func picture(_ w: NSWindow, _ dir: String?, _ name: String) {
        guard let dir, let c = w.contentView, let r = c.bitmapImageRepForCachingDisplay(in: c.bounds) else { return }
        c.cacheDisplay(in: c.bounds, to: r)
        let img = NSImage(size: c.bounds.size)
        img.addRepresentation(r)
        let out = NSImage(size: c.bounds.size, flipped: false) { all in
            img.draw(in: all)
            if let p = popup(w), let v = p.contentView, let q = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: q)
                let i = NSImage(size: v.bounds.size); i.addRepresentation(q)
                i.draw(in: NSRect(origin: NSPoint(x: p.frame.minX - w.frame.minX, y: p.frame.minY - w.frame.minY), size: v.bounds.size), from: .zero, operation: .sourceOver, fraction: 1)
            }
            return true
        }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? out.pngData?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }
}
