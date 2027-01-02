import Foundation

// How far a run away from this Mac is (CloudComputer.swift, GPURuns.swift): one line of words and a bar. The cloud computers' tool writes it
// down itself, in progress.json beside its logs: bytes while it sends, tests while it runs. A training or an upload says it in what it prints.

struct RunProgress: Equatable {
    /// "Uploading 8.2 of 13.4 MB · 1.4 MB/s". Empty: nothing to say, so what it printed last is shown.
    var words = ""
    /// 0 to 1; nil: nobody knows, so there is no bar.
    var part: Double?
    var failed = 0
    /// It sends the project there: what it is for hasn't begun.
    var sends = false

    // MARK: the cloud computers' own file

    static func read(_ path: String) -> RunProgress? {
        (try? String(contentsOfFile: path, encoding: .utf8)).flatMap(JSONText.decode).flatMap(of)
    }

    static func of(_ j: JSON) -> RunProgress? {
        func whole(_ k: String, _ o: JSON) -> Int { Int((o.n(k) ?? 0).clamped(0, 1e12)) }
        let several = whole("machines", j) > 1
        switch j.s("stage") {
        case "starting": return RunProgress(words: several ? "Starting the computers" : "Starting the computer")
        case "sending":
            let done = j.n("done") ?? 0, all = j.n("total") ?? 0
            guard all > 0 else { return RunProgress(words: "Uploading", sends: true) }
            return RunProgress(words: join(["Uploading " + of(done, all), rate(j.n("rate"))]), part: (done / all).clamped(0, 1), sends: true)
        case "unpacking": return RunProgress(words: "Unpacking it there", sends: true)
        case "setup": return RunProgress(words: "Installing what it needs")
        case "saving": return RunProgress(words: "Keeping this for next time")
        case "fetching": return RunProgress(words: join(["Bringing the results back", (j.n("done") ?? 0) > 0 ? size(j.n("done") ?? 0) : nil]))
        case "running":
            if let t = j["tests"] as? JSON {
                let done = whole("done", t), files = whole("files", t), all = whole("total", t), failed = whole("failed", t), guess = t["guess"] as? Bool ?? false
                var said = all > 0 && done <= all ? "\(count(done)) of \(guess ? "about " : "")\(tests(all))" : done > 0 ? tests(done) : files == 1 ? "1 test file" : "\(count(files)) test files"
                if failed > 0 { said += " · \(count(failed)) failed" }
                // What the last run came to isn't what this one will: the bar is full only when it is over.
                return RunProgress(words: said, part: all > 0 ? (Double(done) / Double(all)).clamped(0, guess ? 0.98 : 1) : nil, failed: failed)
            }
            if let p = j.n("percent") { return RunProgress(words: percent(p), part: (p / 100).clamped(0, 1)) }
            if let s = j.n("usual"), s >= 5 { return RunProgress(words: "Takes about \(Activity.clock(s)) as a rule") }
            return nil
        default: return nil
        }
    }

    // MARK: what a program prints

    /// From the last lines of a training or an upload: the newest line that says each thing.
    static func of(lines: [String]) -> RunProgress? {
        var step: (name: String, at: Double, all: Double)?, epoch: String?, loss: String?, left: String?, pace: String?, sent: (Double, Double)?, share: Double?
        for l in lines.reversed() {
            if sent == nil, let m = match(amounts, l), let a = bytes(m[1], m[2].isEmpty ? m[4] : m[2]), let b = bytes(m[3], m[4]), b > 0, a <= b * 1.001 { sent = (a, b) }
            if pace == nil, let m = match(speed, l) { pace = m[1] + " " + m[2].uppercased().replacingOccurrences(of: "I", with: "i").replacingOccurrences(of: "K", with: "k") + "/s" }
            if step == nil {
                if let m = match(steps, l), let a = number(m[2]), let b = number(m[3]), b > 1, a <= b { step = (m[1].lowercased(), a, b) }
                // tqdm: " 45%|████▌     | 4500/10000 [12:00<14:40, 6.25it/s]"
                else if let m = match(bar, l), let a = number(m[1]), let b = number(m[2]), b > 1, a <= b { step = ("step", a, b) }
            }
            if left == nil, let m = match(remaining, l) { left = m[1] }
            if epoch == nil, let m = match(epochs, l) { epoch = "epoch \(m[1]) of \(m[2])" }
            if loss == nil, let m = match(losses, l) { loss = "loss " + m[1] }
            if share == nil, let m = match(percents, l), let p = Double(m[1]), p <= 100 { share = p }
        }
        if let (a, b) = sent { return RunProgress(words: join([of(a, b), pace, left.map { $0 + " left" }]), part: (a / b).clamped(0, 1)) }
        if let s = step { return RunProgress(words: join(["Step \(count(Int(s.at))) of \(count(Int(s.all)))", epoch, loss, left.map { $0 + " left" }]), part: s.at / s.all) }
        if let p = share { return RunProgress(words: join([percent(p), epoch, loss, pace, left.map { $0 + " left" }]), part: p / 100) }
        if epoch != nil || loss != nil {
            let said = join([epoch, loss])
            return RunProgress(words: said.prefix(1).uppercased() + said.dropFirst())
        }
        return nil
    }

    private static let amounts = re(#"([\d.,]+)\s*([KMGT]?i?B?)\s*(?:/|of)\s*([\d.,]+)\s*([KMGT]i?B?)\b"#)
    private static let speed = re(#"([\d.]+)\s*([KMGT]i?B)(?:/s|ps)"#)
    private static let steps = re(#"\b((?:global[ _])?step|iter(?:ation)?|batch|update)s?\b\W{0,4}([\d,_]+)\s*(?:/|of)\s*([\d,_]+)"#)
    private static let bar = re(#"\|\s*([\d,]+)/([\d,]+)\s*\["#)
    private static let remaining = re(#"(?:<|\bETA:?\s*|\beta:?\s*)(\d[\d:]*(?::\d\d|[hms][\dhms]*))"#)
    private static let epochs = re(#"\bepoch\b\W{0,4}(\d+)\s*(?:/|of)\s*(\d+)"#)
    private static let losses = re(#"\b(?:train[ _/])?loss\b['"]?\s*[:=]?\s*(\d+(?:\.\d+)?(?:e-?\d+)?)"#)
    private static let percents = re(#"(?:^|[\s(|:\[])(\d{1,3}(?:\.\d+)?)\s?%"#)
    private static func re(_ s: String) -> NSRegularExpression { try! NSRegularExpression(pattern: s, options: .caseInsensitive) }
    private static func match(_ r: NSRegularExpression, _ s: String) -> [String]? {
        // The last one in the line: what is written over again stands at its end.
        guard let m = r.matches(in: s, range: NSRange(s.startIndex..., in: s)).last else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
    }
    private static func number(_ s: String) -> Double? { Double(s.filter(\.isNumber)).flatMap { $0 < 1e12 ? $0 : nil } }
    private static func bytes(_ n: String, _ unit: String) -> Double? {
        guard let v = Double(n.replacingOccurrences(of: ",", with: "")), let u = unit.uppercased().first else { return nil }
        let k: Double = unit.lowercased().contains("i") ? 1024 : 1000
        return ["K": 1, "M": 2, "G": 3, "T": 4][u].map { v * pow(k, $0) }
    }

    /// Of an upload whose bytes the Mac counted (SentBytes.swift). What goes over the line is a little more than the file.
    static func sent(_ done: Double, _ all: Double?, _ pace: Double?) -> RunProgress? {
        guard done >= 2000 else { return nil }
        guard let all, all > 0 else { return RunProgress(words: join([size(done) + " sent", rate(pace)])) }
        let left = pace.flatMap { $0 >= 1000 && done < all ? (all - done) / $0 : nil }
        return RunProgress(words: join([of(done, all), rate(pace), left.flatMap { $0 >= 1 && $0 < 360_000 ? Activity.clock($0) + " left" : nil }]), part: (done / all).clamped(0, 0.99))
    }

    // MARK: words

    static func join(_ l: [String?]) -> String { l.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }
    static func count(_ n: Int) -> String {
        // The same everywhere, as the rest of the app's English.
        var s = String(n), i = s.count - 3
        while i > 0 { s.insert(",", at: s.index(s.startIndex, offsetBy: i)); i -= 3 }
        return s
    }
    private static func tests(_ n: Int) -> String { n == 1 ? "1 test" : count(n) + " tests" }
    private static func percent(_ p: Double) -> String { "\(Int(p.rounded(.down)))%" }

    private static func unit(_ b: Double) -> (Double, String) { b >= 1e9 ? (1e9, "GB") : b >= 1e6 ? (1e6, "MB") : (1e3, "KB") }
    private static func said(_ b: Double, _ u: (Double, String)) -> String { u.1 == "KB" ? "\(Int((b / u.0).rounded()))" : String(format: "%.1f", b / u.0) }
    static func size(_ b: Double) -> String { let u = unit(b); return said(b, u) + " " + u.1 }
    /// "8.2 of 13.4 MB": always so many digits, or the line would jump.
    static func of(_ a: Double, _ b: Double) -> String { let u = unit(b); return said(min(a, b), u) + " of " + said(b, u) + " " + u.1 }
    static func rate(_ r: Double?) -> String? { r.flatMap { $0 >= 1000 ? size($0) + "/s" : nil } }
}

private extension Double {
    func clamped(_ a: Double, _ b: Double) -> Double { isFinite ? Swift.min(b, Swift.max(a, self)) : a }
}
