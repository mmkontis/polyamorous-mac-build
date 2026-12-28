import AppKit
import CryptoKit

// The apps of our own server (docs/integrations/PLAN.md): what the page Apps lists and what a job can start from. It is asked
// through the Humanlike server this Mac's agents use already (HumanlikeMCP.swift), so there is no sign-in of its own, and an
// app added here is there for every agent that uses that server, in its next chat. The last answer and the logos are kept in
// the data folder, so the page is there without a network too.

struct CatalogApp: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var category = ""
    var logo: String?
    var color: String?
    var on = false
    var needsAccount = false
    /// Whose accounts it works with ("alex@harbor.example"), or could: they are signed in on humanlike.co.
    var accounts: [String] = []
    var tools = 0
    /// Those of its tools that only read. A job that other people's words start may use these without asking you.
    var reads: [String] = []
    var connect: String?
    /// It works, as a teammate whose name you aren't told: their server, their account.
    var unseen: Bool?

    /// Added, but nobody is signed in: its tools would fail.
    var waitsForSignIn: Bool { on && needsAccount && accounts.isEmpty && unseen != true }
}

/// Something that happens in an app and can start a job.
struct CatalogEvent: Codable, Identifiable, Hashable {
    struct Field: Codable, Hashable, Identifiable {
        var key: String
        var label: String
        var required = false
        var id: String { key }
    }
    var id: String
    var name: String
    var app: String
    var appName: String
    var fields: [Field] = []
    /// A public feed: it needs no account.
    var open = false
    var account: String?
    /// Looked for every so many minutes; nil when the app tells our server at once.
    var everyMinutes: Int?
    var logo: String?
    /// Where to sign in, while there is no account.
    var connect: String?

    var ready: Bool { open || account != nil }
}

struct Catalog: Codable, Equatable {
    var apps: [CatalogApp] = []
    var events: [CatalogEvent] = []
    /// The Humanlike server the apps are on, and whether you may change it.
    var server = ""
    var canChange = false
    /// Somebody else can use it too, and with it the accounts on it. `page`: where its owner says who.
    var shared = false
    var page: String?
    /// Why nothing outside can start a job here, and whether you can end that yourself (onlyMine).
    var noJobs: String?
    var yours = false
    /// Jobs that something outside starts aren't switched on for you yet. Only an answer that says so counts.
    var off: Bool?
    /// It can be asked for a few of its apps only. Without that, a job started by other people's words gets none.
    var limitsApps = false
    var origin = ""
    var accountsPage: String?
    var at = Date()

    /// The server's answer. What it calls things is shown as it is, without the characters nobody sees.
    static func read(_ j: JSON, at now: Date = Date()) -> Catalog? {
        guard (j.n("v") ?? 0) >= 1, let apps = j.a("apps") else { return nil }
        func line(_ s: String?) -> String { OutsideQuestion.plain((s ?? "").replacingOccurrences(of: "\n", with: " ")).trimmed.clipped(80) }
        var c = Catalog(), seen = Set<String>()
        c.at = now
        c.origin = j.s("origin") ?? ""
        c.accountsPage = j.s("accounts_url")
        c.limitsApps = j.b("limits_apps") ?? false
        c.server = line(j.d("server")?.s("name"))
        c.canChange = j.d("server")?.b("can_change") ?? false
        c.shared = j.d("server")?.b("shared") ?? false
        c.page = j.d("server")?.s("page")
        c.noJobs = OutsideQuestion.plain(j.d("no_jobs")?.s("why") ?? "").trimmed.clipped(200).nilIfEmpty
        c.yours = j.d("no_jobs")?.b("yours") ?? false
        c.off = j.b("off")
        c.apps = apps.compactMap { one in
            guard let a = one as? JSON, let id = a.s("id"), !id.isEmpty, seen.insert(id).inserted, case let name = line(a.s("name")), !name.isEmpty else { return nil }
            return CatalogApp(id: id, name: name, category: line(a.s("category")), logo: a.s("logo"), color: a.s("color"), on: a.b("on") ?? false,
                              needsAccount: a.b("needs_account") ?? false, accounts: (a.a("accounts") as? [String] ?? []).map(line).filter { !$0.isEmpty },
                              tools: Int(a.n("tools") ?? 0), reads: a.a("reads") as? [String] ?? [], connect: a.s("connect_url"), unseen: a.b("unseen_account"))
        }
        c.events = (j.a("events") ?? []).compactMap { one in
            guard let e = one as? JSON, let id = e.s("id"), !id.isEmpty, seen.insert("event " + id).inserted, let app = e.s("app"),
                  case let (name, appName) = (line(e.s("name")), line(e.s("app_name"))), !name.isEmpty, !appName.isEmpty else { return nil }
            let fields = (e.a("fields") as? [JSON] ?? []).compactMap { f in
                f.s("key").map { CatalogEvent.Field(key: $0, label: line(f.s("label")).nilIfEmpty ?? $0, required: f.b("required") ?? false) }
            }
            return CatalogEvent(id: id, name: name, app: app, appName: appName, fields: fields, open: !e.keys.contains("account"),
                                // Without a name: there is one, but this link isn't told whose.
                                account: e.s("account").map { line($0).nilIfEmpty ?? "Signed in" }, everyMinutes: e.n("every_minutes").map { Int($0) }, logo: e.s("logo"), connect: e.s("connect_url"))
        }
        return c
    }

    /// An address on the server's own site, and no other: what an answer names is opened in your browser, or loaded.
    func own(_ link: String?) -> URL? {
        guard let link, let u = URL(string: link), let o = URL(string: origin), let host = u.host, host == o.host, u.port == o.port,
              u.scheme == "https" || (u.scheme == "http" && ["127.0.0.1", "localhost"].contains(host)) else { return nil }
        return u
    }

    /// What the button beside an app does. nil: only somebody else can do anything about it.
    enum Step { case add, remove, signIn }
    func step(_ a: CatalogApp) -> Step? { !canChange ? nil : a.waitsForSignIn ? .signIn : a.on ? .remove : .add }

    func app(_ id: String) -> CatalogApp? { apps.first { $0.id == id } }
    func event(_ id: String?) -> CatalogEvent? { events.first { $0.id == id } }
    func events(of app: String) -> [CatalogEvent] { events.filter { $0.app == app } }

    /// What is on, then the rest, as the server orders them. `query`: only these.
    func split(_ query: String) -> (on: [CatalogApp], off: [CatalogApp]) {
        let words = query.lowercased().split(separator: " ").map(String.init)
        let hits = apps.filter { a in words.allSatisfy { w in a.name.lowercased().contains(w) || a.category.lowercased().contains(w) || a.id.contains(w) } }
        return (hits.filter(\.on), hits.filter { !$0.on })
    }

    /// Said on the page when you can use the apps and not change them. Not who can: an app kept for Humanlike's own people
    /// keeps the server's owner from it too.
    var onlyToUse: String? { canChange || server.isEmpty ? nil : "You can use the apps of \(server), but not change them." }

    /// The app a job waits for, when it can start one and has nothing for agents: a run can't answer there.
    func cantAnswer(_ t: JobTrigger) -> String? { t.kind == .event && !apps.isEmpty && t.app.map { app($0) == nil } == true ? t.appName : nil }

    /// The apps that can start a job, once each, in the server's order.
    var eventApps: [CatalogEvent] {
        var seen = Set<String>()
        return events.filter { seen.insert($0.app).inserted }
    }
}

/// An app's logo as it comes from the server.
struct AppMark {
    let image: NSImage
    /// Nothing in it is light enough to be seen on the dark page: it is drawn in white there.
    let dark: Bool
    /// It fills its square to the corners, so it gets round ones.
    let square: Bool

    static func look(_ d: Data) -> AppMark? {
        guard let i = NSImage(data: d), i.isValid, i.size.width > 0, i.size.height > 0 else { return nil }
        let n = 32
        guard let c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        i.draw(in: NSRect(x: 0, y: 0, width: n, height: n))
        NSGraphicsContext.restoreGraphicsState()
        guard let px = c.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var solid = 0, light = 0
        for k in 0..<(n * n) where px[k * 4 + 3] > 127 {
            let p = k * 4, a = Double(px[p + 3])
            solid += 1
            // A strong color is seen on black, however dark it counts: YouTube's red.
            if (0.2126 * Double(px[p]) + 0.7152 * Double(px[p + 1]) + 0.0722 * Double(px[p + 2])) / a > 0.24 || Double(max(px[p], px[p + 1], px[p + 2])) / a > 0.6 { light += 1 }
        }
        guard solid > 0 else { return nil }
        let corners = [(1, 1), (n - 2, 1), (1, n - 2), (n - 2, n - 2)].allSatisfy { px[($0.1 * n + $0.0) * 4 + 3] > 240 }
        return AppMark(image: i, dark: Double(light) / Double(solid) < 0.12, square: corners)
    }
}

@MainActor
final class Integrations: ObservableObject {
    static let shared = Integrations(Paths.support)

    @Published private(set) var catalog: Catalog?
    /// The Humanlike server is set up on this Mac; nil until somebody looked.
    @Published private(set) var there: Bool?
    @Published private(set) var loading = false
    /// The server couldn't be asked: what is shown is the last copy. `why`: empty until somebody looked.
    @Published private(set) var old = false
    @Published private(set) var why = ""
    /// The link to your server was refused, so no "Try again" helps: it takes a new one.
    @Published private(set) var shut = false
    @Published var problem: String?
    /// Apps being added or removed right now.
    @Published private(set) var busy: Set<String> = []
    /// The app whose sign-in page is open in your browser.
    @Published private(set) var signingIn: String?
    @Published private(set) var marks: [String: AppMark] = [:]

    /// Answers in the server's place, for the pictures and the checks.
    var stand: ((_ tool: String, _ args: JSON) async throws -> JSON)?
    var openPage: (URL) -> Void = { Browsers.open($0) }
    /// The server answers again.
    var wake: () -> Void = { MacLine.shared.retry() }

    private let file: URL, logos: URL
    private var looking: Task<Void, Never>?
    private var fetching = false
    private var watching: NSObjectProtocol?

    init(_ support: URL) {
        file = support.appendingPathComponent("integrations.json")
        logos = support.appendingPathComponent("integration-logos", isDirectory: true)
        catalog = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder.iso.decode(Catalog.self, from: $0) }
        old = catalog != nil
    }

    func app(_ id: String) -> CatalogApp? { catalog?.app(id) }
    func event(_ id: String?) -> CatalogEvent? { catalog?.event(id) }
    var added: [CatalogApp] { catalog?.apps.filter(\.on) ?? [] }

    private func call(_ tool: String, _ args: JSON = [:]) async throws -> JSON {
        if let stand { return try await stand(tool, args) }
        guard !LookShots.offline else { throw HumanlikeMCP.Failure(message: "No network in the pictures.") }
        return try await HumanlikeMCP.shared.call(tool, args)
    }

    // MARK: the list

    /// `soon`: only when the last look is more than a minute ago (a page that comes up).
    func refresh(soon: Bool = false) async {
        if soon, !old, let at = catalog?.at, Date().timeIntervalSince(at) < 60 { return }
        guard !loading else { return }
        loading = true
        defer { loading = false }
        await showKept(catalog)
        // The pictures show what they were given.
        if stand == nil, LookShots.offline { return there = there ?? false }
        there = stand != nil || HumanlikeMCP.available
        guard there == true else { return }
        if stand == nil { HumanlikeMCP.shared.look() }
        do {
            guard let c = Catalog.read(try await call("code_app_catalog")) else { throw HumanlikeMCP.Failure(message: "Your Humanlike server can't list its apps here yet.") }
            let again = shut || !why.isEmpty
            (catalog, old, problem, shut, why) = (c, false, nil, false, "")
            // What the jobs' line was refused meanwhile it needn't wait for an hour.
            if again { wake() }
            if let d = try? JSONEncoder.iso.encode(c) { try? d.write(to: file, options: .atomic) }
            Task { await fetch(c) }
        } catch {
            (old, shut) = (catalog != nil, HumanlikeMCP.shut(error))
            why = !shut && MacLine.passing(error) ? "Humanlike can't be reached." : Self.words(error)
            // With a last copy on the page, a line over it says why it is one.
            if catalog == nil { problem = Self.words(error) }
        }
    }

    static func words(_ e: Error) -> String {
        let t = e.localizedDescription
        if HumanlikeMCP.shut(e) { return "Your Humanlike link stopped working." }
        if HumanlikeMCP.off(e) { return "Your Humanlike server is switched off." }
        return t.contains("Unknown tool") ? "Your Humanlike server can't list its apps here yet." : t
    }

    /// The line that sets your server up for the agents of this Mac (Humanlike-node/plugins/custom-mcp/local-install.ts), made of
    /// the link you pasted. nil: that is no link of a Humanlike server with its key, and nothing of another address is ever run.
    nonisolated static func installer(_ pasted: String) -> String? {
        guard let (link, host) = server(pasted), !(key(link) ?? "").isEmpty, key(link) != example else { return nil }
        return "curl -fsSL https://\(host)/mcp/local.mjs -o /tmp/humanlike-mcp.mjs && node /tmp/humanlike-mcp.mjs install '\(link)'"
    }

    /// What is wrong with what you pasted. The website's first two tabs show the address alone, for apps that sign you in.
    nonisolated static func wrong(_ pasted: String) -> String {
        guard let (link, _) = server(pasted) else { return "That isn't the link of a Humanlike server. It begins with https://api.humanlike.co/mcp/" }
        return key(link) == example ? "That is only an example. Under Use MCP choose Create link first." : "The key is missing in it. Under Use MCP choose Other, then copy the link again."
    }

    /// The link of a Humanlike server in it, alone or in the lines the website shows for Cursor and Other.
    private nonisolated static func server(_ pasted: String) -> (link: String, host: String)? {
        guard let r = pasted.range(of: "https://[A-Za-z0-9._~:/?&=%+-]+", options: .regularExpression), case let l = String(pasted[r]), let u = URLComponents(string: l), let host = u.host,
              host == "humanlike.co" || host.hasSuffix(".humanlike.co"), u.port == nil, u.user == nil, u.path.hasPrefix("/mcp/") else { return nil }
        // Alone, all of it has to be the link: one with something else in it is none.
        return pasted.trimmed.hasPrefix("https://") && pasted.trimmed != l ? nil : (l, host)
    }
    private nonisolated static func key(_ link: String) -> String? { URLComponents(string: link)?.queryItems?.first { $0.name == "key" }?.value }
    /// What the website shows in the place of a key it can't show.
    private nonisolated static let example = "human_mcp_YOUR_TOKEN"
    static let ownPage = URL(string: "https://humanlike.co/coworker/dashboard/mcps")!

    // MARK: adding and removing

    func add(_ a: CatalogApp) async {
        let went = await change(a, "mcp_app_add") { $0.on = true }
        // Straight on to the sign-in: added without one, it would fail later, in the middle of somebody's work.
        if went, app(a.id)?.waitsForSignIn == true { signIn(a.id) }
    }

    func remove(_ a: CatalogApp) async { _ = await change(a, "mcp_app_remove") { $0.on = false; $0.connect = nil } }

    private func change(_ a: CatalogApp, _ tool: String, _ then: (inout CatalogApp) -> Void) async -> Bool {
        guard busy.insert(a.id).inserted else { return false }
        defer { busy.remove(a.id) }
        do {
            _ = try await call(tool, ["integration_id": a.id])
            if let i = catalog?.apps.firstIndex(where: { $0.id == a.id }) { then(&catalog!.apps[i]) }
            problem = nil
            await refresh()
            return true
        } catch {
            problem = "\(a.name): \(Self.words(error))"
            return false
        }
    }

    /// Adding it lets others use your account in it.
    func shares(_ a: CatalogApp) -> Bool { catalog?.shared == true && a.needsAccount }

    /// Nobody but you changes your server from now on; whoever uses it still can. Then something outside can start a job.
    func onlyMine() async {
        guard busy.insert(Self.server).inserted else { return }
        defer { busy.remove(Self.server) }
        do {
            _ = try await call("mcp_settings_update", ["visibility": "team_use"])
            catalog?.noJobs = nil
            problem = nil
            await refresh()
            MacLine.shared.retry()
        } catch { problem = Self.words(error) }
    }
    /// The server itself among what is `busy`.
    static let server = ""

    // MARK: signing in

    /// Nobody is signed in to it yet, neither for your agents nor for a job that waits for it.
    func needsSignIn(_ id: String) -> Bool {
        if let a = app(id), a.on { return a.waitsForSignIn }
        return catalog?.events(of: id).first.map { !$0.ready } ?? false
    }

    /// Its sign-in page on humanlike.co, in your browser. The app never sees the sign-in; it looks every few seconds whether
    /// there is an account now, for as long as somebody may be at it, and at once when you come back.
    func signIn(_ id: String) {
        guard let c = catalog, let page = c.own(c.app(id)?.connect) ?? c.own(c.events(of: id).compactMap(\.connect).first) ?? c.own(c.accountsPage) else { return }
        signingIn = id
        openPage(page)
        looking?.cancel()
        if watching == nil {
            watching = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { let me = Integrations.shared; if me.signingIn != nil { Task { await me.look() } } }
            }
        }
        looking = Task { [weak self] in
            for k in 0..<40 {
                try? await Task.sleep(for: .seconds(k < 15 ? 4 : 10))
                guard !Task.isCancelled, let self, self.signingIn == id else { return }
                await self.look()
            }
            if self?.signingIn == id { self?.signingIn = nil }
        }
    }

    private func look() async {
        await refresh()
        guard let id = signingIn, !needsSignIn(id) else { return }
        signingIn = nil
        looking?.cancel()
        MacLine.shared.retry()          // a job that waited for this account can start listening
    }

    // MARK: logos

    /// What the page shows while there is no server on this Mac: some of the apps, with the logos of our own site.
    static let some: Catalog = {
        var c = Catalog(origin: "https://humanlike.co")
        c.apps = [("gmail", "Gmail", "gmail.svg"), ("google-calendar", "Google Calendar", "google-calendar.svg"), ("google-drive", "Google Drive", "google-drive.svg"), ("notion", "Notion", "notion.png"),
                  ("linear", "Linear", "linear.svg"), ("github", "GitHub", "github.svg"), ("outlook-mail", "Outlook", "outlook.svg"), ("youtube", "YouTube", "youtube.svg"), ("instagram", "Instagram", "instagram.svg"),
                  ("shopify", "Shopify", "shopify.svg"), ("telegram", "Telegram", "telegram.svg"), ("wordpress", "WordPress", "wordpress.svg")]
            .map { CatalogApp(id: $0.0, name: $0.1, logo: c.origin + "/logos/integrations/" + $0.2) }
        return c
    }()
    func showSome() async { if !LookShots.offline { await fetch(Self.some) } }

    private static func links(_ c: Catalog?) -> [String: String] {
        var out: [String: String] = [:]
        for e in c?.events ?? [] { if let l = e.logo { out[e.app] = l } }
        for a in c?.apps ?? [] { if let l = a.logo { out[a.id] = l } }
        return out
    }

    private nonisolated static func name(_ link: String) -> String { SHA256.hash(data: Data(link.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() }

    /// The logos already on this Mac.
    private func showKept(_ c: Catalog?) async {
        let want = Self.links(c).filter { marks[$0.key] == nil }, folder = logos
        guard !want.isEmpty else { return }
        let found = await Task.detached(priority: .userInitiated) {
            want.compactMapValues { link in (try? Data(contentsOf: folder.appendingPathComponent(Self.name(link)))).flatMap(AppMark.look) }
        }.value
        if !found.isEmpty { marks.merge(found) { $1 } }
    }

    /// The missing ones, from the server's own site only: an address elsewhere would tell a stranger that this Mac shows the page.
    private func fetch(_ c: Catalog) async {
        guard !fetching else { return }
        fetching = true
        defer { fetching = false }
        await showKept(c)
        let want = Self.links(c).filter { marks[$0.key] == nil }.compactMapValues { c.own($0).map { ($0, Self.name($0.absoluteString)) } }
        guard !want.isEmpty else { return }
        try? FileManager.default.createDirectory(at: logos, withIntermediateDirectories: true)
        let folder = logos
        var rest = Array(want)
        while !rest.isEmpty {
            let now = rest.prefix(8)
            rest.removeFirst(now.count)
            let got = await withTaskGroup(of: (String, AppMark?).self) { g in
                for (id, (url, name)) in now {
                    g.addTask {
                        guard let (d, r) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 15)), (r as? HTTPURLResponse)?.statusCode == 200,
                              d.count < 400_000, let m = AppMark.look(d) else { return (id, nil) }
                        try? d.write(to: folder.appendingPathComponent(name), options: .atomic)
                        return (id, m)
                    }
                }
                return await g.reduce(into: [String: AppMark]()) { $0[$1.0] = $1.1 }
            }
            if !got.isEmpty { marks.merge(got) { $1 } }
        }
    }

    // MARK: pictures and checks

    /// A made-up state, for the pictures.
    func demo(_ c: Catalog?, there t: Bool = true, old o: Bool = false, shut x: Bool = false, busy b: Set<String> = [], signingIn s: String? = nil, problem p: String? = nil, marks m: [String: AppMark] = [:]) {
        (catalog, there, old, shut, why, busy, signingIn, problem) = (c, t, o, x, "Humanlike can't be reached.", b, s, p)
        marks.merge(m) { $1 }
    }
}
