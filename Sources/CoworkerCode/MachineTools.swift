import Foundation

// The machines (Machines.swift) for the agent of a chat: list_machines, connect_machine and machine_status. They run in the app's own
// tool server, a program beside the app (CoworkerMCP): it reads machines.json, looks at a machine by itself with ssh, and asks the
// app to keep a new one. None of them runs a command of the agent's there. For that it has its own shell, with the line these tools
// give it, so what you allow it and what it asks you about stays the same.

@MainActor
enum MachineTools {
    static let names = ["list_machines", "connect_machine", "machine_status"]

    static let tools: [JSON] = [
        [
            "name": "list_machines",
            "description": "List the machines with GPUs that are connected in the app over SSH (rented ones, a box at home, a Slurm cluster), each with its name and its exact ssh command. Use it when the user speaks of their GPUs, a server, a pod or a cluster, before asking them for an address.",
            "inputSchema": ["type": "object", "properties": [String: Any]()] as JSON,
            "annotations": ["readOnlyHint": true, "destructiveHint": false, "openWorldHint": false],
        ],
        [
            "name": "connect_machine",
            "description": "Connect a machine over SSH, so the app shows its GPUs, CPU, memory and disk live (side panel › Machines) and machine_status can check on it. Use it when the user asks to connect a GPU, a server or a cluster and gives its SSH command, or a name from ~/.ssh/config. It uses the SSH keys on this Mac; never ask for or pass a password. It tries the connection first and answers with what it found there.",
            "inputSchema": ["type": "object", "properties": [
                "ssh": ["type": "string", "description": "The SSH command as the provider shows it, e.g. ssh root@203.0.113.7 -p 40022 -i ~/.ssh/id_ed25519"],
                "name": ["type": "string", "description": "What to call it, e.g. Pharos. Default: its address"],
            ] as JSON, "required": ["ssh"]] as JSON,
            "annotations": ["readOnlyHint": false, "destructiveHint": false, "openWorldHint": true],
        ],
        [
            "name": "machine_status",
            "description": "Look at a connected machine now: how busy each GPU is, its memory, heat and power, the CPU, memory and disk; on a Slurm cluster also the free GPUs and the user's jobs with their times, and the GPUs of those that run. Use it to answer how a training or a job is doing, whether a GPU is free, or how much is left. It takes a few seconds and changes nothing.",
            "inputSchema": ["type": "object", "properties": ["name": ["type": "string", "description": "A machine's name from list_machines. Leave it out for all of them"]] as JSON] as JSON,
            "annotations": ["readOnlyHint": true, "destructiveHint": false, "openWorldHint": true],
        ],
    ]

    /// `keep` hands a new machine to the app and says whether it took it.
    static func call(_ tool: String, _ a: JSON, keep: (Machine) -> String?) -> (String, Bool) {
        let all = MachineStore.read()
        switch tool {
        case "list_machines":
            guard !all.isEmpty else { return (none, false) }
            return (all.map { "- \($0.name): \($0.command)" }.joined(separator: "\n"), false)
        case "connect_machine":
            do {
                var m = try SSHLine.parse(a.s("ssh") ?? "")
                m.name = (a.s("name") ?? "").trimmed.clipped(60)
                // The same place once more keeps its name, unless it is given a new one.
                let was = all.first { $0.place == m.place }
                if m.name.isEmpty { m.name = was?.name ?? m.host }
                if let was, m.key == nil { m.key = was.key; m.jump = m.jump ?? was.jump }
                switch MachineProbe.once(m, first: true) {
                case .failure(let e): return ("Not connected. \(e.localizedDescription) The command was: \(m.command)", true)
                case .success(let r):
                    if let why = keep(m) { return ("The machine answers, but the app didn't keep it: \(why)\n\n" + report(m, r), true) }
                    return ("Connected. The user sees it live in the side panel under Machines, or in Window › Machines.\n\n" + report(m, r), false)
                }
            } catch { return (error.localizedDescription, true) }
        case "machine_status":
            guard !all.isEmpty else { return (none, true) }
            let said = (a.s("name") ?? "").trimmed, some = said.isEmpty ? all : find(said, all)
            guard !some.isEmpty else { return ("No machine is called \"\(said.clipped(60))\". There are: " + all.map(\.name).joined(separator: ", ") + ".", true) }
            // All at once: one that doesn't answer doesn't hold up the others.
            let got = MachineAnswers(some.count)
            DispatchQueue.concurrentPerform(iterations: min(some.count, 12)) { i in got.set(i, MachineProbe.once(some[i], seconds: 30)) }
            let parts = zip(some, got.all).map { m, r -> String in
                switch r {
                case .success(let r): return report(m, r)
                case .failure(let e): return "\(m.name): no answer. \(e.localizedDescription) The command is: \(m.command)"
                case nil: return "\(m.name): not looked at. Ask for it by its name."
                }
            }
            return (parts.joined(separator: "\n\n"), got.all.allSatisfy { if case .success = $0 { return false }; return true })
        default: return ("Unknown tool \(tool).", true)
        }
    }

    private static let none = "No machine is connected yet. When the user gives an SSH command (ssh user@address -p port), connect it with connect_machine."

    /// Its name, or words of it.
    static func find(_ said: String, _ all: [Machine]) -> [Machine] {
        let s = said.lowercased()
        let exact = all.filter { $0.name.lowercased() == s || $0.host.lowercased() == s || $0.at.lowercased() == s }
        return exact.isEmpty ? all.filter { ($0.name + " " + $0.at).lowercased().contains(s) } : exact
    }

    /// What one look found, in lines.
    static func report(_ m: Machine, _ r: MachineReading, now: Date = Date()) -> String {
        var out = ["\(m.name), \(MachineWords.summary(r)), at \(Dates.clock(now))"]
        func gpu(_ g: MachineGPU) -> String {
            var p = [g.use.map { "\(MachineWords.percent($0)) busy" } ?? "use not told"]
            if let a = g.memory, let b = g.memoryTotal { p.append("memory \(MachineWords.of(a * 1024, b * 1024))") }
            if let h = g.heat { p.append("\(Int(h.rounded())) °C") }
            if let w = g.watts { p.append("\(Int(w.rounded()))" + (g.wattsMost.map { " of \(Int($0.rounded()))" } ?? "") + " W") }
            return "GPU \(g.index) (\(g.short)): " + p.joined(separator: ", ") + (MachineWords.idle(g) ? ", free" : "")
        }
        func rest(_ n: MachineNode) -> String {
            MachineWords.rest(n, disk: true)
        }
        if r.slurm {
            for c in r.clusters { out.append("- Partition \(c.name)\(c.usual ? " (the usual one)" : ""): \(c.free) of \(c.total) GPUs free" + (c.down > 0 ? ", \(c.down) out of service" : "") + ", \(c.busy) busy. \(MachineWords.computers(c))" + (c.cardGB.map { ", \($0) GB of memory on each GPU" } ?? "") + (MachineWords.room(c).isEmpty ? "" : ". " + MachineWords.room(c, short: MachineWords.short(c, in: r.clusters)))) }
            for j in r.jobs {
                out.append("- Job \(j.id) “\(j.name)”: \(MachineWords.job(j))" + (j.gpus > 0 ? ", \(j.gpus * max(1, j.nodes)) GPU\(j.gpus * max(1, j.nodes) == 1 ? "" : "s")" : ""))
                if let n = r.nodes[j.id] { out += n.gpus.map { "  " + gpu($0) } + ["  " + rest(n)] }
                else if j.running { out.append("  Its GPUs didn't answer in time.") }
            }
            if let n = r.own { out.append("- Where you log in: " + rest(n)) }
            out.append("To run something yourself use your shell: \(m.command) '…'. That is the login node, which everybody shares: only light commands there (squeue, tail, ls), and work with sbatch or srun. To look into a running job: srun --jobid=ID --overlap.")
        } else {
            if let n = r.own { out += n.gpus.map { "- " + gpu($0) } + ["- " + rest(n)] }
            out.append("To run something yourself use your shell: \(m.command) '…'")
        }
        return out.joined(separator: "\n")
    }
}

private final class MachineAnswers: @unchecked Sendable {
    private let lock = NSLock()
    private var got: [Result<MachineReading, SSHLine.Bad>?]
    init(_ n: Int) { got = Array(repeating: nil, count: n) }
    func set(_ i: Int, _ r: Result<MachineReading, SSHLine.Bad>) { lock.lock(); got[i] = r; lock.unlock() }
    var all: [Result<MachineReading, SSHLine.Bad>?] { lock.lock(); defer { lock.unlock() }; return got }
}
