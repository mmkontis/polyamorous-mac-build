import Foundation

// What a chat has going on somewhere else than on a cloud computer of `heavy` (CloudComputer.swift): a training or another job on a graphics
// card, and an upload. In the chat each was a command like any other. Now its working line has a mark of its own (CloudMarks.swift), and over it
// stands the same small screen: how far it is, what it printed last and how busy the card is.
// A command is known by where it goes: a machine you connected (Machines.swift) or a service that rents graphics cards. What one that runs in
// the background prints is read from its own file. A job on a cluster goes on without any command: it is found by its number, which the cluster
// gave this chat, among those that run there.

@MainActor
enum GPURuns {
    struct Way: Equatable {
        /// "Pharos", "Modal"; for an upload where it goes to.
        var name: String
        var machine: UUID?
        var upload = false
        /// Where a part of the other kind goes: ssh there and make the folder, then rsync, or the other way round.
        var later: String?
        var mark: PageWork { upload ? .toCloud : .cloudGPU }
    }

    // MARK: where a command goes

    /// For the checks: these, and none of yours.
    static var pretended: [Machine]?
    private static var machines: [Machine] { pretended ?? MachineStore.shared.links.map(\.machine) }
    private static var known = RecentCache<String, Way?>(200)
    private static var names: [String: String]?

    static func way(_ t: TItem) -> Way? {
        guard ToolStyle.kind(t) == .command, let c = Activity.command(t), !c.isEmpty else { return nil }
        let all = machines, key = "\(all.map(\.id.uuidString).joined())|\(c.utf8.count)|\(c.hashValue)"
        if let k = known[key] { return k }
        if names == nil { names = aliases((try? String(contentsOfFile: Paths.home + "/.ssh/config", encoding: .utf8)) ?? "") }
        let w = way(c, all, names ?? [:])
        known[key] = .some(w)
        return w
    }

    /// The short names of ~/.ssh/config and the address behind each.
    nonisolated static func aliases(_ config: String) -> [String: String] {
        var out: [String: String] = [:], now: [String] = []
        for l in config.split(whereSeparator: \.isNewline) {
            let w = l.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" }).map(String.init)
            guard let k = w.first?.lowercased(), w.count > 1 else { continue }
            if k == "host" { now = w.dropFirst().filter { !$0.contains("*") && !$0.contains("?") && !$0.hasPrefix("!") } }
            if k == "match" { now = [] }
            if k == "hostname" { for n in now where out[n.lowercased()] == nil { out[n.lowercased()] = w[1].lowercased() } }
        }
        return out
    }

    /// A command as the shell reads it: without the texts it hands over (<<'E' …), which say nothing about where it goes, and with the names it
    /// gives to its parts filled in: S="ssh -i key me@there"; $S 'nvidia-smi'.
    nonisolated static func plain(_ command: String) -> String {
        var kept: [Substring] = [], end: String?
        for l in command.prefix(30_000).split(separator: "\n", omittingEmptySubsequences: false) {
            if let e = end { if l.trimmingCharacters(in: .whitespaces) == e { end = nil }; continue }
            let line = String(l), r = NSRange(line.startIndex..., in: line)
            if let m = handed.firstMatch(in: line, range: r), let whole = Range(m.range, in: line), let name = Range(m.range(at: 1), in: line) {
                end = String(line[name])
                kept.append(Substring(line.replacingCharacters(in: whole, with: " ")))
            } else { kept.append(l) }
        }
        var s = kept.joined(separator: "\n"), names: [String: String] = [:]
        for m in given.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let n = Range(m.range(at: 1), in: s), let v = Range(m.range(at: 2), in: s) else { continue }
            let value = s[v].trimmingCharacters(in: CharacterSet(charactersIn: "()\"'"))
            if !value.isEmpty, value.count < 800 { names[String(s[n])] = value }
        }
        s = given.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: " ")
        // One name may stand in another.
        for _ in 0..<3 where s.contains("$") && !names.isEmpty {
            var out = "", from = s.startIndex, changed = false
            for m in used.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
                guard let whole = Range(m.range, in: s), let n = Range(m.range(at: 1), in: s) ?? Range(m.range(at: 2), in: s), let v = names[String(s[n])] else { continue }
                out += s[from..<whole.lowerBound] + v
                (from, changed) = (whole.upperBound, true)
            }
            if !changed { break }
            s = String((out + s[from...]).prefix(30_000))
        }
        return s
    }
    nonisolated private static let speaks: Set<String> = ["echo", "printf", "cat", "grep", "rg", "sed", "awk", "git", "gh", "ls", "head", "tail"]
    nonisolated private static let hints = ["ssh", "scp", "rsync", "r2 object", "s3 ", "rclone", "hf ", "huggingface-cli", "gsutil", "gcloud", "modal", "runpodctl", "sky ", "vastai"]
    nonisolated private static let handed = try! NSRegularExpression(pattern: #"(?<!<)<<-?\s*['"]?(\w+)['"]?"#)
    nonisolated private static let given = try! NSRegularExpression(pattern: #"(?:^|(?<=[\s;&(]))([A-Za-z_]\w*)=(\([^()]*\)|"[^"]*"|'[^']*'|[^\s;&|()]*)"#)
    nonisolated private static let used = try! NSRegularExpression(pattern: #""?\$(?:\{=?([A-Za-z_]\w*)(?:\[[@*]\])?\}|=?([A-Za-z_]\w*))"?"#)

    nonisolated static func way(_ command: String, _ machines: [Machine], _ names: [String: String]) -> Way? {
        var first: Way?
        for step in plain(command).components(separatedBy: CharacterSet(charactersIn: "&;|\n")).map(\.trimmed) where !step.isEmpty {
            guard let w = one(step, machines, names) else { continue }
            if first == nil { first = w } else if w.upload != first?.upload { first?.later = w.name; break }
        }
        return first
    }

    /// One part of a command.
    nonisolated private static func one(_ step: String, _ machines: [Machine], _ names: [String: String]) -> Way? {
        // Most parts go nowhere, and that is seen at once.
        guard hints.contains(where: { step.contains($0) }) else { return nil }
        func machine(_ address: String) -> Machine? {
            let h = (address.split(separator: "@").last.map(String.init) ?? address).lowercased(), real = names[h] ?? h
            return machines.first { [h, real].contains($0.host.lowercased()) || (names[$0.host.lowercased()] ?? "-") == real }
        }
        let w = step.split(whereSeparator: { $0 == " " || $0 == "\t" }).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'\"()")) }
        // One that only shows, looks for or writes down such a command doesn't run it.
        if let f = w.first, speaks.contains(f) { return nil }
        func has(_ re: String) -> Bool { step.range(of: re, options: .regularExpression) != nil }
        if let i = w.firstIndex(where: { ["rsync", "scp"].contains(($0 as NSString).lastPathComponent) }) {
            // From here to there: the last one has an address before its colon, and those before it have none.
            let places = w[(i + 1)...].filter { !$0.hasPrefix("-") && ($0.contains("/") || $0.contains(":") || $0.contains(".")) && !$0.hasPrefix("ssh") }
            guard let to = places.last else { return nil }
            let address = to.contains(":") && !to.hasPrefix("/") ? String(to.prefix { $0 != ":" }) : nil
            if let address { return Way(name: machine(address)?.name ?? String(address.split(separator: "@").last ?? "a server"), machine: machine(address)?.id, upload: true) }
            if let from = places.first(where: { $0.contains(":") && !$0.hasPrefix("/") }).flatMap({ machine(String($0.prefix { $0 != ":" })) }) { return Way(name: from.name, machine: from.id) }
            return nil
        }
        if has(#"\br2 object put\b"#) { return Way(name: "Cloudflare R2", upload: true) }
        if has(#"\bs3 (cp|sync|mv) (--\S+ )*(?!s3://)\S+ s3://"#) { return Way(name: has(#"\br2|r2\.cloudflare"#) ? "Cloudflare R2" : "S3", upload: true) }
        if has(#"\brclone (copy|sync|copyto|move)\b"#), let i = w.firstIndex(of: "rclone") {
            let places = w.dropFirst(i + 2).filter { !$0.hasPrefix("-") && ($0.contains("/") || $0.contains(":") || $0.contains(".")) }
            if places.count > 1, !places[0].contains(":"), let to = places[1].split(separator: ":").first, places[1].contains(":") { return Way(name: String(to), upload: true) }
        }
        if has(#"\b(hf|huggingface-cli) upload"#) { return Way(name: "Hugging Face", upload: true) }
        if has(#"\b(gsutil|gcloud storage)\b.* (cp|rsync)\b.* gs://\S+$"#), !has(#"(cp|rsync)\b( -\S+)* gs://"#) { return Way(name: "Google Cloud", upload: true) }
        if let i = w.firstIndex(where: { ["ssh", "autossh"].contains(($0 as NSString).lastPathComponent) }), let m = w[(i + 1)...].lazy.compactMap({ machine($0) }).first { return Way(name: m.name, machine: m.id) }
        for (re, name) in [(#"\bmodal run\b"#, "Modal"), (#"\brunpodctl (exec|create|start)\b"#, "RunPod"), (#"\bsky (launch|exec|jobs launch)\b"#, "SkyPilot"), (#"\bvastai (create|execute|start)\b"#, "Vast"), (#"\b(hf|huggingface-cli) jobs (run|uv)\b"#, "Hugging Face")] where has(re) { return Way(name: name) }
        return nil
    }

    // MARK: commands

    struct Seed: Sendable {
        var id: String, what: String, name: String, upload: Bool, file: String?, folder: String?, began: Date, cards: [MachineGPU]
        /// Where a part of the other kind goes, and the agent's program, among whose children the upload is.
        var later: String?, engine: Int32?
    }

    /// A glance that is over in a moment gets no screen.
    static let patience: TimeInterval = 4

    static func commands(_ s: AgentSession, now: Date = Date()) -> [Seed] {
        let engine = ActivityMonitor.shared.pid(s)
        var all: [Seed] = s.latest(200).reversed().filter { $0.kind == .tool && $0.status == "running" && $0.meta["inherited"] != "1" }.prefix(12).compactMap { t in
            guard now.timeIntervalSince(t.at) >= patience, let w = way(t) else { return nil }
            // One in the background says where its output is. Of one it waits for, Claude Code keeps it in the chat's own folder.
            let file = t.meta["file"], folder = file == nil && s.provider == .claude ? s.engineId : nil
            guard file != nil || folder != nil || engine != nil && (w.upload || w.later != nil) else { return nil }
            let m = w.machine.flatMap { id in MachineStore.shared.links.first { $0.id == id } }
            return Seed(id: t.id, what: Activity.describe(t) ?? Activity.purpose(command: Activity.command(t) ?? ""), name: w.name, upload: w.upload, file: file, folder: folder, began: t.at, cards: m?.now.slurm == false ? m?.now.own?.gpus ?? [] : [], later: w.later, engine: w.upload || w.later != nil ? engine : nil)
        }
        // Of two at once nobody knows which program is whose.
        if all.count(where: { $0.engine != nil }) > 1 { for i in all.indices { all[i].engine = nil } }
        return all
    }

    nonisolated static func read(_ x: Seed) -> CloudComputer.Run? {
        let lines = (x.file ?? x.folder.flatMap { output($0, x.began) }).map { CloudComputer.tail($0) } ?? []
        let printed = RunProgress.of(lines: lines)
        // One that doesn't say how much it has sent: the Mac does.
        let sent = x.engine.flatMap { x.upload && x.later == nil && printed != nil ? nil : SentBytes.look(x.id, root: $0, began: x.began) }
        if sent?.on == true || x.upload && (x.later == nil || x.engine == nil) {
            // An upload of which nobody knows how far it is has nothing to show that its line doesn't.
            guard let far = x.upload && sent?.on != true ? printed ?? sent?.progress : sent?.progress ?? printed else { return nil }
            return .init(id: x.id, what: x.what, began: x.began, lines: lines.isEmpty ? sent?.files ?? [] : lines, kind: .upload, name: x.upload ? x.name : x.later ?? x.name, progress: far)
        }
        if lines.isEmpty && x.cards.isEmpty { return nil }
        return .init(id: x.id, what: x.what, began: x.began, lines: lines, kind: .gpu, name: x.upload ? x.later ?? x.name : x.name, cards: x.cards, progress: printed)
    }

    /// Where Claude Code writes what a command prints while the agent waits for it: <project>/<chat>/tasks/<number>.output.
    nonisolated(unsafe) static var temporary = "/private/tmp/claude-\(getuid())"
    /// The one file that came to be as the command began. When several did, nobody knows whose is whose, and none is shown.
    nonisolated static func output(_ chat: String, _ began: Date) -> String? {
        let fm = FileManager.default
        guard !chat.isEmpty, !chat.contains("/"), let projects = try? fm.contentsOfDirectory(atPath: temporary),
              let dir = projects.lazy.map({ temporary + "/" + $0 + "/" + chat + "/tasks" }).first(where: { fm.fileExists(atPath: $0) }) else { return nil }
        let new = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".output") }.map { dir + "/" + $0 }.filter {
            guard let born = (try? fm.attributesOfItem(atPath: $0))?[.creationDate] as? Date else { return false }
            return (-1.5...6).contains(born.timeIntervalSince(began))
        }
        return new.count == 1 ? new[0] : nil
    }

    // MARK: jobs on a cluster

    private struct Said { var machine: UUID?, handed: Set<String>, asked: Set<String> = [] }
    private static var said = RecentCache<String, Said?>(3000)

    /// The numbers this chat and a cluster told each other, by machine: what it handed in, and what it asked about.
    static func spoken(_ s: AgentSession, now: Date = Date()) -> [UUID: Set<String>] {
        let links = machines
        guard !links.isEmpty else { return [:] }
        var out: [UUID: Set<String>] = [:]
        for t in s.latest(400) where t.kind == .tool && t.meta["inherited"] != "1" && now.timeIntervalSince(t.at) < 7 * 86_400 {
            let old = now.timeIntervalSince(t.at) > 86_400
            let key = "\(t.id)|\(t.toolOutput?.utf8.count ?? 0)|\(links.count)"
            let x: Said?
            if let k = said[key] { x = k } else {
                x = numbers(t)
                said[key] = .some(x)
            }
            // A script of its own may hide the address: with one machine it can only be that one.
            guard let x, let m = x.machine ?? (links.count == 1 ? links[0].id : nil) else { continue }
            // What it only asked about matters for a day, what it handed in for as long as a job may take.
            let n = old ? x.handed : x.handed.union(x.asked)
            if !n.isEmpty { out[m, default: []].formUnion(n) }
        }
        return out
    }

    private static func numbers(_ t: TItem) -> Said? {
        guard ToolStyle.kind(t) == .command, let c = Activity.command(t) else { return nil }
        let out = String((t.toolOutput ?? "").prefix(6000)), w = way(t)
        func all(_ re: String, _ s: String) -> [String] {
            var l: [String] = [], from = s.startIndex
            while l.count < 60, let r = s.range(of: re, options: .regularExpression, range: from..<s.endIndex) { l.append(String(s[r].filter(\.isNumber))); from = r.upperBound }
            return l
        }
        let handed = all(#"Submitted batch job \d{1,12}"#, out)
        guard w?.machine != nil && w?.upload != true else { return handed.isEmpty ? nil : Said(machine: nil, handed: Set(handed)) }
        // Those it asked about by number, or whose output it read. Not what a list of all jobs says: that has the jobs of other chats too.
        // A number that is no job's finds none.
        let number = #"(?<![\d.:])\d{3,9}(?![\d:])"#, bare = c.contains("sbatch") && c.contains("--parsable")
        let mine = Set(handed + (bare ? all(number, out) : [])), asked = Set(all(number, String(plain(c).prefix(6000))))
        return mine.isEmpty && asked.isEmpty ? nil : Said(machine: w?.machine, handed: mine, asked: asked)
    }

    /// Whether a job of this chat may run on a cluster though the chat itself is at rest.
    static func may(_ s: AgentSession) -> Bool {
        if CloudRunLine.shown[s.id] != nil { return true }
        if machines.isEmpty { return false }
        let key = "\(s.latest(1).first?.id ?? "")|\(s.latest(1).first?.toolOutput?.utf8.count ?? 0)|\(machines.count)"
        if let w = mays[s.id], w.key == key { return w.may }
        let may = !spoken(s).isEmpty
        mays[s.id] = (key, may)
        return may
    }
    private static var mays: [UUID: (key: String, may: Bool)] = [:]

    /// The chat's jobs among those a cluster has now.
    nonisolated static func jobs(_ r: MachineReading, _ numbers: Set<String>, _ name: String, now: Date = Date()) -> [CloudComputer.Run] {
        // One on hold goes nowhere until somebody lets it.
        var groups: [[MachineJob]] = []
        for j in r.jobs where (numbers.contains(j.id) || numbers.contains(j.base)) && (j.running || !j.place.contains("Held")) {
            // The parts of one array are one thing: what runs of it stands first.
            if let i = groups.firstIndex(where: { $0[0].base == j.base && !j.base.isEmpty }) { groups[i].append(j) } else { groups.append([j]) }
        }
        return groups.prefix(3).map { g in
            let j = g[0], run = g.filter(\.running), several = run.count > 1 ? ", \(run.count) at once" : ""
            let cards = run.flatMap { r.nodes[$0.id]?.gpus ?? [] }, lines = run.lazy.compactMap { r.printed[$0.id] }.first { !$0.isEmpty } ?? []
            var far = RunProgress.of(lines: lines)
            if !j.running { far = RunProgress(words: RunProgress.join([waits(j.place), j.starts.flatMap { $0 > now ? "starts about " + MachineWords.when($0, now: now) : nil }])) }
            return .init(id: "job-" + (j.base.isEmpty ? j.id : j.base), what: (j.name.isEmpty ? "Job \(j.id)" : j.name) + several, began: now.addingTimeInterval(-(MachineWords.seconds(j.time) ?? 0)), lines: lines, kind: .gpu, name: name, cards: cards, progress: far)
        }
    }

    /// Why one in line doesn't run yet, from what Slurm says in brackets.
    nonisolated private static func waits(_ why: String) -> String {
        if why.contains("Dependency") { return "Waiting for the job before it" }
        return why.contains("Resources") || why.contains("Priority") || why.contains("None") ? "Waiting for a free GPU" : "Waiting in line"
    }

    /// "98% busy": how hard its cards work, all together.
    nonisolated static func busy(_ cards: [MachineGPU]) -> String? {
        let u = cards.compactMap(\.use)
        return u.isEmpty ? nil : "\(Int((u.reduce(0, +) / Double(u.count)).rounded()))% busy"
    }
    /// "2 × GH200".
    nonisolated static func models(_ cards: [MachineGPU]) -> String? {
        guard let g = cards.first else { return nil }
        let n = GPUCard(g.name).label
        return cards.count == 1 ? n : "\(cards.count) × \(n)"
    }
}

/// While a chat is looked at, the connections to the machines its jobs run on. One that has none of its jobs is let go at once.
@MainActor
final class GPUWatch {
    private var held: Set<UUID> = [], looked: [UUID: (numbers: Set<String>, at: Date)] = [:]

    func runs(_ s: AgentSession) -> [CloudComputer.Run] {
        let asked = GPURuns.spoken(s)
        var need: Set<UUID> = [], out: [CloudComputer.Run] = []
        // A command that runs on a machine of its own: how busy that one is.
        for t in s.latest(60) where t.kind == .tool && t.status == "running" { if let w = GPURuns.way(t), !w.upload, let m = w.machine { need.insert(m) } }
        for l in MachineStore.shared.links {
            guard let numbers = asked[l.id] else { continue }
            if let was = looked[l.id], was.numbers == numbers, Date().timeIntervalSince(was.at) < 600, !need.contains(l.id) { continue }
            let mine = GPURuns.jobs(l.now, numbers, l.machine.name)
            out += mine
            var over = l.phase == .live && mine.isEmpty && (l.now.listed || !l.now.slurm && l.now.own != nil)
            if case .failed = l.phase { over = true }
            if over { looked[l.id] = (numbers, Date()) } else { looked[l.id] = nil; need.insert(l.id) }
        }
        for id in need.subtracting(held) { MachineStore.shared.hold(id) }
        for id in held.subtracting(need) { MachineStore.shared.letGo(id) }
        held = need
        return out
    }

    func stop() {
        held.forEach { MachineStore.shared.letGo($0) }
        held = []
    }
}
