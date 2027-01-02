import Foundation

/// One Agents VPS machine, as the cloud hand-off uses it: commands (waited for, or started detached so they keep
/// running after this Mac goes to sleep) and files, through the machine daemon behind the humanlike-agents Worker
/// (`/v1/machines/<key>/api/exec` and `/api/files`). The project key comes from the Keychain (AgentsVPS) and is only
/// ever sent in the authorization header; nothing here logs it.
struct CloudRemote: Sendable {
    var base: String
    var key: String
    var machine: String
    var owner: String
    /// Tests: a folder on this Mac stands for the machine. Its commands run here, with the machine's paths turned into those of that folder.
    struct Stand: Sendable {
        var env: [String: String], paths: [String: String]
        func at(_ s: String) -> String { paths.sorted { $0.key.count > $1.key.count }.reduce(s) { $0.replacingOccurrences(of: $1.key, with: $1.value) } }
    }
    var stand: Stand?
    /// How big it is started. One that runs keeps its size until it wakes the next time, or restarts for it (CloudMachine.swift).
    var size = CloudSize.regular
    /// How big it may get by itself while chats work there (CloudGrow.swift).
    var most = CloudSize.large

    @MainActor static func current(machine: String) -> CloudRemote? {
        let vps = AppModel.shared.vps
        guard let key = vps.key, !key.isEmpty else { return nil }
        var remote = CloudRemote(base: vps.url, key: key, machine: machine, owner: vps.owner)
        remote.size = CloudMachine.shared.wanted
        remote.most = CloudMachine.shared.choice == .regular ? .regular : .large
        return remote
    }

    struct Out: Sendable {
        var stdout: String
        var stderr: String
        var code: Int
        var ok: Bool { code == 0 }
    }

    /// Starts or wakes the machine and waits until it answers (a wake from its disk snapshot takes about a second).
    /// `restart`: one that runs with another size saves its files, stops and starts again with this one, which takes a minute or two.
    func ensure(waitSeconds: Int = 60, restart: Bool = false) async throws {
        if stand != nil { return }
        if !restart { await CloudMachine.shared.settled() }
        do { try await start(size, waitSeconds, restart) } catch {
            // The service may not start one that big: then as big as it always could.
            guard size != .before, CloudSize.refused(error) else { throw error }
            await CloudMachine.shared.wasRefused()
            if !restart { try await start(.before, waitSeconds, false) }
        }
    }

    private func start(_ size: CloudSize, _ waitSeconds: Int, _ restart: Bool) async throws {
        var body = AgentsVPS.wake(owner: owner, size: size.json, idleMinutes: 20, waitSeconds: waitSeconds)
        // While chats work it is saved every few minutes; after an accident it starts again by itself, with more room (CloudAlone.swift).
        (body["saveMinutes"], body["sizeAfterCrash"]) = (CloudHandoff.saveMinutes, CloudSize.large.json)
        // Short of disk or memory while they work, it gets more at once (CloudGrow.swift).
        body["grow"] = CloudHandoff.growBody(most)
        // Projects lie at this Mac's paths there, not in the machine's home folder.
        body["backupAlso"] = ["/Users", "/private"]
        // With much on its disk its files are there at once and come as they are read: 7 GB in 2 seconds, before it copied all of them first.
        body["lazy"] = true
        if restart { body["restart"] = true }
        _ = try await AgentsVPS.call(base, key, "POST", "/v1/machines/" + machine, body: body, timeout: TimeInterval(waitSeconds + (restart ? 360 : 30)))
    }

    /// What the service knows of it, without waking it.
    func info() async throws -> JSON { try await AgentsVPS.call(base, key, "GET", "/v1/machines/" + machine, timeout: 20) as? JSON ?? [:] }

    /// The machine's state without waking it (nil when it doesn't exist or can't be reached).
    func state() async -> String? {
        guard let r = try? await AgentsVPS.call(base, key, "GET", "/v1/machines/" + machine, timeout: 20) as? JSON else { return nil }
        return r.s("state") ?? r.s("phase") ?? r.d("machine")?.s("state") ?? "unknown"   // the service says "phase"
    }

    /// A command through bash on the machine, waited for. Env values (a token) go only in the request body.
    func exec(_ cmd: String, env: [String: String] = [:], timeout: TimeInterval = 120) async throws -> Out {
        if let stand {
            let r = await Shell.run("/bin/bash", ["-c", stand.at(cmd)], env: stand.env.merging(env) { $1 }, cwd: "/tmp", timeout: timeout)
            return Out(stdout: r.out, stderr: r.err, code: r.ok ? 0 : 1)
        }
        let body: JSON = ["cmd": cmd, "env": env, "timeout_ms": Int(timeout * 1000), "stream": false]
        let r = try await AgentsVPS.call(base, key, "POST", "/v1/machines/\(machine)/api/exec", body: body, timeout: timeout + 30)
        guard let j = r as? JSON else { throw EngineError("Agents VPS: unexpected answer to a command.") }
        return Out(stdout: j.s("stdout") ?? "", stderr: j.s("stderr") ?? "", code: Int(j.n("exit_code") ?? -1))
    }

    /// Starts a command detached (its own process group, output to a log): it keeps running when this Mac drops the
    /// connection or sleeps. Returns the process id on the machine.
    func startDetached(_ cmd: String, env: [String: String] = [:]) async throws -> Int {
        if stand != nil { _ = try await exec(cmd, env: env); return 1 }
        let body: JSON = ["cmd": cmd, "env": env, "background": true]
        let r = try await AgentsVPS.call(base, key, "POST", "/v1/machines/\(machine)/api/exec", body: body, timeout: 60)
        guard let pid = (r as? JSON)?.n("pid") else { throw EngineError("Agents VPS: the run didn't start.") }
        return Int(pid)
    }

    /// The same for a chat's run, which the service starts again when the machine stopped by accident. A service from before that has no such
    /// address and says so before it starts anything; then it is started as any other command.
    func startKept(_ id: String, _ cmd: String, env: [String: String]) async throws -> Int {
        if stand != nil { return try await startDetached(cmd, env: env) }
        do {
            let r = try await AgentsVPS.call(base, key, "POST", "/v1/machines/\(machine)/runs/\(id)", body: ["cmd": cmd, "env": env] as JSON, timeout: 60)
            guard let pid = (r as? JSON)?.n("pid") else { throw EngineError("Agents VPS: the run didn't start.") }
            return Int(pid)
        } catch where error.localizedDescription == "Agents VPS: not_found" { return try await startDetached(cmd, env: env) }
    }

    /// It is over, or stopped: never started again.
    func dropRun(_ id: String) async {
        if stand == nil { _ = try? await AgentsVPS.call(base, key, "DELETE", "/v1/machines/\(machine)/runs/\(id)", timeout: 20) }
    }

    private func filesURL(_ path: String) throws -> URL {
        var c = URLComponents(string: base + "/v1/machines/\(machine)/api/files")
        c?.queryItems = [URLQueryItem(name: "path", value: path)]
        guard let u = c?.url else { throw EngineError("Bad VPS address.") }
        return u
    }

    /// Writes a file on the machine (parents made). Large files go up in 32 MB parts and are joined there.
    func put(_ path: String, _ data: Data) async throws {
        let part = 32 << 20
        if data.count <= part { try await putOne(path, data); return }
        var parts: [String] = []
        var i = 0
        while i * part < data.count {
            let p = "\(path).part\(String(format: "%04d", i))"
            try await putOne(p, data.subdata(in: (i * part)..<min(data.count, (i + 1) * part)))
            parts.append(p)
            i += 1
        }
        let q = Launcher.q
        let join = "cat " + parts.map(q).joined(separator: " ") + " > \(q(path)) && rm -f " + parts.map(q).joined(separator: " ")
        let r = try await exec(join, timeout: 300)
        guard r.ok else { throw EngineError("Agents VPS: couldn't join an upload: " + r.stderr.trimmed.clipped(200)) }
    }

    /// One part of many: tried three times, for a first copy is a hundred of them and more.
    func putPart(_ path: String, _ data: Data) async throws {
        for wait in [1, 4] as [UInt64] {
            do { try await putOne(path, data); return } catch is CancellationError { throw CancellationError() } catch { try await Task.sleep(nanoseconds: wait * 1_000_000_000) }
        }
        try await putOne(path, data)
    }

    private func putOne(_ path: String, _ data: Data) async throws {
        if let stand {
            let u = URL(fileURLWithPath: stand.at(path))
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: u)
            return
        }
        var r = URLRequest(url: try filesURL(path))
        r.httpMethod = "PUT"
        r.timeoutInterval = 300
        r.setValue("Bearer " + key, forHTTPHeaderField: "authorization")
        r.setValue("application/octet-stream", forHTTPHeaderField: "content-type")
        let (_, resp) = try await URLSession.shared.upload(for: r, from: data)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw EngineError("Agents VPS: upload failed (HTTP \(code)).") }
    }

    /// One part of many: tried three times, as in putPart.
    func getPart(_ path: String) async throws -> Data? {
        for wait in [1, 4] as [UInt64] {
            do { return try await get(path) } catch is CancellationError { throw CancellationError() } catch { try await Task.sleep(nanoseconds: wait * 1_000_000_000) }
        }
        return try await get(path)
    }

    /// A file's bytes from the machine; nil when it isn't there.
    func get(_ path: String) async throws -> Data? {
        if let stand { return try? Data(contentsOf: URL(fileURLWithPath: stand.at(path))) }
        var r = URLRequest(url: try filesURL(path))
        r.timeoutInterval = 300
        r.setValue("Bearer " + key, forHTTPHeaderField: "authorization")
        let (data, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil }
        guard (200..<300).contains(code) else { throw EngineError("Agents VPS: download failed (HTTP \(code)).") }
        return data
    }

    func delete() async -> Bool {
        (try? await AgentsVPS.call(base, key, "DELETE", "/v1/machines/" + machine, timeout: 60)) != nil
    }
}
