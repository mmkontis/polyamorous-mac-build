import Foundation
import SwiftUI

// Machines with GPUs that you reach over SSH: a rented one (RunPod, Lambda, Vast), a box at home, or a cluster that runs jobs with
// Slurm (Pharos). Each has one connection while somebody looks (MachinesView) and says every few seconds what its GPUs, CPU, memory
// and disk do. Chats have tools for them: list_machines, connect_machine, machine_status (MachineTools.swift).
//
// Only your own SSH keys are used, by /usr/bin/ssh itself. No password and no key is read, asked for or kept here: machines.json has
// addresses and where the key file is. What runs there is `MachineProbe.script`, which reads and changes nothing.

/// One machine, as you gave it.
struct Machine: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = ""
    /// A name in ~/.ssh/config will do too.
    var host = ""
    var user: String?
    var port: Int?
    /// The key file, "~/.ssh/…". Without one, ssh takes those it knows.
    var key: String?
    var jump: String?
    var added = Date()

    var at: String { (user.map { $0 + "@" } ?? "") + host }
    /// The same place, whatever it is called.
    var place: String { at.lowercased() + ":" + String(port ?? 22) }

    /// `first`: it was never met before, so the identity it shows is written down (ssh's accept-new). Later one that changed is refused.
    func arguments(first: Bool = false) -> [String] {
        var a = ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=12", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3"]
        if first { a += ["-o", "StrictHostKeyChecking=accept-new"] }
        if let f = Self.testConfig { a = ["-F", f] + a }
        return a + ways + ["--", at]
    }

    /// tests/machines/run.sh: ssh's settings of the test, so it leaves yours alone. Only in a bare build, never in the app.
    static let testConfig: String? = Bundle.main.bundleIdentifier == nil ? ProcessInfo.processInfo.environment["COWORKER_SSH_CONFIG"] : nil

    private var ways: [String] {
        var a: [String] = []
        if let port { a += ["-p", String(port)] }
        if let key { a += ["-i", (key as NSString).expandingTildeInPath, "-o", "IdentitiesOnly=yes"] }
        if let jump { a += ["-J", jump] }
        return a
    }

    /// The line for a terminal, or for an agent's own shell.
    var command: String {
        var a = ["ssh"]
        if let port { a += ["-p", String(port)] }
        if let key { a += ["-i", key.contains(" ") ? Launcher.q((key as NSString).expandingTildeInPath) : key] }
        if let jump { a += ["-J", jump] }
        return (a + [at]).joined(separator: " ")
    }
}

// MARK: - What you paste

/// The line a provider shows you: "ssh root@203.0.113.7 -p 40022 -i ~/.ssh/id_ed25519". Only an address, a port, a key file and a jump
/// host are taken from it. ssh has options that run a command on this Mac (ProxyCommand, LocalCommand): a line with one is refused,
/// for it can come from a web page or from an agent.
enum SSHLine {
    struct Bad: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

    static func parse(_ line: String) throws -> Machine {
        var words = split(line)
        if words.first == "ssh" || words.first?.hasSuffix("/ssh") == true { words.removeFirst() }
        guard !words.isEmpty else { throw Bad("Paste the SSH command, like: ssh root@203.0.113.7 -p 40022") }
        var m = Machine(), i = 0
        func value(_ w: String) throws -> String {
            if w.count > 2 { return String(w.dropFirst(2)) }
            i += 1
            guard i < words.count else { throw Bad("There is nothing after \(w).") }
            return words[i]
        }
        func port(_ s: String) throws -> Int {
            guard let n = Int(s), (1...65535).contains(n) else { throw Bad("\(s.clipped(20)) is no port.") }
            return n
        }
        while i < words.count {
            let w = words[i]
            if w == "--" { i += 1; continue }
            if w.hasPrefix("-"), let f = w.dropFirst().first {
                switch f {
                case "p": m.port = try port(try value(w))
                case "i": m.key = try value(w)
                case "l": m.user = try value(w)
                case "J": m.jump = try value(w)
                case "o":
                    let o = try value(w), cut = o.firstIndex { $0 == "=" || $0 == " " }
                    let k = (cut.map { String(o[..<$0]) } ?? o).lowercased(), v = cut.map { String(o[o.index(after: $0)...]).trimmed } ?? ""
                    switch k {
                    case "port": m.port = try port(v)
                    case "user": m.user = v
                    case "identityfile": m.key = v
                    case "proxyjump": m.jump = v
                    // How strict ssh is with an unknown machine is decided here, not by a pasted line.
                    case "stricthostkeychecking", "userknownhostsfile", "identitiesonly", "serveraliveinterval", "serveralivecountmax", "connecttimeout", "loglevel", "batchmode", "tcpkeepalive": break
                    default: throw Bad("The option \(k.clipped(30)) isn't taken from a pasted line. Put this machine in ~/.ssh/config and give its name there.")
                    }
                // Ports passed on to this Mac: no part of the address.
                case "L", "R", "D", "e", "c", "m", "b": _ = try value(w)
                case "T", "t", "A", "a", "N", "n", "f", "v", "q", "4", "6", "X", "x", "Y", "C", "g", "K", "k": break
                default: throw Bad("The option \(w.clipped(20)) isn't taken from a pasted line. Put this machine in ~/.ssh/config and give its name there.")
                }
                i += 1; continue
            }
            // What stands after the address is a command to run there.
            if !m.host.isEmpty { break }
            var a = w
            if a.lowercased().hasPrefix("ssh://") { a = String(a.dropFirst(6)); while a.hasSuffix("/") { a.removeLast() } }
            if let k = a.lastIndex(of: "@") { m.user = String(a[..<k]); a = String(a[a.index(after: k)...]) }
            // host:port, but not an IPv6 address.
            if a.filter({ $0 == ":" }).count == 1, let k = a.firstIndex(of: ":") { m.port = try port(String(a[a.index(after: k)...])); a = String(a[..<k]) }
            m.host = a
            i += 1
        }
        try check(m)
        if let k = m.key {
            m.key = Paths.tilde((k as NSString).expandingTildeInPath)
            if k.hasSuffix(".pub") { throw Bad("That is the public half of the key. Give the file without .pub.") }
            guard FileManager.default.fileExists(atPath: (k as NSString).expandingTildeInPath) else { throw Bad("There is no key file at \(Paths.tilde(k)).") }
        }
        return m
    }

    /// Nothing that ssh would take for an option, or a shell for more than a word.
    static func check(_ m: Machine) throws {
        func fine(_ s: String, _ extra: String) -> Bool {
            !s.isEmpty && !s.hasPrefix("-") && s.count < 256 && s.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || extra.unicodeScalars.contains($0)) }
        }
        guard !m.host.isEmpty else { throw Bad("There is no address in that line.") }
        guard fine(m.host, "._-:[]%") else { throw Bad("\(m.host.clipped(40)) is no address.") }
        if let u = m.user, !fine(u, "._-+") { throw Bad("\(u.clipped(40)) is no user name.") }
        if let j = m.jump, !fine(j, "._-+@:,[]") { throw Bad("\(j.clipped(40)) is no jump host.") }
        if let k = m.key, k.isEmpty || k.hasPrefix("-") || k.contains("\n") { throw Bad("That is no key file.") }
    }

    /// Words as a shell would part them, quotes taken off. Nothing in them is run or filled in.
    static func split(_ line: String) -> [String] {
        var out: [String] = [], cur = "", quote: Character?, any = false, esc = false
        for c in line.replacingOccurrences(of: "\\\n", with: " ") {
            if esc { cur.append(c); esc = false; any = true; continue }
            if c == "\\", quote != "'" { esc = true; continue }
            if let q = quote { if c == q { quote = nil } else { cur.append(c) }; continue }
            if c == "\"" || c == "'" { quote = c; any = true; continue }
            if c.isWhitespace { if !cur.isEmpty || any { out.append(cur) }; (cur, any) = ("", false); continue }
            cur.append(c)
        }
        if !cur.isEmpty || any { out.append(cur) }
        return out
    }

    /// The names in ~/.ssh/config, for the form.
    static func known(_ file: String = Paths.home + "/.ssh/config") -> [String] {
        guard let t = try? String(contentsOfFile: file, encoding: .utf8) else { return [] }
        var out: [String] = []
        for l in t.split(separator: "\n") {
            let w = l.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard w.first?.lowercased() == "host" else { continue }
            for n in w.dropFirst() where !n.contains("*") && !n.contains("?") && !n.hasPrefix("!") && !out.contains(n) { out.append(n) }
        }
        return out
    }
}

// MARK: - What it says

struct MachineGPU: Hashable, Identifiable {
    var id: Int { index }
    var index = 0
    var name = ""
    /// In percent; nil where the driver doesn't say (a part of a card, MIG).
    var use: Double?
    /// In MB.
    var memory: Double?, memoryTotal: Double?
    var heat: Double?, watts: Double?, wattsMost: Double?

    /// "NVIDIA GH200 144G HBM3e" without the maker.
    var short: String { name.replacingOccurrences(of: "NVIDIA ", with: "").replacingOccurrences(of: "GeForce ", with: "") }
}

/// One computer: the machine itself, or the one a Slurm job of yours runs on.
struct MachineNode: Hashable {
    var host = ""
    var cores = 0
    var chip = ""
    /// 0 to 100.
    var cpu: Double?
    /// In KB.
    var memory: Double = 0, memoryTotal: Double = 0
    var disk: Double = 0, diskTotal: Double = 0
    var load: Double?
    var gpus: [MachineGPU] = []
    var at = Date.distantPast
    fileprivate var ticks: (busy: Double, idle: Double)?

    static func == (a: Self, b: Self) -> Bool { a.at == b.at && a.host == b.host && a.gpus == b.gpus && a.cpu == b.cpu && a.memory == b.memory && a.disk == b.disk }
    func hash(into h: inout Hasher) { h.combine(host); h.combine(at) }
}

/// A job of yours on a cluster that runs Slurm.
struct MachineJob: Hashable, Identifiable {
    var id: String
    /// The number it was handed in under: of the whole, for a part of an array.
    var base = ""
    var name = ""
    var state = ""
    var time = "", most = ""
    var nodes = 1
    /// The GPUs it asked for, on each node.
    var gpus = 0
    /// Where it runs, or why it waits.
    var place = ""
    /// When the cluster thinks a waiting one starts. It moves as other jobs come and go.
    var starts: Date?
    var running: Bool { state == "RUNNING" || state == "COMPLETING" }
}

/// One computer of a cluster and its GPUs, everybody's jobs counted.
struct MachineHost: Hashable, Identifiable {
    var id: String { name }
    var name = ""
    var gpus = 0, used = 0
    /// Switched off, being repaired, or not answering.
    var down = false
    var cores = 0, coresUsed = 0
    /// In MB, what jobs may have of it. 0 where it isn't told.
    var memory: Double = 0
    /// When the first of its jobs has to be over, by its time limit. It can be sooner.
    var freeBy: Date?
}

/// The GPUs of one part of a cluster (Slurm's partition), everybody's jobs counted.
struct MachineCluster: Hashable, Identifiable {
    var id: String { name }
    var name = ""
    /// Where a job goes that names none.
    var usual = false
    var free = 0, total = 0, down = 0
    /// What kind of GPU it has, as the cluster calls it: "nvidia_gh200_144g_hbm3e". Empty where it doesn't say.
    var card = ""
    var hosts: [MachineHost] = []
    /// The longest a job may take there, as Slurm writes it: "7-00:00:00".
    var most = ""
    /// Jobs that wait for it, everybody's.
    var waiting = 0

    /// The memory of one GPU in GB, where its name has it: "nvidia_gh200_144g_hbm3e", "NVIDIA H100 80GB HBM3".
    var cardGB: Int? {
        card.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).lazy.compactMap { w -> Int? in
            let s = w.lowercased(), n = s.hasSuffix("gb") ? s.dropLast(2) : s.hasSuffix("g") ? s.dropLast() : ""
            return Int(n).flatMap { (4...2048).contains($0) ? $0 : nil }
        }.first
    }

    /// `total` counts those out of service too.
    var busy: Int { max(0, total - free - down) }
    /// With none free: when the next one is, at the latest.
    var nextFree: Date? { free > 0 ? nil : hosts.filter { !$0.down }.compactMap(\.freeBy).min() }
}

/// Everything known about a machine now, built line by line from what the script there prints.
struct MachineReading {
    var nodes: [String: MachineNode] = [:]
    var jobs: [MachineJob] = []
    var clusters: [MachineCluster] = []
    var slurm = false
    /// The jobs were asked for and the answer is in `jobs`, also when there are none.
    private(set) var listed = false
    /// The last lines each running job of yours printed, by its number.
    private(set) var printed: [String: [String]] = [:]
    private var saying: [String: [String]] = [:]
    /// How many GPUs your own jobs have on each computer of the cluster.
    private(set) var mine: [String: Int] = [:]
    private var coming: [MachineJob] = [], cards: [String: [MachineGPU]] = [:], count: [String: MachineCluster] = [:]
    private var ends: [String: Date] = [:], queue: [String: Int] = [:], starts: [String: String] = [:]
    static let mostHosts = 1024

    /// The machine you log in to.
    static let own = "-"
    var own: MachineNode? { nodes[Self.own] }

    /// One line in. True when a whole look is in, and there is something new to show. Lines it doesn't know (a greeting) are left.
    mutating func take(_ line: String, at now: Date = Date()) -> Bool {
        guard line.utf8.count < 2000 else { return false }
        let p = line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard p.count >= 2, p[0].count == 1, !p[1].isEmpty, p[1].count < 40 else { return false }
        let src = p[1]
        func n(_ i: Int) -> Double? { i < p.count ? Double(p[i]).flatMap { $0.isFinite ? $0 : nil } : nil }
        // Jobs that come and go would fill it up.
        if nodes[src] == nil, nodes.count > 40, "hcmdl.".contains(p[0]) { return false }
        switch p[0] {
        case "h":
            guard p.count >= 5 else { return false }
            var x = nodes[src] ?? MachineNode()
            (x.host, x.cores, x.chip) = (p[2].clipped(60), Int(p[4]) ?? 0, (p.count > 5 ? p[5] : "").clipped(60))
            nodes[src] = x
        case "c":
            guard let b = n(2), let i = n(3) else { return false }
            if let was = nodes[src]?.ticks, b + i > was.busy + was.idle { nodes[src]?.cpu = max(0, min(100, 100 * (b - was.busy) / (b + i - was.busy - was.idle))) }
            nodes[src, default: MachineNode()].ticks = (b, i)
        case "m":
            guard let t = n(2), let a = n(3), t > 0 else { return false }
            nodes[src, default: MachineNode()].memoryTotal = t; nodes[src]?.memory = max(0, t - a)
        case "d":
            guard let t = n(2), let u = n(3), t > 0 else { return false }
            nodes[src, default: MachineNode()].diskTotal = t; nodes[src]?.disk = u
        case "l": nodes[src, default: MachineNode()].load = n(2)
        case "g":
            // The driver's own csv after the second bar: index, name, use, memory, all of it, heat, watts, most.
            let f = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).last.map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } } ?? []
            guard f.count >= 8, let i = Int(f[0]), i >= 0, (cards[src]?.count ?? 0) < 64 else { return false }
            func v(_ k: Int) -> Double? { Double(f[k]) }
            cards[src, default: []].append(MachineGPU(index: i, name: f[1].clipped(50), use: v(2), memory: v(3), memoryTotal: v(4), heat: v(5), watts: v(6), wattsMost: v(7)))
        case ".":
            nodes[src, default: MachineNode()].gpus = cards.removeValue(forKey: src) ?? []
            nodes[src]?.at = now
            return true
        case "s": slurm = true
        case "j":
            // id=the number it was handed in under|state|time|most|nodes|gres|where or why|start|name: a name can have a bar of its own.
            guard p.count >= 11, coming.count < 200 else { return false }
            let number = p[2].split(separator: "=", maxSplits: 1).map { String($0).clipped(20) }, id = number.first ?? ""
            starts[id] = p[9]
            coming.append(MachineJob(id: id, base: number.count > 1 ? number[1] : "", name: (line.split(separator: "|", maxSplits: 10, omittingEmptySubsequences: false).last.map(String.init) ?? "").trimmed.clipped(60), state: p[3], time: p[4], most: p[5], nodes: Int(p[6]) ?? 1, gpus: Self.gpus(p[7]), place: p[8].clipped(60)))
        case "o":
            // A line of what a job printed: it may have bars of its own.
            guard (saying[src]?.count ?? 0) < 40, saying[src] != nil || saying.count < 20 else { return false }
            let l = CloudComputer.clean(line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).last.map(String.init) ?? "")
            if !l.trimmed.isEmpty { saying[src, default: []].append(String(l.prefix(400))) }
        case "O":
            printed[src] = saying.removeValue(forKey: src) ?? []
            return true
        case "J":
            listed = true
            jobs = coming
            coming = []
            // Its clock may be in another time zone: how long until then is what counts.
            if p.count > 2, let there = Self.stamp(p[2]) {
                for i in jobs.indices where !jobs[i].running {
                    guard let s = starts[jobs[i].id].flatMap(Self.stamp), s > there else { continue }
                    jobs[i].starts = now.addingTimeInterval(s.timeIntervalSince(there))
                }
            }
            // Those that run, then as they start; one that nobody has given a time comes last.
            jobs.sort { ($0.running ? 0 : 1, $0.starts ?? .distantFuture, $0.id) < ($1.running ? 0 : 1, $1.starts ?? .distantFuture, $1.id) }
            starts = [:]
            mine = [:]
            for j in jobs where j.running && j.gpus > 0 { for h in Self.hosts(j.place) { mine[h, default: 0] += j.gpus } }
            // What a job that is over said last isn't its state now.
            let on = Set(jobs.filter(\.running).map(\.id))
            nodes = nodes.filter { $0.key == Self.own || on.contains($0.key) }
            printed = printed.filter { on.contains($0.key) }
            return true
        case "n":
            // node|partition|gres|used|state|cores (taken/idle/other/all)|longest job|memory in MB, once for each partition it is in.
            guard p.count >= 7, count.count < 50 else { return false }
            let all = Self.gpus(p[4]), state = p[6].lowercased(), name = p[3].replacingOccurrences(of: "*", with: "").clipped(30)
            guard all > 0 else { return false }
            var c = count[name] ?? MachineCluster(name: name, usual: p[3].hasSuffix("*"))
            c.total += all
            if c.card.isEmpty { c.card = Self.kind(p[4]) }
            let used = min(all, Self.gpus(p[5])), out = ["down", "drain", "drng", "fail", "maint", "unk", "inval", "boot", "pow"].contains(where: state.hasPrefix) || state.contains("*")
            if out { c.down += all } else { c.free += all - used }
            let cores = p.count > 7 ? p[7].split(separator: "/").map { Int($0) ?? 0 } : []
            if p.count > 8 { c.most = p[8].clipped(20) }
            if c.hosts.count < Self.mostHosts { c.hosts.append(MachineHost(name: p[2].clipped(60), gpus: all, used: used, down: out, cores: cores.count == 4 ? cores[3] : 0, coresUsed: cores.count == 4 ? cores[0] : 0, memory: max(0, n(9) ?? 0))) }
            count[name] = c
        case "b":
            // A job of anybody that has GPUs: where|time left.
            guard p.count >= 4, ends.count < Self.mostHosts * 4, let left = MachineWords.seconds(p[3]) else { return false }
            let t = now.addingTimeInterval(left)
            for h in Self.hosts(p[2]) { ends[h] = min(ends[h] ?? t, t) }
        case "w":
            // Jobs that wait: partition, or several of them|how many.
            guard p.count >= 4, let k = Int(p[3]), k > 0, queue.count < 200 else { return false }
            for q in p[2].split(separator: ",") { queue[String(q).clipped(30), default: 0] += k }
        case "N":
            clusters = count.values.map { c in
                var c = c
                c.waiting = queue[c.name] ?? 0
                for i in c.hosts.indices where c.hosts[i].used > 0 { c.hosts[i].freeBy = ends[c.hosts[i].name] }
                c.hosts.sort { $0.name.compare($1.name, options: .numeric) == .orderedAscending }
                return c
            }
            .sorted { ($0.usual ? 0 : 1, $0.name) < ($1.usual ? 0 : 1, $1.name) }
            (count, ends, queue) = ([:], [:], [:])
            return true
        default: break
        }
        return false
    }

    /// "ga[001-003,007],login1": each by its name.
    static func hosts(_ s: String) -> [String] {
        var parts: [String] = [], cur = "", deep = 0
        for c in s {
            if c == "[" { deep += 1 } else if c == "]" { deep -= 1 }
            if c == ",", deep <= 0 { parts.append(cur); cur = "" } else { cur.append(c) }
        }
        parts.append(cur)
        var out: [String] = []
        for p in parts where !p.isEmpty {
            guard let a = p.firstIndex(of: "["), let b = p[a...].firstIndex(of: "]") else { out.append(p); continue }
            let head = p[..<a], tail = p[p.index(after: b)...]
            for r in p[p.index(after: a)..<b].split(separator: ",") {
                let e = r.split(separator: "-")
                guard e.count == 2, let x = Int(e[0]), let y = Int(e[1]), x <= y, y - x < mostHosts else { out.append("\(head)\(r)\(tail)"); continue }
                for n in x...y { let d = String(n); out.append(head + String(repeating: "0", count: max(0, e[0].count - d.count)) + d + tail) }
            }
            if out.count > mostHosts { break }
        }
        return Array(out.prefix(mostHosts))
    }

    /// "2026-12-25T23:03:11", without a zone. Only for how long it is from one to another.
    static func stamp(_ s: String) -> Date? { s.count == 19 ? stamps.date(from: s) : nil }
    private static let stamps: DateFormatter = {
        let f = DateFormatter()
        (f.locale, f.timeZone, f.dateFormat) = (Locale(identifier: "en_US_POSIX"), TimeZone(identifier: "UTC"), "yyyy-MM-dd'T'HH:mm:ss")
        return f
    }()

    /// The kind in the same words: "nvidia_gh200_144g_hbm3e". The first, where there are more.
    static func kind(_ s: String) -> String {
        for part in s.split(separator: ",") {
            let w = part.split(separator: ":", omittingEmptySubsequences: false)
            if w.count > 2, w[0].hasSuffix("gpu"), Int(w[1]) == nil { return String(w[1]).clipped(60) }
        }
        return ""
    }

    /// "gpu:nvidia_gh200_144g_hbm3e:2(S:0-1)" or "gres/gpu:2" or "gpu:a100:4,gpu:t4:1": how many.
    static func gpus(_ s: String) -> Int {
        var n = 0
        for part in s.replacingOccurrences(of: #"\([^)]*\)"#, with: "", options: .regularExpression).split(separator: ",") where part.contains("gpu") {
            n += part.split(whereSeparator: { $0 == ":" || $0 == "=" }).last.flatMap { Int($0) } ?? (part.hasSuffix("gpu") ? 1 : 0)
        }
        return n
    }
}

// MARK: - What runs there

enum MachineProbe {
    /// How often it looks, in seconds. The jobs of a cluster every fifth time and its nodes every twentieth: those two ask the
    /// cluster's one scheduler, which everybody there shares.
    static let every = 3

    /// Reads one computer: its CPU, memory, disk and GPUs. On the machine itself and, with `srun --overlap`, beside a job of yours.
    /// It ends by itself after about an hour (the link starts it again), so none is left behind whatever happens to this Mac.
    static let look = #"""
    src=$1 every=$2 times=$3 gpu=$4
    p() { printf '%s\n' "$1" 2>/dev/null || exit 0; }
    chip=$(lscpu 2>/dev/null | sed -n 's/^Model name: *//p' | head -n 1)
    [ -n "$chip" ] || chip=$(sed -n 's/^model name[^:]*: *//p' /proc/cpuinfo 2>/dev/null | head -n 1)
    p "h|$src|$(hostname 2>/dev/null || uname -n)|$(uname -m)|$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 0)|$chip"
    while [ "$times" -gt 0 ]; do
      if [ -r /proc/stat ]; then
        read -r x a b c d e f g h x < /proc/stat
        p "c|$src|$((a + b + c + ${f:-0} + ${g:-0} + ${h:-0}))|$((d + ${e:-0}))"
        t=0; v=0
        while read -r k n x; do case $k in MemTotal:) t=$n ;; MemAvailable:) v=$n; break ;; esac; done < /proc/meminfo
        p "m|$src|$t|$v"
        read -r l x < /proc/loadavg; p "l|$src|$l"
      fi
      df -kP "$HOME" 2>/dev/null | { read -r x; read -r x t u x; [ -n "$t" ] && p "d|$src|$t|$u"; }
      if [ "$gpu" = 1 ]; then
        nvidia-smi --query-gpu=index,name,utilization.gpu,memory.used,memory.total,temperature.gpu,power.draw,power.limit --format=csv,noheader,nounits 2>/dev/null |
          while IFS= read -r g; do p "g|$src|$g"; done
      fi
      p ".|$src"
      times=$((times - 1))
      [ "$times" -gt 0 ] && sleep "$every"
    done
    """#

    /// `once`: two looks a second apart (how busy a CPU is takes two), and it is over.
    static func script(once: Bool = false) -> String {
        """
        export LC_ALL=C
        PATH=$PATH:/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/opt/slurm/bin
        look=\(Launcher.q(look))
        every=\(once ? 1 : every) once=\(once ? 1 : 0)
        """ + "\n" + #"""
        kids=
        bye() { trap - EXIT; [ -n "$kids" ] && kill $kids 2>/dev/null; exit 0; }
        trap bye EXIT HUP INT TERM PIPE
        p() { printf '%s\n' "$1" 2>/dev/null || bye; }
        times=1200; [ $once = 1 ] && times=2
        if ! command -v squeue >/dev/null 2>&1; then
          sh -c "$look" look - $every $times 1 </dev/null & kids=$!
          wait $kids; kids=; exit 0
        fi
        # A cluster: this is where you log in, for light work only, and the GPUs are where your jobs run.
        p "s|-|slurm"
        sh -c "$look" look - $((every * 2)) $((times / (2 - once))) 0 </dev/null & kids=$!; own=$!
        me=$(id -un); on=; round=0; files=
        while :; do
          if [ $((round % 4)) = 0 ]; then
            sinfo -h -N -O 'NodeList:60,Partition:40,Gres:90,GresUsed:120,StateCompact:16,CPUsState:24,Time:20,Memory:16' 2>/dev/null |
              while read -r node part all used state cpus most mem x; do p "n|-|$node|$part|$all|$used|$state|$cpus|$most|$mem"; done
            # When each computer has a GPU free again, and how many jobs wait. Whose they are isn't asked.
            squeue -h -t R,PD -O 'StateCompact:|,Partition:|,NodeList:|,tres-alloc:|,TimeLeft:|' 2>/dev/null |
              awk -F'|' '$4 !~ /gpu/ { next } $1 == "R" { print "b|-|" $3 "|" $5 } $1 == "PD" { w[$2]++ } END { for (k in w) print "w|-|" k "|" w[k] }' 2>/dev/null |
              while IFS= read -r j; do p "$j"; done
            p "N|-"
          fi
          q=$(squeue -h -u "$me" -o '%A=%F|%T|%M|%l|%D|%b|%R|%S|%j' 2>/dev/null) && {
            printf '%s\n' "$q" | head -n 200 | while IFS= read -r j; do [ -n "$j" ] && p "j|-|$j"; done
            p "J|-|$(date +%Y-%m-%dT%H:%M:%S)"
            n=0
            for id in $(printf '%s\n' "$q" | sed -n 's/^\([0-9][0-9]*\)=[0-9]*|RUNNING|.*/\1/p'); do
              n=$((n + 1)); [ $n -gt 4 ] && break
              # What it printed last. Where that is written is asked for once.
              f=$(printf '%s\n' "$files" | sed -n "s/^$id=//p" | tail -n 1)
              if [ -z "$f" ]; then
                f=$(scontrol show job "$id" 2>/dev/null | sed -n 's/^ *StdOut=//p' | head -n 1); files="$files
        $id=${f:--}"
              fi
              if [ -r "$f" ] && [ -f "$f" ]; then
                tail -c 6000 "$f" 2>/dev/null | tr '\r' '\n' | tail -n 24 | cut -c1-400 | while IFS= read -r o; do p "o|$id|$o"; done
                p "O|$id"
              fi
              pid=$(printf '%s\n' $on | sed -n "s/^$id=//p" | tail -n 1)
              [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && continue
              srun --jobid="$id" --overlap -N1 -n1 -c1 --mem=0 sh -c "$look" look "$id" $every $times 1 </dev/null 2>/dev/null & pid=$!
              on="$on $id=$pid"; kids="$kids $pid"
            done
          }
          [ $once = 1 ] && break
          round=$((round + 1)); [ $round -gt 240 ] && exit 0
          sleep 15
        done
        # One look: the jobs that don't answer in time are left out.
        w=0; for k in $kids; do while kill -0 $k 2>/dev/null && [ $w -lt 12 ]; do sleep 1; w=$((w + 1)); done; done
        """# + "\n"
    }

    /// Why it didn't work, for people. ssh says it on its error output, among greetings.
    static func why(_ err: String, _ code: Int32) -> String {
        let e = err.lowercased()
        if e.contains("host key verification failed") || e.contains("identification has changed") {
            return e.contains("changed") ? "It shows another identity than last time. Rented machines often take over an old address: remove it here and connect it again if you expected that." : "Its identity isn't known on this Mac yet. Connect it again from here."
        }
        if e.contains("permission denied") { return "It didn't take your key. Give the key file with -i, or put your public key on the machine." }
        if e.contains("could not resolve") { return "There is no machine at that address." }
        if e.contains("connection refused") { return "The machine is there, but SSH isn't, on that port." }
        if e.contains("timed out") || e.contains("no route") || e.contains("unreachable") { return "It doesn't answer. Is it running?" }
        if e.contains("load key") || e.contains("bad permissions") || e.contains("unprotected private key") { return "The key file can't be used: only you may read it (chmod 600)." }
        if e.contains("connection closed") || e.contains("connection reset") || e.contains("broken pipe") { return "It closed the connection." }
        let last = err.split(separator: "\n").map { String($0).trimmed }.last { !$0.isEmpty && !$0.hasPrefix("**") }
        return last.map { $0.clipped(160) } ?? (code == 0 ? "It ended without an answer." : "ssh ended with \(code).")
    }

    /// One look, for the form and for the tools of chats. Not on the main thread.
    static func once(_ m: Machine, first: Bool = false, seconds: Double = 40) -> Result<MachineReading, SSHLine.Bad> {
        let p = Process(), inp = Pipe(), out = Pipe(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = m.arguments(first: first) + ["sh -s"]
        (p.standardInput, p.standardOutput, p.standardError) = (inp, out, err)
        let said = MachineBox(), wrong = MachineBox(), group = DispatchGroup()
        do { try p.run() } catch { return .failure(.init("ssh didn't start: \(error.localizedDescription)")) }
        for (pipe, box) in [(out, said), (err, wrong)] {
            group.enter()
            DispatchQueue.global().async { box.set(pipe.fileHandleForReading.readDataToEndOfFile()); group.leave() }
        }
        DispatchQueue.global().async { signal(SIGPIPE, SIG_IGN); try? inp.fileHandleForWriting.write(contentsOf: Data(script(once: true).utf8)); try? inp.fileHandleForWriting.close() }
        let late = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: late)
        _ = group.wait(timeout: .now() + seconds + 5)
        late.cancel()
        if p.isRunning { p.terminate() }
        p.waitUntilExit()
        var r = MachineReading()
        for l in String(decoding: said.data, as: UTF8.self).split(separator: "\n") { _ = r.take(String(l)) }
        guard r.own != nil else { return .failure(.init(why(String(decoding: wrong.data, as: UTF8.self), p.terminationStatus))) }
        return .success(r)
    }
}

private final class MachineBox: @unchecked Sendable {
    private let lock = NSLock()
    private var d = Data()
    var data: Data { lock.lock(); defer { lock.unlock() }; return d }
    func set(_ x: Data) { lock.lock(); d = x; lock.unlock() }
}

// MARK: - The connection

/// One machine's connection while somebody looks, and the last ten minutes of what it said, for the graphs.
@MainActor
final class MachineLink: ObservableObject, Identifiable {
    enum Phase: Equatable { case off, connecting, live, failed(String) }
    struct Dot: Equatable { var at: Date; var v: Double }

    let machine: Machine
    nonisolated var id: UUID { machine.id }
    @Published private(set) var phase = Phase.off
    @Published private(set) var now = MachineReading()
    /// "-/cpu", "47171/gpu0": how busy, 0 to 100.
    private(set) var past: [String: [Dot]] = [:]
    static let keep: TimeInterval = 600

    private var process: Process?
    private var run = 0, failures = 0
    private var wanted = false
    private var again: Task<Void, Never>?

    init(_ m: Machine) { machine = m }

    func start() {
        wanted = true
        guard process == nil else { return }
        again?.cancel(); again = nil
        if phase != .live { phase = .connecting }
        run += 1
        let n = run, p = Process(), inp = Pipe(), out = Pipe(), err = Pipe(), tail = MachineTail(), feed = MachineFeed()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = machine.arguments() + ["sh -s"]
        (p.standardInput, p.standardOutput, p.standardError) = (inp, out, err)
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard !d.isEmpty else { h.readabilityHandler = nil; return }
            // Read there, shown here: one message for each whole look, whatever the pieces it came in.
            guard let r = feed.take(d) else { return }
            Task { @MainActor in self?.heard(r, n) }
        }
        err.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; if d.isEmpty { h.readabilityHandler = nil } else { tail.add(d) } }
        p.terminationHandler = { [weak self] p in
            let why = MachineProbe.why(tail.text, p.terminationStatus)
            Task { @MainActor in self?.ended(why, n) }
        }
        do { try p.run() } catch { phase = .failed("ssh didn't start: \(error.localizedDescription)"); return }
        process = p
        let text = Data(MachineProbe.script().utf8)
        DispatchQueue.global(qos: .utility).async { try? inp.fileHandleForWriting.write(contentsOf: text); try? inp.fileHandleForWriting.close() }
    }

    func stop() {
        wanted = false
        again?.cancel(); again = nil
        run += 1
        process?.terminate()
        process = nil
        if case .failed = phase {} else { phase = .off }
    }

    /// You pressed Try Again.
    func retry() { failures = 0; if process == nil { phase = .connecting; start() } }

    private func heard(_ r: MachineReading, _ n: Int) {
        guard n == run else { return }
        failures = 0
        show(r)
    }

    /// A look, with its place in the graphs.
    func show(_ r: MachineReading, at t: Date = Date()) {
        for (src, x) in r.nodes where x.at != now.nodes[src]?.at {
            if let c = x.cpu { add("\(src)/cpu", c, t) }
            for g in x.gpus { if let u = g.use { add("\(src)/gpu\(g.index)", u, t) } }
        }
        past = past.filter { k, _ in r.nodes[String(k.prefix { $0 != "/" })] != nil }
        now = r
        if phase != .live { phase = .live }
    }

    private func add(_ k: String, _ v: Double, _ t: Date) {
        past[k, default: []].append(Dot(at: t, v: v))
        if let i = past[k]?.firstIndex(where: { t.timeIntervalSince($0.at) <= Self.keep }), i > 0 { past[k]?.removeFirst(i) }
    }

    private func ended(_ why: String, _ n: Int) {
        guard n == run else { return }
        process = nil
        guard wanted else { return }
        failures += 1
        // The script there ends once an hour, and networks come and go: the first time it is quietly started again.
        let wait = [2.0, 10, 30, 60][min(failures, 4) - 1]
        if failures > 1 || phase == .connecting { phase = .failed(why) }
        // A key it doesn't take, or an address nobody has: asking again changes nothing, and some machines lock you out for it.
        if why.contains("key") || why.contains("identity") || why.contains("no machine") { return }
        again = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self, self.wanted else { return }
            self.start()
        }
    }

    /// For pictures and checks.
    func pretend(_ p: Phase, _ r: MachineReading, past: [String: [Dot]] = [:]) { (phase, now, self.past) = (p, r, past) }
}

/// Bytes in, whole looks out.
private final class MachineFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var rest = Data(), reading = MachineReading()
    func take(_ d: Data) -> MachineReading? {
        lock.lock(); defer { lock.unlock() }
        rest.append(d)
        // A line that never ends is no line of ours.
        if rest.count > 1 << 20 { rest = Data() }
        var new = false
        while let i = rest.firstIndex(of: 10) {
            new = reading.take(String(decoding: rest[rest.startIndex..<i], as: UTF8.self)) || new
            rest = Data(rest[(i + 1)...])
        }
        return new ? reading : nil
    }
}

private final class MachineTail: @unchecked Sendable {
    private let lock = NSLock()
    private var d = Data()
    func add(_ x: Data) { lock.lock(); d.append(x); if d.count > 8000 { d = Data(d.suffix(8000)) }; lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: d, as: UTF8.self) }
}

// MARK: - The list

@MainActor
final class MachineStore: ObservableObject {
    static let shared = MachineStore()
    nonisolated static var file: URL { Paths.support.appendingPathComponent("machines.json") }

    @Published private(set) var links: [MachineLink] = []
    private let file: URL
    private var watchers = 0, pretending = false
    /// Machines a chat looks at for a job of its own (GPURuns.swift), and by how many.
    private var held: [UUID: Int] = [:]
    private var leaving: Task<Void, Never>?

    init(file: URL = MachineStore.file) {
        self.file = file
        links = Self.read(file).map(MachineLink.init)
    }

    /// Also by the tools of chats, which are a program of their own.
    nonisolated static func read(_ file: URL = MachineStore.file) -> [Machine] {
        guard let d = try? Data(contentsOf: file), let l = try? JSONDecoder.iso.decode([Machine].self, from: d) else { return [] }
        // Written by hand or by another build, it is checked again: these words go to ssh.
        return l.filter { (try? SSHLine.check($0)) != nil }
    }

    private func save() {
        guard let d = try? JSONEncoder.iso.encode(links.map(\.machine)) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// The same place again only gets its new name and key.
    @discardableResult
    func add(_ m: Machine) -> Machine {
        var m = m
        if m.name.trimmed.isEmpty { m.name = m.host }
        if let i = links.firstIndex(where: { $0.machine.id == m.id || $0.machine.place == m.place }) {
            m.id = links[i].machine.id; m.added = links[i].machine.added
            links[i].stop()
            links[i] = MachineLink(m)
            if watchers > 0 { links[i].start() }
        } else {
            let l = MachineLink(m)
            links.append(l)
            if watchers > 0 { l.start() }
        }
        save()
        return m
    }

    func remove(_ id: UUID) {
        links.first { $0.id == id }?.stop()
        links.removeAll { $0.id == id }
        save()
    }

    /// Somebody looks: the panel, or the window. A minute after the last one has gone the connections end.
    func watch() {
        watchers += 1
        leaving?.cancel(); leaving = nil
        if pretending { return }
        links.forEach { $0.start() }
    }

    func unwatch() {
        watchers = max(0, watchers - 1)
        guard watchers == 0, !pretending else { return }
        leaving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled, let self, self.watchers == 0 else { return }
            self.links.forEach { if self.held[$0.id] == nil { $0.stop() } }
        }
    }

    /// A chat whose job runs on this one is looked at: only this one is connected, until it is let go.
    func hold(_ id: UUID) {
        held[id, default: 0] += 1
        if !pretending { links.first { $0.id == id }?.start() }
    }

    func letGo(_ id: UUID) {
        guard let n = held[id] else { return }
        held[id] = n > 1 ? n - 1 : nil
        guard n == 1, !pretending else { return }
        // Going from one chat to the next and back doesn't connect anew.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(45))
            guard let self, self.held[id] == nil, self.watchers == 0 else { return }
            self.links.first { $0.id == id }?.stop()
        }
    }

    /// The app quits: no ssh stays behind.
    func quit() { links.forEach { $0.stop() } }

    /// For pictures: these, and nothing is connected.
    func pretend(_ l: [MachineLink]) { (links, pretending) = (l, true) }
}
