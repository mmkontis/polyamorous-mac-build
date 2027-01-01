import Foundation

struct RPCError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

/// Lets one through at a time, in the order they came.
@MainActor
final class Turnstile {
    private static var all: [String: Turnstile] = [:]
    static func of(_ key: String) -> Turnstile {
        if let t = all[key] { return t }
        let t = Turnstile()
        all[key] = t
        return t
    }
    private(set) var taken = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        guard taken else { taken = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }
    /// At once, when nobody is in there: for what can't wait here.
    func enterNow() -> Bool {
        guard !taken else { return false }
        taken = true
        return true
    }
    func leave() { if waiting.isEmpty { taken = false } else { waiting.removeFirst().resume() } }
}

/// JSON-RPC over stdio to `codex app-server`, the protocol the Codex desktop app and IDE extensions use. Antigravity's
/// `agy acp` speaks the same with a "jsonrpc": "2.0" tag on every message (ACP).
@MainActor
final class CodexRPC {
    private let proc: LineProcess
    private let name: String
    private let tagged: Bool
    private var nextId = 1
    private var pending: [Int: CheckedContinuation<Any, Error>] = [:]
    private(set) var alive = false
    var pid: Int32? { alive && proc.pid > 0 ? proc.pid : nil }

    var onNotification: ((String, JSON) -> Void)?
    var onServerRequest: ((Any, String, JSON) -> Void)?
    var onExit: ((Int32, String) -> Void)?

    init(_ launch: Launch, name: String = "Codex", jsonrpc: Bool = false) {
        proc = LineProcess(launch)
        self.name = name
        tagged = jsonrpc
    }

    /// No program behind it: what would be sent goes to `tap` (the engines' checks).
    static func forTests(_ tap: @escaping (JSON) -> Void) -> CodexRPC {
        let r = CodexRPC(Launch(exe: "/usr/bin/true", args: [], env: [:], cwd: nil))
        r.proc.tap = { if let m = JSONText.decode($0) { tap(m) } }
        r.alive = true
        return r
    }
    /// One message as if the program sent it.
    func replay(_ m: JSON) { handle(m) }

    /// A `codex app-server` that has answered its first question. Codex sets up its databases as it starts, and one
    /// that starts at the same moment as another in the same profile gives up ("failed to initialize sqlite state
    /// runtime"): of five chats started together two to four had no agent. So one at a time per profile, and once more
    /// when something outside this app got in the way. `ready` sets the handlers, before anything can arrive.
    static func open(_ launch: Launch, home: String, capabilities: JSON = [:], _ ready: (CodexRPC) -> Void = { _ in }) async throws -> CodexRPC {
        let gate = Turnstile.of(home)
        await gate.enter()
        defer { gate.leave() }
        var tries = 0
        while true {
            let r = CodexRPC(launch)
            do {
                try r.start()
                _ = try await r.request("initialize", ["clientInfo": ["name": "coworker_code", "title": "Coworker Code", "version": AppInfo.version],
                                                       "capabilities": capabilities], timeout: 30)
                ready(r)
                r.notify("initialized")
                return r
            } catch {
                r.stop()
                tries += 1
                guard tries < 4, error.localizedDescription.contains("state runtime") else { throw error }
                try? await Task.sleep(for: .milliseconds(300 * tries))
            }
        }
    }

    private func line(_ m: JSON) -> String {
        var m = m
        if tagged { m["jsonrpc"] = "2.0" }
        return JSONText.encode(m)
    }

    func start() throws {
        proc.onJSON = { [weak self] m in self?.handle(m) }
        proc.onExit = { [weak self] code in
            guard let self else { return }
            self.alive = false
            let tail = self.proc.stderrTail
            for (_, c) in self.pending { c.resume(throwing: RPCError("\(self.name) stopped (exit \(code)). \(tail.trimmed.clipped(300))")) }
            self.pending.removeAll()
            self.onExit?(code, tail)
        }
        try proc.start()
        alive = true
    }

    func request(_ method: String, _ params: Any?, timeout: TimeInterval = 60) async throws -> Any {
        guard alive else { throw RPCError("\(name) is not running.") }
        let id = nextId
        nextId += 1
        var m: JSON = ["id": id, "method": method]
        m["params"] = params ?? NSNull()
        let text = line(m)
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<Any, Error>) in
            pending[id] = c
            proc.send(text)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                MainActor.assumeIsolated {
                    if let c = self?.pending.removeValue(forKey: id) { c.resume(throwing: RPCError("\(method) timed out.")) }
                }
            }
        }
    }

    func notify(_ method: String, _ params: Any? = nil) {
        var m: JSON = ["method": method]
        if let params { m["params"] = params }
        proc.send(line(m))
    }

    func respond(_ id: Any, result: Any) {
        proc.send(line(["id": id, "result": result]))
    }

    func respondError(_ id: Any, _ message: String) {
        proc.send(line(["id": id, "error": ["code": -32601, "message": message]]))
    }

    func stop() {
        alive = false
        proc.closeInput()
        proc.terminate()
        // Whoever still waits for an answer hears it now, not once the program has gone (or a minute later).
        for (_, c) in pending { c.resume(throwing: RPCError("\(name) was ended.")) }
        pending.removeAll()
    }

    private func handle(_ m: JSON) {
        if let method = m.s("method") {
            let params = m.d("params") ?? [:]
            if let id = m["id"] { onServerRequest?(id, method, params) } else { onNotification?(method, params) }
            return
        }
        guard let idNum = m["id"] as? NSNumber, let c = pending.removeValue(forKey: idNum.intValue) else { return }
        if let e = m.d("error") {
            c.resume(throwing: RPCError(e.s("message") ?? "\(name) error"))
        } else {
            c.resume(returning: m["result"] ?? NSNull())
        }
    }
}
