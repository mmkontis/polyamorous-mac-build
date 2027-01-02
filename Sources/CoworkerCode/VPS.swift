import Foundation
import Security

/// Secrets this app owns (the Agents VPS project key, long-lived Claude tokens for VPS runs), in the login Keychain.
enum SecretStore {
    static let service = "co.humanlike.coworker-code"

    private static func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    /// What a bare build sets or deletes stays in its own memory. A test must never change what the app has in the Keychain: one wrote over
    /// the app's cloud key, and macOS would have asked for the password before the app could read it again (30 Dec 2026).
    nonisolated(unsafe) private static var own: [String: String?] = [:]
    private static let ownLock = NSLock()
    /// Only the command that is there to save a key.
    private static let writes = !viaTool || CommandLine.arguments.contains("--set-speech-key")
    /// Set or deleted by this bare build: `.some(nil)` is deleted.
    private static func ownOne(_ account: String) -> String?? { ownLock.lock(); defer { ownLock.unlock() }; return own[account] }
    private static func keep(_ account: String, _ value: String?) { ownLock.lock(); own[account] = .some(value); ownLock.unlock() }

    @discardableResult
    static func set(_ account: String, _ value: String) -> Bool {
        guard writes else { keep(account, value); return true }
        SecItemDelete(base(account) as CFDictionary)
        var add = base(account)
        add[kSecValueData as String] = Data(value.utf8)
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    /// A bare build (swift build, bench and self-test runs) is ad-hoc signed with a new code hash every build, so the
    /// Keychain asked for the login password on each launch. Those read through /usr/bin/security instead, which the
    /// items already trust (as Accounts does for Claude tokens). The signed app keeps reading directly.
    private static let viaTool = Bundle.main.bundleIdentifier != "co.humanlike.coworker-code"

    /// Runs /usr/bin/security synchronously: the exit status and stdout without the trailing newline. It waits on a
    /// semaphore, not waitUntilExit: that one runs the run loop, so SwiftUI could draw again inside the view that
    /// asked (graph cycles), and the admin inbox's first `AdminState.shared` re-entered its own creation and trapped
    /// (the --units crash of 7 Dec 2026).
    private static func tool(_ args: [String]) -> (ok: Bool, out: String) {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = args
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        guard (try? p.run()) != nil else { return (false, "") }
        let d = out.fileHandleForReading.readDataToEndOfFile()
        exited.wait()
        var s = String(decoding: d, as: UTF8.self)
        if s.hasSuffix("\n") { s.removeLast() }
        return (p.terminationStatus == 0, s)
    }

    /// Read without macOS asking anything on the screen. `closed`: it is there, but only for whoever knows the password.
    static func quietly(_ account: String) -> (value: String?, closed: Bool) {
        if viaTool { return (get(account), false) }
        SecKeychainSetUserInteractionAllowed(false)
        defer { SecKeychainSetUserInteractionAllowed(true) }
        var q = base(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        switch SecItemCopyMatching(q as CFDictionary, &out) {
        case errSecSuccess: return ((out as? Data).flatMap { String(data: $0, encoding: .utf8) }, false)
        case errSecItemNotFound: return (nil, false)
        default: return (nil, true)
        }
    }

    static func get(_ account: String) -> String? {
        if let mine = ownOne(account) { return mine }
        if viaTool {
            let r = tool(["find-generic-password", "-s", service, "-a", account, "-w"])
            return r.ok ? r.out : nil
        }
        var q = base(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    /// Bare builds: what /usr/bin/security said, per account. Asked off the main thread: waiting for a process on
    /// it runs the run loop, and a view drawing that called this was drawn again inside itself (SwiftUI graph cycles).
    nonisolated(unsafe) private static var hasCache: [String: Bool] = [:]
    nonisolated(unsafe) private static var asking: Set<String> = []
    private static let cacheLock = NSLock()

    static func has(_ account: String) -> Bool {
        if let mine = ownOne(account) { return mine != nil }
        // Without -w the tool only looks the item up and never touches the secret, so this never prompts.
        if viaTool {
            cacheLock.lock(); defer { cacheLock.unlock() }
            if let known = hasCache[account] { return known }
            if !asking.contains(account) {
                asking.insert(account)
                DispatchQueue.global(qos: .utility).async {
                    let ok = tool(["find-generic-password", "-s", service, "-a", account]).ok
                    cacheLock.lock(); hasCache[account] = ok; asking.remove(account); cacheLock.unlock()
                }
            }
            return false
        }
        var q = base(account)
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }

    static func delete(_ account: String) {
        guard writes else { keep(account, nil); return }
        SecItemDelete(base(account) as CFDictionary)
    }
}

struct VPSMachine: Identifiable, Hashable {
    var id: String { key }
    var key: String
    var state: String
    var display: String?
    var size: String?
}

/// The Humanlike Agents VPS (Cloudflare Containers with Claude Code and Codex installed), over its HTTPS API.
/// Sessions run there turn by turn through the machine daemon's streamed exec.
@MainActor
final class AgentsVPS: ObservableObject {
    static let keyName = "agents-vps-project-key"
    static let defaultURL = "https://humanlike-agents.mmkontis.workers.dev"

    @Published var url: String { didSet { UserDefaults.standard.set(url, forKey: "vpsURL") } }
    @Published var machines: [VPSMachine] = []
    @Published var status = ""
    @Published var busy = false
    @Published var hasKey = SecretStore.has(AgentsVPS.keyName)

    let owner = "coworker-code-" + NSUserName()

    init() {
        url = UserDefaults.standard.string(forKey: "vpsURL") ?? Self.defaultURL
    }

    var key: String? {
        let r = SecretStore.quietly(Self.keyName)
        guard r.closed else { return r.value }
        mendKey()
        return SecretStore.quietly(Self.keyName).value ?? SecretStore.get(Self.keyName)
    }

    /// One the app may not read (another program wrote it) is taken from this Mac's env files again, once, so macOS needn't ask you for it.
    /// Also as the app starts, so it is in order before anybody needs it. Asks nothing on the screen.
    func mendKey() {
        guard !renewed, SecretStore.quietly(Self.keyName).closed else { return }
        renewed = true
        _ = importFromEnvFiles()
    }
    private var renewed = false

    /// Finds HUMANLIKE_AGENTS_KEY / _URL in the HumanlikeAI env files and saves the key to the Keychain.
    func importFromEnvFiles() -> Bool {
        let root = Paths.home + "/Projects/HumanlikeAI"
        var files = [root + "/Humanlike-node/.env.local", root + "/.env.local"]
        if let wt = try? FileManager.default.contentsOfDirectory(atPath: root + "/.claude/worktrees") {
            files += wt.sorted().map { "\(root)/.claude/worktrees/\($0)/Humanlike-node/.env.local" }
        }
        for f in files {
            guard let text = try? String(contentsOfFile: f, encoding: .utf8) else { continue }
            var foundKey: String?, foundURL: String?
            for line in text.split(separator: "\n") {
                let l = line.trimmingCharacters(in: .whitespaces)
                func value(_ name: String) -> String? {
                    guard l.hasPrefix(name + "=") else { return nil }
                    return String(l.dropFirst(name.count + 1)).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                }
                if let v = value("HUMANLIKE_AGENTS_KEY"), !v.isEmpty { foundKey = v }
                if let v = value("HUMANLIKE_AGENTS_URL"), !v.isEmpty { foundURL = v }
            }
            if let k = foundKey {
                SecretStore.set(Self.keyName, k)
                if let u = foundURL { url = u }
                hasKey = true
                status = "Connected with the project key from \(Paths.tilde(f))."
                return true
            }
        }
        status = "No HUMANLIKE_AGENTS_KEY found in the HumanlikeAI env files."
        return false
    }

    func setKey(_ k: String) {
        SecretStore.set(Self.keyName, k.trimmed)
        hasKey = true
    }

    func forget() {
        SecretStore.delete(Self.keyName)
        hasKey = false
        machines = []
    }

    func refresh() async {
        guard let key else { status = "Add the project key first."; return }
        busy = true
        defer { busy = false }
        do {
            let r = try await Self.call(url, key, "GET", "/v1/machines?owner=" + owner)
            let rows = (r as? [Any]) ?? ((r as? JSON)?.a("machines")) ?? ((r as? JSON)?.a("rows")) ?? []
            machines = rows.compactMap { $0 as? JSON }.compactMap { m in
                guard let k = m.s("key") ?? m.s("id") else { return nil }
                return VPSMachine(key: k, state: m.s("state") ?? "unknown", display: m.s("display"), size: m.s("size"))
            }
            status = machines.isEmpty ? "Connected. No machines yet; one starts with the first VPS chat." : "Connected."
        } catch {
            status = error.localizedDescription
        }
    }

    /// What a machine is started with. The key is that of the service's owner, so its limits for guests don't hold (`admin`): so many hours
    /// a day, so many starts an hour, so many minutes a run. It still sleeps once nothing has run on it for `idleMinutes`.
    nonisolated static func wake(owner: String, size: Any, idleMinutes: Int, waitSeconds: Int) -> JSON {
        ["owner": owner, "admin": true, "display": "headless", "size": size, "persist": "disk", "idleMinutes": idleMinutes, "waitSeconds": waitSeconds]
    }

    /// Starts or wakes a machine and waits until it is ready.
    func ensure(_ machine: String) async throws {
        guard let key else { throw EngineError("Connect the Agents VPS first (Accounts › Agents VPS).") }
        let body = Self.wake(owner: owner, size: "standard-2", idleMinutes: 30, waitSeconds: 120)
        _ = try await Self.call(url, key, "POST", "/v1/machines/" + machine, body: body, timeout: 150)
    }

    func sleep(_ machine: String) async {
        guard let key else { return }
        _ = try? await Self.call(url, key, "POST", "/v1/machines/\(machine)/sleep", body: [String: Any]())
        await refresh()
    }

    /// One shell command on the machine, with its output streamed back line by line.
    func run(_ machine: String, _ cmd: String, env: [String: String] = [:]) -> AsyncThrowingStream<JSON, Error> {
        Self.exec(url, key ?? "", machine: machine, cmd: cmd, env: env)
    }

    nonisolated static func call(_ base: String, _ key: String, _ method: String, _ path: String, body: Any? = nil,
                                 timeout: TimeInterval = 60) async throws -> Any {
        guard let u = URL(string: base + path) else { throw EngineError("Bad VPS address.") }
        var r = URLRequest(url: u)
        r.httpMethod = method
        r.timeoutInterval = timeout
        r.setValue("Bearer " + key, forHTTPHeaderField: "authorization")
        if let body {
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
            r.setValue("application/json", forHTTPHeaderField: "content-type")
        }
        let (data, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        guard (200..<300).contains(code) else {
            let j = obj as? JSON
            let msg = j?.s("message") ?? j?.s("error") ?? j?.d("error")?.s("message") ?? "HTTP \(code)"
            throw EngineError("Agents VPS: \(msg)")
        }
        return obj ?? NSNull()
    }

    nonisolated static func exec(_ base: String, _ key: String, machine: String, cmd: String, env: [String: String]) -> AsyncThrowingStream<JSON, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                do {
                    guard let u = URL(string: "\(base)/v1/machines/\(machine)/api/exec") else { throw EngineError("Bad VPS address.") }
                    var r = URLRequest(url: u)
                    r.httpMethod = "POST"
                    r.timeoutInterval = 3700
                    r.setValue("Bearer " + key, forHTTPHeaderField: "authorization")
                    r.setValue("application/json", forHTTPHeaderField: "content-type")
                    r.httpBody = try JSONSerialization.data(withJSONObject: ["cmd": cmd, "env": env, "timeout_ms": 3_600_000, "stream": true] as JSON)
                    let (bytes, resp) = try await URLSession.shared.bytes(for: r)
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    guard code == 200 else { throw EngineError("Agents VPS exec failed (HTTP \(code)).") }
                    for try await line in bytes.lines {
                        if let j = JSONText.decode(line) { cont.yield(j) }
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    /// Removes a machine and its disk; returns false when the service refuses (then it is only put to sleep).
    func delete(_ machine: String) async -> Bool {
        guard let key else { return false }
        let ok = (try? await Self.call(url, key, "DELETE", "/v1/machines/" + machine)) != nil
        if !ok { await sleep(machine) } else { await refresh() }
        return ok
    }

    // MARK: Codex sign-in on the machine

    struct DeviceCode: Equatable {
        var url: String
        var code: String
    }

    /// Marks a VPS Codex account as signed in (the sign-in itself stays on the machine; nothing secret is kept here).
    nonisolated static func codexMarker(_ accountId: String) -> String { "vps-codex-signed-in:" + accountId }

    /// Signs a Codex profile in on the machine itself with ChatGPT's one-time code: you approve it in your browser,
    /// and the sign-in stays on the machine's disk; this Mac never holds it. `onCode` gets the link and code to show.
    func addCodexAccount(name: String, machine: String, progress: @escaping @MainActor (String) -> Void,
                         onCode: @escaping @MainActor (DeviceCode) -> Void) async -> Account? {
        let slug = name.lowercased().filter { $0.isLetter || $0.isNumber }
        let home = "~/.codex-" + (slug.isEmpty ? "vps" : slug)
        let qh = Launcher.qPath(home)
        do {
            progress("Waking the VPS machine “\(machine)”…")
            try await ensure(machine)
        } catch {
            progress(error.localizedDescription)
            return nil
        }
        progress("Starting the ChatGPT sign-in on the machine…")
        var output = "", exit: Int32 = -1, shown = false
        do {
            for try await chunk in run(machine, "mkdir -p \(qh) && CODEX_HOME=\(qh) codex login --device-auth < /dev/null") {
                if let o = chunk.s("stdout") ?? chunk.s("stderr") {
                    output += o
                    if !shown, let code = Self.deviceCode(Self.clean(output)) {
                        shown = true
                        onCode(code)
                        progress("Enter the code on the sign-in page, as the ChatGPT account you want on the VPS. It expires in 15 minutes.")
                    }
                }
                if let c = chunk.n("exit_code") { exit = Int32(c) }
            }
        } catch {
            progress(error.localizedDescription)
            return nil
        }
        guard exit == 0 else {
            let tail = Self.clean(output).trimmed.suffixClipped(300)
            progress("The sign-in didn't finish. " + (tail.localizedCaseInsensitiveContains("device") && tail.localizedCaseInsensitiveContains("enable")
                ? "Turn on device code sign-in for Codex in ChatGPT › Settings › Security, then try again. " : "") + tail)
            return nil
        }
        // Which ChatGPT account it is: only the email and plan are read from the sign-in, on the machine.
        let who = """
        CODEX_HOME=\(qh) python3 - <<'PY'
        import base64, json, os
        d = json.load(open(os.path.join(os.environ["CODEX_HOME"], "auth.json")))
        t = ((d.get("tokens") or {}).get("id_token") or "").split(".")
        c = json.loads(base64.urlsafe_b64decode(t[1] + "=" * (-len(t[1]) % 4))) if len(t) > 1 else {}
        print(c.get("email", ""), (c.get("https://api.openai.com/auth") or {}).get("chatgpt_plan_type", ""))
        PY
        """
        var email: String?, plan: String?
        do {
            var out = ""
            for try await chunk in run(machine, who) { if let o = chunk.s("stdout") { out += o } }
            let parts = out.trimmed.split(separator: " ").map(String.init)
            if let e = parts.first, e.contains("@") { email = e }
            if parts.count > 1, !parts[1].isEmpty { plan = parts[1] }
        } catch {}
        var a = Account(id: "codex:vps:\(machine):\(home)", provider: .codex, home: home, host: "vps:" + machine,
                        name: "\(name.trimmed.isEmpty ? "Codex" : name.trimmed) on VPS")
        a.email = email
        a.plan = plan
        if let email, let local = AppModel.shared.accounts.accounts.first(where: {
            $0.provider == .codex && !$0.isVPS && $0.email?.lowercased() == email.lowercased()
        }) {
            a.limitsFrom = local.id
        }
        SecretStore.set(Self.codexMarker(a.id), ISO8601DateFormatter().string(from: Date()))
        progress("Signed in on \(machine)\(email.map { " as \($0)" } ?? ""). \(a.label) is ready.")
        return a
    }

    nonisolated static func deviceCode(_ text: String) -> DeviceCode? {
        guard let u = text.range(of: #"https://\S*device\S*"#, options: .regularExpression),
              let c = text.range(of: #"\b[A-Z0-9]{4,5}-[A-Z0-9]{4,6}\b"#, options: .regularExpression) else { return nil }
        return DeviceCode(url: String(text[u]), code: String(text[c]))
    }

    /// Revokes a Codex sign-in on the machine (codex logout) and forgets it here.
    func signOutCodex(_ a: Account) async {
        if let machine = a.vpsMachine, (try? await ensure(machine)) != nil {
            do { for try await _ in run(machine, "CODEX_HOME=\(Launcher.qPath(a.home)) codex logout < /dev/null") {} } catch {}
        }
        SecretStore.delete(Self.codexMarker(a.id))
    }

    // MARK: Claude sign-in for VPS runs

    nonisolated static func tokenName(_ accountId: String) -> String { "vps-claude-token:" + accountId }

    /// Runs `claude setup-token` for a local profile (browser sign-in, under a pseudo-terminal because it draws a
    /// terminal UI), keeps the long-lived token in this Mac's Keychain, and adds a VPS account that uses it.
    func addClaudeAccount(from local: Account, machine: String, progress: @escaping @MainActor (String) -> Void) async -> Account? {
        guard let claude = Shell.which("claude") else { progress("Claude Code CLI not found."); return nil }
        var env = Shell.baseEnv()
        if !local.isDefaultHome { env["CLAUDE_CONFIG_DIR"] = local.home }
        env["COLUMNS"] = "400"
        let p = LineProcess(Launch(exe: "/usr/bin/script", args: ["-q", "/dev/null", claude, "setup-token"], env: env, cwd: nil))
        var output = ""
        progress("Opening the Anthropic sign-in in your browser. Sign in as \(local.email ?? local.name)…")
        let token: String? = await withCheckedContinuation { cont in
            p.onLine = { line in output += line + "\n" }
            p.onExit = { _ in cont.resume(returning: Self.extractToken(output)) }
            do { try p.start() } catch { cont.resume(returning: nil) }
        }
        guard let token else {
            progress("No token came back. " + Self.clean(output).suffixClipped(300))
            return nil
        }
        var a = Account(id: "claude:vps:\(machine):\(local.id)", provider: .claude, home: "~/.claude", host: "vps:" + machine,
                        name: "\(local.name) on VPS")
        a.email = local.email
        a.org = local.org
        a.plan = local.plan
        a.limitsFrom = local.id
        SecretStore.set(Self.tokenName(a.id), token)
        progress("Token saved in this Mac's Keychain. \(a.label) is ready.")
        return a
    }

    nonisolated static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: #"\u001B\[[0-9;?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\u001B\][^\u0007]*\u0007"#, with: "", options: .regularExpression)
    }

    nonisolated static func extractToken(_ raw: String) -> String? {
        let text = clean(raw)
        var region = text
        if let a = text.range(of: "Your OAuth token") {
            region = String(text[a.upperBound...])
            if let b = region.range(of: "Store this token") { region = String(region[..<b.lowerBound]) }
        }
        // The terminal may wrap the token over several lines: join them before matching.
        let joined = region.components(separatedBy: .whitespacesAndNewlines).joined()
        guard let r = joined.range(of: #"sk-ant-[A-Za-z0-9_\-]{20,}"#, options: .regularExpression) else { return nil }
        return String(joined[r])
    }
}
