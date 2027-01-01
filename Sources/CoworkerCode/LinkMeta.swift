import AppKit
import SwiftUI

// Marks before links and email addresses in answers: a site's own favicon before a link; before an address, the mark
// of the provider that runs its mail (found from the domain's MX records), and a click opens that account's inbox.
// Private by design: icons come from each site itself (/favicon.ico, else the icon its home page declares), never
// from Google's or DuckDuckGo's icon services, which would learn every domain in every answer. Nothing waits: a
// letter mark shows at once and the real one replaces it when it lands (docs/link-chips has the research).

enum MailProvider: String, Codable {
    case gmail, googleWorkspace, microsoft365, outlook, zoho, proton, icloud, fastmail, yahoo, cloudflare, amazon, custom, none

    var name: String {
        switch self {
        case .gmail: return "Gmail"
        case .googleWorkspace: return "Google Workspace"
        case .microsoft365: return "Microsoft 365"
        case .outlook: return "Outlook.com"
        case .zoho: return "Zoho Mail"
        case .proton: return "Proton Mail"
        case .icloud: return "iCloud Mail"
        case .fastmail: return "Fastmail"
        case .yahoo: return "Yahoo Mail"
        case .cloudflare: return "Cloudflare Email Routing"
        case .amazon: return "Amazon WorkMail"
        case .custom: return "Own mail server"
        case .none: return "No mail"
        }
    }

    /// The mark drawn for it: a letter on the provider's color (no images from anywhere).
    var mark: (letter: String, color: NSColor) {
        switch self {
        case .gmail, .googleWorkspace: return ("G", NSColor(red: 0.26, green: 0.52, blue: 0.96, alpha: 1))
        case .microsoft365, .outlook: return ("M", NSColor(red: 0.0, green: 0.47, blue: 0.83, alpha: 1))
        case .zoho: return ("Z", NSColor(red: 0.89, green: 0.16, blue: 0.2, alpha: 1))
        case .proton: return ("P", NSColor(red: 0.43, green: 0.29, blue: 0.96, alpha: 1))
        case .icloud: return ("i", NSColor(red: 0.2, green: 0.6, blue: 0.95, alpha: 1))
        case .fastmail: return ("F", NSColor(red: 0.04, green: 0.27, blue: 0.55, alpha: 1))
        case .yahoo: return ("Y", NSColor(red: 0.38, green: 0.12, blue: 0.82, alpha: 1))
        case .cloudflare: return ("C", NSColor(red: 0.96, green: 0.5, blue: 0.12, alpha: 1))
        case .amazon: return ("A", NSColor(red: 0.98, green: 0.6, blue: 0.0, alpha: 1))
        case .custom, .none: return ("@", NSColor.secondaryLabelColor)
        }
    }

    static let consumer: Set<String> = ["gmail.com", "googlemail.com", "outlook.com", "hotmail.com", "live.com", "msn.com",
                                        "icloud.com", "me.com", "mac.com", "proton.me", "protonmail.com", "yahoo.com", "fastmail.com", "zoho.com"]

    /// The provider from a domain's MX hosts (lowercased, no trailing dot).
    static func from(mx hosts: [String], domain: String) -> MailProvider {
        let d = domain.lowercased()
        if hosts.isEmpty { return .none }
        func any(_ f: (String) -> Bool) -> Bool { hosts.contains(where: f) }
        if any({ $0 == "smtp.google.com" || $0.hasSuffix("aspmx.l.google.com") || $0.contains("googlemail.com") || $0.contains("gmail-smtp-in.l.google.com") }) {
            return d == "gmail.com" || d == "googlemail.com" ? .gmail : .googleWorkspace
        }
        if any({ $0.hasSuffix(".olc.protection.outlook.com") || $0.hasSuffix(".pamx1.hotmail.com") }) { return .outlook }
        if any({ $0.hasSuffix(".mail.protection.outlook.com") }) { return .microsoft365 }
        if any({ $0.contains(".zoho.") || $0.hasPrefix("smtpin") && $0.contains("zoho") }) { return .zoho }
        if any({ $0.hasSuffix("protonmail.ch") }) { return .proton }
        if any({ $0.hasSuffix(".mail.icloud.com") }) { return .icloud }
        if any({ $0.hasSuffix(".messagingengine.com") }) { return .fastmail }
        if any({ $0.hasSuffix(".yahoodns.net") || $0.hasSuffix(".mail.yahoo.com") }) { return .yahoo }
        if any({ $0.hasSuffix(".mx.cloudflare.net") }) { return .cloudflare }
        if any({ $0.contains("amazonaws.com") }) { return .amazon }
        return .custom
    }

    /// The one whose web page this is.
    static func at(_ u: URL) -> MailProvider? {
        guard u.scheme == "https" else { return nil }
        return [.gmail, .microsoft365, .outlook, .zoho, .proton, .icloud, .fastmail, .yahoo].first { (p: MailProvider) in p.inboxURL(for: "")?.host == u.host?.lowercased() }
    }

    /// One click to that account's own inbox. Google opens the account by address even with several signed in.
    func inboxURL(for email: String) -> URL? {
        let e = email.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? email
        switch self {
        case .gmail, .googleWorkspace: return URL(string: "https://mail.google.com/mail/u/?authuser=\(e)")
        case .microsoft365: return URL(string: "https://outlook.office.com/mail/?login_hint=\(e)")
        case .outlook: return URL(string: "https://outlook.live.com/mail/0/?login_hint=\(e)")
        case .zoho: return URL(string: "https://mail.zoho.com/")
        case .proton: return URL(string: "https://mail.proton.me/")
        case .icloud: return URL(string: "https://www.icloud.com/mail")
        case .fastmail: return URL(string: "https://app.fastmail.com/")
        case .yahoo: return URL(string: "https://mail.yahoo.com/")
        default: return nil
        }
    }
}

@MainActor
final class LinkMeta: ObservableObject {
    static let shared = LinkMeta()
    /// Moves when icons or providers land, so the texts showing them draw again (coalesced).
    @Published private(set) var version = 0

    private var icons: [String: NSImage] = [:]          // host → icon (32 px)
    private var noIcon: [String: Date] = [:]            // hosts without one, not asked again for a day
    private var served: [String: (icon: NSImage?, at: Date)] = [:]      // a server on this Mac → its icon, if it has one
    private var mx: [String: MailProvider] = [:]        // domain → provider
    private var mxHosts: [String: String] = [:]         // domain → first MX host, for the tooltip
    private(set) var asking: Set<String> = [] {
        didSet { if noted != nil { noted?.formUnion(asking) } }
    }
    /// All that was asked since a check set this to []: a question that is answered at once has left `asking` before anyone looks.
    var noted: Set<String>?
    private var bumpQueued = false
    private let dir: URL = {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("CoworkerCode/link-meta", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    private lazy var mxFile = dir.appendingPathComponent("mx.json")

    struct MXEntry: Codable { var provider: MailProvider; var host: String; var at: Date }

    init() {
        if let d = try? Data(contentsOf: dir.appendingPathComponent("mx.json")),
           let all = try? JSONDecoder().decode([String: MXEntry].self, from: d) {
            for (k, v) in all where Date().timeIntervalSince(v.at) < 7 * 86400 { mx[k] = v.provider; mxHosts[k] = v.host }
        }
    }

    private func bump() {
        guard !bumpQueued else { return }
        bumpQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            MainActor.assumeIsolated { self?.bumpQueued = false; self?.version += 1 }
        }
    }

    // MARK: favicons

    /// Stands for `version` in a chat that something outside started (\.fromOutside): the marks known already, and nothing asked.
    static let still = -2

    /// The site's icon if known; nil starts a fetch (the caller draws the letter mark meanwhile), unless it isn't to ask.
    /// `keeps`: also on disk, for the next start. Not for the pages of a browser: that would be a list of where one was.
    func icon(for host: String, asks: Bool = true, keeps: Bool = true) -> NSImage? {
        let h = host.lowercased()
        if let i = icons[h] { return i }
        if let t = noIcon[h], Date().timeIntervalSince(t) < 86400 { return nil }
        let file = dir.appendingPathComponent(h + ".png")
        if let attrs = try? FileManager.default.attributesOfItem(atPath: file.path), let m = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(m) < 14 * 86400, let img = NSImage(contentsOf: file) {
            icons[h] = img
            return img
        }
        guard asks, !asking.contains("icon:" + h) else { return nil }
        asking.insert("icon:" + h)
        Task.detached(priority: .utility) {
            let img = await Self.fetchIcon(host: h)
            await MainActor.run {
                self.asking.remove("icon:" + h)
                if let img, let png = img.pngData { self.icons[h] = img; if keeps { try? png.write(to: file) }; self.bump() }
                else { self.noIcon[h] = Date() }
            }
        }
        return nil
    }

    /// The icon of what a server on this Mac gives, `place` being its name and port. Never on disk, and asked for again after ten
    /// minutes: by then something else may answer there. The one before stays up meanwhile.
    func icon(of place: String, at servers: [URL]) -> NSImage? {
        let known = served[place]
        if let known, Date().timeIntervalSince(known.at) < 600 { return known.icon }
        guard !servers.isEmpty, !asking.contains("icon:" + place) else { return known?.icon }
        asking.insert("icon:" + place)
        Task.detached(priority: .utility) {
            var img: NSImage?
            for s in servers where img == nil { img = await Self.fetchIcon(base: s) }
            let found = img
            await MainActor.run {
                self.asking.remove("icon:" + place)
                self.served[place] = (found, Date())
                if found != nil || known?.icon != nil { self.bump() }
            }
        }
        return known?.icon
    }

    /// For the pictures of the window, where no server runs.
    func stand(in icon: NSImage?, of place: String) { served[place] = (icon, Date()) }

    nonisolated static func fetchIcon(host: String) async -> NSImage? {
        guard let base = URL(string: "https://\(host)/") else { return nil }
        return await fetchIcon(base: base)
    }

    nonisolated static func fetchIcon(base: URL) async -> NSImage? {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 5
        cfg.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (Macintosh) CoworkerCode"]
        let session = URLSession(configuration: cfg)
        func image(_ url: URL) async -> NSImage? {
            guard let (d, r) = try? await session.data(from: url), (r as? HTTPURLResponse)?.statusCode == 200 || url.scheme == "data", d.count < 600_000,
                  let img = NSImage(data: d), img.size.width > 0 else { return nil }
            return img.downscaled(to: 32)
        }
        if let i = await image(base.appendingPathComponent("favicon.ico")) { return i }
        // The icon the home page declares (only its first 64 KB are read).
        var req = URLRequest(url: base)
        req.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
        guard let (d, _) = try? await session.data(for: req) else { return nil }
        let html = String(decoding: d.prefix(65536), as: UTF8.self)
        for href in iconLinks(in: html) {
            if let u = URL(string: href, relativeTo: base)?.absoluteURL, let i = await image(u) { return i }
        }
        return nil
    }

    /// The icons a page declares, best first: about 32 px, then SVG, then any, then apple-touch-icon.
    nonisolated static func iconLinks(in html: String) -> [String] {
        let tag = try! NSRegularExpression(pattern: #"<link\b[^>]*>"#, options: [.caseInsensitive])
        let ns = html as NSString
        var found: [(score: Int, href: String)] = []
        for m in tag.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let t = ns.substring(with: m.range)
            func attr(_ name: String) -> String? {
                guard let r = t.range(of: name + #"\s*=\s*["']([^"']+)["']"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
                let v = String(t[r]); guard let q = v.firstIndex(where: { $0 == "\"" || $0 == "'" }) else { return nil }
                return String(v[v.index(after: q)...].dropLast())
            }
            guard let rel = attr("rel")?.lowercased(), rel.contains("icon"), let href = attr("href") else { continue }
            var score = 50
            if rel.contains("apple-touch") { score = 80 }
            if href.lowercased().hasSuffix(".svg") { score = 20 }
            if let s = attr("sizes"), let n = Int(s.lowercased().split(separator: "x").first ?? "") { score = min(score, abs(n - 32) / 4 + 10) }
            found.append((score, href))
        }
        return found.sorted { $0.score < $1.score }.map(\.href)
    }

    // MARK: mail providers

    func provider(for email: String, asks: Bool = true) -> MailProvider? {
        guard let domain = email.split(separator: "@").last.map({ String($0).lowercased() }) else { return nil }
        if let p = mx[domain] { return p }
        guard asks, !asking.contains("mx:" + domain) else { return nil }
        asking.insert("mx:" + domain)
        Task.detached(priority: .utility) {
            let hosts = await Self.mxHosts(domain)
            let p = MailProvider.from(mx: hosts, domain: domain)
            await MainActor.run {
                self.asking.remove("mx:" + domain)
                self.mx[domain] = p
                self.mxHosts[domain] = hosts.first ?? ""
                self.saveMX()
                self.bump()
            }
        }
        return nil
    }

    func mxHost(for email: String) -> String? { email.split(separator: "@").last.flatMap { mxHosts[String($0).lowercased()] } }

    private func saveMX() {
        let all = mx.reduce(into: [String: MXEntry]()) { $0[$1.key] = MXEntry(provider: $1.value, host: mxHosts[$1.key] ?? "", at: Date()) }
        if let d = try? JSONEncoder().encode(all) { try? d.write(to: mxFile, options: .atomic) }
    }

    /// The domain's MX hosts, lowest preference first, through this Mac's own resolver (VPN and split DNS respected).
    nonisolated static func mxHosts(_ domain: String) async -> [String] {
        let r = await Shell.run("/usr/bin/dig", ["+short", "+time=2", "+tries=1", "MX", domain], timeout: 6)
        return parseMX(r.out)
    }

    nonisolated static func parseMX(_ out: String) -> [String] {
        out.split(separator: "\n").compactMap { line -> (Int, String)? in
            let p = line.split(separator: " ")
            guard p.count == 2, let n = Int(p[0]) else { return nil }
            return (n, String(p[1]).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")))
        }.sorted { $0.0 < $1.0 }.map(\.1)
    }

    // MARK: marks

    /// A 14 pt mark for a text: the image given, else a letter on a soft tile.
    nonisolated static func mark(image: NSImage?, letter: String, color: NSColor, size: CGFloat) -> NSImage {
        let box = NSSize(width: size + 3, height: size)          // 3 pt of air after it
        return NSImage(size: box, flipped: false) { _ in
            let r = NSRect(x: 0, y: 0, width: size, height: size)
            if let image {
                image.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1)
            } else {
                color.withAlphaComponent(0.18).setFill()
                NSBezierPath(roundedRect: r, xRadius: 3.5, yRadius: 3.5).fill()
                let f = NSFont.systemFont(ofSize: size * 0.68, weight: .bold)
                let s = NSAttributedString(string: letter.uppercased(), attributes: [.font: f, .foregroundColor: color])
                let sz = s.size()
                s.draw(at: NSPoint(x: (size - sz.width) / 2, y: (size - sz.height) / 2 + 0.5))
            }
            return true
        }
    }
}

extension NSImage {
    func downscaled(to px: CGFloat) -> NSImage {
        let out = NSImage(size: NSSize(width: px, height: px))
        out.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        draw(in: NSRect(x: 0, y: 0, width: px, height: px), from: .zero, operation: .copy, fraction: 1)
        out.unlockFocus()
        return out
    }

    var pngData: Data? {
        guard let t = tiffRepresentation, let r = NSBitmapImageRep(data: t) else { return nil }
        return r.representation(using: .png, properties: [:])
    }
}
