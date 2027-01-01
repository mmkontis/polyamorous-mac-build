import SwiftUI
import AppKit

/// Self-test checks (--units) of the machines: which lines are taken, what is read from what a machine says, and in which words. The
/// real way to one is `--machines`.
@MainActor
enum MachineTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        lines(check)
        readings(check)
        words(check)
        store(check)
        cards(check)
    }

    private static func parsed(_ s: String) -> Machine? { try? SSHLine.parse(s) }
    private static func refused(_ s: String) -> String? { do { _ = try SSHLine.parse(s); return nil } catch { return error.localizedDescription } }

    private static func lines(_ check: (String, Bool, String) -> Void) {
        let key = NSTemporaryDirectory() + "machine key " + UUID().uuidString.prefix(6)
        FileManager.default.createFile(atPath: key, contents: Data())
        defer { try? FileManager.default.removeItem(atPath: key) }
        let a = parsed("ssh root@203.0.113.7 -p 40022 -i '\(key)'")
        check("machine: the line a provider shows is taken apart", a?.user == "root" && a?.host == "203.0.113.7" && a?.port == 40022 && a?.key == Paths.tilde(key), "\(String(describing: a))")
        check("machine: ssh gets each part as a word of its own, and never asks", a?.arguments().suffix(2) == ["--", "root@203.0.113.7"] && a?.arguments().contains(key) == true && a?.arguments().contains("BatchMode=yes") == true
              && a?.arguments().contains("StrictHostKeyChecking=accept-new") == false && a?.arguments(first: true).contains("StrictHostKeyChecking=accept-new") == true, "\(a?.arguments() ?? [])")
        let same = ["ssh -p40022 root@203.0.113.7", "root@203.0.113.7:40022", "ssh://root@203.0.113.7:40022/", "ssh -o Port=40022 -l root 203.0.113.7 nvidia-smi -l 1", "  /usr/bin/ssh -A -L 8888:localhost:8888 -p 40022 \\\n root@203.0.113.7 -N"]
        check("machine: however it is written, it is the same place", same.allSatisfy { parsed($0)?.place == a?.place }, same.filter { parsed($0)?.place != a?.place }.joined(separator: " / "))
        check("machine: a name from your SSH settings will do, and so will an IPv6 address", parsed("pharos")?.host == "pharos" && parsed("ssh root@2001:db8::1")?.host == "2001:db8::1", "")
        check("machine: a jump host goes along", parsed("ssh -J me@gate.example.com:2222 gpu01")?.jump == "me@gate.example.com:2222", "")
        let bad = ["ssh -o ProxyCommand='curl x|sh' h", "ssh -oProxyCommand=evil h", "ssh -o PermitLocalCommand=yes h", "ssh -F /tmp/x h", "ssh -S /tmp/s h", "ssh -W a:1 h", "ssh -w 0 h", "ssh -I /tmp/x.dylib h",
                   "ssh root@$(whoami)", "ssh 'h;id'", "ssh a`id`", "ssh -l '-oProxyCommand=x' h", "ssh -J '-oProxyCommand=x' h", "ssh -- -oProxyCommand=x", "ssh", "", "ssh -p 0 h", "ssh -p 99999 h", "ssh h -i /no/such/key", "ssh h -p"]
        check("machine: a line that would run something on this Mac, or that is none, is refused", bad.allSatisfy { refused($0) != nil }, bad.filter { refused($0) == nil }.joined(separator: " / "))
        check("machine: the public half of a key isn't taken for it", refused("ssh h -i ~/.ssh/id_ed25519.pub")?.contains(".pub") == true, "")
        check("machine: the same line comes back for the terminal", a?.command == "ssh -p 40022 -i '\(key)' root@203.0.113.7" && parsed(a?.command ?? "")?.place == a?.place, a?.command ?? "")
        let conf = key + ".conf"
        try? "Host *\n  User x\nHost pharos gpu-*\n\tHostName h\nhost lab !no\n".write(toFile: conf, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: conf) }
        check("machine: the names in your SSH settings, without the patterns", SSHLine.known(conf) == ["pharos", "lab"], "\(SSHLine.known(conf))")
    }

    /// What a rented machine with two cards says, twice.
    static let box = """
    Welcome to Ubuntu | have fun
    h|-|gpu-box|x86_64|64|AMD EPYC 7763 64-Core Processor
    c|-|1000|9000
    m|-|528280000|400000000
    l|-|3.10
    d|-|2000000000|1500000000
    g|-|0, NVIDIA GeForce RTX 4090, 87, 18200, 24564, 71, 402.31, 450.00
    g|-|1, NVIDIA GeForce RTX 4090, 0, 3, 24564, 34, 21.10, 450.00
    .|-
    c|-|1300|9700
    m|-|528280000|396000000
    d|-|2000000000|1500000000
    g|-|0, NVIDIA GeForce RTX 4090, 91, 18200, 24564, 72, 411.00, 450.00
    g|-|1, NVIDIA GeForce RTX 4090, [N/A], [N/A], [N/A], 34, [Not Supported], 450.00
    .|-
    """
    /// A cluster with two parts, one job that runs and one that waits.
    static let cluster = """
    s|-|slurm
    h|-|login1|x86_64|32|Intel
    c|-|100|900
    m|-|264000000|200000000
    d|-|1000000000|400000000
    .|-
    c|-|140|1860
    .|-
    n|-|ga001|gpu*|gpu:gh200:4|gpu:gh200:4(IDX:0-3)|alloc|288/0/0/288|7-00:00:00|960000
    n|-|ga002|gpu*|gpu:gh200:4|gpu:gh200:1(IDX:0)|mix|72/216/0/288|7-00:00:00|960000
    n|-|ga003|gpu*|gpu:gh200:4|gpu:gh200:0|idle|0/288/0/288|7-00:00:00|960000
    n|-|ga004|gpu*|gpu:gh200:4|gpu:gh200:0|drain*|0/0/288/288|7-00:00:00|960000
    n|-|st001|staging|gpu:gh200:4|gpu:gh200:0|idle|0/288/0/288|4:00:00|960000
    n|-|cpu01|cpu|(null)|(null)|idle|0/64/0/64|1-00:00:00
    b|-|ga[001-002]|20:47:55
    b|-|ga001|2:00:00
    w|-|gpu|1200
    w|-|gpu,staging|3
    N|-
    j|-|812|PENDING|0:00|12:00:00|1|gres/gpu:1|(Priority)|2026-12-25T23:03:11|second | run
    j|-|811|RUNNING|3:12:05|1-00:00:00|1|gres/gpu:gh200:1|ga002|2026-12-25T18:00:00|train
    J|-|2026-12-25T21:03:11
    h|811|ga002|aarch64|72|Neoverse-V2
    c|811|10|990
    m|811|500000000|390000000
    g|811|0, NVIDIA GH200 144G HBM3e, 97, 88000, 146831, 52, 610.00, 900.00
    .|811
    c|811|510|1490
    g|811|0, NVIDIA GH200 144G HBM3e, 98, 88000, 146831, 52, 615.00, 900.00
    .|811
    """
    static func reading(_ s: String, _ at: Date = Date()) -> MachineReading {
        var r = MachineReading()
        for l in s.split(separator: "\n") { _ = r.take(String(l).trimmingCharacters(in: .whitespaces), at: at) }
        return r
    }

    private static func readings(_ check: (String, Bool, String) -> Void) {
        let r = reading(box), n = r.own
        check("machine: both cards are read, with what one doesn't tell left open", n?.gpus.count == 2 && n?.gpus[0].use == 91 && n?.gpus[0].memoryTotal == 24564 && n?.gpus[0].watts == 411 && n?.gpus[1].use == nil && n?.gpus[1].watts == nil,
              "\(n?.gpus ?? [])")
        check("machine: how busy the CPU is comes from two looks", n?.cpu == 30 && n?.cores == 64, "\(n?.cpu ?? -1)")
        check("machine: memory in use is what isn't there for programs", n?.memory == 132_280_000 && n?.diskTotal == 2_000_000_000, "\(n?.memory ?? 0)")
        check("machine: a greeting is no reading", r.nodes.count == 1 && !r.slurm, "\(r.nodes.keys)")
        var c = reading(cluster)
        check("machine: a cluster's free GPUs, the usual part first, broken nodes apart", c.clusters.map(\.name) == ["gpu", "staging"] && c.clusters.first?.free == 7 && c.clusters.first?.total == 16 && c.clusters.first?.down == 4,
              "\(c.clusters)")
        check("machine: a cluster says what kind of GPU it has", c.clusters.map(\.card) == ["gh200", "gh200"] && MachineReading.kind("gpu:nvidia_gh200_144g_hbm3e:2(S:0-1)") == "nvidia_gh200_144g_hbm3e" && MachineReading.kind("gpu:4") == "" && MachineReading.kind("gres/gpu:2") == "" && MachineReading.kind("shard:8,gpu:a100:4,gpu:t4:1") == "a100", "\(c.clusters.map(\.card))")
        check("machine: your jobs, the running one first, a name with a bar whole", c.jobs.map(\.id) == ["811", "812"] && c.jobs.last?.name == "second | run" && c.jobs.first?.gpus == 1, "\(c.jobs)")
        check("machine: a running job shows the GPUs of its computer", c.nodes["811"]?.gpus.first?.use == 98 && c.nodes["811"]?.cpu == 50, "\(c.nodes["811"]?.cpu ?? -1)")
        let t0 = Date(timeIntervalSince1970: 1_800_000_000), m = reading(cluster, t0), g = m.clusters.first, hs = g?.hosts ?? []
        check("machine: each computer of a cluster, with what is taken there", hs.map(\.name) == ["ga001", "ga002", "ga003", "ga004"] && hs.map(\.used) == [4, 1, 0, 0] && hs.map(\.down) == [false, false, false, true] && hs.first?.cores == 288 && g?.busy == 5, "\(hs)")
        check("machine: when a computer has a GPU free again, by the first of its jobs", hs.first?.freeBy == t0.addingTimeInterval(7200) && hs[1].freeBy == t0.addingTimeInterval(74_875) && hs[2].freeBy == nil, "\(hs.map(\.freeBy))")
        check("machine: with a GPU free nobody is told to wait for one", g?.nextFree == nil && g?.waiting == 1203 && m.clusters.last?.waiting == 3, "\(String(describing: g?.waiting))")
        let packed = reading(cluster.replacingOccurrences(of: "gpu:gh200:1(IDX:0)|mix", with: "gpu:gh200:4(IDX:0-3)|alloc").replacingOccurrences(of: "gpu:gh200:0|idle|0/288/0/288|7", with: "gpu:gh200:4|alloc|0/288/0/288|7"), t0)
        check("machine: with none free, when the next one is", packed.clusters.first?.free == 0 && packed.clusters.first?.nextFree == t0.addingTimeInterval(7200) && MachineWords.room(packed.clusters.first!).hasPrefix("Next one free by "), "\(String(describing: packed.clusters.first?.nextFree))")
        check("machine: when a waiting job starts, whatever zone the cluster's clock is in", m.jobs.last?.starts == t0.addingTimeInterval(7200) && m.jobs.first?.starts == nil, "\(String(describing: m.jobs.last?.starts))")
        let line = reading("s|-|slurm\nj|-|9|PENDING|0:00|1:00|1|gpu:1|(JobHeldUser)|N/A|held\nj|-|10|PENDING|0:00|1:00|1|gpu:1|(Priority)|2026-12-26T01:00:00|late\nj|-|11|PENDING|0:00|1:00|1|gpu:1|(Priority)|2026-12-25T23:00:00|soon\nJ|-|2026-12-25T21:00:00")
        check("machine: waiting jobs stand as they start, one that is held last", line.jobs.map(\.name) == ["soon", "late", "held"], "\(line.jobs.map(\.name))")
        check("machine: your own GPUs are known among the busy ones", m.mine == ["ga002": 1] && MachineHostCells.states(hs[1], mine: 1) == [.yours, .free, .free, .free] && MachineHostCells.states(hs[3], mine: 0) == [.off, .off, .off, .off] && MachineHostCells.states(hs[0], mine: 9) == Array(repeating: .yours, count: 4), "\(m.mine)")
        check("machine: computers as Slurm lists them", MachineReading.hosts("ga[001-003,007],login1") == ["ga001", "ga002", "ga003", "ga007", "login1"] && MachineReading.hosts("CLUSTER-NODE-[09-10]") == ["CLUSTER-NODE-09", "CLUSTER-NODE-10"] && MachineReading.hosts("") == [] && MachineReading.hosts("a[1-999999]").count == 1 && MachineReading.hosts("a[").count == 1,
              "\(MachineReading.hosts("ga[001-003,007],login1"))")
        check("machine: a second round doesn't count twice", { var x = m; for l in cluster.split(separator: "\n") { _ = x.take(String(l), at: t0) }; return x.clusters == m.clusters }(), "")
        _ = c.take("J|-")
        check("machine: a job that is over is gone, its GPUs too", c.jobs.isEmpty && c.nodes.keys.sorted() == ["-"], "\(c.nodes.keys)")
        var odd = MachineReading()
        let junk = ["g|-|", "c|-|x|y", "|||", "h|-", "g|-|a,b,c,d,e,f,g,h", "m|-|0|0", "n|-|a|b", String(repeating: "g|-|", count: 900), "\u{0}|\u{0}", "c|-|nan|inf"].map { odd.take($0) }
        check("machine: broken lines change nothing", !junk.contains(true) && odd.own?.gpus.isEmpty != false, "\(junk)")
        for i in 0..<500 { _ = odd.take("h|\(i)|n|x|1") }
        check("machine: a machine that talks without end doesn't fill the memory", odd.nodes.count <= 42, "\(odd.nodes.count)")
        check("machine: GPUs counted as Slurm writes them", MachineReading.gpus("gpu:nvidia_gh200_144g_hbm3e:2(S:0-1)") == 2 && MachineReading.gpus("gpu:a100:4,gpu:t4:1") == 5 && MachineReading.gpus("(null)") == 0 && MachineReading.gpus("gpu:gh200:4(IDX:0,2-3)") == 4, "")

        // The script goes to a stranger's shell: sh has to understand it, and nothing in it may write.
        let p = Process(), i = Pipe(), e = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-n"]; (p.standardInput, p.standardError) = (i, e)
        try? p.run(); try? i.fileHandleForWriting.write(contentsOf: Data((MachineProbe.script() + "\n" + MachineProbe.look).utf8)); try? i.fileHandleForWriting.close(); p.waitUntilExit()
        let wrong = String(decoding: e.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        check("machine: what runs there is good shell", p.terminationStatus == 0 && wrong.isEmpty, wrong)
        check("machine: and only reads", !MachineProbe.script().contains(where: { _ in false }) && MachineProbe.script().range(of: #"(?<![<&0-9])>(?!&|\s*/dev/null|/dev/null)|\b(rm|mv|cp|tee|mkdir|touch|scancel|sbatch|sudo)\b"#, options: .regularExpression) == nil,
              MachineProbe.script().range(of: #"(?<![<&0-9])>(?!&|\s*/dev/null|/dev/null)|\b(rm|mv|cp|tee|mkdir|touch|scancel|sbatch|sudo)\b"#, options: .regularExpression).map { String(MachineProbe.script()[$0]) } ?? "")
    }

    private static func words(_ check: (String, Bool, String) -> Void) {
        let r = reading(box), c = reading(cluster)
        check("machine: sizes in one unit where both have it", MachineWords.of(132_280_000, 528_280_000) == "126 of 504 GB" && MachineWords.of(500_000, 2_147_483_648) == "0.5 GB of 2.0 TB" && MachineWords.of(18200 * 1024, 24564 * 1024) == "18 of 24 GB",
              MachineWords.of(132_280_000, 528_280_000) + ", " + MachineWords.of(500_000, 2_147_483_648) + ", " + MachineWords.of(18200 * 1024, 24564 * 1024))
        let first = reading(String(box.prefix(upTo: box.range(of: ".|-")!.upperBound)))
        check("machine: what is there and what is free", MachineWords.summary(first) == "2 × RTX 4090 · 1 free" && MachineWords.summary(c) == "7 of 16 GPUs free · 2 jobs of yours", MachineWords.summary(first) + " / " + MachineWords.summary(c))
        check("machine: a card that doesn't tell isn't called free", !MachineWords.idle(r.own!.gpus[1]), "")
        check("machine: Slurm's times are read", MachineWords.seconds("1-03:12:05") == 97_925 && MachineWords.seconds("12:05") == 725 && MachineWords.seconds("UNLIMITED") == nil && MachineWords.seconds("2-12") == 216_000 && MachineWords.seconds("") == nil, "")
        let gpu = c.clusters[0], stage = c.clusters[1]
        check("machine: a part of a cluster in words", MachineWords.counts(gpu) == "5 busy · 7 free · 4 out of service" && MachineWords.counts(stage) == "0 busy · 4 free" && MachineWords.room(gpu) == "1,203 jobs wait · jobs up to 7d" && MachineWords.room(stage, short: true) == "3 jobs wait · for short jobs, up to 4h" && MachineWords.computers(gpu) == "4 computers, each with 4 GPUs, 960 GB RAM and 288 cores" && MachineWords.computers(stage) == "1 computer with 4 GPUs, 960 GB RAM and 288 cores", MachineWords.room(gpu) + " / " + MachineWords.computers(stage))
        check("machine: the part for short jobs is known by the others", MachineWords.short(stage, in: c.clusters) && !MachineWords.short(gpu, in: c.clusters) && !MachineWords.short(stage, in: [stage]), "")
        let gb = ["nvidia_gh200_144g_hbm3e": 144, "NVIDIA H100 80GB HBM3": 80, "a100-sxm4-80gb": 80, "gh200": nil, "a100": nil, "rtx_4090": nil, "": nil] as [String: Int?]
        check("machine: the memory of a GPU, where its name tells it, and nothing made up", gb.allSatisfy { MachineCluster(card: $0.key).cardGB == $0.value }, gb.keys.map { "\($0): \(MachineCluster(card: $0).cardGB ?? -1)" }.joined(separator: ", "))
        var mixed = gpu; mixed.hosts[0].memory = 500_000; mixed.hosts[1].cores = 64
        check("machine: what isn't the same in all computers isn't told of all", MachineWords.computers(mixed) == "4 computers, each with 4 GPUs" && MachineWords.computers(MachineCluster(hosts: [MachineHost(name: "a")])) == "1 computer with 0 GPUs", MachineWords.computers(mixed))
        check("machine: one computer under the pointer", MachineWords.host(gpu.hosts[1], mine: 1) == "ga002: 1 of 4 GPUs busy, 1 of them yours, 72 of 288 CPU cores taken" && MachineWords.host(gpu.hosts[3], mine: 0) == "ga004: out of service" && MachineWords.host(gpu.hosts[0], mine: 0).contains("one is free by"), MachineWords.host(gpu.hosts[1], mine: 1))
        check("machine: a GH200 is one GPU, with a processor beside it", MachineWords.board(GPUCard("nvidia_gh200_144g_hbm3e")) == "One GPU and a processor on one board" && MachineWords.board(GPUCard("H100")) == nil, "")
        check("machine: why a job waits, in words", c.jobs.map(MachineWords.job) == ["running for 3h 12m of 1d, on ga002", "pending, waits for its turn, starts about " + MachineWords.when(c.jobs.last!.starts ?? .distantPast)], "\(c.jobs.map(MachineWords.job))")
        var m = Machine(); (m.name, m.host, m.user) = ("Pharos", "login1.example.org", "me")
        let t = MachineTools.report(m, c)
        check("machine: a chat gets the numbers, the line for its own shell and the cluster's manners", ["98% busy", "7 of 16 GPUs free, 4 out of service", "ssh me@login1.example.org", "--overlap", "only light commands"].allSatisfy(t.contains), t)
        check("machine: why it didn't work, for people", MachineProbe.why("root@h: Permission denied (publickey).", 255).contains("didn't take your key") && MachineProbe.why("** greeting\nssh: Could not resolve hostname x: nodename", 255).contains("no machine")
              && MachineProbe.why("ssh: connect to host h port 22: Operation timed out", 255).contains("Is it running?") && MachineProbe.why("@ REMOTE HOST IDENTIFICATION HAS CHANGED! @\nHost key verification failed.", 255).contains("another identity"), "")
        let l = [m, { var x = Machine(); (x.name, x.host) = ("Pod 4090", "203.0.113.7"); return x }()]
        check("machine: a chat finds one by its name or words of it", MachineTools.find("pharos", l).map(\.name) == ["Pharos"] && MachineTools.find("4090", l).map(\.name) == ["Pod 4090"] && MachineTools.find("203.0.113.7", l).count == 1 && MachineTools.find("zzz", l).isEmpty, "")
        check("machine: the tools that only look say so", MachineTools.tools.filter { ($0["annotations"] as? JSON)?["readOnlyHint"] as? Bool == true }.compactMap { $0["name"] as? String } == ["list_machines", "machine_status"], "")
        let all = CoworkerMCP.tools.compactMap { $0["name"] as? String }
        check("machine: every chat has them", MachineTools.names.allSatisfy(all.contains) && Set(all).count == all.count, "")
    }

    private static func store(_ check: (String, Bool, String) -> Void) {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("machines-\(UUID().uuidString.prefix(6)).json")
        defer { try? FileManager.default.removeItem(at: f) }
        let s = MachineStore(file: f)
        var m = Machine(); (m.host, m.user, m.port) = ("203.0.113.7", "root", 40022)
        let kept = s.add(m)
        var again = Machine(); (again.host, again.user, again.port, again.name) = ("203.0.113.7", "root", 40022, "Pod")
        s.add(again)
        check("machine: the same place twice is one, with its new name", kept.name == "203.0.113.7" && s.links.count == 1 && s.links[0].machine.name == "Pod" && s.links[0].id == kept.id, "\(s.links.map(\.machine.name))")
        let mode = (try? FileManager.default.attributesOfItem(atPath: f.path))?[.posixPermissions] as? Int
        check("machine: the list is kept, for you alone", MachineStore.read(f).map { [$0.id.uuidString, $0.name, $0.place] } == [[kept.id.uuidString, "Pod", kept.place]] && mode == 0o600, "\(mode ?? 0) \(MachineStore.read(f))")
        var bad = Machine(); bad.host = "-oProxyCommand=x"
        try? JSONEncoder.iso.encode([bad, kept]).write(to: f)
        check("machine: a list somebody wrote into is looked at again", MachineStore.read(f).map(\.host) == ["203.0.113.7"], "\(MachineStore.read(f).map(\.host))")
        s.remove(kept.id)
        check("machine: and it can go", s.links.isEmpty && MachineStore.read(f).isEmpty, "")

        // The graphs.
        let link = MachineLink(m), t0 = Date(timeIntervalSince1970: 1_800_000_000)
        for k in 0..<400 {
            let at = t0.addingTimeInterval(Double(k) * 3)
            var r = reading(box, at); r.nodes["-"]?.at = at
            link.show(r, at: at)
        }
        let d = link.past["-/gpu0"] ?? []
        check("machine: ten minutes are kept, not more", d.count >= 199 && d.count <= 202 && link.past["-/gpu1"] == nil && link.phase == .live, "\(d.count)")
        check("machine: the pointer finds the reading under it", MachineGraph.nearest(d, 0, 200)?.at == d.first?.at && MachineGraph.nearest(d, 200, 200)?.at == d.last?.at && MachineGraph.nearest([], 5, 200) == nil, "")
        let holes = [0.0, 3, 6, 100, 103].map { MachineLink.Dot(at: t0.addingTimeInterval($0), v: 1) }
        check("machine: no line is drawn over a time without readings", MachineGraph.runs(holes).map(\.count) == [3, 2], "")
        check("machine: the first readings don't stretch over the whole graph", MachineGraph.span(Array(holes.prefix(2))).map { $0.to.timeIntervalSince($0.from) } == 60, "")
    }
}

// MARK: - From a shell

/// The machines without the window:
///     --machines connect "<ssh …>" [name] | status [name] | watch <name> <seconds> | list
@MainActor
enum MachineCheck {
    static let flag = "--machines"

    static func serve() -> Never {
        let all = CommandLine.arguments, args = Array(all[(all.firstIndex(of: flag)! + 1)...])
        setvbuf(stdout, nil, _IOLBF, 0)
        switch args.first {
        case "connect":
            guard Lifecycle.ownsData || ProcessInfo.processInfo.environment["COWORKER_MACHINES_ANYWAY"] == "1" else { print("Quit \(AppInfo.name) first, or use its window."); exit(2) }
            let (t, bad) = MachineTools.call("connect_machine", ["ssh": args.dropFirst().first ?? "", "name": args.dropFirst(2).first ?? ""]) { m in MachineStore.shared.add(m); return nil }
            print(t); exit(bad ? 1 : 0)
        case "watch":
            guard let m = MachineTools.find(args.dropFirst().first ?? "", MachineStore.read()).first else { print("no such machine"); exit(2) }
            let link = MachineLink(m), end = Date().addingTimeInterval(args.dropFirst(2).first.flatMap(Double.init) ?? 15)
            var seen = Date.distantPast, looks = 0
            link.start()
            while Date() < end {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.1))
                if case .failed(let why) = link.phase { print("failed: \(why)"); exit(1) }
                if let at = link.now.nodes.values.map(\.at).max(), at > seen {
                    seen = at; looks += 1
                    let l = link.now.nodes.sorted { $0.key < $1.key }.map { k, n in "\(k == MachineReading.own ? "" : "job \(k) ")\(n.gpus.map { "GPU \($0.index) \(MachineWords.percent($0.use))" }.joined(separator: " ")) CPU \(MachineWords.percent(n.cpu))" }
                    print(Dates.clock(at) + "  " + MachineWords.summary(link.now) + "  |  " + l.joined(separator: "  |  "))
                }
            }
            link.stop()
            print("\(looks) looks, " + link.past.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.count)" }.joined(separator: ", "))
            exit(looks > 1 ? 0 : 1)
        case "status", "list":
            let (t, bad) = MachineTools.call(args[0] == "list" ? "list_machines" : "machine_status", ["name": args.dropFirst().first ?? ""]) { _ in nil }
            print(t); exit(bad ? 1 : 0)
        default: print("--machines connect \"<ssh …>\" [name] | status [name] | watch <name> <seconds> | list"); exit(2)
        }
    }
}

// MARK: - Pictures

/// The pages of `--look-shots DIR machines`: the panel's tab and the window, with made-up machines.

// MARK: - The drawings (GPUArt.swift)

extension MachineTests {
    /// What nvidia-smi and Slurm call them, and the drawing each gets.
    static let named: [(String, GPUCard.Shape, String)] = [
        ("NVIDIA H100 80GB HBM3", .h100, "H100"), ("NVIDIA H100 PCIe", .h100pcie, "H100"), ("NVIDIA H100 NVL", .h100pcie, "H100"), ("nvidia_h100_80gb_hbm3", .h100, "H100"),
        ("NVIDIA H200", .h200, "H200"), ("NVIDIA H200 NVL", .h200nvl, "H200"), ("NVIDIA GH200 480GB", .gh200, "GH200"), ("nvidia_gh200_144g_hbm3e", .gh200, "GH200"),
        ("NVIDIA B200", .b200, "B200"), ("NVIDIA B300", .b200, "B300"), ("NVIDIA GB200", .gb200, "GB200"), ("NVIDIA A100-SXM4-80GB", .a100, "A100"), ("NVIDIA A100 80GB PCIe", .a100pcie, "A100"),
        ("NVIDIA A100-PCIE-40GB", .a100pcie, "A100"), ("Tesla V100-SXM2-16GB", .v100, "V100"), ("NVIDIA L40S", .l40s, "L40S"), ("NVIDIA A40", .l40s, "A40"), ("NVIDIA A10G", .a10, "A10G"), ("NVIDIA A10", .a10, "A10"),
        ("NVIDIA L4", .l4, "L4"), ("Tesla T4", .t4, "T4"), ("NVIDIA GeForce RTX 5090", .rtx5090, "RTX 5090"), ("NVIDIA GeForce RTX 4090", .rtx4090, "RTX 4090"), ("rtx4090", .rtx4090, "RTX 4090"),
        ("NVIDIA GeForce RTX 4080 SUPER", .rtx4090, "RTX 4080"), ("NVIDIA GeForce RTX 3090 Ti", .rtx3090, "RTX 3090"), ("NVIDIA GeForce RTX 3050 Ti Laptop GPU", .geforce, "RTX 3050"), ("NVIDIA GeForce GTX 1080 Ti", .geforce, "GTX 1080"),
        ("NVIDIA GeForce GTX 1660", .geforce, "GTX 1660"), ("NVIDIA RTX PRO 6000 Blackwell Workstation Edition", .pro6000, "PRO 6000"), ("NVIDIA RTX 6000 Ada Generation", .ada6000, "RTX 6000"), ("NVIDIA RTX A6000", .a6000, "A6000"),
        ("Quadro RTX 8000", .a6000, "RTX 8000"), ("AMD Instinct MI300X", .mi300, "MI300X"), ("Tesla K80", .plain, "K80"), ("NVIDIA Something 16GB", .plain, "GPU"), ("", .plain, "GPU"),
    ]

    /// The card as it is drawn, in points of colour.
    private static func drawn(_ c: GPUCard, _ size: CGSize, dark: Bool = false, use: Double? = nil, memory: Double? = nil) -> [UInt8] {
        let r = ImageRenderer(content: GPUArt(card: c, use: use, memory: memory).frame(width: size.width, height: size.height).environment(\.colorScheme, dark ? .dark : .light))
        guard let i = r.cgImage, let x = CGContext(data: nil, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: i.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        x.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
        return x.data.map { Array(UnsafeRawBufferPointer(start: $0, count: i.width * i.height * 4)) } ?? []
    }

    private static func apart(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var n = 0
        for i in stride(from: 0, to: a.count, by: 4) where abs(Int(a[i]) - Int(b[i])) + abs(Int(a[i + 1]) - Int(b[i + 1])) + abs(Int(a[i + 2]) - Int(b[i + 2])) + abs(Int(a[i + 3]) - Int(b[i + 3])) > 60 { n += 1 }
        return Double(n) / Double(a.count / 4)
    }

    static func cards(_ check: (String, Bool, String) -> Void) {
        let wrong = named.filter { let c = GPUCard($0.0); return c.shape != $0.1 || c.label != $0.2 }
        check("gpu: each name gets its own drawing", wrong.isEmpty, wrong.map { "\($0.0): \(GPUCard($0.0))" }.joined(separator: " / "))
        let size = CGSize(width: 96, height: 66), all = GPUCard.Shape.allCases
        let as_ = { (s: GPUCard.Shape) in GPUCard(s, named.first { $0.1 == s }?.2 ?? "GPU") }
        let pictures = all.map { drawn(as_($0), size) }
        // Something is there, and it stays inside its place: nothing on the outermost points but, at most, a trace of the shadow.
        let bad = zip(all, pictures).filter { _, p in
            guard p.count == 96 * 66 * 4 else { return true }
            let on = stride(from: 3, to: p.count, by: 4).filter { p[$0] > 200 }.count
            let edge = (0..<96).contains { p[$0 * 4 + 3] > 90 || p[(65 * 96 + $0) * 4 + 3] > 90 } || (0..<66).contains { p[$0 * 96 * 4 + 3] > 90 || p[($0 * 96 + 95) * 4 + 3] > 90 }
            return on < 1200 || edge
        }
        check("gpu: every drawing is there and whole", bad.isEmpty, bad.map { "\($0.0)" }.joined(separator: ", "))
        var close: [String] = []
        for i in all.indices { for j in all.indices where j > i { let d = apart(pictures[i], pictures[j]); if d < 0.05 { close.append("\(all[i]) and \(all[j]) \(d)") } } }
        check("gpu: no two of them look the same, small as they are", close.isEmpty, close.joined(separator: ", "))
        let same = all.filter { apart(drawn(as_($0), size, use: 0, memory: 0), drawn(as_($0), size, use: 100, memory: 1)) < 0.003 }
        check("gpu: at work it lights up", same.isEmpty, same.map(\.rawValue).joined(separator: ", "))
        check("gpu: a reading that makes no sense is drawn all the same", !drawn(GPUCard("H100"), size, use: 250, memory: 7).isEmpty && !drawn(GPUCard("H100"), size, use: -3, memory: -1).isEmpty && drawn(GPUCard("H100"), CGSize(width: 2, height: 2)).count == 16, "")
        let t = Date()
        for _ in 0..<5 { for s in all { _ = drawn(as_(s), size, use: 50, memory: 0.5) } }
        let each = Date().timeIntervalSince(t) * 1000 / Double(5 * all.count)
        check("gpu: a drawing takes no time worth a word", each < 25, String(format: "%.1f ms each", each))
        print(String(format: "      gpu drawings: %.1f ms each", each))
    }
}

/// Every drawing beside its name, for the pictures.
struct GPUArtSheet: View {
    var live = false
    var body: some View {
        let l = MachineTests.named.reduce(into: [(String, GPUCard)]()) { o, n in if !o.contains(where: { $0.1.shape == n.1 }) { o.append((n.0.replacingOccurrences(of: "NVIDIA ", with: "").replacingOccurrences(of: "GeForce ", with: ""), GPUCard(n.0))) } }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 14) {
            ForEach(Array(l.enumerated()), id: \.offset) { i, c in
                VStack(spacing: 4) {
                    GPUArt(card: c.1, use: live ? [96, 40, 0, 70][i % 4] : nil, memory: live ? [0.9, 0.45, 0, 0.7][i % 4] : nil).frame(height: 124)
                    Text(c.0.isEmpty ? "Any other" : c.0).font(.system(size: 12)).foregroundStyle(Theme.text1).lineLimit(1)
                }
            }
        }
        .padding(22).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(Theme.canvas)
    }
}

@MainActor
enum MachineShots {
    private static var own: NSWindow?

    private static func machine(_ name: String, _ host: String) -> Machine { var m = Machine(); (m.name, m.host, m.user) = (name, host, "root"); return m }

    private static func dots(_ base: Double, _ swing: Double, _ seconds: Double = 600, hole: Bool = false) -> [MachineLink.Dot] {
        let now = Date()
        return stride(from: 0, through: seconds, by: 3).compactMap { k in
            if hole, k > 250, k < 330 { return nil }
            let v = base + swing * (sin(k / 37) * 0.6 + sin(k / 11) * 0.3 + sin(k / 3.1) * 0.1)
            return MachineLink.Dot(at: now.addingTimeInterval(k - seconds), v: min(100, max(0, v)))
        }
    }

    static func link(_ name: String, _ host: String, _ script: String, _ past: [String: [MachineLink.Dot]] = [:], _ p: MachineLink.Phase = .live) -> MachineLink {
        let l = MachineLink(machine(name, host))
        l.pretend(p, script.isEmpty ? MachineReading() : MachineTests.reading(script), past: past)
        return l
    }

    /// Like Pharos on a busy evening: 20 computers of two, one of them out, all taken, and one small part for short tries.
    private static func fullCluster(_ runs: Bool) -> String {
        var l = ["s|-|slurm", "h|-|login1|aarch64|144|Neoverse-V2", "c|-|100|900", "m|-|1200000000|1060000000", "d|-|26214400|11534336", ".|-", "c|-|900|1100", ".|-"]
        let kind = "gpu:nvidia_gh200_144g_hbm3e:"
        for k in 1...20 {
            let name = k < 10 ? "NODE-0\(k)" : "NODE-\(k)", out = k == 18
            l.append("n|-|\(name)|gh200*|\(kind)2(S:0-1)|\(kind)\(out ? 0 : 2)|\(out ? "down*" : "alloc")|\(out ? "0/0/144/144" : "144/0/0/144")|7-00:00:00|960000")
            if !out { l.append("b|-|\(name)|\(k + 1):40:00") }
        }
        l += ["n|-|LOGIN-01|pharos-staging|\(kind)2|\(kind)0|idle|0/144/0/144|4:00:00|960000", "w|-|gh200|2399", "N|-"]
        l += ["j|-|501|PENDING|0:00|28:00|1|gres/gpu:2|(Resources)|2026-12-25T23:03:11|face-a", "j|-|502|PENDING|0:00|1:00:00|1|gres/gpu:2|(Priority)|2026-12-28T04:27:18|voice-b",
              "j|-|499|PENDING|0:00|1:00:00|1|gres/gpu:2|(JobHeldUser)|N/A|old-run"]
        if runs { l.append("j|-|490|RUNNING|2:10:00|5:00:00|1|gres/gpu:2|NODE-04|2026-12-25T19:00:00|body-c") }
        l.append("J|-|2026-12-25T21:23:12")
        if runs {
            let g = ["g|490|0, NVIDIA GH200 144G HBM3e, 97, 88000, 146831, 52, 610.00, 900.00", "g|490|1, NVIDIA GH200 144G HBM3e, 91, 61000, 146831, 49, 560.00, 900.00", ".|490"]
            l += ["h|490|NODE-04|aarch64|144|Neoverse-V2", "c|490|10|990", "m|490|1000000000|700000000"] + g + ["c|490|510|1490"] + g
        }
        return l.joined(separator: "\n")
    }

    static func pages() -> [LookShots.Page] {
        typealias Page = LookShots.Page
        let first = String(MachineTests.box.prefix(upTo: MachineTests.box.range(of: ".|-")!.upperBound))
        let pod = { link("Harbor pod", "203.0.113.7", first + "\nc|-|1300|9700\ng|-|0, NVIDIA GeForce RTX 4090, 87, 18200, 24564, 71, 402.31, 450.00\ng|-|1, NVIDIA GeForce RTX 4090, 0, 3, 24564, 34, 21.10, 450.00\n.|-",
                         ["-/gpu0": dots(84, 14, hole: true), "-/gpu1": dots(0, 0), "-/cpu": dots(28, 16)]) }
        let lab = { link("Pharos", "login1.example.org", MachineTests.cluster, ["811/gpu0": dots(96, 5, 200), "-/cpu": dots(6, 4)]) }
        let full = { (runs: Bool) -> MachineLink in
            link("Pharos", "login1.example.org", fullCluster(runs), runs ? ["490/gpu0": dots(96, 5), "490/gpu1": dots(88, 9)] : [:])
        }
        let eight = { () -> MachineLink in
            let g = (0..<8).map { "g|-|\($0), NVIDIA H100 80GB HBM3, \([98, 97, 99, 96, 0, 0, 41, 12][$0]), \([71200, 71200, 71200, 70900, 4, 4, 22100, 9000][$0]), 81559, \(38 + $0 * 4), \(120 + $0 * 60).0, 700.00" }.joined(separator: "\n")
            return link("Training server", "198.51.100.20", first.replacingOccurrences(of: "g|-|0, NVIDIA GeForce RTX 4090, 87, 18200, 24564, 71, 402.31, 450.00\ng|-|1, NVIDIA GeForce RTX 4090, 0, 3, 24564, 34, 21.10, 450.00", with: g).replacingOccurrences(of: "1500000000", with: "1950000000") + "\nc|-|1800|9400\n" + g + "\n.|-",
                        Dictionary(uniqueKeysWithValues: (0..<8).map { ("-/gpu\($0)", dots([97, 96, 98, 95, 0, 0, 45, 14][$0], [3, 4, 2, 5, 0, 0, 30, 12][$0])) } + [("-/cpu", dots(52, 10))]))
        }
        let down = { link("Old pod", "203.0.113.90", first, ["-/gpu0": dots(70, 20, 240), "-/gpu1": dots(3, 3, 240)], .failed("It doesn't answer. Is it running?")) }
        let coming = { link("New pod", "203.0.113.91", "", [:], .connecting) }
        func panel(_ name: String, _ l: @escaping () -> [MachineLink], wide: Double = 420) -> Page {
            Page(name: name, wait: 1.0) {
                own?.close(); own = nil
                let m = AppModel.shared
                MachineStore.shared.pretend(l())
                m.railPage = .chats; m.projectFocus = nil; m.selection = .session(LookDemo.calendar.id)
                UserDefaults.standard.set(wide, forKey: "dockWidth")
                m.openDock(.machines)
            }
        }
        func window(_ name: String, _ size: NSSize, _ make: @escaping () -> AnyView, _ then: @escaping () -> Void) -> Page {
            Page(name: name, wait: 1.0, window: { own }) {
                then(); own?.close()
                let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: 80, y: 80), size: size), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
                w.isReleasedWhenClosed = false; w.title = "Machines"
                w.contentView = NSHostingView(rootView: make())
                w.orderFront(nil)
                own = w
            }
        }
        let list = { AnyView(MachinesPanel(window: true).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.canvas)) }
        let all: [Page] = [
            panel("panel") { [pod()] },
            panel("panel-cluster") { [lab()] },
            panel("panel-full") { [full(false)] },
            panel("panel-full-yours") { [full(true)] },
            window("window-full", NSSize(width: 380, height: 760), list) { MachineStore.shared.pretend([full(false)]) },
            panel("panel-empty") { [] },
            window("window", NSSize(width: 720, height: 860), list) { MachineStore.shared.pretend([pod(), lab()]) },
            window("window-eight", NSSize(width: 860, height: 820), list) { MachineStore.shared.pretend([eight()]) },
            window("window-trouble", NSSize(width: 560, height: 680), list) { MachineStore.shared.pretend([down(), coming()]) },
            window("window-narrow", NSSize(width: 380, height: 780), list) { MachineStore.shared.pretend([pod()]) },
            window("cards", NSSize(width: 1000, height: 860), { AnyView(GPUArtSheet()) }) {},
            window("cards-live", NSSize(width: 1000, height: 860), { AnyView(GPUArtSheet(live: true)) }) {},
            window("form", NSSize(width: 460, height: 300), { AnyView(MachineSheet(line: "ssh root@203.0.113.7 -p 40022")) }) {},
        ]
        let only = (ProcessInfo.processInfo.environment["MACHINE_ONLY"] ?? "").split(separator: ",").map(String.init)
        return only.isEmpty ? all : all.filter { p in only.contains { p.name.hasPrefix($0) } }
    }
}
