import Foundation

/// A client for the Humanlike MCP server this Mac already runs for its AI apps (`humanlike` in ~/.claude.json,
/// a local stdio server that talks to humanlike.co). Linear is reached through it: humanlike.co holds the Linear
/// sign-in (Connections), so Coworker Code needs no key of its own. One process, kept open, newline-delimited
/// JSON-RPC (MCP stdio).
@MainActor
final class HumanlikeMCP {
    static let shared = HumanlikeMCP()
    struct Failure: LocalizedError { let message: String; var errorDescription: String? { message } }

    private var proc: LineProcess?
    private var ready = false
    private var starting: Task<Void, Error>?
    private var nextId = 1
    private var pending: [Int: CheckedContinuation<JSON, Error>] = [:]
    struct Entry: Equatable { var exe: String; var args: [String]; var env: [String: String] }
    /// How it was set up when it was last started. `key`: when the file with your key was written. What is in it isn't read here.
    private struct Setup: Equatable { var entry: Entry?; var link: String?; var key: Date? }
    private var began: Setup?
    private var setup: Setup { Setup(entry: Self.entry(home), link: Self.link(home), key: key) }
    private var key: Date? { (try? FileManager.default.attributesOfItem(atPath: home + "/.config/humanlike-mcp/token"))?[.modificationDate] as? Date }
    /// It was started with another link or key than before.
    var renewed: () -> Void = { MacLine.shared.anew() }

    /// Where its files are; a check has its own (tests/triggers/run.sh).
    nonisolated static let home = ProcessInfo.processInfo.environment["COWORKER_CODE_HUMANLIKE"] ?? Paths.home
    private let home: String
    init(_ home: String = HumanlikeMCP.home) { self.home = home }

    /// The server's command, as the CLIs are given it (~/.claude.json › mcpServers › humanlike), with its own environment only.
    static func entry(_ home: String = HumanlikeMCP.home) -> Entry? {
        var exe = "/opt/homebrew/bin/node", args = [home + "/.config/humanlike-mcp/humanlike-mcp.mjs"], env: [String: String] = [:]
        if let s = JSONText.read(home + "/.claude.json")?.d("mcpServers")?.d("humanlike"), let cmd = s.s("command") {
            exe = cmd
            args = (s["args"] as? [String]) ?? []
            env = (s["env"] as? [String: String]) ?? [:]
        } else if !FileManager.default.fileExists(atPath: args[0]) { return nil }
        if !exe.hasPrefix("/") { guard let w = Shell.which(exe) else { return nil }; exe = w }
        return FileManager.default.isExecutableFile(atPath: exe) ? Entry(exe: exe, args: args, env: env) : nil
    }

    /// Your server's address, where the local one keeps it.
    static func link(_ home: String = HumanlikeMCP.home) -> String? { JSONText.read(home + "/.config/humanlike-mcp/config.json")?.s("url") }

    static func launch(_ home: String = HumanlikeMCP.home) -> Launch? {
        guard let e = entry(home) else { return nil }
        return Launch(exe: e.exe, args: e.args, env: Shell.baseEnv().merging(e.env) { $1 }, cwd: Paths.home)
    }

    static var available: Bool { launch() != nil }

    /// Set up anew since it was started (another link, another person, a new key), it ends. The next call starts the one there is now.
    func look() { if proc != nil, let began, began != setup { stop() } }

    private func ensure() async throws {
        if let starting { return try await starting.value }
        if ready, proc?.isRunning == true {
            if began?.key == key { return }
            stop()
        }
        let t = Task { @MainActor in
            defer { self.starting = nil }
            guard let l = Self.launch(home) else { throw Failure(message: "The Humanlike MCP isn't set up on this Mac (~/.claude.json › humanlike).") }
            let p = LineProcess(l)
            // One that was ended says so a moment later, when the next one may be here already.
            p.onLine = { [weak self, weak p] line in if let self, self.proc === p { self.handle(line) } }
            p.onExit = { [weak self, weak p] _ in if let self, self.proc === p { self.exited() } }
            try p.start()
            self.proc = p
            self.ready = false
            let now = self.setup
            if let was = self.began, was != now { self.renewed() }
            self.began = now
            do {
                _ = try await self.request("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:] as JSON,
                                                          "clientInfo": ["name": "coworker-code", "version": "0.1"]], timeout: 20)
            } catch {
                if self.proc === p { self.stop() }
                throw error
            }
            p.send(JSONText.encode(["jsonrpc": "2.0", "method": "notifications/initialized"]))
            self.ready = true
        }
        starting = t
        try await t.value
    }

    private func request(_ method: String, _ params: JSON, timeout: TimeInterval) async throws -> JSON {
        guard let p = proc else { throw Failure(message: "The Humanlike MCP isn't running.") }
        nextId += 1
        let id = nextId
        p.send(JSONText.encode(["jsonrpc": "2.0", "id": id, "method": method, "params": params]))
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            if let c = self?.pending.removeValue(forKey: id) { c.resume(throwing: Failure(message: "Humanlike didn't answer in \(Int(timeout)) s.")) }
        }
        return try await withCheckedThrowingContinuation { pending[id] = $0 }
    }

    private func handle(_ line: String) {
        guard let j = JSONText.decode(line) else { return }
        guard let id = j["id"] as? Int else {
            // The server says no before it has read what was asked (a link that ran out, a server that is gone), so its answer
            // names no call. It is the answer to every one that waits.
            guard j["method"] == nil, let e = j["error"], !(e is NSNull) else { return }
            let no = Failure(message: (e as? JSON)?.s("message") ?? "Humanlike is unreachable: \(e)"), all = pending
            pending = [:]
            return all.values.forEach { $0.resume(throwing: no) }
        }
        guard let c = pending.removeValue(forKey: id) else { return }
        if let e = j.d("error") { c.resume(throwing: Failure(message: e.s("message") ?? "Humanlike error")) }
        else { c.resume(returning: j.d("result") ?? [:]) }
    }

    private func exited() {
        ready = false
        proc = nil
        for (_, c) in pending { c.resume(throwing: Failure(message: "The Humanlike MCP stopped.")) }
        pending = [:]
    }

    /// Calls one of the server's tools and returns its answer: the JSON in its text, or `["text": …]`.
    func call(_ tool: String, _ args: JSON = [:], timeout: TimeInterval = 45) async throws -> JSON {
        try await ensure()
        let r: JSON
        do { r = try await request("tools/call", ["name": tool, "arguments": args], timeout: timeout) } catch {
            // It keeps the link it was started with. The next call starts it with the one there is by then, and hears why a
            // server that was there a moment ago doesn't answer any more.
            if Self.shut(error) || error.localizedDescription.contains("No reply to") { stop() }
            throw error
        }
        let text = ((r.a("content") as? [JSON]) ?? []).compactMap { $0.s("text") }.joined(separator: "\n")
        if r["isError"] as? Bool == true { throw Failure(message: text.isEmpty ? "\(tool) failed" : text.clipped(300)) }
        return JSONText.decode(text) ?? ["text": text]
    }

    /// The link to your server was refused: it ran out, somebody took it back, or its server is gone.
    static func shut(_ e: Error) -> Bool { e is Failure && ["Unauthorized", "Server not found"].contains { e.localizedDescription.contains($0) } }
    /// The server is there, but its owner has switched it off.
    static func off(_ e: Error) -> Bool { e is Failure && e.localizedDescription.contains("Server is not live") }

    func stop() { proc?.terminate(); exited() }
}
