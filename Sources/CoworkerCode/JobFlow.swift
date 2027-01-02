import Foundation

// Triggers, conditions and waits for jobs, kept small and model-judged:
//   when it starts   startAt, or once (a single run at startAt or now)
//   how it repeats   the schedule (every N hours, every day, weekdays)
//   when it ends     maxRuns, endAt, or the condition met (stopWhenMet)
//   what follows     ifMet / ifNotMet right after a run, onTimeout when it ends unmet, then: a chain with waits
// Every run of a job with a condition ends its answer with "Outcome: met" or "Outcome: not met" (and a few words);
// that line picks the branch. No scripting: the agent judges the condition from what it finds.

/// A follow-up prompt: runs in the job's thread after its wait.
struct JobStep: Codable, Hashable {
    var prompt: String
    var waitMinutes: Int? = nil      // wait before it runs, counted from the end of what came before
    var label: String? = nil         // optional short name for the UI
}

enum JobOutcome: String, Codable { case met, notMet = "not met", done }

/// A step waiting its turn. kind: "if met", "if not met", "on timeout", "then 1", "then 2", ...
struct JobQueued: Codable, Hashable {
    var kind: String
    var step: JobStep
    var at: Date?                    // set when the step before it finished
}

/// What is due on a tick.
enum JobDue: Equatable { case main, step, end }

/// One sentence of a job as the Jobs page shows it, with where the job is in it.
struct JobLine: Hashable {
    enum State: Hashable { case current, pending, done, skipped }
    var kind: String
    var head: String     // "Every day at 09:00 until Sat 12 Dec", "If they replied", "Then, after 2 days"
    var body: String     // the prompt
    var state: State
}

extension Job {
    var hasCondition: Bool { !(condition ?? "").trimmed.isEmpty }
    var stopsWhenMet: Bool { hasCondition && (stopWhenMet ?? true) }
    var isFinished: Bool { finishedAt != nil }
    var hasFlow: Bool {
        once == true || startAt != nil || maxRuns != nil || endAt != nil || hasCondition
            || ifMet != nil || ifNotMet != nil || onTimeout != nil || !(then ?? []).isEmpty
    }

    // MARK: the state machine (pure: every call takes the time, so the self-tests drive it)

    func due(_ now: Date) -> JobDue? {
        guard enabled, finishedAt == nil, inFlight == nil else { return nil }
        if let q = queue?.first { return (q.at ?? now) <= now ? .step : nil }
        if endReason != nil { return nil }
        if let e = endAt, e <= now { return .end }
        if let n = nextRun, n <= now { return .main }
        return nil
    }

    /// When the next thing happens: a run, a waiting step, or the end date. nil while a run goes on or when done.
    func plannedNext(_ now: Date) -> Date? {
        if finishedAt != nil || inFlight != nil { return nil }
        if let q = queue?.first { return q.at ?? now }
        if endReason != nil { return nil }
        if let m = maxRuns, (runCount ?? 0) >= m { return nil }
        if trigger != nil || employee?.loops == false { return endAt }       // whenever it happens, until then
        var t: Date
        if once == true {
            if (runCount ?? 0) > 0 { return nil }
            t = startAt ?? now
        } else if let s = startAt, s > now, (runCount ?? 0) == 0 {
            t = schedule == .every ? s : next(after: s.addingTimeInterval(-1))
        } else {
            let from = lastRun ?? now
            t = next(after: from)
            if t <= now { t = next(after: now) }
        }
        if let e = endAt, t >= e { return e }
        return t
    }

    mutating func refreshNext(_ now: Date) { nextRun = plannedNext(now) }

    /// A run of the main prompt starts.
    mutating func beginMain(_ now: Date) {
        runCount = (runCount ?? 0) + 1
        inFlight = "main"
        inFlightSince = now
        lastRun = now
        nextRun = nil
    }

    /// The first waiting step starts; returns it.
    @discardableResult
    mutating func beginStep(_ now: Date) -> JobQueued? {
        guard var q = queue, !q.isEmpty else { return nil }
        let first = q.removeFirst()
        queue = q.isEmpty ? nil : q
        inFlight = first.kind
        inFlightSince = now
        nextRun = nil
        return first
    }

    /// The run going on ended with this outcome: pick the branch, end the job if it is time, arm the next step.
    mutating func finish(_ outcome: JobOutcome, label: String?, _ now: Date) {
        let kind = inFlight
        inFlight = nil
        inFlightSince = nil
        if kind == "main" {
            lastOutcome = outcome
            lastLabel = label
            if outcome == .met {
                if metAt == nil { metAt = now }
                if let s = ifMet { enqueue(s, "if met") }
                if stopsWhenMet { endMain("met") }
            } else if outcome == .notMet, let s = ifNotMet {
                enqueue(s, "if not met")
            }
            if endReason == nil {
                if once == true { endMain("once") }
                else if let m = maxRuns, (runCount ?? 0) >= m { endMain("run limit") }
            }
        } else if let kind {
            ran = (ran ?? []) + [kind]
        }
        settle(now)
    }

    /// The end date passed between runs.
    mutating func expire(_ now: Date) {
        endMain("end date")
        settle(now)
    }

    /// The repeating part is over: queue what follows it.
    mutating func endMain(_ reason: String) {
        guard endReason == nil else { return }
        endReason = reason
        if reason == "run limit" || reason == "end date", hasCondition, metAt == nil, let s = onTimeout { enqueue(s, "on timeout") }
        for (i, s) in (then ?? []).enumerated() { enqueue(s, "then \(i + 1)") }
    }

    private mutating func enqueue(_ s: JobStep, _ kind: String) {
        guard !s.prompt.trimmed.isEmpty else { return }
        queue = (queue ?? []) + [JobQueued(kind: kind, step: s)]
    }

    /// Times the first waiting step, marks the job done when nothing is left, and works out the next time.
    private mutating func settle(_ now: Date) {
        if var q = queue, !q.isEmpty {
            if q[0].at == nil { q[0].at = now.addingTimeInterval(Double(max(0, q[0].step.waitMinutes ?? 0)) * 60) }
            queue = q
        } else {
            queue = nil
            if endReason != nil, finishedAt == nil { finishedAt = now }
        }
        refreshNext(now)
    }

    /// The run going on is let go before its end: it had not begun, or it began under other rules. It doesn't count, and a step
    /// is first in line again.
    mutating func letGo(_ now: Date) {
        if inFlight == "main" {
            runCount = max(0, (runCount ?? 1) - 1)
        } else if let kind = inFlight, let line = lines.first(where: { $0.kind == kind }) {
            queue = [JobQueued(kind: kind, step: JobStep(prompt: line.body), at: now)] + (queue ?? [])
        } else {
            return finish(.done, label: nil, now)
        }
        (inFlight, inFlightSince) = (nil, nil)
        refreshNext(now)
    }

    /// The run that was going on when the job was changed to another folder or agent has ended.
    mutating func moveOn() { if moves == true { (lastSession, moves) = (nil, nil) } }

    /// Back to the start, settings kept.
    mutating func resetProgress(_ now: Date) {
        runCount = nil; inFlight = nil; inFlightSince = nil; lastOutcome = nil; lastLabel = nil
        metAt = nil; queue = nil; endReason = nil; finishedAt = nil; ran = nil
        moveOn()
        refreshNext(now)
    }

    // MARK: prompts

    var outcomeRule: String {
        let c = (condition ?? "").trimmed
        return "This job checks a condition on every run: \"\(c)\". Decide it from what you find this time, then end your answer with one last line, exactly `Outcome: met` or `Outcome: not met`, followed by ` · ` and a few words (for example `Outcome: not met · no reply yet`)."
    }

    /// What a step is told, in the job's thread.
    func stepPrompt(_ q: JobQueued) -> String {
        let why: String
        switch q.kind {
        case "if met": why = "the check was met" + ((lastLabel ?? "").isEmpty ? "" : " (\(lastLabel!))")
        case "if not met": why = "the last check was not met" + ((lastLabel ?? "").isEmpty ? "" : " (\(lastLabel!))")
        case "on timeout": why = "the job ended (\(endReason ?? "time up")) without the condition ever being met"
        default: why = "the job's earlier part has finished"
        }
        return "Next step of the job \"\(title)\", because \(why):\n\n\(q.step.prompt)"
    }

    /// Reads "Outcome: met · they replied" from the end of an answer.
    static func parseOutcome(_ answer: String) -> (JobOutcome, String?)? {
        let lines = answer.split(separator: "\n").map { $0.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "").trimmed }.filter { !$0.isEmpty }
        let re = try! NSRegularExpression(pattern: #"^[^A-Za-z]*outcome\s*[:\-]?\s*(not met|met|done)\b[\s·:\-.,;]*(.*)$"#, options: [.caseInsensitive])
        for line in lines.suffix(4).reversed() {
            let ns = line as NSString
            guard let m = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
            let word = ns.substring(with: m.range(at: 1)).lowercased()
            let label = ns.substring(with: m.range(at: 2)).trimmed
            let outcome: JobOutcome = word == "met" ? .met : word == "done" ? .done : .notMet
            return (outcome, label.isEmpty ? nil : label)
        }
        return nil
    }

    // MARK: sentences

    var conditionPhrase: String {
        var c = (condition ?? "").trimmed
        while c.hasSuffix("?") || c.hasSuffix(".") { c.removeLast() }
        return c
    }

    /// "Every day at 09:00 until Sat 12 Dec, 09:00", "Once, Tue 8 Dec at 09:00", "Every 6 hours for 4 runs".
    var whenPhrase: String {
        if let trigger { return trigger.phrase + (once == true || maxRuns == 1 ? ", once" : maxRuns.map { ", \($0) times" } ?? "") + (endAt.map { " until " + JobFlow.when($0) } ?? "") }
        if once == true {
            guard let s = startAt else { return "Once, now" }
            return "Once, " + JobFlow.when(s)
        }
        var p = summary
        if let s = startAt, (runCount ?? 0) == 0 { p = "From \(JobFlow.when(s)), " + p.prefix(1).lowercased() + p.dropFirst() }
        if let m = maxRuns {
            switch schedule {
            case .daily: p += m == 1 ? " for 1 day" : " for \(m) days"
            case .weekdays: p += m == 1 ? " for 1 weekday" : " for \(m) weekdays"
            case .every: p += m == 1 ? ", once" : ", \(m) times"
            }
        }
        if let e = endAt { p += " until " + JobFlow.when(e) }
        return p
    }

    /// The job as plain sentences, each marked done, current, waiting or skipped.
    var lines: [JobLine] {
        var out: [JobLine] = []
        let ended = endReason != nil
        let queued = queue ?? []
        func state(_ kind: String) -> JobLine.State {
            if inFlight == kind || queued.first?.kind == kind { return .current }
            if queued.contains(where: { $0.kind == kind }) || !ended { return .pending }
            return (ran ?? []).contains(kind) ? .done : .skipped
        }
        var head = whenPhrase
        if stopsWhenMet && once != true { head += (maxRuns != nil || endAt != nil ? " or until " : " until ") + conditionPhrase }
        let mainState: JobLine.State = inFlight == "main" || (!ended && queued.isEmpty) ? .current : (ended ? .done : .pending)
        out.append(JobLine(kind: "main", head: head, body: prompt, state: mainState))
        let c = conditionPhrase
        if let s = ifMet { out.append(JobLine(kind: "if met", head: "If " + (c.isEmpty ? "met" : c), body: s.prompt, state: state("if met"))) }
        if let s = ifNotMet { out.append(JobLine(kind: "if not met", head: "If not" + (c.isEmpty ? " met" : ""), body: s.prompt, state: state("if not met"))) }
        if let s = onTimeout {
            let by = endAt.map { "by " + JobFlow.when($0) } ?? maxRuns.map { "after \($0) run\($0 == 1 ? "" : "s")" } ?? "by the end"
            out.append(JobLine(kind: "on timeout", head: (ifNotMet == nil ? "If not " : "If still not ") + by, body: s.prompt, state: state("on timeout")))
        }
        for (i, s) in (then ?? []).enumerated() {
            let w = s.waitMinutes ?? 0
            out.append(JobLine(kind: "then \(i + 1)", head: w > 0 ? "Then, after \(JobFlow.words(minutes: w))" : "Then", body: s.prompt, state: state("then \(i + 1)")))
        }
        return out
    }

    /// One line for where the job is now: "Next run in 3h", "Waiting 2d, then: If they replied", "Done · met".
    func status(_ now: Date) -> String {
        if let f = finishedAt {
            let why = endReason.map { r -> String in
                switch r { case "met": return "met"; case "run limit": return "ran \(runCount ?? 0) times"; case "end date": return "end date reached"; default: return "ran" }
            } ?? "ran"
            return "Done \(JobFlow.when(f)) · \(why)"
        }
        if inFlight != nil { return "Running" }
        if !enabled { return "Paused" }
        if let q = queue?.first, let at = q.at {
            let line = lines.first { $0.kind == q.kind }
            let name = q.kind.hasPrefix("then") ? (line?.body ?? q.step.prompt).clipped(48) : (line?.head ?? q.kind)
            return at > now ? "Waiting \(Dates.until(at, now: now)), then: \(name)" : "Next: \(name)"
        }
        guard let n = nextRun else { return "" }
        if let e = endAt, n == e { return "Ends in \(Dates.until(e, now: now))" }
        return "Next in \(Dates.until(n, now: now))"
    }

    /// "3 of 7 runs", or nothing.
    var progress: String? {
        let r = runCount ?? 0
        if let m = maxRuns, once != true { return "\(r) of \(m) run\(m == 1 ? "" : "s")" }
        _ = r
        return nil   // the runs toggle beside it already counts them
    }
}

enum JobFlow {
    /// "Tue 8 Dec, 09:00", or "today 09:00" / "tomorrow 09:00".
    static func when(_ d: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        if cal.isDate(d, inSameDayAs: now) { return "today " + f.string(from: d) }
        if let t = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(d, inSameDayAs: t) { return "tomorrow " + f.string(from: d) }
        f.dateFormat = "EEE d MMM, HH:mm"
        return f.string(from: d)
    }

    /// "2 days", "1 day 4 hours", "3 hours", "90 minutes" reads "1 hour 30 minutes".
    static func words(minutes m: Int) -> String {
        func n(_ v: Int, _ w: String) -> String { "\(v) \(w)\(v == 1 ? "" : "s")" }
        if m < 60 { return n(m, "minute") }
        let h = m / 60, d = h / 24
        if d >= 1 { return h % 24 == 0 ? n(d, "day") : n(d, "day") + " " + n(h % 24, "hour") }
        return m % 60 == 0 ? n(h, "hour") : n(h, "hour") + " " + n(m % 60, "minute")
    }

    /// A wait: "2d", "3h", "90m", "1w", "2 days", "in 3 hours". Minutes, or nil.
    static func minutes(_ s: String?) -> Int? {
        guard var t = s?.lowercased().trimmed, !t.isEmpty else { return nil }
        if t.hasPrefix("in ") { t = String(t.dropFirst(3)).trimmed }
        guard let r = t.range(of: #"^(\d+(?:\.\d+)?)\s*([a-z]*)$"#, options: .regularExpression) else { return nil }
        let m = String(t[r])
        let num = Double(m.prefix { $0.isNumber || $0 == "." }) ?? 0
        let unit = m.drop { $0.isNumber || $0 == "." }.trimmed
        let per: Double
        switch unit {
        case "", "m", "min", "mins", "minute", "minutes": per = 1
        case "h", "hr", "hrs", "hour", "hours": per = 60
        case "d", "day", "days": per = 1440
        case "w", "wk", "week", "weeks": per = 10080
        default: return nil
        }
        return Int((num * per).rounded())
    }

    /// A time: an ISO date-time ("2026-12-08T09:00", "2026-12-08 09:00", "2026-12-08", with or without a zone, local
    /// when none), or a wait from now ("2d", "in 3 hours").
    static func date(_ s: String?, now: Date = Date()) -> Date? {
        guard let t = s?.trimmed, !t.isEmpty else { return nil }
        if let m = minutes(t) { return now.addingTimeInterval(Double(m) * 60) }
        if let d = Dates.parse(t) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        for fmt in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            f.dateFormat = fmt
            if let d = f.date(from: t) { return fmt == "yyyy-MM-dd" ? Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: d) : d }
        }
        return nil
    }
}
