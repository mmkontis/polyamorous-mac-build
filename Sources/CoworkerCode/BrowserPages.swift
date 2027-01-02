import SwiftUI
import AppKit

// The pages open in a browser, under its row in the Activity Monitor (Programs.swift): each with its favicon, its title and, in
// Safari, what its own process takes. Safari, and the browsers made from Chromium, tell their tabs to an app the user has allowed
// to ask (AppleScript); macOS puts that question the first time such a row is opened. Nothing of it is kept: titles, addresses
// and icons are in memory only while the page shows. The tabs of a private window in Chromium are counted, never named; Safari
// doesn't say which windows are private.

struct OpenPage: Sendable, Hashable, Codable {
    var title = ""
    var url = ""
    var pid: Int32 = 0           // the process that runs it; 0 when the browser doesn't say, or the tab sleeps
    var hidden = false           // in a private window

    /// The site whose icon stands for it. Not one on this Mac (`servers`) or its network.
    var site: String? {
        guard let u = URLComponents(string: url), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), let h = u.host?.lowercased(),
              h.contains("."), !h.contains(":"), !h.hasSuffix(".local"), h.contains(where: \.isLetter) else { return nil }
        return h
    }

    /// A server on this Mac that gives it, by number: macOS lets an app ask those without encryption, and one server may listen at
    /// only one of the two that "localhost" means.
    var servers: [URL] {
        guard let u = URLComponents(string: url), u.scheme?.lowercased() == "http", let h = u.host?.lowercased() else { return [] }
        let at = ["localhost": ["127.0.0.1", "[::1]"], "127.0.0.1": ["127.0.0.1"], "[::1]": ["[::1]"], "::1": ["[::1]"]][h] ?? []
        return at.compactMap { URL(string: "http://\($0):\(u.port ?? 80)/") }
    }

    /// The address in short, beside the title: "docs.example.com", "localhost:3000".
    var place: String {
        guard let u = URLComponents(string: url), let h = u.host, ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return "" }
        return (h.hasPrefix("www.") ? String(h.dropFirst(4)) : h) + (u.port.map { ":\($0)" } ?? "")
    }

    var word: String { hidden ? "Private page" : !title.trimmed.isEmpty ? title.trimmed : !place.isEmpty ? place : "Empty page" }
}

enum BrowserPages {
    enum Kind: String { case safari, chromium }
    enum Answer: Sendable, Hashable { case pages([OpenPage]), refused, nothing }

    static let known: [String: Kind] = [
        "com.apple.Safari": .safari, "com.apple.SafariTechnologyPreview": .safari,
        "com.google.Chrome": .chromium, "com.google.Chrome.beta": .chromium, "com.google.Chrome.dev": .chromium, "com.google.Chrome.canary": .chromium,
        "com.microsoft.edgemac": .chromium, "com.brave.Browser": .chromium, "com.vivaldi.Vivaldi": .chromium, "company.thebrowser.Browser": .chromium,
        "org.chromium.Chromium": .chromium,
    ]

    /// Asked by process, not by name: a test browser of the same program would answer in its place. All tabs of a window at once.
    private static let script = #"""
    function run(argv) {
      const out = [], safari = argv[0] === 'safari'
      for (const id of argv.slice(1)) {
        for (const w of Application(Number(id)).windows()) {
          try {
            const t = w.tabs, n = t.length
            if (!n) continue
            let hidden = false
            if (!safari) { try { hidden = w.mode() === 'incognito' } catch (e) {} }
            if (hidden) { for (let i = 0; i < n; i++) out.push({ title: '', url: '', pid: 0, hidden }); continue }
            let names
            try { names = t.name() } catch (e) { names = t.title() }
            const urls = t.url(), pids = safari ? t.pid() : []
            names.forEach((x, i) => out.push({ title: x || '', url: urls[i] || '', pid: pids[i] || 0, hidden }))
          } catch (e) {}
        }
      }
      return JSON.stringify(out)
    }
    """#

    /// The first time, macOS asks the user, and this waits for the answer.
    static func ask(_ pids: [Int32], _ kind: Kind) async -> Answer {
        let r = await Shell.run("/usr/bin/osascript", ["-l", "JavaScript", "-e", script, kind.rawValue] + pids.map(String.init), timeout: 120)
        return answer(out: r.out, err: r.err)
    }

    static func answer(out: String, err: String) -> Answer {
        if let p = try? JSONDecoder().decode([OpenPage].self, from: Data(out.utf8)) { return .pages(p) }
        return err.contains("-1743") ? .refused : .nothing
    }

    /// A page as it is shown.
    struct Line: Identifiable, Hashable, ProgramUse {
        /// The browser and the place among its tabs. The list is one for all browsers: two rows of one name in it, and one stays blank.
        var id: String
        var page: OpenPage
        var use: ProgramSampler.Use?
        var shared = false           // another page above runs in the same process, and has the numbers
        var word: String { page.word }
        var cpu: Double { use?.cpu ?? 0 }
        var gpu: Double { 0 }
        var mem: UInt64 { use?.mem ?? 0 }
    }

    /// Sorted like the programs where each page's use is known, else in the order of the tabs.
    static func lines(_ pages: [OpenPage], of browser: String, use: [Int32: ProgramSampler.Use], sort: ProgramSort) -> [Line] {
        var seen: Set<Int32> = []
        let all = pages.enumerated().map { i, p -> Line in
            let id = "\(browser)/page \(i)"
            guard p.pid > 0, let u = use[p.pid] else { return Line(id: id, page: p) }
            return seen.insert(p.pid).inserted ? Line(id: id, page: p, use: u) : Line(id: id, page: p, shared: true)
        }
        return sort == .name || !seen.isEmpty ? sort.sorted(all) : all
    }

    static let settings = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Automation")!
}

// MARK: - The rows

struct BrowserPageLines: View {
    var browser: String
    var answer: BrowserPages.Answer?
    var use: [Int32: ProgramSampler.Use]
    var sort: ProgramSort
    var ready: Bool

    var body: some View {
        switch answer {
        case .pages(let all): ForEach(BrowserPages.lines(all, of: browser, use: use, sort: sort)) { BrowserPageLine(line: $0, ready: ready) }
        case .refused:
            HStack(spacing: 8) {
                Text("macOS doesn't let \(AppInfo.name) see its pages").foregroundStyle(Theme.text3)
                Button("Allow") { NSWorkspace.shared.open(BrowserPages.settings) }.controlSize(.small)
                Spacer()
            }
            .font(.system(size: 12)).padding(.leading, 58).frame(height: 28).background(Color.primary.opacity(0.025))
        default: EmptyView()
        }
    }
}

struct BrowserPageLine: View {
    var line: BrowserPages.Line
    var ready: Bool

    var body: some View {
        let c = ProgramsView.cols
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                BrowserPageIcon(page: line.page)
                Text(line.word).foregroundStyle(Theme.text1).lineLimit(1).truncationMode(.tail).layoutPriority(1)
                if !line.page.place.isEmpty, line.page.place != line.word {
                    Text(line.page.place).font(.system(size: 11)).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(line.use != nil && ready ? ActivityFormat.cpu(line.cpu) : "").foregroundStyle(line.cpu >= 80 ? Color.red : line.cpu < 0.05 ? Theme.text3 : Theme.text2)
                .padding(.leading, 60).frame(width: c[0], alignment: .leading)
            Color.clear.frame(width: c[1], height: 1)
            Text(line.use != nil ? ActivityFormat.mem(line.mem) : line.shared ? "shared" : "").foregroundStyle(Theme.text3).frame(width: c[2], alignment: .trailing)
        }
        .font(.system(size: 12)).monospacedDigit()
        .padding(.leading, 58).padding(.trailing, 14).frame(height: 26)
        .background(Color.primary.opacity(0.025))
        .help(line.page.hidden ? "In a private window" : line.page.url.clipped(200))
    }
}

struct BrowserPageIcon: View {
    var page: OpenPage
    @ObservedObject private var meta = LinkMeta.shared

    private var icon: NSImage? {
        if let s = page.site { return meta.icon(for: s, keeps: false) }
        return meta.icon(of: page.place, at: page.servers)
    }

    var body: some View {
        Group {
            if let i = icon {
                Image(nsImage: i).resizable().interpolation(.high).clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            } else if let l = page.place.first(where: \.isLetter), !page.hidden {
                Text(String(l).uppercased()).font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.text2)
                    .frame(width: 14, height: 14).background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Theme.track))
            } else {
                Image(systemName: page.hidden ? "eye.slash" : "globe").font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .frame(width: 14, height: 14)
    }
}

// MARK: - Checks (--units)

enum BrowserPagesTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let sites: [(String, String?, String)] = [
            ("https://www.example.com:8443/a?b=c", "www.example.com", "example.com:8443"), ("http://localhost:3000/x", nil, "localhost:3000"), ("http://192.168.1.4/", nil, "192.168.1.4"),
            ("http://box.local/", nil, "box.local"), ("chrome://newtab/", nil, ""), ("file:///x/a.html", nil, ""), ("", nil, ""), ("about:blank", nil, ""),
        ]
        let wrong = sites.filter { let p = OpenPage(url: $0.0); return p.site != $0.1 || p.place != $0.2 }
        check("pages: a site's icon is asked for only from a site out there", wrong.isEmpty, wrong.map { "\($0.0): \(OpenPage(url: $0.0).site ?? "-") \(OpenPage(url: $0.0).place)" }.joined(separator: " / "))
        let local: [(String, [String])] = [
            ("http://localhost:3000/x?y=1", ["http://127.0.0.1:3000/", "http://[::1]:3000/"]), ("http://127.0.0.1:81/", ["http://127.0.0.1:81/"]), ("http://localhost/", ["http://127.0.0.1:80/", "http://[::1]:80/"]),
            ("https://localhost:3000/", []), ("http://192.168.1.4:3000/", []), ("http://box.local/", []), ("https://example.com/", []), ("", []),
        ]
        let off = local.filter { OpenPage(url: $0.0).servers.map(\.absoluteString) != $0.1 }
        check("pages: a server on this Mac is asked for its icon, one elsewhere on the network isn't", off.isEmpty, off.map { "\($0.0): \(OpenPage(url: $0.0).servers)" }.joined(separator: " / "))
        MainActor.assumeIsolated { FilePageTests.servedIcon(check) }
        let told = BrowserPages.answer(out: #"[{"title":"Maps","url":"https://maps.example.com/","pid":12,"hidden":false},{"title":"","url":"","pid":0,"hidden":true}]"# + "\n", err: "")
        check("pages: what a browser tells is read", told == .pages([OpenPage(title: "Maps", url: "https://maps.example.com/", pid: 12), OpenPage(hidden: true)]), "\(told)")
        check("pages: not allowed is not the same as no answer", BrowserPages.answer(out: "", err: "execution error: Not authorized to send Apple events to Safari. (-1743)") == .refused
              && BrowserPages.answer(out: "", err: "Application can't be found. (-2700)") == .nothing, "")
        check("pages: each has a name", [OpenPage(title: " A "), OpenPage(url: "https://www.example.com/"), OpenPage(hidden: true), OpenPage()].map(\.word) == ["A", "example.com", "Private page", "Empty page"], "")
        let pages = [OpenPage(title: "B", pid: 1), OpenPage(title: "A", pid: 2), OpenPage(title: "C", pid: 1), OpenPage(title: "D")]
        let use: [Int32: ProgramSampler.Use] = [1: .init(cpu: 3, mem: 10), 2: .init(cpu: 9, mem: 5)]
        let l = BrowserPages.lines(pages, of: "A", use: use, sort: .cpu)
        check("pages: two in one process are counted once", l.map(\.word) == ["A", "B", "C", "D"] && l.map(\.shared) == [false, false, true, false] && l.reduce(0) { $0 + $1.mem } == 15, "\(l.map(\.word))")
        let other = BrowserPages.lines(pages, of: "B", use: [:], sort: .cpu)
        check("pages: no two rows of the list have one name, over all browsers", Set((l + other).map(\.id)).count == 8, (l + other).map(\.id).joined(separator: ", "))
        let plain = pages.map { OpenPage(title: $0.title) }
        check("pages: where their use isn't told they stand like the tabs", BrowserPages.lines(plain, of: "A", use: use, sort: .cpu).map(\.word) == ["B", "A", "C", "D"] && BrowserPages.lines(plain, of: "A", use: use, sort: .name).map(\.word) == ["A", "B", "C", "D"], "")
    }
}
