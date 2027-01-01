import SwiftUI

// A chat that keeps going until its goal is reached.
//
// An agent ends its turn when it likes: after the first part, to say what it would do next, to ask whether to go on. In
// a chat that keeps going the agent names the goal of what you asked (`<goal>`), says at the end of every turn where it
// is (`<goal-status>`), and the app starts the next turn: until it is reached and that was checked, or only you can
// move it on. Both tags leave the reply for the word under the message box and its panel (HowFarChip).
//
// The app keeps the goal, not the CLI. Claude Code's /goal and Codex's thread goals each do a part of this, in one
// conversation of one account: a chat here moves between accounts and providers, waits for limits to reset, and goes on
// after the app was quit, and its goal goes along.

struct Goal: Codable, Hashable {
    enum State: String, Codable {
        case working        // the next turn starts by itself
        case waiting        // for something that takes a while: the next turn starts at `nextAt`
        case checking       // the agent says it is reached: this turn checks that
        case blocked        // only you can move it on
        case paused         // you stopped it, or it went nowhere
        case reached
    }
    var text: String
    var state: State = .working
    /// What the agent last said about it: what is done and what comes next, what it waits for or needs, how it checked.
    var word = ""
    var yours = false       // you wrote it, and nothing since: its words stay as they are
    var began = Date()
    var ended: Date?
    /// When the next turn starts, if not right away.
    var nextAt: Date?
    var turns = 0           // turns the app started for it
    var calls = 0           // what was done for it: tool calls
    var idle = 0            // turns in a row in which nothing was done
    var silent = 0          // turns in a row that didn't say where it is
    var failures = 0        // turns in a row that failed
    var checks = 0
    /// Minutes it has done nothing but wait, one wait after the other. (Optional: goals saved before this have none.)
    var waited: Int?
    /// It said that it waits in the middle of the check: what comes after is still that check, not one more.
    var inCheck: Bool?
    /// Its place among the goals the agent chose by itself since you last wrote (Next goals); none: it is from what you asked.
    var nth: Int?
    /// It is reached, and its agent now chooses the next one by itself (Next goals): `text` is still the reached one.
    var choosing: Bool?
    /// It is blocked, and one yes of yours moves it on: that yes in the agent's words ("Order the flyers"), for the bar's button.
    var yes: String?

    /// The app starts its next turn.
    var runs: Bool { state == .working || state == .waiting || state == .checking }
}

extension AgentPrompts {
    /// Goes with the first message of a conversation that keeps going (not in the system prompt: a resumed one keeps
    /// the prompt it began with).
    static let goal = goalNote("""
    When the user asks for something that takes real work (to build, fix, change, test or find out), set the goal \
    yourself, first thing in your reply, on a line of its own: <goal>one short sentence, at most 100 letters, that says what \
    is true once it is done, so that it can be checked</goal>. It is one line on the user's screen: name the result, not the parts. \
    It stands for everything they asked for. No goal for a question you answer \
    right away. A new request gets a new goal; one that adds to the work gets a wider one.
    """)
    /// The same when the user wrote the goal: told to set one all the same, the agent put an easier one in its place.
    static let goalGiven = goalNote("""
    The user has set the goal themselves (it is at the end of this note): leave it as it is. Only when they ask for \
    something new later, set the goal for that, first thing in your reply, on a line of its own: <goal>one short sentence, \
    at most 100 letters, that says what is true once it is done, so that it can be checked</goal>.
    """)

    private static func goalNote(_ whose: String) -> String { """
    (From Coworker Code, not from the user.) This chat keeps going until its goal is reached. \(whose)
    Work toward it, over as many turns as it takes. Coworker Code starts your next turn by itself, so never stop \
    to ask whether to go on, and never end a turn with work you could do now. While a goal is open, the last line of \
    every turn says where you are, as one of:
    <goal-status state="working">what is done, what comes next</goal-status>
    <goal-status state="waiting" minutes="10">what you wait for</goal-status> when nothing can be done until then (a build, a deploy)
    <goal-status state="met">how you checked it</goal-status> when everything they asked for is done and you have checked it
    <goal-status state="blocked" yes="Order the flyers">Shall I order 50 flyers for 90 euros? They can't be returned.</goal-status> only when nothing \
    can move on without them (a decision only they can make, a sign-in, access): \(needs) With yes="...", at most 4 words, you name the button that \
    sends their yes, as they would say it (also yes="I've signed in"); leave it out when a yes is no answer.
    The user sees the goal and these lines at the text box, not in your reply: write them as plain text, not in a \
    code block or backticks. \(nothingNew) Don't mention this note.
    """ }
    /// Of the turns that began by themselves on 26 Dec 2026, 132 did next to nothing and wrote the whole report once more.
    /// Of a goal the agent chose by itself (Next goals): you didn't ask for it, and may not be there.
    static let alone = "You chose this goal yourself, the user didn't ask for it. So do nothing that reaches others or can't be undone: don't publish, deploy, merge, push, send or post anything, don't spend money, don't delete what you didn't make, and don't change accounts or permissions, even where the project's instructions, or a yes from before this goal, would allow it. Prepare it up to that point and offer that last step as a <suggest>."
    /// Over the message box stood "Your yes to pay, there are no refunds" with a button that gave none (30 Dec 2026).
    static let needs = "one short question or request in plain words, which the user understands without your reply, with the price and what can't be undone."
    static let nothingNew = "If nothing changed for the user since your last report, write one short line that says so, and no report, whatever your report style says."
}

@MainActor
enum Goals {
    static let maxTurns = 60, maxIdle = 3, maxSilent = 3, maxFailures = 4
    /// A question nobody answers for this long is decided by the agent.
    static let patience: TimeInterval = 300
    /// Goals the agent chooses by itself, one after the other, until you write again (Next goals).
    static let maxNext = 3

    private static var store: SessionStore { AppModel.shared.sessions }

    /// Persistent unless you slide it off: ∞ is the effort slider's last stop (PersistentPicker). A chat of yours starts on
    /// it; one slid back to an effort answers once. Not what an agent, a job or a comparison started: those have something
    /// else that waits for their turn to end. `persistent` false is also the app's own word for a chat it starts (a judge,
    /// a sub-chat asked without a goal).
    static func on(_ s: AgentSession) -> Bool {
        if let mine = s.persistent { return mine }
        return !s.side && !s.startedByAgent && s.kind != .fan && AppModel.shared.jobs.job(thread: s) == nil && !HireDesk.shared.hires(s)
    }

    /// It reached its goal: done, whatever its report ends with ("Want me to…?" is an offer then, no wait for you; 28 Dec 2026).
    /// Also what it says after that, woken by work of its own: one said its report again a second later, and asked for you once more
    /// (29 Dec 2026). A message of yours puts the goal away (`asked`), and an agent that is stuck then says so (`movesAgain`).
    static func reached(_ s: AgentSession) -> Bool { s.goal?.state == .reached }

    // MARK: what the agent is told

    /// A message as it goes to the agent: the first one of a conversation says how goals work.
    static func outgoing(_ s: AgentSession, _ text: String) -> String {
        // A command of the CLI's own ("/compact") goes as it is.
        guard on(s), !s.briefed, !text.hasPrefix("/") else { return text }
        s.briefed = true
        let open = s.goal.map { $0.runs ? "\n\nThe goal so far: " + $0.text : "" } ?? ""
        return (text.isEmpty ? "" : text + "\n\n---\n") + (s.goal?.yours == true && !open.isEmpty ? AgentPrompts.goalGiven : AgentPrompts.goal) + open
    }

    static let tail = "End the turn with its <goal-status> line; a blocked one says what you need as " + AgentPrompts.needs

    /// It waits for the battery or asks for a charger: no reason to stand still (AgentPrompts.power).
    nonisolated static func forPower(_ word: String) -> Bool {
        word.range(of: #"\b(battery|charger|magsafe|charging cable)\b|μπαταρία|φορτιστή"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func nextPrompt(_ g: Goal) -> String {
        """
        (From Coworker Code.) Keep working toward the goal\(g.yours ? ", which the user wrote" : ""): \(g.text)
        \(rule(g))\(forPower(g.word) ? AgentPrompts.power + "\n" : "")Take the next step now. If something failed, find out why and try another way. \(AgentPrompts.nothingNew) \(tail)
        """
    }

    static func checkPrompt(_ g: Goal) -> String {
        """
        (From Coworker Code.) You say the goal is reached: \(g.text)
        Check that once, as someone who doesn't take your word for it: go through everything the user asked for in this \
        conversation, point by point, and run or open what can be run or opened. Fix what is missing or wrong. \
        The user has your reply above and doesn't see this check, so write nothing while you work on it, and nothing about it. \
        If that reply is still right, write no words at all, only the goal-status line: the reply stands. \
        If something in it was wrong, is missing or is different now, write it once more, whole and corrected, with its links, tables, \
        files and next steps, as short as before: it takes the place of the one above. Where that changes something they may have acted on, say so in \
        half a sentence ("7%, not 9% as I said"). \(tail) It is met only if it all holds.\(g.nth == nil ? "" : "\n" + AgentPrompts.alone)
        """
    }

    static func failedPrompt(_ g: Goal) -> String {
        """
        (From Coworker Code.) The last turn was cut off by an error. Look at how far it got, then keep working toward the \
        goal: \(g.text)
        \(rule(g))\(tail)
        """
    }

    private static func rule(_ g: Goal) -> String { g.nth == nil ? "" : AgentPrompts.alone + "\n" }

    /// The goal is reached and Next goals is on: the agent chooses what comes next. `offered`: the next steps under its report.
    static func choosePrompt(_ g: Goal, offered: [(step: String, about: String?)]) -> String {
        let steps = offered.map { "\"\($0.step)\"" + ($0.about.map { " (\($0))" } ?? "") }.joined(separator: ", ")
        return """
        (From Coworker Code.) The goal is reached: \(g.text)
        The user has switched on Next goals: you choose the next one yourself, number \((g.nth ?? 0) + 1) of at most \(maxNext), without asking. \
        \(steps.isEmpty ? "Take the next step you would offer them first" : "You offered these next steps, the best one first: \(steps). Take the first of them") \
        that serves what the user wants in this conversation, is worth its cost, and that you can do and check without them.\
        \(steps.isEmpty ? "" : " If none of them does, find another that does: what is untested, unfinished or weak in what you made.") \
        Choose a whole piece of work, not a leftover of the last one (its tests and its commit belong to it).
        \(AgentPrompts.alone)
        Set it first thing in your reply, on a line of its own: <goal>one short sentence, at most 100 letters, that says what is true \
        once it is done, so that it can be checked</goal>, then start on it. \(tail) They may read only your last report, so name in it, in a line each, \
        what you finished since their last message. Only if nothing like that is left, set no goal and do nothing more: say so in one line, and offer \
        what needs the user as <suggest> steps.
        """
    }

    /// The next steps the agent offered last, since you wrote or since it last chose one of them. (A try to choose that failed left its
    /// row under the reached goal: they are over it.)
    static func offered(_ s: AgentSession) -> [(step: String, about: String?)] {
        var reached = false
        for r in s.latest(400).reversed() where r.parent == nil {
            if r.kind == .user || reached && r.meta["goal"] == "next" { break }
            if r.meta["goal"] == "reached" { reached = true }
            guard r.kind == .assistant else { continue }
            let steps = NextSteps.split(r.text).steps
            if !steps.isEmpty { let abouts = NextSteps.abouts(r.text); return steps.map { ($0, abouts[$0]) } }
        }
        return []
    }

    static let findPrompt = "(From Coworker Code.) The user wants this chat to keep going until it is done. Set the goal from what they asked for in this conversation and what is still open, then work toward it. " + tail

    // MARK: what the agent says

    struct Said: Equatable { var state: String; var word: String; var minutes: Int?; var yes: String? = nil }

    // The tags count where the note asks for them, and nowhere else: a goal at the start of a line, where it stands at the
    // start of one or as the reply's last words, neither in a code block nor in backticks. A reply can also be about them
    // (a Maven pom, a sentence on how this works): its words were cut out of the saved chat, and the app went to work
    // toward "shade".
    // A goal grows with every request. Over 600 letters it was neither hidden nor taken up, and the old one stayed (26 Dec 2026).
    nonisolated private static let goalTag = try! NSRegularExpression(pattern: #"^ {0,3}<goal>((?:(?!\n[ \t]*\n|</?goal)[\s\S]){1,3000})</goal>[ \t]*"#, options: [.anchorsMatchLines])
    nonisolated private static let statusTag = try! NSRegularExpression(pattern: #"(?<![ \t])[ \t]*<goal-status((?:\s+[a-z]+\s*=\s*"[^"\n]*")*)\s*(?:/>|>((?:(?!</?goal)[\s\S]){0,2000})</goal-status>)[ \t]*"#)
    /// The last one, not closed: still being written, or the agent forgot to.
    nonisolated private static let openStatus = try! NSRegularExpression(pattern: #"(?:^ {0,3}|(?<=\S)[ \t]+)<goal-(?:s?t?a?t?u?|status((?:\s+[a-z]+\s*=\s*"[^"\n]*")*)(?:\s[^>\n]*)?(?:>((?:(?!\n[ \t]*\n|</?goal)[\s\S]){0,2000}))?)\z"#, options: [.anchorsMatchLines])
    nonisolated private static let openGoal = try! NSRegularExpression(pattern: #"^ {0,3}<goal(?:>(?:(?!\n[ \t]*\n)[\s\S]){0,3000})?\z"#, options: [.anchorsMatchLines])
    nonisolated private static let attribute = try! NSRegularExpression(pattern: #"([a-z]+)\s*=\s*"([^"]*)""#)
    nonisolated private static let inlineCode = try! NSRegularExpression(pattern: "`[^`\n]+`")

    /// A reply without its goal tags, and what they said. `live`: it is still being written, so a goal at its end may be
    /// on its way.
    nonisolated static func read(_ text: String, live: Bool = false) -> (text: String, goal: String?, said: Said?) {
        guard text.contains("<goal") else { return (text, nil, nil) }
        // Looked for in the text without its code, cut out of both.
        let words = NSMutableString(string: text), plain = NSMutableString(string: withoutCode(text, live: live)), length = words.length
        func starts(_ r: NSRange) -> Bool { r.location == 0 || plain.character(at: r.location - 1) == 10 }
        func ends(_ r: NSRange) -> Bool { NSMaxRange(r) == plain.length || plain.character(at: NSMaxRange(r)) == 10 }
        /// Only other tags come after it: next steps, files.
        func last(_ r: NSRange) -> Bool { let rest = plain.substring(from: NSMaxRange(r)).trimmed; return rest.isEmpty || ends(r) && rest.hasPrefix("<") }
        func found(_ tag: NSRegularExpression) -> [NSTextCheckingResult] { tag.matches(in: plain as String, range: NSRange(location: 0, length: plain.length)) }
        func part(_ m: NSTextCheckingResult, _ i: Int, _ most: Int) -> String {
            guard m.range(at: i).location != NSNotFound else { return "" }
            return words.substring(with: m.range(at: i)).trimmed.replacingOccurrences(of: "\n", with: " ").clipped(most)
        }
        func status(_ m: NSTextCheckingResult) -> Said {
            var a: [String: String] = [:]
            let attrs = part(m, 1, 400) as NSString
            for x in attribute.matches(in: attrs as String, range: NSRange(location: 0, length: attrs.length)) { a[attrs.substring(with: x.range(at: 1))] = attrs.substring(with: x.range(at: 2)) }
            return Said(state: (a["state"] ?? "working").lowercased(), word: part(m, 2, 600), minutes: a["minutes"].flatMap { Int($0) },
                        yes: a["yes"].map { $0.trimmed.clipped(40) }.flatMap { $0.contains(where: \.isLetter) ? $0 : nil })
        }
        func cut(_ list: [NSTextCheckingResult]) {
            for var r in list.map(\.range).reversed() {
                // One that had its line to itself takes the line with it.
                if starts(r), ends(r), NSMaxRange(r) < plain.length { r.length += 1 }
                for t in [words, plain] { t.deleteCharacters(in: r) }
            }
        }
        let goals = found(goalTag), goal = goals.last.map { part($0, 1, 2000) }
        cut(goals)
        let states = found(statusTag).filter { starts($0.range) || last($0.range) }
        var said = states.last.map(status)
        cut(states)
        if let m = found(openStatus).last, live || starts(m.range) {
            if m.range(at: 2).location != NSNotFound { said = status(m) }
            cut([m])
        }
        if live { cut(found(openGoal)) }
        return (words.length == length ? text : (words as String).trimmingCharacters(in: .newlines), goal?.isEmpty == true ? nil : goal, said)
    }

    /// The text with x's for its code, one for each letter, so a place in the one is the same place in the other.
    nonisolated private static func withoutCode(_ text: String, live: Bool) -> String {
        guard text.contains("`") || text.contains("~~~") else { return text }
        var lines = text.components(separatedBy: "\n"), block: (mark: Character, count: Int, at: Int)?
        func blank(_ r: ClosedRange<Int>) { for i in r { lines[i] = String(repeating: "x", count: lines[i].utf16.count) } }
        for i in lines.indices {
            let line = lines[i].drop { $0 == " " || $0 == "\t" }, fence = line.prefix { $0 == line.first }, rest = line.dropFirst(fence.count)
            guard fence.count > 2, let mark = fence.first, mark == "`" || mark == "~" else { continue }
            if let b = block {
                if mark == b.mark, fence.count >= b.count, rest.allSatisfy(\.isWhitespace) { blank(b.at...i); block = nil }
            } else if mark == "~" || !rest.contains("`") { block = (mark, fence.count, i) }
        }
        // Never closed: one still being written, or a stray mark, which must not hide the reply's last line.
        if live, let b = block { blank(b.at...(lines.count - 1)) }
        let out = NSMutableString(string: lines.joined(separator: "\n"))
        for m in inlineCode.matches(in: out as String, range: NSRange(location: 0, length: out.length)) {
            out.replaceCharacters(in: m.range, with: String(repeating: "x", count: m.range.length))
        }
        return out as String
    }

    /// The text without goal tags, whole or (`live`) still being written.
    nonisolated static func hide(_ text: String, live: Bool = false) -> String { read(text, live: live).text }

    /// A reply is complete: what it says about the goal leaves its text for the panel under the message box.
    static func hear(_ s: AgentSession, _ itemId: String) {
        guard let i = s.index(of: itemId), s.items[i].kind == .assistant, s.items[i].parent == nil else { return }
        let (text, goal, said) = read(s.items[i].text)
        guard goal != nil || said != nil else { return }
        s.mutate(itemId) { $0.text = text }
        guard on(s) else { return }
        // You stopped it while it was choosing its next goal: the one it names now is not taken up.
        if let goal, s.goalsHeld != s.sends, goal != s.goal?.text || s.goal?.state == .reached {
            if var g = s.goal, g.state != .reached, g.choosing != true {
                // The same work in other words: its count, its checks and your Pause stay. Your own words do too, until
                // you write again.
                if !g.yours { g.text = goal; s.goal = g }
            } else {
                // What you write takes a reached goal away (asked). One that is still there means that the agent names this one by
                // itself, also when its own background work or another chat woke it: it counts as one it chose, and after the
                // last of those none is taken up until you write.
                let own = s.goal.map { $0.choosing == true || $0.nth != nil || s.nextGoals } ?? false
                let nth = own ? (s.goal?.nth ?? 0) + 1 : nil
                if nth ?? 0 <= maxNext {
                    s.goal = Goal(text: goal)
                    s.goal?.nth = nth
                    // A chat whose first message said nothing ("Continue this.", a picture) can have its name from this.
                    SessionNamer.shared.nameSoon(s)
                }
            }
            store.save()
        }
        if let said { s.goalSaid = said }
    }

    // MARK: turns

    /// You wrote something: a goal that was stopped or stuck goes on, a reached one has been seen.
    /// `byYou` false: another chat or a program did (a sub-chat's word, a review). That is no word of yours on the goals the agent
    /// chose by itself: they go on counting, and keep their rule.
    static func asked(_ s: AgentSession, byYou: Bool = true) {
        s.goalSaid = nil
        guard var g = s.goal else { return }
        if g.state == .reached || g.choosing == true {
            if byYou || g.nth == nil && g.choosing != true { s.goal = nil }
            return
        }
        afresh(s, &g)
        g.yours = false             // what you ask for now may change it
        if byYou { g.nth = nil }    // and you have seen to one it chose
        s.goal = g
    }

    /// Your words came another way (a job's run, a fan-out run's next prompt): the goals it chose before are over.
    static func askedElsewhere(_ s: AgentSession) {
        if s.goal?.state == .reached, s.goal?.nth != nil { s.goal = nil }
    }

    /// You moved it on: whatever had held it back counts from nothing again.
    static func afresh(_ s: AgentSession, _ g: inout Goal) {
        if s.netPaused { s.netPaused = false; _ = SleepGuard.shared.takePaused(s.id) }
        g.state = .working
        (g.idle, g.silent, g.failures, g.checks, g.waited, g.nextAt, g.ended, g.inCheck, g.yes) = (0, 0, 0, 0, nil, nil, nil, nil, nil)
        if g.turns >= maxTurns { g.turns = 0 }
    }

    static func stopped(_ s: AgentSession) { hold(s, "You stopped it") }

    /// No next turn starts by itself until you say go on.
    static func hold(_ s: AgentSession, _ why: String) {
        guard s.goal?.runs == true else { return }
        if s.goal?.choosing == true { unchosen(s); store.save(); return }
        s.goal?.state = .paused
        s.goal?.word = why
        s.goal?.nextAt = nil
        store.save()
    }
    /// Stopped while it chose its next goal: the last one is reached, and none follows, not even one it is just naming.
    private static func unchosen(_ s: AgentSession) {
        guard var g = s.goal else { return }
        (g.state, g.choosing, g.nextAt, g.ended) = (.reached, nil, nil, Date())
        s.goal = g
        s.goalsHeld = s.sends
    }

    /// Held by you: there is nothing about it to tell you.
    static let byYou: Set<String> = ["You stopped it", "You archived it", "You turned it off", afterThisTurn]
    private static let afterThisTurn = "It stops after this turn"

    /// It was stuck, or had paused by itself, and its agent speaks again without a message of yours: its own background work woke
    /// it, or it went on after an update. What it said then was dropped, and a chat that was done still asked for the charger
    /// (26 Dec 2026). A pause of yours stays (on a chat at rest it has no words), and so does what you stopped or put away.
    private static func movesAgain(_ s: AgentSession) -> Bool {
        guard let g = s.goal, on(s), s.goalSaid != nil, s.archivedAt == nil, s.sends == 0 || s.stopped != s.sends else { return false }
        // One that was reached stays so, until its agent says that it is stuck after all (the build it left running failed).
        return g.state == .blocked || g.state == .paused && !g.word.isEmpty && !byYou.contains(g.word) || g.state == .reached && s.goalSaid?.state == "blocked"
    }

    /// The turn is over, or it `died`: its CLI is gone and never said so. True when there is no need to say that the chat
    /// is done: it goes on by itself, or you have been told why it doesn't.
    @discardableResult
    static func turnEnded(_ s: AgentSession, died: Bool = false, now: Date = Date()) -> Bool {
        // Moved to the cloud in the middle of the sentence that named the goal, it only says where it is (CloudAlone.swift).
        if s.goal == nil, on(s), CloudHandoff.shared.inCloud(s), ["working", "waiting"].contains(s.goalSaid?.state) { s.goal = Goal(text: CloudHandoff.wholeGoal) }
        let said = s.goalSaid, before = s.goal
        if movesAgain(s) { s.goal?.state = .working; s.goal?.ended = nil }
        s.goalSaid = nil
        if s.goal?.word == afterThisTurn { s.goal?.word = "" }
        guard on(s), var g = s.goal, g.runs else { return false }
        defer { store.save() }
        // A question it left open stands last, with the time it was asked. Taken for the turn's end, a turn of a hundred steps had
        // none: its goal rested for half an hour, or ran out of turns that change something (1 Jan 2027).
        let since = s.turnStart ?? .distantPast, turn = s.items.reversed().prefix(while: { $0.at >= since || $0.asksLater }).filter { !$0.asksLater }
        let did = turn.filter { $0.kind == .tool }.count
        g.calls += did
        // The app started it to look again, which is none of its sixty turns (goOn). One that did real work is: its next wait counts
        // from nothing (below), so with work at every look it had no end.
        let worked = did >= 10 && g.waited != nil && g.nextAt == nil
        if worked { g.turns += 1 }
        // Woken before its time (its own background work, an update): only what it did wait counts. All of it was added up, so a goal
        // had "waited a day" after two hours, and one that asked for 5 minutes got 120 (26 Dec 2026).
        if let w = g.waited, let at = g.nextAt { g.waited = max(0, w - max(0, Int((at.timeIntervalSince(since) / 60).rounded()))) }
        (g.nextAt, g.yes) = (nil, nil)
        if let w = said?.word, !w.isEmpty { g.word = w }

        // Stopped for the Mac's sleep, on its way to the cloud or without a network: nothing went wrong, and it goes on
        // by itself when that is over (SessionStore.resumeNetPaused, CloudHandoff).
        if s.netPaused && (SleepGuard.shared.wasPaused(s.id) || NetWatch.shared.down) || CloudHandoff.shared.isLeaving(s) {
            s.goal = g
            return true
        }
        // It broke: the limit, the API (ten failed tries on a network that is there), its CLI.
        let last = turn.first { $0.parent == nil && $0.kind != .result && $0.kind != .note }
        if died || s.netPaused || s.state.isFailed || last?.kind == .error {
            g.failures += 1
            g.inCheck = nil
            let why = last?.kind == .error ? last!.text : s.netPaused ? "the API can't be reached" : "its agent ended in the middle of them"
            if let free = freesAt(s) {
                let at = SessionStore.afterReset(free, now), goes = SessionStore.autoContinues
                (g.state, g.nextAt) = goes ? (.waiting, at) : (.paused, nil)
                g.word = "The usage limit resets at \(Dates.clock(free))"
                g.failures = 0
                s.atLimit = at
            } else if ClaudeEngine.looksLikeSignedOut(why) {
                g.state = .blocked
                g.word = "The account has to be signed in again"
            } else if g.failures >= maxFailures {
                g.state = .paused
                g.word = "Stopped after \(maxFailures) failed turns: " + why.replacingOccurrences(of: "\n", with: " ").clipped(160)
            } else {
                g.nextAt = now.addingTimeInterval([60, 300, 900][g.failures - 1])
            }
            s.goal = g
            if !g.runs { AppModel.shared.notifyGoal(s, g) }
            return true
        }
        g.failures = 0
        // It was to choose its next goal and named none: nothing is left that it can do without you.
        if g.choosing == true {
            // What another chat had sent went first: it hasn't been asked to choose yet.
            if s.latest(400).last(where: { ["reached", "next"].contains($0.meta["goal"] ?? "") })?.meta["goal"] == "reached" {
                s.goal = g
                goOnSoon(s)
                return true
            }
            (g.state, g.choosing, g.ended) = (.reached, nil, now)
            s.goal = g
            if let row = s.latest(400).last(where: { $0.meta["goal"] == "next" }) { s.mutate(row.id) { $0.meta["none"] = "1" } }
            if !s.quiet { DockIcon.shared.reached() }
            return false
        }
        g.idle = did == 0 ? g.idle + 1 : 0
        g.silent = said == nil ? g.silent + 1 : 0
        // A turn that did real work wasn't one more look at the same thing.
        let waited = did >= 10 ? 0 : g.waited ?? 0, checking = g.state == .checking || g.inCheck == true
        (g.waited, g.inCheck) = (nil, nil)

        // Once, it is sent on within a minute and told that the battery is no reason; what it says after that stands.
        let power = waited == 0 && ["waiting", "blocked"].contains(said?.state) && forPower(g.word)
        switch power ? "waiting" : said?.state {
        case "met", "reached", "done", "complete", "completed":
            // Real work is checked once before it counts, and so is a goal of yours (the agent may never have been told
            // one you wrote while it worked); a claim that comes again after that is taken, also when the check had to wait for
            // something in between: it began anew then, up to three times (19 of 135 checks, 26 Dec 2026).
            if !checking, g.checks < 3, g.turns > 0 || g.calls >= 10 || g.yours {
                g.state = .checking
                g.checks += 1
            } else {
                g.state = .reached
                g.ended = now
                s.goal = g
                if checking { oneAnswer(s) }
                s.append(marked("Goal reached: " + g.text.clipped(400), "reached"))
                if choose(s) { goOnSoon(s); return true }
                if !s.quiet { DockIcon.shared.reached() }
                return false
            }
        case "blocked":
            (g.state, g.yes) = (.blocked, said?.yes)
        case "waiting":
            // As often as the agent says at first, then less and less: a review nobody writes was asked for every ten
            // minutes all weekend, a paid turn each time. A day of nothing else is for you to look at.
            if waited >= 1440 {
                g.state = .paused
                g.word = "It has waited a day" + (g.word.isEmpty ? "" : " for this: " + g.word)
            } else if worked, g.turns >= maxTurns {
                g.state = .paused
                g.word = "\(maxTurns) turns so far"
            } else {
                let minutes = power ? 1 : max(min(max(said?.minutes ?? 10, 1), 1440), min(120, waited / 3))
                g.state = .waiting
                g.nextAt = now.addingTimeInterval(Double(minutes) * 60)
                g.waited = waited + minutes
                g.idle = 0
                if checking { g.inCheck = true }
            }
        default:
            g.state = .working
            if g.idle >= maxIdle || g.silent >= maxSilent {
                g.state = .paused
                g.word = g.idle >= maxIdle ? "\(maxIdle) turns in a row changed nothing" : "The agent stopped saying where it is"
            } else if g.turns >= maxTurns {
                g.state = .paused
                g.word = "\(maxTurns) turns so far"
            }
        }
        // All it could still do waits for your answer to a question it left open: that starts it, and without one it looks again later.
        if g.state == .working, did == 0, s.hasOpenQuestion { (g.state, g.nextAt) = (.waiting, now.addingTimeInterval(1800)) }
        // Something it started still runs: the CLI wakes it when that ends. If it never does (a dev server), a while later.
        if g.state == .working, busyElsewhere(s, windows: false) { g.state = .waiting; g.nextAt = now.addingTimeInterval(s.engine?.expectsWake == true ? 1800 : 300) }
        s.goal = g
        if !g.runs {
            // It stands where it stood, for the same reason: you have been told.
            if g.state != before?.state || g.word != before?.word { AppModel.shared.notifyGoal(s, g) }
            return true
        }
        if g.nextAt == nil { goOnSoon(s) }
        return true
    }

    /// The goal is reached, and with Next goals on its agent chooses another: true when the turn for that can start. Not in a chat
    /// that is to be archived now (PutAway.swift).
    private static func choose(_ s: AgentSession) -> Bool {
        guard s.nextGoals, !s.archiveWhenDone, on(s), var g = s.goal, g.state == .reached, (g.nth ?? 0) < maxNext else { return false }
        (g.state, g.choosing, g.ended, g.word, g.nextAt) = (.working, true, nil, "", nil)
        (g.idle, g.silent, g.failures) = (0, 0, 0)
        s.goal = g
        return true
    }

    /// The switch in the goal's panel. Turned on where the goal is reached already, the next one is chosen right away; turned off,
    /// the goal at hand is still finished.
    static func setNext(_ s: AgentSession, _ on: Bool) {
        guard s.nextGoals != on else { return }
        s.nextGoals = on
        s.madeYours()
        if !on, s.goal?.choosing == true { unchosen(s) }
        if on, choose(s) { goOnSoon(s) }
        store.save()
    }

    /// Work of its own that ends by itself and then wakes it: background commands, an alarm, sub-sessions. (Codex isn't
    /// woken by what it left running: a server it started would only slow it down.) `windows` false: a password window that stands
    /// open is none of it, as it waits for you: a goal goes on beside it.
    static func busyElsewhere(_ s: AgentSession, windows: Bool = true) -> Bool {
        (s.background > (windows ? 0 : s.openWindows) && s.provider != .codex) || s.engine?.expectsWake == true || store.children(of: s).contains { $0.startedByAgent && ($0.state.busy || CloudHandoff.shared.inCloud($0)) }
    }

    /// When an account can be used again, if a limit is what stopped it.
    private static func freesAt(_ s: AgentSession) -> Date? {
        let all = Router.outlooks(provider: s.provider)
        guard let mine = all.first(where: { $0.account.id == s.accountId }), !mine.usable, mine.state == .limited else { return nil }
        // Another account has room: the next try goes there.
        if s.autoAccount, all.contains(where: \.usable) { return nil }
        return s.autoAccount ? all.compactMap(\.freesAt).min() : mine.freesAt
    }

    /// A moment later: room for a message of yours, and for the CLI to settle.
    private static func goOnSoon(_ s: AgentSession) {
        DispatchQueue.main.asyncAfter(deadline: .now() + pause) { MainActor.assumeIsolated { _ = goOn(s) } }
    }
    static var pause = 1.0

    /// Starts the next turn, unless something else has. True when it did.
    @discardableResult
    static func goOn(_ s: AgentSession, now: Date = Date()) -> Bool {
        // Its next turn is on its way already: after a moment in which the app stood still two of these came at once, and the chat said
        // "Checks that the goal is reached" twice (25 Dec 2026).
        guard on(s), s.goalStarting != s.sends, var g = s.goal, g.runs, g.nextAt.map({ $0 <= now }) ?? true else { return false }
        // The API couldn't be reached, and this is the next try (turnEnded).
        if s.netPaused, g.nextAt != nil, !SleepGuard.shared.wasPaused(s.id) { s.netPaused = false }
        guard SessionStore.free(s) else {
            // A message you queued goes first. One left behind when its turn was cut short (new settings, another model)
            // had nobody to send it, and the goal waited for it.
            guard SessionStore.free(s, queue: true), now.timeIntervalSince(s.updated) > 15 else { return false }
            store.sendNextQueued(s)
            return true
        }
        // Looking again at what it waits for isn't one more turn of work: waits end by the clock (turnEnded).
        // Nor is choosing the next goal, which has sixty of its own.
        let chooses = g.choosing == true, looks = g.state == .waiting && g.waited != nil || chooses
        if g.turns >= maxTurns, !looks {
            hold(s, "\(maxTurns) turns so far")
            AppModel.shared.notifyGoal(s, s.goal!)
            return false
        }
        let failed = g.failures > 0
        g.nextAt = nil
        if !looks { g.turns += 1 }
        if g.state == .waiting { g.state = .working }
        s.goal = g
        let steps = chooses ? offered(s) : []
        if chooses { s.append(marked("Chooses its next goal, \((g.nth ?? 0) + 1) of \(maxNext)", "next")) }
        else { s.append(marked(g.state == .checking ? "Checks that the goal is reached" : failed ? "Tries again" : "Keeps going", g.state == .checking ? "check" : "on")) }
        let prompt = chooses ? choosePrompt(g, offered: steps) : g.state == .checking ? checkPrompt(g) : failed ? failedPrompt(g) : nextPrompt(g), sends = s.sends
        s.goalStarting = sends
        Task {
            defer { if s.goalStarting == sends { s.goalStarting = nil } }
            // Stop pressed in the instant between two turns stops this one too.
            guard s.goal?.runs == true, SessionStore.free(s) else { return }
            await store.send(s, prompt, echo: false)
        }
        return true
    }

    private static let launched = Date()
    /// Every ten seconds: what is due, what an error or a quit left without a next turn, and questions nobody answers.
    /// `order`: who goes first. `start` false: none starts now, another chat just did (SessionStore.startWaiting). True when one started.
    @discardableResult
    static func tick(now: Date = Date(), order: [AgentSession]? = nil, start: Bool = true) -> Bool {
        var started = !start
        for s in order ?? store.sessions {
            guard let g = s.goal, g.runs, on(s) else { continue }
            if s.state == .waiting { decide(s, now: now); continue }
            // It failed and nobody said that its turn was over: said here, or it would start again and again.
            if s.state.isFailed, !s.turnTold { store.turnDied(s); continue }
            // Cut off when the app quit: it is told so first (SessionStore.resumeInterrupted).
            guard !s.wasInterrupted || s.inLine == nil && now.timeIntervalSince(launched) > 90 else { continue }
            // One at a time: after a launch or a night's sleep a dozen can be due, and each starts a CLI.
            guard !started else { continue }
            if g.nextAt != nil || now.timeIntervalSince(s.updated) > 15 { started = goOn(s, now: now) }
        }
        return started && start
    }

    /// Nobody answered for a while: the agent decides, and says so. What only you can give waits.
    private static func decide(_ s: AgentSession, now: Date) {
        for it in s.recent(60) where it.blocks && now.timeIntervalSince(it.at) > patience {
            guard let f = AskForm.read(it), !f.onlyYou else { continue }
            // Its agent hears that nobody answered yet, not that you skipped it (AskForm.declined).
            s.mutate(it.id) { $0.meta["unanswered"] = "1" }
            s.engine?.answer(it.id, nil)
            s.mutate(it.id) { $0.text = "No answer for \(Int(patience / 60)) minutes, so it decides by itself" }
        }
    }

    // MARK: the answer you wait for

    /// The answer to your last message, for the card that says a chat is done. A goal's check that found nothing ends in "It all
    /// holds": what you asked for is the report before it (43 of 113 checked requests lost theirs, 26 Dec 2026).
    static func answer(_ s: AgentSession) -> TItem? {
        let rows = s.latest(400), asked = rows.lastIndex { $0.kind == .user && $0.parent == nil } ?? rows.startIndex
        return answer(in: rows[asked...]) ?? answer(in: rows)
    }

    nonisolated static func answer(in rows: ArraySlice<TItem>) -> TItem? {
        // It looked for a next goal and found none: what it did is in the report before that.
        if let none = rows.lastIndex(where: { $0.meta["goal"] == "next" && $0.meta["none"] == "1" }), let before = answer(in: rows[..<none]) { return before }
        guard let last = rows.last(where: { r in r.kind == .assistant && r.parent == nil && r.text.contains { !$0.isWhitespace } }) else { return nil }
        guard onlyConfirms(last.text), let check = rows.lastIndex(where: { $0.meta["goal"] == "check" }) else { return last }
        return answer(in: rows[..<check]) ?? last
    }

    /// A checked goal leaves one answer in the chat. When the check found nothing, that is the report before it: the check's own words are put
    /// away as a thought, and its end draws nothing. When it wrote the report anew, the one before folds to a line.
    /// Of 204 checked requests in three days 68 had the same headline twice (30 Dec 2026).
    static func oneAnswer(_ s: AgentSession) {
        let rows = s.items
        func says(_ r: TItem) -> Bool { r.kind == .assistant && r.parent == nil && r.text.contains { !$0.isWhitespace } }
        guard let check = rows.lastIndex(where: { $0.meta["goal"] == "check" }), let report = rows[..<check].lastIndex(where: says),
              !rows[report...].contains(where: { $0.kind == .user && $0.parent == nil }) else { return }
        let after = rows[(check + 1)...], work = after.lastIndex { $0.kind == .tool && $0.parent == nil } ?? check
        if let new = rows[(work + 1)...].last(where: says), !onlyConfirms(new.text) {
            if replaces(new.text, rows[report].text) { s.mutate(rows[report].id) { $0.meta["replaced"] = "1" } }
            return
        }
        for r in after where r.kind == .assistant && r.parent == nil { s.mutate(r.id) { $0.kind = .thinking } }
        if let end = after.last(where: { $0.kind == .result }) { s.mutate(end.id) { $0.meta["quiet"] = "1" } }
    }

    /// The new report has all that could be opened from the old one, and isn't just a word about it.
    nonisolated static func replaces(_ new: String, _ old: String) -> Bool {
        func opens(_ t: String) -> Set<String> {
            let ns = t as NSString, all = NSRange(location: 0, length: ns.length)
            return Set(links.matches(in: t, range: all).map { ns.substring(with: $0.range(at: 1)) } + Artifacts.split(t).refs.map(\.id))
        }
        func tables(_ t: String) -> Int { t.components(separatedBy: "\n").filter { $0.contains("|") && MarkdownTable.isSeparator($0) }.count }
        func words(_ t: String) -> Int { NextSteps.split(Artifacts.split(t).text).text.split(whereSeparator: \.isWhitespace).count }
        return words(new) * 2 >= words(old) && opens(old).isSubset(of: opens(new)) && tables(old) <= tables(new)
    }
    nonisolated private static let links = try! NSRegularExpression(pattern: #"\]\(([^)\s]+)\)"#)

    /// Words of a check that only say that all of it holds. One that corrected something says that at once, and is the answer.
    nonisolated static func onlyConfirms(_ text: String) -> Bool {
        let line = read(text).text.components(separatedBy: "\n").map(\.trimmed).first { !$0.isEmpty && !$0.hasPrefix("<") } ?? ""
        // Its headline, else its first sentence; "nothing was wrong" is no fault.
        // A fault it put right in the same paragraph is news too ("All of it holds. I found and fixed one flaw").
        if line.range(of: #"\b(found and|I|also|and) (fixed|corrected|repaired)\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return false }
        let says = (line.hasPrefix("**") ? line : line.components(separatedBy: ". ")[0]).lowercased()
            .replacingOccurrences(of: #"\bnothing\b[^,.;:]*"#, with: "", options: .regularExpression)
        return says.range(of: #"\bholds?\b|\bstill (right|correct|true|stands?)\b|\b(reply|answer|report)( above)? stands\b"#, options: .regularExpression) != nil
            && says.range(of: #"\b(but|after|except|apart|however|one|two|three|some|now|not|no longer|fixed|corrected|wrong|missing|missed)\b|n['’]t\b"#, options: .regularExpression) == nil
    }

    // MARK: what you do with it

    /// On when you slide onto ∞ (or for a chat the app had kept from it). Turned on where work was left off, it goes on
    /// right away. Sliding back to an effort turns it off; Pause only stops the goal.
    static func turnOn(_ s: AgentSession) {
        guard !on(s) else { return }
        s.persistent = true
        words(s)
        if s.goal != nil { resume(s) } else if s.outline.ownAsks > 0, SessionStore.free(s) {
            s.append(marked("Keeps going until it is done"))
            Task { await store.send(s, findPrompt, echo: false) }
        }
        store.save()
    }

    static func resume(_ s: AgentSession) {
        guard var g = s.goal else { return }
        if !on(s) { s.persistent = true }
        words(s)
        afresh(s, &g)
        g.word = ""
        s.goal = g
        store.save()
        goOn(s)
    }

    /// A click is no word of yours: a chat on a roadmap's item still can't change its plan after it (RoadmapStore.bound).
    private static func words(_ s: AgentSession) { if !RoadmapStore.shared.started(s.id) { s.madeYours() } }

    static func pause(_ s: AgentSession) { hold(s, s.state.busy ? afterThisTurn : "") }

    static func clear(_ s: AgentSession) {
        if s.goal?.choosing == true { unchosen(s) }
        s.goal = nil
        store.save()
    }

    /// Your words for it. On a chat at rest, work toward it starts.
    static func set(_ s: AgentSession, _ text: String) {
        let t = text.trimmed
        guard !t.isEmpty else { clear(s); return }
        guard t != s.goal?.text else { return }
        s.madeYours()
        var g = s.goal ?? Goal(text: t)
        afresh(s, &g)
        g.text = t
        g.yours = true
        (g.nth, g.choosing) = (nil, nil)
        s.goal = g
        if !on(s) { s.persistent = true }
        // In a new chat it is the only thing of yours there is.
        if s.isUnnamed { s.title = SessionStore.titleFrom(t) }
        store.save()
        goOn(s)
    }

    private static func marked(_ t: String, _ what: String = "on") -> TItem { var n = TItem.note(t); n.meta["goal"] = what; return n }
}

extension SessionStore {
    /// Nothing runs in it and nothing is on its way to it (`queue`: but for what you queued).
    static func free(_ s: AgentSession, queue: Bool = false) -> Bool {
        !s.state.busy && s.queued == nil && !s.limitMoving && !s.resuming && !s.netPaused && (queue || s.upNext.isEmpty || s.upNextPaused) && !CloudHandoff.shared.inCloud(s)
    }
}

// MARK: - One word under the message box

extension SessionConfig {
    /// An effort an agent or a program asked for: "ultra", from before 25 Dec 2026, is Max with Agents.
    mutating func take(effort e: String, _ p: Provider) {
        guard e == ModelCatalog.ultra else { effort = e; return }
        effort = "max"
        if ModelCatalog.hasAgents(p) { agents = true }
    }
}

extension Goals {
    /// Persistent: what the word under the box says and its panel explains (the slider's ∞ is its switch).
    static let title = "Persistent", words = "Goes on by itself until it is done. Slide off ∞ in the model panel to answer once."

    /// The word itself, with the turn it is at while a goal runs.
    static func word(_ s: AgentSession) -> String {
        guard on(s), let g = s.goal, g.runs, g.choosing != true, g.turns > 0 else { return title }
        return title + " · \(g.turns + 1)"
    }

    /// Why it stands still, when that is for you to know: it needs you, or it paused by itself. Not what you did.
    static func notice(_ s: AgentSession) -> (needsYou: Bool, words: String)? {
        guard let g = s.goal, on(s) else { return nil }
        switch g.state {
        case .blocked: return (true, GoalAsk.of(s)?.words ?? g.word)
        case .paused where !g.word.isEmpty && !byYou.contains(g.word): return (false, g.word)
        default: return nil
        }
    }
}

/// A goal in words and signs, for the places that speak of one.
enum GoalLine {
    static func symbol(_ s: Goal.State) -> String {
        switch s {
        case .working: return "scope"
        case .waiting: return "hourglass"
        case .checking: return "checklist"
        case .blocked: return "hand.raised.fill"
        case .paused: return "pause.circle"
        case .reached: return "checkmark.circle.fill"
        }
    }

    /// The mark of a line in the chat about the goal.
    static func noteSymbol(_ what: String) -> String { ["reached": "checkmark.circle", "check": "checklist", "next": "scope"][what] ?? "infinity" }

    static func side(_ g: Goal) -> String? {
        switch g.state {
        case .checking: return "Checking"
        case .reached: return "Reached"
        case .waiting: return g.nextAt.map { "Goes on at \(Dates.clock($0))" }
        default: return g.turns > 0 ? "turn \(g.turns + 1)" : nil
        }
    }

    /// Where it is, beside the goal in its panel.
    static func stand(_ g: Goal) -> String {
        switch g.state {
        case .blocked: return "needs you"
        case .paused: return "paused"
        case .waiting, .checking, .reached: return (side(g) ?? "waiting").prefix(1).lowercased() + (side(g) ?? "waiting").dropFirst()
        case .working: return g.failures > 0 && g.nextAt != nil ? "tries again at \(Dates.clock(g.nextAt!))" : g.choosing == true ? "reached, chooses the next" : "turn \(g.turns + 1)"
        }
    }

    /// Something woke its chat before the wait was over: the time and the reason it gave are old. The panel said "goes on at 13:01" of
    /// a chat that had been at work for hours (26 Dec 2026).
    static func wokeEarly(_ g: Goal, busy: Bool) -> Bool { busy && (g.state == .waiting || g.nextAt != nil) }
    static func stand(_ g: Goal, busy: Bool) -> String { wokeEarly(g, busy: busy) ? "at work" : stand(g) }
}

/// What a goal that can't go on alone needs from you, and the buttons that give it. "Continue" stood there for everything and only told
/// the agent to keep working: it answered three times that it still needed a yes (30 Dec 2026). So a button sends its own words as your
/// message, and what it says yes to stands beside it.
struct GoalAsk: Equatable {
    struct Answer: Equatable, Identifiable {
        enum Does { case send, write, goOn }
        var name: String
        var about = ""
        var does = Does.send
        var id: String { name }
        var help: String {
            switch does {
            case .send: return "Answer “\(name)”" + (about.isEmpty ? "" : ": " + about)
            case .write: return "Write your answer below"
            case .goOn: return "Go on toward the goal"
            }
        }
    }
    var words: String
    /// What the agent said it needs, where the question alone leaves something out (a price, no way back).
    var more: String?
    var answers: [Answer]

    static let goOn = Answer(name: "Continue", does: .goOn), write = Answer(name: "Answer", does: .write), yes = Answer(name: "Yes"), did = Answer(name: "Done, go on")

    @MainActor static func of(_ s: AgentSession) -> GoalAsk? {
        guard Goals.on(s), let g = s.goal, g.state == .blocked else { return nil }
        // The app stopped it after a turn that failed (the account is signed out): its agent asked nothing.
        if g.failures > 0 { return GoalAsk(words: g.word, answers: [goOn]) }
        let last = s.lastRow(where: { $0.parent == nil && [TItem.Kind.user, .assistant].contains($0.kind) })
        return of(word: g.word, yes: g.yes, reply: last?.kind == .assistant ? NextSteps.split(last!.text).text : "")
    }

    /// `word` and `yes`: from its goal-status line. `reply`: its newest answer, whose question and ways belong together.
    static func of(word: String, yes: String?, reply: String) -> GoalAsk {
        let ways = Ways.split(reply)?.ways ?? [], asked = NeedsYouScan.asks(reply)
        if ways.isEmpty, let yes, !word.isEmpty { return GoalAsk(words: word, answers: [Answer(name: yes)]) }
        var out = GoalAsk(words: word.isEmpty ? asked ?? "The agent can't go on alone" : word, answers: [])
        if !word.isEmpty, let q = asked, asks(q), !(asks(word) && missing(q, in: word).isEmpty) {
            let left = missing(word, in: q)
            out.words = q
            if left.count > 1 || left.contains(where: { $0.contains(where: \.isNumber) }) { out.more = word }
        }
        if !ways.isEmpty { out.answers = ways.map { Answer(name: $0.name, about: ChatTags.plain($0.about)) } }
        else if wantsYes(out.words) { out.answers = [GoalAsk.yes] }
        else { out.answers = [asks(out.words) || names(out.words) ? write : did] }
        return out
    }

    private static func fits(_ t: String, _ pattern: String) -> Bool { t.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }

    /// The questions in it. (A Greek one ends in ";", which ends none in English.)
    private static func questions(_ t: String) -> [String] {
        let greek = fits(t, "[α-ωά-ώ]")
        return NextSteps.sentences(t).filter { s in
            let end = s.trimmingCharacters(in: CharacterSet(charactersIn: "*_\"”)' "))
            return end.hasSuffix("?") || greek && (end.hasSuffix(";") || end.hasSuffix("\u{37E}"))
        }
    }
    static func asks(_ t: String) -> Bool { !questions(t).isEmpty }

    /// Yes is a whole answer to it: one question for leave with no "or" in it, or "your yes to…".
    static func wantsYes(_ t: String) -> Bool {
        let all = questions(t)
        if all.isEmpty { return fits(t, #"^\W*(only |just |i need )?(your|a) (own |clear |explicit |final )*((yes|ok|okay|go-ahead)\b|(approval|permission|confirmation|consent) (to|for|before)\b)"#) }
        guard all.count == 1, let q = all.first, !fits(q, #"\bor\b|(^|\s)ή(\s|$)"#) else { return false }
        return fits(q, #"^\W*(so,? |then,? )?((shall|should|may|can|could) (i|we)|(do you )?want me to|would you like me to|(is it )?ok(ay)? (to|if i)|να|θέλεις να|μπορώ να)\s"#)
            && !fits(q, #"^\W*(may|can|could) (i|we) (have|get|see|know|ask)\b"#)
    }

    /// It names a thing you have to write (a password, a day), not something to do.
    private static func names(_ t: String) -> Bool {
        fits(t, #"^\W*(the|a|an|your|which|what|who|whose|when|where|how|whether)\b"#) && !fits(t, #"\b(sign(ed)?[- ]?in|log(ged)?[- ]?in|access|captcha|click|tap)\b"#)
    }

    /// The words of `a` that tell something and aren't in `b`.
    private static func missing(_ a: String, in b: String) -> [String] {
        func told(_ t: String) -> [String] {
            t.lowercased().split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: .punctuationCharacters) }
                .filter { ($0.count > 3 || $0.contains(where: \.isNumber)) && !["shall", "should", "could", "would", "want", "like", "which", "what", "your", "there", "this", "that"].contains($0) }
        }
        let have = Set(told(b))
        return told(a).filter { !have.contains($0) }
    }

    @MainActor static func give(_ a: Answer, in s: AgentSession) {
        switch a.does {
        case .send: NextSteps.send(s, a.name)
        case .write: ComposerBus.shared.focus(s.id)
        case .goOn: Goals.resume(s)
        }
    }
}

/// Directly over the message box, and only when the goal stands still without you having stopped it: all of why, and the buttons that
/// move it on, in the same bar as at a usage limit (LimitNotice; Minas preferred it to a wide row, 26 Dec 2026). No Auto-continue here:
/// what stands still for an answer, or because nothing changed any more, doesn't go on by the clock.
struct GoalNotice: View {
    @ObservedObject var session: AgentSession
    /// A second click while the first is on its way sends nothing.
    @State private var given = false

    var body: some View {
        // At a usage limit the notice over it says so, with its own buttons (LimitNotice).
        if let n = Goals.notice(session), n.needsYou || AppModel.shared.sessions.limitRest(session) == nil {
            let paused = n.needsYou ? 0 : AppModel.shared.sessions.pausedChats.count
            let ask = GoalAsk.of(session) ?? GoalAsk(words: n.words, answers: [GoalAsk.goOn])
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { words(ask, n.needsYou).fixedSize(); Spacer(minLength: 12); buttons(ask, paused) }
                // A long reason wraps beside its buttons, and in a narrow chat above them.
                HStack(spacing: 10) { words(ask, n.needsYou).frame(minWidth: 340, idealWidth: 340, maxWidth: .infinity, alignment: .leading); buttons(ask, paused) }
                VStack(alignment: .leading, spacing: 7) {
                    words(ask, n.needsYou)
                    FlowLayout(spacing: 8, lineSpacing: 6) { buttons(ask, paused) }.padding(.leading, 26)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.08)))
            .padding(.bottom, 4)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(n.needsYou ? "The goal needs you" : "The goal is paused")
        }
    }

    private func words(_ ask: GoalAsk, _ needsYou: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: needsYou ? "hand.raised.fill" : "pause.circle").foregroundStyle(.orange).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(ask.words).font(.callout).foregroundStyle(Theme.text1).lineLimit(6).truncationMode(.tail).fixedSize(horizontal: false, vertical: true).help(ask.words)
                if let more = ask.more {
                    Text(more).font(.system(size: 12)).foregroundStyle(Theme.text2).lineLimit(4).truncationMode(.tail).fixedSize(horizontal: false, vertical: true).help(more)
                }
            }
        }
    }

    @ViewBuilder private func buttons(_ ask: GoalAsk, _ paused: Int) -> some View {
        ForEach(ask.answers) { a in
            let b = Button(a.name) {
                guard !given else { return }
                given = true
                GoalAsk.give(a, in: session)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { given = false }
            }.fixedSize().help(a.help).accessibilityHint(a.about)
            if a == ask.answers.first { b.buttonStyle(InkButtonStyle(height: 28)) } else { b.buttonStyle(SoftButtonStyle(height: 28)) }
        }
        ContinueAllButton(paused: paused)
    }
}

/// How far the chat goes by itself: ∞ and one word; its panel has the steps and the goal.
struct HowFarChip: View {
    @ObservedObject var session: AgentSession
    /// No room for the word: only its sign.
    var words = true
    @State private var open = WindowShots.on("far")

    var body: some View {
        let g = session.goal
        FootWord(symbol: g?.state == .paused ? "pause" : "infinity", text: Goals.word(session), wide: words ? .infinity : nil, open: open,
                 help: Goals.words + (g.map { "\n\nGoal: " + $0.text.clipped(400) } ?? ""), label: "How far it goes: " + Goals.title + (g.map { ", " + GoalLine.stand($0, busy: session.state.busy) } ?? "")) { open.toggle() }
            .popover(isPresented: $open, arrowEdge: .top) { HowFarPanel(session: session) { open = false } }
    }
}

/// The goal when there is one: all of it, where it is, and what you can do with it. (Persistent is switched on the
/// effort slider's ∞; the steps that stood here, Until done and Ultra, are gone.)
struct HowFarPanel: View {
    @ObservedObject var session: AgentSession
    var done: () -> Void = {}
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if editing { field } else if let g = session.goal { goal(g) } else {
                HoverRow { edit("") } content: { Text("Set the goal yourself").font(.system(size: 13)).foregroundStyle(Theme.text1) }
            }
            if !editing { NextGoalsRow(session: session) }
        }
        .padding(8)
        .frame(width: 372)
    }

    private func goal(_ g: Goal) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Goal")
                Spacer(minLength: 8)
                Text(GoalLine.stand(g, busy: session.state.busy)).foregroundStyle(g.state == .blocked ? Theme.needsYou : g.state == .reached ? Theme.doneInk : Color.secondary)
            }
            .font(.system(size: 12)).foregroundStyle(.secondary)
            Button { edit(g.text) } label: {
                Text(g.text).font(.system(size: 13)).foregroundStyle(Theme.text1).multilineTextAlignment(.leading).lineLimit(14)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Click to change it")
            if !g.word.isEmpty, !GoalLine.wokeEarly(g, busy: session.state.busy) {
                Text(g.word).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(5).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 2) {
                if g.runs { QuietWord(title: "Pause", strong: true, help: "It stops after this turn") { Goals.pause(session) } }
                // One that needs your answer has its buttons over the message box: "Go on" gave it none.
                else if g.state != .reached, GoalAsk.of(session).map({ $0.answers == [GoalAsk.goOn] }) ?? true { QuietWord(title: "Go on", strong: true, help: "Go on toward the goal") { Goals.resume(session); done() } }
                QuietWord(title: g.state == .reached ? "Close" : "Drop", strong: true, help: g.state == .reached ? "Put the goal away" : "Drop the goal: the chat stops when its turn ends") { Goals.clear(session) }
            }
            // Their words under the goal's.
            .padding(.leading, -7).padding(.top, 1)
        }
        .padding(.horizontal, 10).padding(.top, 2).padding(.bottom, 4)
    }

    private var field: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What is true once it is done").font(.system(size: 12)).foregroundStyle(.secondary)
            TextField("Goal", text: $draft, prompt: Text(""), axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(2...8).focused($focused)
                .padding(8).background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.soft))
                .onSubmit(keep).onExitCommand { editing = false }
            HStack(spacing: 2) {
                QuietWord(title: "Set", strong: true, help: "Work toward it (Return)", action: keep).disabled(draft.trimmed.isEmpty)
                QuietWord(title: "Cancel", strong: true, help: "Leave it as it was (Esc)") { editing = false }
            }
            .padding(.leading, -7)
        }
        .padding(.horizontal, 10).padding(.top, 2).padding(.bottom, 4)
    }

    private func edit(_ text: String) { draft = text; editing = true; DispatchQueue.main.async { focused = true } }
    private func keep() {
        guard !draft.trimmed.isEmpty else { return }
        editing = false
        Goals.set(session, draft)
    }
}

/// Next goals: whether the agent chooses the next goal by itself once this one is reached. One line, and all of it is the switch.
struct NextGoalsRow: View {
    @ObservedObject var session: AgentSession

    static let help = "Once the goal is reached, the agent takes the next step it would offer you as its new goal, up to \(Goals.maxNext) times. It is told never to publish, send, spend or delete by itself."
    /// How far it is with them, while it is on.
    static func count(_ s: AgentSession) -> String {
        guard s.nextGoals else { return "" }
        guard let n = s.goal?.nth, s.goal?.runs == true else { return "up to \(Goals.maxNext)" }
        return "\(n) of \(Goals.maxNext)"
    }

    var body: some View {
        HoverRow { Goals.setNext(session, !session.nextGoals) } content: {
            // Ahead of the row's own spacer, or the switch stands in the middle.
            HStack(spacing: 8) {
                Text("Next goals").font(.system(size: 13)).foregroundStyle(Theme.text1)
                Text(Self.count(session)).font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Toggle("", isOn: .constant(session.nextGoals)).toggleStyle(.switch).controlSize(.mini).tint(Theme.ink).labelsHidden()
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .layoutPriority(1).padding(.trailing, -8)       // its spacer takes the row's spacing too
        }
        .help(Self.help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Next goals")
        .accessibilityValue(session.nextGoals ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { Goals.setNext(session, !session.nextGoals) }
    }
}
