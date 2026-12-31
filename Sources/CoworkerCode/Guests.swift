import SwiftUI
import AppKit

// Guests: people you let work on your API credit, up to an amount you set (server/guests). You give a mail address or a link, they
// prove their address with a code by mail, and their Claude Code asks through guest.humanlike.co, which holds the API key, counts
// what each answer costs and stops at the amount. Here: what the server is asked, the key on a guest's Mac and their profile.
// GuestsTab.swift is the host's page, GuestJoin.swift the guest's way in.
//
// A subscription is never lent: Anthropic gives each person their own sign-in. A guest who should work on one gets a seat of their own.

enum Guests {
    static let site = URL(string: ProcessInfo.processInfo.environment["COWORKER_CODE_GUESTS"] ?? "https://guest.humanlike.co")!
    /// Where a seat is given and taken back.
    static let members = URL(string: "https://claude.ai/admin-settings/members")!

    struct Trouble: LocalizedError {
        var status = 0
        var text: String
        var errorDescription: String? { text }
    }

    nonisolated static func call(_ path: String, _ body: JSON? = nil, key: String? = nil) async throws -> JSON {
        var r = URLRequest(url: site.appendingPathComponent(path))
        r.timeoutInterval = 20
        r.cachePolicy = .reloadIgnoringLocalCacheData
        if let body {
            r.httpMethod = "POST"
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let key { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let (data, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0, j = JSONText.decode(data) ?? [:]
        guard code == 200 else { throw Trouble(status: code, text: j.s("error").flatMap { $0.contains(" ") ? $0 : nil } ?? "That didn't work (\(code)). Try again.") }
        return j
    }

    /// "$20", "$3.20".
    nonisolated static func money(_ d: Double) -> String {
        let r = (d * 100).rounded() / 100
        return r == r.rounded() ? "$\(Int(r))" : String(format: "$%.2f", r)
    }

    // MARK: the profile on a guest's Mac

    nonisolated private static let folder = "claude-guest-"
    /// Its number stands in the folder's name, so it is the same one when a guest comes in again.
    nonisolated static func home(_ id: String) -> String { CoworkerProfiles.folder + "/" + folder + id.replacingOccurrences(of: "-", with: "").prefix(12) }
    nonisolated static func isGuest(_ a: Account) -> Bool { a.provider == .claude && a.host == nil && isGuest(id: a.id) }
    nonisolated static func isGuest(id: String) -> Bool { id.hasPrefix("claude:") && id.contains("/" + folder) }
    nonisolated static func number(_ a: Account) -> String? { isGuest(a) ? JSONText.read(a.home + "/guest.json")?.s("id") : nil }

    /// The profile's settings: Claude Code asks through the guest server and reads the key from the Keychain. Nothing of another way in
    /// that the main profile has comes along: it would be used in place of the guest's.
    nonisolated static func settings(_ base: JSON, id: String, site: URL = site) -> JSON {
        var s = base, env = base.d("env") ?? [:]
        for k in env.keys where k.hasPrefix("ANTHROPIC_") || k.hasPrefix("CLAUDE_CODE_USE_") || k == "CLAUDE_CODE_OAUTH_TOKEN" { env[k] = nil }
        env["ANTHROPIC_BASE_URL"] = site.absoluteString
        s["env"] = env
        s["apiKeyHelper"] = "/usr/bin/security find-generic-password -s \(GuestKey.service) -a \(id) -w"
        for k in ["forceLoginMethod", "forceLoginOrgUUID", "awsAuthRefresh", "awsCredentialExport"] { s[k] = nil }
        return s
    }

    /// What is left, as one limit that never resets. It stands with the long ones: a guest's chats stop when it is used up.
    nonisolated static func reading(_ j: JSON, now: Date = Date()) -> LimitSnapshot {
        guard let budget = j.n("budget"), let spent = j.n("spent"), budget > 0 else { return .failure("The guest server didn't say what is left.") }
        let left = max(0, budget - spent)
        // Two cents are not enough for an answer.
        let used = left < 0.02 ? 100 : min(100, spent / budget * 100)
        return LimitSnapshot(at: now, windows: [LimitWindow(key: "guest_credit", label: "Credit", used: used, resetsAt: nil, minutes: 43_200)],
                             plan: "\(money(left)) of \(money(budget)) left", status: "allowed", error: nil, source: "guest")
    }

    nonisolated static func fetch(_ a: Account) async -> LimitSnapshot {
        guard let id = number(a), let key = await GuestKey.read(id) else { return .failure("The guest key is gone (401). Open your invite again.") }
        do { return reading(try await call("v1/guest", key: key)) }
        catch let e as Trouble { return .failure(e.status == 401 ? "Your time as a guest is over (401)." : e.text) }
        catch { return .failure(error.localizedDescription) }
    }

    /// Makes or renews the profile and puts the key in the Keychain.
    @MainActor static func settle(id: String, key: String, host: String) async throws -> Account {
        guard id.range(of: #"^[0-9a-f-]{36}$"#, options: .regularExpression) != nil, key.range(of: #"^pg_[0-9a-f]{32}_[\w-]{20,64}$"#, options: .regularExpression) != nil
        else { throw Trouble(text: "The guest server sent something unknown.") }
        guard await GuestKey.save(id, key) else { throw Trouble(text: "The key couldn't be put into the Keychain.") }
        let home = home(id)
        ProfileSeed.mirrorMain(into: home)
        ProfileSeed.write(settings(JSONText.read(home + "/settings.json") ?? [:], id: id), to: home + "/settings.json")
        ProfileSeed.write(["id": id, "host": host], to: home + "/guest.json")
        let a = Account(id: "claude:" + home, provider: .claude, home: home, host: nil, name: "Guest of \(host)")
        let m = AppModel.shared
        await m.accounts.addSaved(a)
        await m.usage.refresh(a)
        return m.accounts.account(a.id) ?? a
    }
}

/// Keys in the Keychain, written and read by the system's own tool, which Claude Code uses too: so macOS never asks about them.
enum GuestKey {
    static let service = "polyamorous-guest"

    static func read(_ id: String) async -> String? { await get(service, id) }
    /// The key of the line to your phone: who has it is the host.
    static func host() async -> String? { await get("polyamorous-link", "mac") }

    private static func get(_ service: String, _ account: String) async -> String? {
        let r = await Shell.run("/usr/bin/security", ["find-generic-password", "-s", service, "-a", account, "-w"], timeout: 10)
        return r.ok ? r.out.trimmed.nilIfEmpty : nil
    }

    /// Told through its input, never on a command line, where other programs could read it.
    static func save(_ id: String, _ key: String) async -> Bool {
        // The tool ends well also when what it was told went wrong: read back.
        guard await write(id, key) else { return false }
        return await read(id) == key
    }
    private static func write(_ id: String, _ key: String) async -> Bool {
        await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process(), input = Pipe()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
                p.arguments = ["-i"]
                p.standardInput = input
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                guard (try? p.run()) != nil else { return c.resume(returning: false) }
                input.fileHandleForWriting.write(Data("add-generic-password -U -s \(service) -a \(id) -l \"Polyamorous Guest\" -w \(key)\n".utf8))
                try? input.fileHandleForWriting.close()
                p.waitUntilExit()
                c.resume(returning: p.terminationStatus == 0)
            }
        }
    }

    static func forget(_ id: String) {
        Task.detached { _ = await Shell.run("/usr/bin/security", ["delete-generic-password", "-s", service, "-a", id], timeout: 10) }
    }
}

// MARK: - The host's list

struct Guest: Identifiable, Equatable {
    enum State: String { case open, late, came = "in", ended }
    var id: String
    var name: String? = nil
    var email: String?
    /// A Claude seat of their own, for so many months; else API credit.
    var seat = false
    var budget = 0.0, spent = 0.0, months = 0
    var state: State
    var ends: Date?, joined: Date?, last: Date?, until: Date?

    /// What the list calls them.
    var title: String { name ?? email ?? "Link" }
    var left: Double { max(0, budget - spent) }
    var out: Bool { !seat && state == .came && left < 0.02 }
    var over: Bool { seat && state == .came && until.map { $0 < Date() } == true }

    /// The line under the name.
    func words(now: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "d MMM"
        func day(_ d: Date?) -> String { d.map { f.string(from: $0) } ?? "" }
        switch state {
        case .open: return with(email == nil ? "Whoever opens the link first, until \(day(ends))" : "Invited, until \(day(ends))")
        case .late: return "Nobody came in, and the link is over"
        case .came where seat: return over ? "The seat was until \(day(until)). Take it back on claude.ai" : "Claude seat until \(day(until))"
        case .came: return with(out ? "Used up, \(Guests.money(spent)) spent" : last.map { "\(Guests.money(spent)) spent, last answer \(Dates.ago($0, now: now))" } ?? "Came in \(day(joined)), nothing asked yet")
        case .ended: return with(seat ? "Ended" : "Ended, \(Guests.money(spent)) spent")
        }
    }
    /// The address stands behind a name, where both are known.
    private func with(_ t: String) -> String { name == nil ? t : [email, t].compactMap { $0 }.joined(separator: " · ") }

    /// "Nick nick@example.com", also as mail programs write it: "Nick Berg <nick@example.com>". Without an address in it, all of it is taken for one.
    static func read(_ text: String) -> (name: String?, email: String) {
        let t = text.trimmed
        guard let r = t.range(of: #"[^\s@<>"',;]+@[^\s@<>"',;]+"#, options: .regularExpression) else { return (nil, t) }
        let name = (t[..<r.lowerBound] + " " + t[r.upperBound...]).components(separatedBy: CharacterSet(charactersIn: "<>\"',;").union(.whitespacesAndNewlines)).filter { !$0.isEmpty }.joined(separator: " ")
        return (name.nilIfEmpty, String(t[r]))
    }
}

extension Guest {
    init?(_ j: JSON) {
        guard let id = j.s("id"), let state = State(rawValue: j.s("state") ?? "") else { return nil }
        self.init(id: id, name: j.s("name")?.trimmed.nilIfEmpty, email: j.s("email"), seat: j.s("pays") == "seat", budget: j.n("budget") ?? 0, spent: j.n("spent") ?? 0, months: Int(j.n("months") ?? 0), state: state,
                  ends: Dates.epoch(j.n("ends")), joined: Dates.epoch(j.n("joined")), last: Dates.epoch(j.n("last")), until: Dates.epoch(j.n("until")))
    }
}

@MainActor
final class GuestList: ObservableObject {
    static let shared = GuestList()
    @Published var guests: [Guest] = []
    @Published private(set) var busy = false
    /// What was just done, or what went wrong.
    @Published var note: (text: String, bad: Bool)?
    private var offline = false
    /// A check has one of its own.
    var clipboard = NSPasteboard.general
    /// The links of invites nobody took yet. The server knows only their hash, so they are kept here.
    private(set) var links: [String: String] = [:]
    private let file = Paths.support.appendingPathComponent("guest-links.json")

    init() { links = (JSONText.read(file.path) as? [String: String]) ?? [:] }

    /// Only a Mac with the line to your phone is known to the server as a host's.
    static var canHost: Bool { PhoneLink.installed || shared.offline }

    func setForTests(_ list: [Guest], links: [String: String] = [:], note: (String, Bool)? = nil) { offline = true; guests = list; self.links = links; self.note = note.map { (text: $0.0, bad: $0.1) } }

    var count: Int { guests.filter { $0.state != .ended && $0.state != .late }.count }

    func refresh() async {
        guard !offline, let key = await GuestKey.host() else { return }
        do {
            take(try await Guests.call("host/guests", key: key))
            if note?.bad == true { note = nil }
        } catch { say(Self.why(error), bad: true) }
    }

    private func take(_ j: JSON) {
        let list = ((j.a("guests") as? [JSON]) ?? []).compactMap(Guest.init)
        if list != guests { guests = list }
        // A link that was taken, or is over, is of no use any more.
        let open = Set(list.filter { $0.state == .open }.map(\.id))
        if links.keys.contains(where: { !open.contains($0) }) { links = links.filter { open.contains($0.key) }; keep() }
    }

    func say(_ text: String, bad: Bool = false) { note = (text: text, bad: bad) }
    private func keep() { ProfileSeed.write(links, to: file.path) }
    private static func why(_ e: Error) -> String { (e as? Guests.Trouble)?.text ?? "The guest server can't be reached. Try again." }

    /// True when the invite was made. With an address it goes there by mail; without one the link is on the clipboard.
    func invite(name: String? = nil, email: String, seat: Bool, amount: Double) async -> Bool {
        guard !busy, !offline else { return false }
        busy = true
        defer { busy = false }
        guard let key = await GuestKey.host() else { say("This Mac isn't known to the guest server.", bad: true); return false }
        var b: JSON = ["pays": seat ? "seat" : "api", "from": Onboarding.userName.isEmpty ? Onboarding.suggestedName : Onboarding.userName]
        b[seat ? "months" : "budget"] = amount
        if !email.isEmpty { b["email"] = email }
        if let name { b["name"] = name }
        do {
            let j = try await Guests.call("host/guests", b, key: key)
            guard let g = j.d("guest").flatMap(Guest.init), let link = j.s("link") else { throw Guests.Trouble(text: "The guest server sent something unknown.") }
            links[g.id] = link
            keep()
            guests.insert(g, at: 0)
            if email.isEmpty { copy(link); say("Link copied. It works for one person, for 14 days.") }
            else if j.b("sent") == true { say("Invite sent to \(name ?? email).") }
            else { copy(link); say("The mail didn't go out. The link is copied, so you can send it yourself.", bad: true) }
            return true
        } catch { say(Self.why(error), bad: true); return false }
    }

    func copy(_ link: String) {
        clipboard.clearContents()
        clipboard.setString(link, forType: .string)
    }

    func more(_ g: Guest, _ dollars: Double) { change(g, ["budget": min(1000, g.budget + dollars)], "\(g.name ?? g.email ?? "The guest") has \(Guests.money(min(1000, g.budget + dollars))) now.") }
    func rename(_ g: Guest, _ name: String) { change(g, ["name": name.trimmed], nil) }
    /// An invite is taken back, a guest is out at once, and one who is out already is put away.
    func end(_ g: Guest) { change(g, ["end": true], nil) }

    private func change(_ g: Guest, _ b: JSON, _ said: String?) {
        guard !offline else { return }
        Task {
            guard let key = await GuestKey.host() else { return }
            do { _ = try await Guests.call("host/guests/\(g.id)", b, key: key); if let said { say(said) } } catch { say(Self.why(error), bad: true); return }
            await refresh()
        }
    }
}
