import SwiftUI
import Darwin

/// A page's server a chat left running, which the app keeps on itself after a restart. The quit ends it with the agent that started
/// it, and until build 154 every restart woke the agent for it: a chat that was long done read its whole conversation again, only to
/// type the same command (31 Dec 2026: one chat eleven times in a day).
struct KeptServer: Codable, Hashable, Identifiable {
    var id: String                  // the call that started it
    var name: String                // what the agent called it: "Start the preview again"
    var command: String
    var folder: String
    var port: Int?
    var path: String?               // the PATH it ran with
    var since = Date()
    /// Its process while the app runs it, and when that began: with both, one that outlived a crash is known again.
    var pid: Int32?
    var began: UInt64?
    /// It didn't come back: its line in the chat has Start, and the agent hears of it with your next message.
    var off: Bool?
    var on: Bool { off != true }
    /// Nobody but its agent knows where it has to be started: no Start.
    var lost: Bool { folder.isEmpty && ServerCommand.file(command) != nil }
}

/// What a command says about itself. Asked before a chat is left asleep: a watch, a test or a build wakes its chat when it ends, and
/// a server never ends.
enum ServerCommand {
    /// Only looks, waits or goes somewhere: said twice, it does nothing twice.
    private static let quiet = Set("""
        cd echo export true false sleep lsof grep rg test [ [[ ]] fi exit return printf source . cat head tail cut tr wc nc curl ulimit set unset setopt pgrep ps date pwd ls :
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let around: Set<String> = ["exec", "nohup", "env", "if", "elif", "then", "else", "nice", "caffeinate", "command", "time", "!"]
    private static let loops: Set<String> = ["while", "until", "for", "do", "done", "case", "trap", "eval", "sudo"]

    private static func fits(_ s: String, _ p: String) -> Bool { s.range(of: "^(?:" + p + ")$", options: .regularExpression) != nil }

    /// The one program a command is there for, in words; nil when it does more than go to a folder, look whether it runs already and
    /// start it. Only such a command is typed again without an agent to look.
    static func program(_ command: String) -> [String]? {
        guard command.utf8.count < 2000, !["$(", "`", "<<", "<(", ">("].contains(where: { command.contains($0) }) else { return nil }
        var t = DelayRules.bare(command).replacingOccurrences(of: #"\\\n"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[0-9]?>&[0-9-]"#, with: " ", options: .regularExpression)
        // What it writes goes to a log or nowhere.
        while let r = t.range(of: #"(?:&|[0-9])?>{1,2}\|?\s*[^\s;|&)]*"#, options: .regularExpression) {
            let to = t[r].drop { "&0123456789>| \t".contains($0) }
            guard to == "/dev/null" || [".log", ".out", ".txt"].contains(where: { to.hasSuffix($0) }) else { return nil }
            t.replaceSubrange(r, with: " ")
        }
        t = t.replacingOccurrences(of: #"<\s*/dev/null"#, with: " ", options: .regularExpression)
        for both in ["&&", "||"] { t = t.replacingOccurrences(of: both, with: ";") }
        guard !t.contains("&"), !t.contains("<") else { return nil }
        var found: [String]?
        for part in t.split(whereSeparator: { ";|\n".contains($0) }) {
            var w = part.split(whereSeparator: { $0.isWhitespace || "(){}".contains($0) }).map(String.init)
            while let f = w.first, around.contains(f) || fits(f, #"[A-Za-z_]\w*=.*"#) { w.removeFirst() }
            guard let f = w.first else { continue }
            let head = (f as NSString).lastPathComponent
            guard !loops.contains(head) else { return nil }
            // Only reads whether the file is sound.
            if head == "node", w.count > 1, w[1] == "--check" || w[1] == "-c" { continue }
            if quiet.contains(head) {
                switch head {
                case "source", ".": guard w.count > 1, w[1].hasSuffix("activate") || w[1].hasSuffix("nvm.sh") || w[1].hasSuffix(".env") else { return nil }
                case "curl": guard !w.contains(where: { fits($0, "-[A-Za-z]*[XdFT].*|--(?:data|form|request|upload|json).*") }) else { return nil }
                case "nc": if !w.contains(where: { fits($0, "-[A-Za-z]*z[A-Za-z]*") }) { guard found == nil else { return nil }; found = w }
                default: break
                }
                continue
            }
            guard found == nil else { return nil }
            found = w
        }
        return found
    }

    /// The words of names and options: "web/serveAll.mjs" is serve, all and mjs.
    static func words(_ w: [String]) -> Set<String> {
        var out: Set<String> = []
        for one in w {
            let name = (one as NSString).lastPathComponent.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
            for x in name.lowercased().split(whereSeparator: { !$0.isLetter }) { out.insert(String(x)) }
        }
        return out
    }
    private static let serving: Set<String> = ["serve", "server", "serving", "dev", "preview", "vite", "vinext", "uvicorn", "gunicorn", "hypercorn", "flask", "runserver", "rails", "caddy", "nginx",
                                               "localhost", "storybook", "streamlit", "gradio", "jupyter", "tensorboard"]
    private static let ending: Set<String> = ["test", "tests", "spec", "vitest", "jest", "pytest", "playwright", "cypress", "bench", "benchmark", "lint", "check", "checks", "shot", "shots",
                                              "screenshot", "screenshots", "wait", "race", "poll", "publish", "deploy", "release", "train", "tail", "logs", "login"]

    /// It is there to serve pages, by its words and by the ports it listens at.
    static func serves(_ command: String, ports: [Int]) -> Bool {
        let w = words(program(command) ?? DelayRules.bare(command).split(whereSeparator: \.isWhitespace).map(String.init))
        guard !ports.isEmpty, w.isDisjoint(with: ending) else { return false }
        return !w.isDisjoint(with: serving) || w.contains("start") || ports.contains { names(command, $0) }
    }

    /// The same where nobody could look at its ports: a crash, or a chat saved by an older build. Its words have to be plain.
    static func surelyServes(_ command: String) -> Bool {
        guard let p = program(command) else { return false }
        let w = words(p)
        return w.isDisjoint(with: ending) && w.isDisjoint(with: ["build", "watch", "install", "add"]) && !w.isDisjoint(with: serving)
    }

    static func names(_ command: String, _ port: Int) -> Bool { command.range(of: "(?<![0-9])\(port)(?![0-9])", options: .regularExpression) != nil }

    /// The port a command gives. One in the address of something else (a database) is not its own.
    static func port(_ command: String) -> Int? {
        for p in [#"(?:--port|--listen|-p|-l)[ =]([0-9]{2,5})\b"#, #"\bPORT=([0-9]{2,5})\b"#, #"TCP:([0-9]{2,5})\b"#] {
            guard let r = command.range(of: p, options: .regularExpression) else { continue }
            if let n = Int(command[r].filter(\.isNumber)), (1...65_535).contains(n) { return n }
        }
        return program(command)?.dropFirst().lazy.compactMap { Int($0) }.first { (1024...65_535).contains($0) }
    }

    /// It goes to a folder itself before it starts anything.
    static func goes(_ command: String) -> Bool { command.range(of: #"(?:^|[;&|({\s])cd\s"#, options: .regularExpression) != nil }

    /// The file it starts, as it is called from the folder it is typed in; nil when it names none, or goes to a folder of its own.
    static func file(_ command: String) -> String? {
        guard !goes(command), let p = program(command), let first = p.first else { return nil }
        if ["pnpm", "npm", "yarn"].contains((first as NSString).lastPathComponent) { return p.contains { $0 == "-C" || $0.hasPrefix("--dir") || $0.hasPrefix("--prefix") } ? nil : "package.json" }
        return p.dropFirst().first { !$0.hasPrefix("-") && !$0.hasPrefix("/") && fits($0, #"[\w./@-]+\.(?:[mc]?[jt]s|py|rb|sh|php)"#) }
    }

    /// The file it starts isn't in this folder: typed there it can only fail.
    static func misses(_ command: String, in folder: String) -> Bool {
        file(command).map { !FileManager.default.fileExists(atPath: (folder as NSString).appendingPathComponent($0)) } ?? false
    }

    /// The folder a command goes to last, when it names it whole.
    static func went(_ command: String) -> String? {
        guard let r = command.range(of: #"(?s)(?:^|[;&|({\s])cd\s+["']?[~/][^\s"';&|)]*(?!.*[;&|({\s]cd\s)"#, options: .regularExpression) else { return nil }
        guard let at = command[r].firstIndex(where: { $0 == "/" || $0 == "~" }) else { return nil }
        return (String(command[r][at...]) as NSString).expandingTildeInPath
    }

    /// Where it has to be typed: in the chat's folder when it goes to one of its own first; nil when only its agent knows from where.
    /// `typed`: Codex says where.
    static func folder(_ command: String, chat: String, was: String?, typed: String? = nil) -> String? {
        if let typed { return typed }
        let t = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if !goes(t) { return was ?? chat }
        guard let r = t.range(of: #"(?:^|[;&|({\s])cd\s+["']?"#, options: .regularExpression), let to = t[r.upperBound...].first else { return nil }
        return to == "/" || to == "~" || t[r.upperBound...].hasPrefix("$HOME") ? chat : nil
    }
}

extension ProcStats {
    /// The TCP ports a process listens at.
    static func listens(_ pid: Int32) -> [Int] {
        let need = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0), each = MemoryLayout<proc_fdinfo>.stride
        guard need > 0 else { return [] }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(need) / each + 16)
        let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard got > 0 else { return [] }
        var out: Set<Int> = []
        for f in fds.prefix(Int(got) / each) where f.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var s = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, f.proc_fd, PROC_PIDFDSOCKETINFO, &s, size) >= size, s.psi.soi_kind == 2 /* SOCKINFO_TCP */,
                  s.psi.soi_proto.pri_tcp.tcpsi_state == 1 /* TSI_S_LISTEN */ else { continue }
            out.insert(Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: s.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport))))
        }
        return out.sorted()
    }

    /// The folder a process is in.
    static func folder(_ pid: Int32) -> String? {
        var v = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &v, size) == size else { return nil }
        let p = withUnsafeBytes(of: v.pvi_cdir.vip_path) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
        return p.isEmpty ? nil : p
    }

    /// One variable a process was started with; the system hides those of its own programs.
    static func variable(_ name: String, of pid: Int32) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return nil }
        let start = Array((name + "=").utf8)
        // After its arguments: what looks like one in them is none.
        let argc = Int(buf.withUnsafeBytes { $0.load(as: Int32.self) })
        return buf[4..<size].split(separator: 0).dropFirst(1 + argc).first { $0.starts(with: start) }.map { String(decoding: $0.dropFirst(start.count), as: UTF8.self) }
    }
}

@MainActor
final class KeptServers {
    static let shared = KeptServers()
    private var running: [String: Process] = [:]
    /// They answered once: what ends after that was ended by somebody.
    private var up: Set<String> = []
    /// Chats whose agent hasn't heard yet what became of its servers in the restart.
    private var untold: Set<UUID> = []
    private var quitting = false

    // MARK: before a quit

    /// A command an agent runs in the background, and the processes behind one.
    struct Call { var id: String, name: String, command: String, at: Date, folder: String? = nil }
    struct Group { var ports: [Int], began: UInt64, folder: String? = nil, path: String? = nil }

    /// Every call with the processes that are its own, when all of them serve pages; nil when one doesn't, or it isn't clear.
    static func matched(_ calls: [Call], _ groups: [Group], chat: String) -> [KeptServer]? {
        guard !calls.isEmpty, calls.count == groups.count else { return nil }
        var left = groups.sorted { $0.began < $1.began }, own: [String: Group] = [:]
        for c in calls { if let i = left.firstIndex(where: { $0.ports.contains { ServerCommand.names(c.command, $0) } }) { own[c.id] = left.remove(at: i) } }
        for c in calls.sorted(by: { $0.at < $1.at }) where own[c.id] == nil { own[c.id] = left.removeFirst() }
        var out: [KeptServer] = []
        for c in calls {
            // Ports from 49152 on are given out by the system: a browser under test has one, a page has not, unless the command names it.
            guard let g = own[c.id] else { return nil }
            let ports = g.ports.filter { $0 < 49_152 || ServerCommand.names(c.command, $0) }
            guard ServerCommand.serves(c.command, ports: ports) else { return nil }
            out.append(KeptServer(id: c.id, name: c.name, command: c.command, folder: ServerCommand.folder(c.command, chat: chat, was: g.folder, typed: c.folder) ?? "",
                                  port: ports.first { ServerCommand.names(c.command, $0) } ?? ports.first, path: g.path, since: c.at))
        }
        return out
    }

    /// Claude Code calls it Bash and gives it a name; Codex calls it Shell, has the command alone, and says where it typed it.
    /// (Only the first was known here: a finished Codex chat was woken by every restart, eight times in one night.)
    nonisolated static func call(_ t: TItem, chat: String) -> Call? {
        guard let input = t.toolInput else { return nil }
        let codex = t.toolName == "Shell", j = codex ? nil : JSONText.decode(input)
        guard codex || t.toolName == "Bash", let c = codex ? CodexEngine.plain(input).trimmed : j?.s("command")?.trimmed, !c.isEmpty else { return nil }
        return Call(id: t.id, name: (j?.s("description")?.trimmed.nilIfEmpty ?? c).clipped(120), command: c, at: t.at, folder: codex ? t.meta["cwd"] ?? chat : nil)
    }

    /// Of the programs an agent has started, those of its calls: Codex's helpers stand beside them, each a group of its own too, and it
    /// doesn't say which is which. A command begins as its row does. Nil when two fit one call and neither port tells.
    static func own(_ calls: [Call], _ groups: [Group]) -> [Group]? {
        var left = groups, out: [Group] = []
        for c in calls.sorted(by: { $0.at < $1.at }) {
            let at = c.at.timeIntervalSince1970
            let near = left.indices.filter { (-3...5).contains(Double(left[$0].began) - at) }
            let listens = near.filter { !left[$0].ports.isEmpty }, named = near.filter { left[$0].ports.contains { ServerCommand.names(c.command, $0) } }
            guard let one = [named, listens, near].first(where: { $0.count == 1 }) else { return nil }
            out.append(left.remove(at: one[0]))
        }
        return out
    }

    /// What a chat has left running, when that is nothing but servers. Each command is a group of its own, in Claude Code and in Codex.
    static func left(by s: AgentSession, _ table: ProcStats.Table) -> [KeptServer]? {
        guard s.leftRunning, s.engine?.wakesAt == nil, let pid = s.engine?.pid else { return nil }
        let calls = s.items.filter { $0.kind == .tool && $0.status == "running" && $0.meta["background"] == "1" }.compactMap { call($0, chat: s.cwd) }
        guard calls.count == s.background else { return nil }
        let groups = (table.children[pid] ?? []).filter { getpgid($0) == $0 }.map { root -> Group in
            let all = table.tree(root)
            return Group(ports: Array(Set(all.flatMap(ProcStats.listens))).sorted(), began: table.infos[root]?.started ?? 0, folder: ProcStats.folder(root),
                         path: all.lazy.compactMap { ProcStats.variable("PATH", of: $0) }.first)
        }
        guard s.provider == .codex else { return matched(calls, groups, chat: s.cwd) }
        return own(calls, groups).flatMap { matched(calls, $0, chat: s.cwd) }
    }

    /// Before the chats are saved for the last time: which of them can sleep on.
    func note(_ sessions: [AgentSession]) {
        let some = sessions.filter { $0.leftRunning && $0.engine?.pid != nil }
        guard !some.isEmpty else { return }
        let table = ProcStats.Table.read()
        for s in some { s.leftServers = Self.left(by: s, table) }
    }

    /// Those the app runs end with it. They stay in their chats' files.
    func quit() {
        quitting = true
        let table = ProcStats.Table.read()
        for p in running.values where p.isRunning { ProcStats.signalTree(p.processIdentifier, SIGTERM, table: table) }
    }

    // MARK: after a launch

    /// What a chat's file says it had left running, when nobody could look before the app was gone, or an older build saved it: servers,
    /// by their words. An alarm it had set is no server.
    nonisolated static func guess(_ rows: [TItem], chat: String) -> [KeptServer]? {
        let left = rows.filter { $0.kind == .tool && $0.status == "running" && $0.meta["background"] == "1" }
        let since = rows.lastIndex { $0.kind == .user } ?? 0
        guard !left.isEmpty, !rows[since...].contains(where: { ["ScheduleWakeup", "CronCreate"].contains($0.toolName ?? "") }) else { return nil }
        var out: [KeptServer] = []
        for t in left {
            guard let c = call(t, chat: chat), ServerCommand.surelyServes(c.command) else { return nil }
            out.append(KeptServer(id: c.id, name: c.name, command: c.command, folder: ServerCommand.folder(c.command, chat: chat, was: nil, typed: c.folder) ?? "",
                                  port: ServerCommand.port(c.command), since: c.at))
        }
        return out
    }

    /// Where a server was typed when nobody saw it: a chat's commands stay in the folder the last one went to, so it is the newest one before it
    /// that has the file it starts. Empty: none has.
    nonisolated static func place(_ k: KeptServer, _ rows: [TItem]) -> String {
        let before = rows[..<(rows.firstIndex { $0.id == k.id } ?? rows.count)]
        for t in before.reversed() where t.toolName == "Bash" {
            guard let c = t.toolInput.flatMap(JSONText.decode)?.s("command"), let to = ServerCommand.went(c) else { continue }
            if !ServerCommand.misses(k.command, in: to) { return to }
        }
        return ""
    }

    /// Starts again what the chats had on, one after the other. `on` false: going on after a restart is turned off, so each waits for you.
    func begin(_ sessions: [AgentSession], on: Bool = true, pause: Double = 0.5) async {
        for s in sessions {
            for k in s.servers {
                untold.insert(s.id)
                guard on else { change(s, k.id) { $0.off = true; $0.pid = nil }; continue }
                await start(s, k.id, asked: false)
                if pause > 0 { try? await Task.sleep(for: .seconds(pause)) }
            }
        }
    }

    private func change(_ s: AgentSession, _ id: String, _ f: (inout KeptServer) -> Void) {
        guard let i = s.servers.firstIndex(where: { $0.id == id }) else { return }
        var k = s.servers[i]
        f(&k)
        if k != s.servers[i] { s.servers[i] = k }
    }

    static func log(_ id: String) -> URL { Paths.support.appendingPathComponent("servers", isDirectory: true).appendingPathComponent(id.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" } + ".log") }

    /// `asked`: you clicked Start. By itself the app only repeats a command that does nothing but start one program.
    func start(_ s: AgentSession, _ id: String, asked: Bool) async {
        guard var k = s.servers.first(where: { $0.id == id }), running[id]?.isRunning != true else { return }
        if ServerCommand.misses(k.command, in: k.folder.isEmpty ? s.cwd : k.folder) {
            let one = k, chat = s.id, files = SessionStore.files
            k.folder = await Task.detached(priority: .userInitiated) { Self.place(one, files.savedRows(chat)) }.value
            let to = k.folder
            change(s, id) { $0.folder = to }
            guard !to.isEmpty else { change(s, id) { $0.off = true; $0.pid = nil; $0.began = nil }; return }
        }
        func off() { change(s, id) { $0.off = true; $0.pid = nil; $0.began = nil } }
        var there: ObjCBool = false
        let folder = k.folder.isEmpty && asked ? s.cwd : k.folder
        guard asked || ServerCommand.program(k.command) != nil, !folder.isEmpty, FileManager.default.fileExists(atPath: folder, isDirectory: &there), there.boolValue else { off(); return }
        // One that outlived a crash of the app makes room first.
        if let p = k.pid, let i = ProcStats.info(p), i.started == k.began { ProcStats.signalTree(p, SIGTERM) }
        // The one before the restart may still be closing. After that the port belongs to somebody else, who has this page on already.
        if let port = k.port {
            var tries = 0
            while await Task.detached(operation: { PageShots.answers(port) }).value {
                tries += 1
                guard tries < 12 else { s.servers.removeAll { $0.id == id }; return }
                try? await Task.sleep(for: .seconds(0.4))
            }
        }
        guard !quitting, s.archivedAt == nil, s.servers.contains(where: { $0.id == id }), running[id]?.isRunning != true else { return }
        let p = Process(), log = Self.log(id)
        try? FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let out = try? FileHandle(forWritingTo: log)
        (p.executableURL, p.arguments) = (URL(fileURLWithPath: "/bin/zsh"), ["-c", k.command])
        var env = Shell.baseEnv()
        if let path = k.path { env["PATH"] = path }
        p.environment = env
        p.currentDirectoryURL = URL(fileURLWithPath: folder)
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out ?? FileHandle.nullDevice
        p.standardError = out ?? FileHandle.nullDevice
        let chat = s.id
        p.terminationHandler = { p in
            let pid = p.processIdentifier
            DispatchQueue.main.async { MainActor.assumeIsolated { KeptServers.shared.ended(chat, id, pid) } }
        }
        up.remove(id)
        do { try p.run() } catch { off(); return }
        try? out?.close()
        running[id] = p
        let pid = p.processIdentifier
        change(s, id) { $0.off = nil; $0.pid = pid; $0.began = ProcStats.info(pid)?.started; $0.since = Date() }
        // Told apart from one that never came up (ended).
        Task { [weak self] in
            for n in 1...120 {
                try? await Task.sleep(for: .seconds(0.5))
                guard let self, self.running[id]?.processIdentifier == pid else { return }
                if let port = k.port { guard await Task.detached(operation: { PageShots.answers(port) }).value else { continue } } else if n < 20 { continue }
                self.up.insert(id)
                return
            }
        }
    }

    /// It ended by itself, or its agent ended it. One that never came up says so in its chat.
    private func ended(_ chat: UUID, _ id: String, _ pid: Int32) {
        guard !quitting, running[id]?.processIdentifier == pid else { return }
        running[id] = nil
        guard let s = AppModel.shared.sessions.session(chat) else { return }
        if up.remove(id) != nil { s.servers.removeAll { $0.id == id } }
        else { change(s, id) { $0.off = true; $0.pid = nil; $0.began = nil } }
        AppModel.shared.sessions.save()
    }

    /// Stop on its line, and a chat that is put away or deleted. `id` nil: all of the chat's.
    func stop(_ s: AgentSession, _ id: String? = nil) {
        for k in s.servers where id == nil || k.id == id {
            up.remove(k.id)
            if let p = running.removeValue(forKey: k.id), p.isRunning {
                let table = ProcStats.Table.read(), all = table.tree(p.processIdentifier).compactMap { table.infos[$0] }
                ProcStats.signalTree(p.processIdentifier, SIGTERM, table: table)
                DispatchQueue.global().asyncAfter(deadline: .now() + 3) { for i in all where ProcStats.info(i.pid)?.started == i.started { kill(i.pid, SIGKILL) } }
            }
            try? FileManager.default.removeItem(at: Self.log(k.id))
        }
        s.servers.removeAll { id == nil || $0.id == id }
    }

    // MARK: what its agent hears

    /// Once after a restart, with the next message: what runs without it, so that it doesn't start it a second time.
    func takeNote(_ s: AgentSession) -> String? {
        guard untold.remove(s.id) != nil else { return nil }
        let on = s.servers.filter(\.on), off = s.servers.filter { !$0.on }
        guard !s.servers.isEmpty else { return nil }
        var t = "(From Coworker Code, not from the user.) Coworker Code was restarted since your last turn, and what you had left running stopped with it."
        if !on.isEmpty {
            let each: [String] = on.map { k in
                var facts: [String] = []
                if let p = k.port { facts.append("port \(p)") }
                if let p = k.pid { facts.append("process \(p)") }
                facts.append("output in " + Self.log(k.id).path)
                return "“\(k.name)” (\(facts.joined(separator: ", ")))"
            }
            t += " The app started this again by itself, so don't start it a second time: \(each.joined(separator: "; ")). To change or stop it, end that process first."
        }
        if !off.isEmpty {
            let each: [String] = off.map { "“\($0.name)”" }
            t += " This is still off: \(each.joined(separator: "; ")). Start it again if it is still needed."
        }
        return t
    }
}

/// Under a chat that is done: its page is on, with a way to open it and to stop it; or it is off, with Start.
struct KeptServerLine: View {
    @ObservedObject var session: AgentSession

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(session.servers) { k in row(k) }
        }
        .padding(.top, 2)
    }

    private func row(_ k: KeptServer) -> some View {
        let place = k.port.map { "localhost:\($0)" } ?? k.name
        return HStack(spacing: 8) {
            Circle().fill(k.on ? Theme.text2 : Theme.text3.opacity(0.5)).frame(width: 5, height: 5).accessibilityHidden(true)
            if k.on, let port = k.port, let url = URL(string: "http://localhost:\(port)/") {
                Button { FileLinks.open(url) } label: { Text(place).font(.system(size: 13)).foregroundStyle(Theme.text2).lineLimit(1).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
            } else {
                Text(k.on ? place : place + " is off").font(.system(size: 13)).foregroundStyle(k.on ? Theme.text2 : Theme.text3).lineLimit(1).truncationMode(.tail)
            }
            if k.on || !k.lost {
                Button(k.on ? "Stop" : "Start") {
                    if k.on { KeptServers.shared.stop(session, k.id) } else { Task { await KeptServers.shared.start(session, k.id, asked: true) } }
                    AppModel.shared.sessions.save()
                }
                .buttonStyle(SoftButtonStyle(height: 20))
            }
        }
        .frame(minHeight: 24)
        .help(k.name + (k.on ? ". It runs without the agent and uses no credits" : k.lost ? ". Ask for it here and its agent starts it" : ""))
    }
}
