import Foundation

/// Checks of chats that keep going (Goals.swift; run with --units): an agent of paper says what the real one would, and
/// every turn the app starts for it is counted. No CLI starts.
@MainActor
enum GoalTests {
    final class Paper: Engine {
        var sent: [String] = []
        var answered: [String] = []
        var alive = true
        var wakes = false
        var isAlive: Bool { alive }
        var expectsWake: Bool { wakes }
        var wakesAt: Date?
        func start(resume: String?, fork: Bool) async throws {}
        func send(_ text: String, images: [String]) { sent.append(text) }
        func interrupt() {}
        func respond(permission itemId: String, allow: Bool, always: Bool) {}
        func answer(_ itemId: String, _ answers: [String: [String]]?) { answered.append(itemId) }
        func setMode(_ mode: String) {}
        func stop() {}
    }

    static func unitChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { report(name, ok, detail) }
        // What the tags say, and what is left for the reader.
        let r = Goals.read("<goal>The parser reads all 40 files\nwithout an error</goal>\nLooking at the parser first.\n\n<goal-status state=\"working\">2 of 40 fail, next: dates</goal-status>")
        check("goal: its tags leave the reply", r.text == "Looking at the parser first." && r.goal == "The parser reads all 40 files without an error" && r.said == Goals.Said(state: "working", word: "2 of 40 fail, next: dates", minutes: nil), "\(r)")
        let w = Goals.read("Building.\n<goal-status state=\"waiting\" minutes=\"25\">the build</goal-status>")
        check("goal: a wait says how long", w.said == Goals.Said(state: "waiting", word: "the build", minutes: 25), "\(w)")
        check("goal: a short form too", Goals.read("Done.\n<goal-status state=\"met\"/>").said?.state == "met", "")
        check("goal: one still being written never shows", ["Hi.\n<goal", "Hi.\n<goal>The par", "Hi.\n<goal-sta", "Hi.\n<goal-status state=\"wor", "Hi.\n<goal-status state=\"working\">2 of"].allSatisfy { Goals.hide($0, live: true) == "Hi." }, "")
        check("goal: other text is left alone", Goals.hide("The goal is <good>, a < b") == "The goal is <good>, a < b" && NextSteps.split("Hi.\n<goal>x</goal>").text == "Hi.", "")

        // A goal grows with every request: over 600 letters it stayed in the reply, and the old one stood.
        let long = String(repeating: "Every file parses, also the old ones. ", count: 24).trimmed, grown = Goals.read("<goal>\(long)</goal>\nOn it.")
        check("goal: a long one is taken up whole and leaves the reply, also while it is written", long.count > 800 && grown.goal == long && grown.text == "On it." && Goals.hide("Hi.\n<goal>" + long, live: true) == "Hi.", "\(grown.goal?.count ?? 0)")
        check("goal: and agents are asked for a short one", AgentPrompts.goal.contains("at most 100 letters") && AgentPrompts.goalGiven.contains("at most 100 letters"), "")
        check("goal: with nothing new there is no report again", [AgentPrompts.goal, AgentPrompts.background, Goals.nextPrompt(Goal(text: "x"))].allSatisfy { $0.contains(AgentPrompts.nothingNew) }, "")
        let sure = ["It all holds.", "**Everything holds.** Nothing was missing.", "The goal holds: 40 of 40 parse.\n\nMore."], found = ["It holds now.", "**Nine hold, one was wrong.**", "Fixed the date. It holds.", "The price doesn’t hold.", "The old price no longer holds.", "**The shop is live.**", ""]
        check("goal: a check's words that only confirm are told from those that corrected something", sure.allSatisfy(Goals.onlyConfirms) && !found.contains(where: Goals.onlyConfirms), "\(sure.map(Goals.onlyConfirms)) \(found.map(Goals.onlyConfirms))")
        let wait = Goal(text: "x", state: .waiting, nextAt: Date().addingTimeInterval(600))
        check("goal: woken before its time, its panel says that it works, not when it goes on", GoalLine.stand(wait, busy: true) == "at work" && GoalLine.stand(wait, busy: false).hasPrefix("goes on at") && GoalLine.stand(Goal(text: "x"), busy: true) == "turn 1", GoalLine.stand(wait, busy: false))

        let model = AppModel.shared, store = model.sessions
        let home = NSTemporaryDirectory() + "cc-goal-units"
        let a = Account(id: "antigravity:" + home, provider: .antigravity, home: home, host: nil, name: "g", email: "g@test.example")
        let saved = model.accounts.setForTests([a])
        Goals.pause = 0
        defer { model.accounts.restoreForTests(saved); Goals.pause = 1 }
        var made: [AgentSession] = []
        defer { for s in made { store.delete(s) } }
        func chat(_ f: (AgentSession) -> Void = { _ in }) -> (AgentSession, Paper) {
            let s = store.create(provider: .antigravity, cwd: "/tmp", accountId: a.id, title: "Goal chat")
            let e = Paper()
            s.engine = e
            s.engineId = "x"
            made.append(s)
            f(s)
            return (s, e)
        }
        func settle() { ChatFilesTests.settle(0.08) }
        func ask(_ s: AgentSession, _ t: String) { ChatFilesTests.wait { await store.send(s, t) } }
        /// A turn of the agent's: `calls` tools, then the reply, then the end.
        func turn(_ s: AgentSession, _ reply: String, calls: Int = 1, error: String? = nil) {
            for _ in 0..<calls { var t = TItem(kind: .tool); t.toolName = "Bash"; t.status = "done"; s.append(t) }
            let it = TItem(kind: .assistant, text: reply)
            s.append(it)
            Goals.hear(s, it.id)
            if let error { s.append(.error(error)) }
            s.append(TItem(kind: .result))
            s.state = .idle
            store.turnFinished(s)
            settle()
        }

        // A piece of work, from your message to the end.
        var (s, e) = chat()
        ask(s, "Fix the parser")
        check("goal: the first message says how it works, and the chat shows only your words", e.sent.last?.hasPrefix("Fix the parser\n\n---\n") == true && e.sent.last?.contains("<goal-status") == true
              && s.items.last?.text == "Fix the parser", "\(e.sent.last?.clipped(80) ?? "-")")
        turn(s, "<goal>Every file parses</goal>\nThree left.\n<goal-status state=\"working\">37 of 40</goal-status>", calls: 3)
        check("goal: the agent sets it from what you asked", s.goal?.text == "Every file parses" && s.goal?.word == "37 of 40" && s.items.contains { $0.text == "Three left." }, "\(String(describing: s.goal))")
        check("goal: the next turn starts by itself", e.sent.count == 2 && e.sent.last?.contains("Every file parses") == true && s.state == .running && s.goal?.turns == 1, "\(e.sent.count) \(s.state)")
        check("goal: how it works is said once", e.sent.last?.contains("<goal>one short sentence") == false, "")
        turn(s, "All parse.\n<goal-status state=\"met\">ran them all</goal-status>")
        check("goal: a claim to have reached it is checked once", s.goal?.state == .checking && e.sent.count == 3 && e.sent.last?.contains("doesn't take your word") == true, "\(String(describing: s.goal?.state))")
        turn(s, "One was wrong, fixed.\n<goal-status state=\"working\">run them again</goal-status>")
        check("goal: a check that finds something goes on", s.goal?.state == .working && e.sent.count == 4, "\(String(describing: s.goal?.state))")
        turn(s, "All parse.\n<goal-status state=\"met\">ran them all again</goal-status>")
        turn(s, "Holds.\n<goal-status state=\"met\">40 of 40</goal-status>")
        check("goal: reached, it stops", s.goal?.state == .reached && s.goal?.word == "40 of 40" && e.sent.count == 5 && s.state == .idle && s.items.last?.text == "Goal reached: Every file parses", "\(String(describing: s.goal?.state)) \(e.sent.count)")
        ask(s, "Thanks")
        check("goal: a reached one goes with your next message", s.goal == nil && e.sent.last == "Thanks", "\(e.sent.last ?? "")")
        turn(s, "You're welcome.", calls: 0)
        check("goal: a chat without one ends its turn as ever", s.state == .idle && e.sent.count == 6, "\(e.sent.count)")

        // A checked goal leaves one answer in the chat.
        do {
            func shown(_ c: AgentSession) -> [String] { c.items.filter { $0.kind == .assistant && !$0.text.trimmed.isEmpty && $0.meta["replaced"] == nil }.map(\.text) }
            func begin(_ report: String) -> AgentSession {
                let c = chat().0
                ask(c, "Publish the page")
                turn(c, "<goal>The page is live</goal>\nBuilding.\n<goal-status state=\"working\">half</goal-status>", calls: 2)
                turn(c, report + "\n<goal-status state=\"met\">opened it</goal-status>")
                return c
            }
            let report = "The page is [live](https://harbor.example/book) and takes cards.\n<suggest>Add a photo</suggest>", met = "<goal-status state=\"met\">opened it again</goal-status>"
            let told = begin(report)
            check("one answer: the check is told to stay silent, or to write the whole reply once more", (told.engine as? Paper)?.sent.last?.contains("write no words at all") == true && (told.engine as? Paper)?.sent.last?.contains("takes the place of the one above") == true, "")
            // It says what it is about to do, and then nothing: the report stands.
            let says = TItem(kind: .assistant, text: "I'll open the page.")
            told.append(says)
            turn(told, met, calls: 2)
            let f = TranscriptView.facts(told.items), ends = told.items.filter { $0.kind == .result }
            check("one answer: a check that found nothing leaves the report alone", told.goal?.state == .reached && shown(told).last == report && !shown(told).contains(says.text) && told.items.contains { $0.id == says.id && $0.kind == .thinking }, "\(shown(told))")
            check("one answer: with its buttons and next steps, and no second footer", ends.count == 3 && f.newestResult == ends[1].id && told.items.first { $0.id == f.newestAnswer }?.text == report && TranscriptView.drawsNothing(ends[2]) && !TranscriptView.drawsNothing(ends[1]), "\(ends.count)")
            check("one answer: and it is the one you are told of", Goals.answer(told)?.text == report, Goals.answer(told)?.text ?? "-")
            for word in ["It all holds.", "The reply above stands.", "Everything in it is still right."] {
                let c = begin(report)
                turn(c, word + "\n" + met)
                check("one answer: \"\(word)\" is no second answer", shown(c).last == report, "\(shown(c))")
            }
            // It found something: the new one stands, the old one folds.
            let new = "The page is [live](https://harbor.example/book) and takes cards, but not yet American Express.\n<suggest>Add a photo</suggest>"
            let c = begin(report)
            turn(c, new + "\n" + met)
            check("one answer: written anew it takes the place of the first", shown(c).last == new && !shown(c).contains(report) && c.items.contains { $0.text == report && $0.meta["replaced"] == "1" } && Goals.answer(c)?.text == new, "\(shown(c))")
            // Something of the first is missing in it, so both stay.
            let less = begin(report)
            turn(less, "American Express doesn't work yet, all the rest is as it was before.\n" + met)
            check("one answer: one that lost the link or is only a word doesn't", shown(less).contains(report) && !Goals.replaces("Fixed.", "The page is up and running for all of them.") && !Goals.replaces("See [it](https://a.example)", "See\n\n| a | b |\n|---|---|\n| 1 | 2 |"), "\(shown(less))")
        }

        // A small thing needs no second look.
        (s, e) = chat()
        ask(s, "Rename it")
        turn(s, "<goal>It is renamed</goal>\nDone.\n<goal-status state=\"met\">looked</goal-status>", calls: 2)
        check("goal: a small thing is done in one turn", s.goal?.state == .reached && e.sent.count == 1, "\(e.sent.count)")

        // Next goals: off, a reached goal is the end (above). On, its agent chooses another, three times at most.
        do {
            let met = "<goal-status state=\"met\">looked</goal-status>"
            let offers = "\n<suggest about=\"Covers empty files\">Add parser tests</suggest>\n<suggest>Publish it</suggest>\n"
            func start() -> (AgentSession, Paper) {
                let c = chat { $0.nextGoals = true }
                ask(c.0, "Rename it")
                turn(c.0, "<goal>It is renamed</goal>\nDone." + offers + met, calls: 2)
                return c
            }
            check("next goals: off until you switch it on, and saved with the chat", !chat().0.nextGoals && AgentSession(record: chat { $0.nextGoals = true }.0.record).nextGoals && !AgentSession(record: chat().0.record).nextGoals, "")
            let (n, ne) = start()
            let asked = ne.sent.last ?? ""
            check("next goals: once it is reached the agent is told to choose another, from what it offered", ne.sent.count == 2 && asked.contains("The goal is reached: It is renamed") && asked.contains("\"Add parser tests\" (Covers empty files), \"Publish it\"")
                  && asked.contains("number 1 of at most 3") && n.goal?.choosing == true && n.state == .running, asked.clipped(300))
            check("next goals: and never to publish, send, spend or delete by itself", asked.contains(AgentPrompts.alone) && ["publish", "send", "spend money", "delete"].allSatisfy(AgentPrompts.alone.contains), "")
            check("next goals: the chat says so in a line of its own", n.items.suffix(2).map(\.text) == ["Goal reached: It is renamed", "Chooses its next goal, 1 of 3"], "\(n.items.suffix(2).map(\.text))")
            check("next goals: its panel says that it chooses", GoalLine.stand(n.goal!) == "reached, chooses the next" && Goals.word(n) == "Persistent", GoalLine.stand(n.goal!))
            check("next goals: that is saved too", AgentSession(record: n.record).goal?.choosing == true, "")
            turn(n, "<goal>The parser has tests</goal>\nOne written.\n<goal-status state=\"working\">1 of 3</goal-status>")
            check("next goals: it works toward the one it chose, with the same rule in every turn", n.goal?.text == "The parser has tests" && n.goal?.nth == 1 && n.goal?.choosing == nil && ne.sent.count == 3
                  && ne.sent.last?.contains("Keep working toward the goal: The parser has tests") == true && ne.sent.last?.contains(AgentPrompts.alone) == true && NextGoalsRow.count(n) == "1 of 3", "\(String(describing: n.goal))")
            turn(n, "All three." + met)
            check("next goals: what it chose is checked like yours", n.goal?.state == .checking && ne.sent.last?.contains("doesn't take your word") == true && ne.sent.last?.contains(AgentPrompts.alone) == true, "")
            turn(n, "It holds.\n" + met)
            check("next goals: then it chooses the second, and nothing offered before is offered again", n.goal?.choosing == true && ne.sent.last?.contains("number 2 of at most 3") == true && ne.sent.last?.contains("Take the next step you would offer them first") == true, ne.sent.last?.clipped(260) ?? "")
            turn(n, "<goal>The docs name it</goal>\nDone.\n" + met)
            turn(n, "<goal>The old name is gone</goal>\nDone.\n" + met)
            let end = ne.sent.count
            check("next goals: after the third it stops", n.goal?.state == .reached && n.goal?.nth == 3 && n.state == .idle && n.items.last?.text == "Goal reached: The old name is gone", "\(String(describing: n.goal)) \(end)")
            // Awake again without a word of yours: by its own background work, or by another chat.
            func hands(_ s: AgentSession, _ t: String) { ChatFilesTests.wait { await store.send(s, t, program: true) } }
            turn(n, "<goal>The build is green too</goal>\nBegan.\n<goal-status state=\"working\">x</goal-status>")
            check("next goals: woken by its own work after the third, it takes up no fourth", n.goal?.state == .reached && n.goal?.nth == 3 && ne.sent.count == end && n.state == .idle && !n.items.contains { $0.text.contains("<goal>") }, "\(String(describing: n.goal)) \(ne.sent.count - end)")
            hands(n, "The sub-chat is done")
            turn(n, "<goal>What it found is in</goal>\nBegan.\n<goal-status state=\"working\">x</goal-status>")
            check("next goals: nor when another chat writes to it", n.goal?.state == .reached && n.goal?.nth == 3 && ne.sent.count == end + 1 && n.state == .idle, "\(String(describing: n.goal)) \(ne.sent.count - end)")
            let after = ne.sent.count
            ask(n, "And now the icon")
            turn(n, "<goal>The icon is new</goal>\nDone.\n" + met)
            check("next goals: your next message counts from the start", ne.sent.count == after + 2 && ne.sent.last?.contains("number 1 of at most 3") == true, "\(ne.sent.count - after)")

            // Nothing left to do.
            let (o, oe) = start()
            turn(o, "Nothing left that I can do alone.\n<suggest>Publish it</suggest>", calls: 0)
            check("next goals: with nothing left it names none and stops", o.goal?.state == .reached && o.goal?.choosing == nil && oe.sent.count == 2 && o.state == .idle, "\(String(describing: o.goal))")
            check("next goals: and the answer you waited for is still the report", Goals.answer(o)?.text.hasPrefix("Done.") == true, Goals.answer(o)?.text ?? "-")
            Goals.setNext(o, false); Goals.setNext(o, true); settle()
            check("next goals: switched on where the goal is reached, it chooses right away", o.goal?.choosing == true && oe.sent.count == 3, "\(oe.sent.count)")
            turn(o, "<goal>It is renamed</goal>\nOnce more.\n<goal-status state=\"working\">x</goal-status>")
            check("next goals: the same goal over again is none", o.goal?.state == .reached && oe.sent.count == 3, "\(String(describing: o.goal))")

            // Another chat's word leaves the count and the rule as they are, also out of the queue; yours doesn't.
            let (u, ue) = start()
            turn(u, "Nothing left that I can do alone.", calls: 0)
            turn(u, "<goal>The build is green too</goal>\nBegan.\n<goal-status state=\"working\">x</goal-status>")
            check("next goals: a goal it names when its own work wakes it is one of the three", u.goal?.nth == 1 && ue.sent.last?.contains(AgentPrompts.alone) == true, "\(String(describing: u.goal))")
            func wait() { RunLoop.main.run(until: Date().addingTimeInterval(0.9)) }
            store.enqueue(u, "The sub-chat is done", program: true)
            turn(u, "More.\n<goal-status state=\"working\">x</goal-status>"); wait()
            check("next goals: what another chat sends isn't your word", ue.sent.last == "The sub-chat is done" && u.goal?.nth == 1 && u.goal?.state == .working, "\(ue.sent.last?.clipped(80) ?? "") \(String(describing: u.goal))")
            turn(u, "Read.\n<goal-status state=\"working\">x</goal-status>")
            check("next goals: and the rule stands in the turn after it", ue.sent.last?.contains(AgentPrompts.alone) == true, ue.sent.last?.clipped(200) ?? "")
            turn(u, "Done.\n" + met)
            store.enqueue(u, "One more thing from it", program: true)
            turn(u, "It holds.\n" + met); wait()
            let first = ue.sent.last == "One more thing from it"
            turn(u, "Read that too.", calls: 0)
            check("next goals: a message of another chat goes first, then it still chooses", first && u.goal?.choosing == true && ue.sent.last?.contains("number 2 of at most 3") == true, "\(first) \(ue.sent.last?.clipped(200) ?? "")")
            store.enqueue(u, "Now the docs")
            turn(u, "<goal>The docs name it</goal>\nBegan.\n<goal-status state=\"working\">x</goal-status>"); wait()
            check("next goals: what you had queued is your word", ue.sent.last == "Now the docs" && u.goal?.text == "The docs name it" && u.goal?.nth == nil, "\(ue.sent.last?.clipped(80) ?? "") \(String(describing: u.goal))")
            store.stop(u)

            // Yours comes first.
            let (p, pe) = start()
            store.stop(p)
            turn(p, "<goal>The parser has tests</goal>\nBegan.\n<goal-status state=\"working\">x</goal-status>")
            check("next goals: stopped while it chooses, it takes up none", p.goal?.state == .reached && p.goal?.text == "It is renamed" && pe.sent.count == 2 && p.state == .idle, "\(String(describing: p.goal)) \(pe.sent.count)")
            ask(p, "Go on with the tests")
            turn(p, "<goal>The parser has tests</goal>\nBegan.\n<goal-status state=\"working\">x</goal-status>")
            check("next goals: and what you ask after that is yours", p.goal?.text == "The parser has tests" && p.goal?.nth == nil && pe.sent.last?.contains(AgentPrompts.alone) == false, "\(String(describing: p.goal))")
            let (q, qe) = start()
            Goals.setNext(q, false)
            turn(q, "<goal>The parser has tests</goal>\nBegan.\n<goal-status state=\"working\">x</goal-status>")
            check("next goals: switched off while it chooses, it takes up none", q.goal?.state == .reached && qe.sent.count == 2, "\(String(describing: q.goal))")
            let (r, re) = start()
            turn(r, "<goal>The parser has tests</goal>\nBegan.\n<goal-status state=\"working\">x</goal-status>")
            Goals.setNext(r, false)
            turn(r, "Done.\n" + met); turn(r, "It holds.\n" + met)
            check("next goals: switched off later, the one at hand is finished and no other follows", r.goal?.state == .reached && r.goal?.text == "The parser has tests" && re.sent.count == 4, "\(String(describing: r.goal)) \(re.sent.count)")

            // A turn that broke while it chose.
            let (f, fe) = start()
            turn(f, "", error: "API Error: 529 overloaded")
            Goals.tick(now: Date().addingTimeInterval(61)); settle()
            check("next goals: a turn that failed while it chose is tried again, with the same steps", fe.sent.count == 3 && fe.sent.last?.contains("\"Add parser tests\"") == true && f.goal?.choosing == true, fe.sent.last?.clipped(200) ?? "")
        }

        // What stops it.
        (s, e) = chat()
        ask(s, "Deploy it")
        turn(s, "<goal>It is live</goal>\n<goal-status state=\"blocked\">the password for the host</goal-status>")
        check("goal: only you can move it on, so it waits for you", s.goal?.state == .blocked && e.sent.count == 1 && s.state == .idle, "\(String(describing: s.goal?.state))")
        let entry = NeedsYouScan.entries(s, isJob: false)
        check("goal: and it is among what needs you", entry.first?.kind == .goal && entry.first?.need == "the password for the host" && entry.count == 1, "\(entry.map(\.need))")
        ask(s, "It is hunter2")
        check("goal: your answer sets it going again", s.goal?.state == .working && e.sent.count == 2, "")
        store.stop(s)
        check("goal: Stop stops it too", s.goal?.state == .paused, "\(String(describing: s.goal?.state))")
        turn(s, "Stopped.\n<goal-status state=\"working\">half</goal-status>")
        check("goal: and it stays stopped", e.sent.count == 2 && s.state == .idle && s.goal?.state == .paused, "\(e.sent.count)")
        Goals.resume(s); settle()
        check("goal: until you say go on", e.sent.count == 3 && s.goal?.state == .working, "\(e.sent.count)")
        for _ in 0..<3 { turn(s, "Thinking.\n<goal-status state=\"working\">soon</goal-status>", calls: 0) }
        check("goal: three turns that change nothing end it", s.goal?.state == .paused && s.goal?.word.contains("changed nothing") == true && e.sent.count == 5, "\(e.sent.count) \(s.goal?.word ?? "")")

        // The buttons over the message box answer it: "Continue" only told it to keep working, and it asked for the yes once more.
        do {
            let (b, be) = chat()
            ask(b, "Order the flyers")
            turn(b, "<goal>The flyers are ordered</goal>\nThe cart is full.\n\n**Needs you:** Shall I order the flyers?\n\n- **Order them:** 90 euros, no way back\n- **Not yet:** costs nothing\n\n<goal-status state=\"blocked\">Your yes to pay 90 euros for the flyers, they can't be returned</goal-status>")
            let one = GoalAsk.of(b)
            check("goal ask: the question, what it leaves out, and its ways as buttons", one?.words == "Shall I order the flyers?" && one?.more == "Your yes to pay 90 euros for the flyers, they can't be returned"
                  && one?.answers.map(\.name) == ["Order them", "Not yet"] && one?.answers.first?.help == "Answer “Order them”: 90 euros, no way back", "\(String(describing: one))")
            if let a = one?.answers.first { GoalAsk.give(a, in: b); settle() }
            check("goal ask: a click sends what the button says as your message, and it goes on", be.sent.last == "Order them" && b.items.last { $0.kind == .user }?.text == "Order them" && b.goal?.state == .working && GoalAsk.of(b) == nil && Goals.notice(b) == nil,
                  "\(be.sent.last?.clipped(120) ?? "-") \(String(describing: b.goal))")
            turn(b, "The price went up.\n<goal-status state=\"blocked\" yes=\"Order for 95 euros\">Shall I order them for 95 euros? They can't be returned.</goal-status>")
            let two = GoalAsk.of(b), kept = AgentSession(record: b.record).goal?.yes
            check("goal ask: the agent names the yes, and it is kept with the chat", two == GoalAsk(words: "Shall I order them for 95 euros? They can't be returned.", answers: [.init(name: "Order for 95 euros")]) && kept == "Order for 95 euros", "\(String(describing: two)) \(kept ?? "-")")
            let row = NeedsYouScan.entries(b, isJob: false).first
            check("goal ask: the same button in Needs you, and no Go on", row?.steps == ["Order for 95 euros"] && row?.goesOn == false && row?.need == two?.words, "\(String(describing: row))")
            if let a = two?.answers.first { GoalAsk.give(a, in: b); settle() }
            check("goal ask: a yes is used once", be.sent.last == "Order for 95 euros" && b.goal?.yes == nil && b.goal?.state == .working, "\(be.sent.last?.clipped(120) ?? "-")")
            store.stop(b)
        }

        // Your messages come first.
        (s, e) = chat()
        ask(s, "Go")
        store.enqueue(s, "And the docs")
        turn(s, "<goal>Done</goal>\n<goal-status state=\"working\">x</goal-status>")
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))
        check("goal: a message you queued goes before its next turn", e.sent.count == 2 && e.sent.last == "And the docs", "\(e.sent.count) \(e.sent.last?.clipped(60) ?? "")")
        store.stop(s)

        // Waiting and failing, by the clock.
        (s, e) = chat()
        ask(s, "Build")
        turn(s, "<goal>It builds</goal>\n<goal-status state=\"waiting\" minutes=\"20\">the build</goal-status>")
        Goals.tick(now: Date().addingTimeInterval(19 * 60)); settle()
        let early = e.sent.count
        Goals.tick(now: Date().addingTimeInterval(21 * 60)); settle()
        check("goal: it waits as long as the agent said, then looks again", early == 1 && e.sent.count == 2, "\(early) \(e.sent.count)")
        turn(s, "", error: "API Error: 529 overloaded")
        check("goal: a failed turn is tried again after a minute", s.goal?.failures == 1 && e.sent.count == 2 && abs((s.goal?.nextAt?.timeIntervalSinceNow ?? 0) - 60) < 2, "\(String(describing: s.goal?.nextAt?.timeIntervalSinceNow))")
        Goals.tick(now: Date().addingTimeInterval(61)); settle()
        check("goal: and told that it was cut off", e.sent.count == 3 && e.sent.last?.contains("cut off by an error") == true, "")
        for _ in 0..<3 { turn(s, "", error: "API Error: 529 overloaded"); Goals.tick(now: Date().addingTimeInterval(1000)); settle() }
        check("goal: four failures in a row end it", s.goal?.state == .paused && s.goal?.word.contains("4 failed") == true && e.sent.count == 5, "\(e.sent.count) \(s.goal?.word ?? "")")

        // A question nobody answers.
        (s, e) = chat()
        ask(s, "Paint it")
        s.goal = Goal(text: "It is painted")
        var q = TItem(id: "q1", kind: .permission)
        q.status = "pending"
        q.meta["ask"] = AskForm(fields: [AskForm.Field(id: "c", question: "Which colour?", kind: .one, options: [AskForm.Option(label: "Red")])]).text
        s.append(q)
        s.state = .waiting
        Goals.tick(now: Date().addingTimeInterval(200))
        let patient = e.answered.isEmpty
        Goals.tick(now: Date().addingTimeInterval(400))
        check("goal: a question nobody answers for five minutes is decided by the agent", patient && e.answered == ["q1"], "\(e.answered)")
        check("goal: and it hears that nobody answered yet, not that you skipped it", AskForm.declined(s.items.first { $0.id == "q1" }) == AskForm.unanswered && AskForm.declined(q) == AskForm.skipped, "")
        // What only you can give: a tool that wants a yes heard a no after five minutes (24 Dec 2026).
        (s, e) = chat()
        ask(s, "Paint it")
        s.goal = Goal(text: "It is painted")
        for (id, form) in [("allow", AskForm(message: "Allow Claude to use TextEdit?", fields: AskForm.yes)), ("key", AskForm(fields: [AskForm.Field(id: "k", kind: .secret)])),
                           ("page", AskForm(message: "Sign in", link: "https://example.com"))] {
            var only = TItem(id: id, kind: .permission)
            only.status = "pending"
            only.meta["ask"] = form.text
            s.append(only)
        }
        s.state = .waiting
        Goals.tick(now: Date().addingTimeInterval(4000))
        check("goal: a permission, a secret and a sign-in wait for you", e.answered.isEmpty && s.items.filter(\.blocks).count == 3, "\(e.answered)")

        // The app was quit in between: the goal and the switch are saved, and it goes on.
        (s, e) = chat()
        s.goal = Goal(text: "All of it", word: "half", turns: 4)
        s.persistent = true
        s.briefed = true
        let back = AgentSession(record: s.record)
        check("goal: it is saved with the chat", back.goal == s.goal && back.persistent == true && back.briefed, "")
        s.updated = Date().addingTimeInterval(-60)
        Goals.tick(); settle()
        check("goal: left without a next turn, it goes on", e.sent.count == 1 && s.goal?.turns == 5, "\(e.sent.count)")
        s.compacted()
        turn(s, "ok\n<goal-status state=\"working\">x</goal-status>")
        check("goal: after the conversation was compacted, it is told again how goals work", e.sent.last?.contains("<goal>one short sentence") == true && e.sent.last?.contains("The goal so far: All of it") == true, "")

        // Off.
        let (o, oe) = chat { $0.persistent = false }
        ask(o, "Fix it")
        turn(o, "<goal>x</goal>Fixed.\n<goal-status state=\"working\">y</goal-status>")
        check("goal: turned off, a chat stops after its turn and hears nothing of goals", oe.sent == ["Fix it"] && o.goal == nil && o.items.contains { $0.text == "Fixed." }, "\(oe.sent)")
        let kid = store.create(provider: .antigravity, cwd: "/tmp", accountId: a.id, parent: o, kind: .sub, title: "Kid")
        kid.startedByAgent = true
        check("goal: not in a sub-session an agent started, nor on a side chat", !Goals.on(kid) && { kid.startedByAgent = false; kid.side = true; return !Goals.on(kid) }(), "")
        // The battery is no reason to stand still: sent on once within a minute, told so, and then what it says stands.
        do {
            let (b, be) = chat()
            ask(b, "Fix it")
            turn(b, "<goal>It builds</goal>\n<goal-status state=\"waiting\" minutes=\"60\">The build starts at 12% battery</goal-status>")
            let soon = b.goal?.state == .waiting && (b.goal?.nextAt).map { $0.timeIntervalSinceNow < 61 } == true
            check("battery: a wait for it lasts a minute, not an hour", soon, "\(String(describing: b.goal))")
            check("battery: and the next turn says that it is no reason", Goals.nextPrompt(b.goal!).contains(AgentPrompts.power) && !Goals.nextPrompt(Goal(text: "x", word: "the build")).contains(AgentPrompts.power), "")
            let (c, _) = chat()
            ask(c, "Fix it")
            turn(c, "<goal>It builds</goal>\n<goal-status state=\"blocked\">Plug in the MagSafe cable</goal-status>")
            check("battery: it doesn't stop to ask for a charger", c.goal?.state == .waiting, "\(String(describing: c.goal))")
            let (d, _) = chat()
            ask(d, "Fix it")
            turn(d, "<goal>It builds</goal>\n<goal-status state=\"blocked\">Which account should pay?</goal-status>")
            check("battery: a real question still stops it", d.goal?.state == .blocked, "\(String(describing: d.goal))")
            let (old, heard) = chat { $0.tablesTold = false }
            ask(old, "Fix it")
            check("battery: a chat begun before the rule hears it with the next message, one that has it doesn't", heard.sent.last?.contains(AgentPrompts.power) == true && be.sent.first?.contains(AgentPrompts.power) == false, "")
        }
        // The rule about tables, for a chat begun before it was in the system prompt.
        do {
            let (old, heard) = chat { $0.tablesTold = false }
            ask(old, "Which is better?")
            let first = heard.sent.last?.contains("begin the answer with a markdown table") == true, once = old.tablesTold && old.tablesSaid && AgentSession(record: old.record).tablesSaid
            // A copy may begin before the message that carried it.
            let copy = store.forkAt(old, at: nil, kind: .sub, title: "Copy", side: false)
            check("tables: a copy of such a chat hears it too", !copy.tablesTold && copy.tablesSaid, "\(copy.tablesTold) \(copy.tablesSaid)")
            made.append(copy)
            old.forgot()
            let new = chat().0
            new.forgot()
            check("tables: an older chat hears the rule once, and again after a summary or a message that never arrived", first && once && !old.tablesTold && new.tablesTold, "\(first) \(once) \(old.tablesTold) \(new.tablesTold)")
        }
        // Rules that changed in an update reach the chats that are open, once.
        do {
            var before = chat().0.record
            let same = AgentSession(record: before).tablesTold
            before.rules = "an older build's"
            let old = AgentSession(record: before)
            before.rules = nil
            let older = AgentSession(record: before)
            before.engineId = nil
            check("rules: a chat that was told others hears the new ones, one that has them or hasn't begun doesn't", same && !old.tablesTold && !older.tablesTold && AgentSession(record: before).tablesTold
                  && AgentPrompts.rulesStamp.count == 12, "\(same) \(old.tablesTold) \(older.tablesTold) \(AgentPrompts.rulesStamp)")
            let said = AgentPrompts.withTables(old, "Go on"), again = AgentPrompts.withTables(old, "Go on")
            check("rules: once, with your message, and it is kept", said.hasPrefix("Go on\n\n---\n") && said.contains(AgentPrompts.reply) && again == "Go on" && AgentSession(record: old.record).tablesTold, again.clipped(60))
            check("rules: with how large a file stands and how an email is shown, as new chats have it", said.contains(AgentPrompts.sizes) && said.contains(AgentPrompts.mails) && AgentPrompts.artifacts.contains(AgentPrompts.sizes) && AgentPrompts.artifacts.contains(AgentPrompts.mails + ";\n")
                  && said.contains("size=\"icon\"") && said.contains("height=\"420\"") && said.contains("only a draft gets Send"), said.suffix(200).description)
        }
        check("goal: a command of the CLI's own goes as it is", { let (c, ce) = chat(); ask(c, "/compact"); return ce.sent == ["/compact"] && !c.briefed }(), "")
        // A new conversation hears it again.
        let (n, ne) = chat { $0.briefed = true }
        ne.alive = true
        ask(n, "One")
        check("goal: said once per conversation", ne.sent == ["One"], "\(ne.sent)")
    }
}
