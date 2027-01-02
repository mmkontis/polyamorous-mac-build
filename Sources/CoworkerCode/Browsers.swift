import AppKit
import SwiftUI

/// The browsers on this Mac, and a web address opened in one of them where you see it.
///
/// macOS gives an address to any running copy of a browser, also to one that has no window: an agent's Chrome, or the one behind this
/// app's own Browser. With no Chrome window of yours open, every link you clicked went there, and nothing showed (Minas, 27 Dec
/// 2026: four such copies ran). With one of those about, the browser is started as you would start it, with the address: the copy
/// with your own profile takes it when it runs, and else it begins.
@MainActor
enum Browsers {
    struct App: Identifiable, Equatable {
        let url: URL
        let id: String
        var name: String { FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "") }
    }

    /// How an address goes out: to whatever macOS has for it (no `browser`) or to one browser, and whether that one is started anew.
    struct Way: Equatable { var url: URL; var browser: URL?; var anew = false }

    /// The one macOS opens links with first, then the others by name.
    static var all: [App] {
        let web = URL(string: "https://example.com")!, first = NSWorkspace.shared.urlForApplication(toOpen: web)
        let found = pick(NSWorkspace.shared.urlsForApplications(toOpen: web).compactMap { u in Bundle(url: u)?.bundleIdentifier.map { App(url: u, id: $0) } }, own: Bundle.main.bundleIdentifier)
        return found.filter { $0.url == first } + found.filter { $0.url != first }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Each once, without this app itself and without copies kept somewhere (a backup of another app opens links too).
    nonisolated static func pick(_ apps: [App], own: String?) -> [App] {
        var seen: Set<String> = []
        return apps.filter { a in
            let folder = a.url.deletingLastPathComponent().path
            let placed = folder.hasPrefix("/Applications") || folder.hasPrefix("/System") || folder == NSHomeDirectory() + "/Applications"
            return placed && a.id != own && !a.id.hasPrefix("com.theunivation.coworker") && seen.insert(a.id).inserted
        }
    }

    /// A copy no person looks at: without a window, or on a profile of a program's own.
    nonisolated static func hidden(_ arguments: [String]) -> Bool {
        arguments.contains { $0 == "--headless" || $0.hasPrefix("--headless=") || $0 == "-headless" || $0 == "--user-data-dir" || $0.hasPrefix("--user-data-dir=") }
    }

    private static func copies(_ app: URL) -> [NSRunningApplication] {
        guard let id = Bundle(url: app)?.bundleIdentifier else { return [] }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
    }

    /// `copies`: the arguments of each running copy of that browser.
    nonisolated static func way(_ url: URL, first: URL?, picked: URL?, copies: [[String]]) -> Way {
        let anew = copies.contains(where: hidden)
        return Way(url: url, browser: picked ?? (anew ? first : nil), anew: anew)
    }

    static func isWeb(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased() ?? "") }

    /// Opens an address in your first browser, or in the one picked. Anything that is no web address goes to macOS as before.
    static func open(_ url: URL, in picked: App? = nil) {
        guard isWeb(url) else { NSWorkspace.shared.open(url); return }
        let first = NSWorkspace.shared.urlForApplication(toOpen: url), app = picked?.url ?? first
        go(way(url, first: first, picked: picked?.url, copies: app.map { copies($0).map { ProcStats.args($0.processIdentifier) } } ?? []))
    }

    /// For the checks: takes the address in the browser's place.
    static var instead: ((Way) -> Void)?
    static var insteadBuiltIn: ((URL) -> Void)?
    /// For the checks: opens for real, behind what is on the screen.
    static var behind = false

    private static func go(_ w: Way) {
        if let instead { instead(w); return }
        guard let app = w.browser else { NSWorkspace.shared.open(w.url); return }
        let c = NSWorkspace.OpenConfiguration()
        c.activates = !behind
        guard w.anew else { NSWorkspace.shared.open([w.url], withApplicationAt: app, configuration: c, completionHandler: nil); return }
        c.createsNewApplicationInstance = true
        c.arguments = [w.url.absoluteString]
        NSWorkspace.shared.openApplication(at: app, configuration: c) { _, trouble in
            Task { @MainActor in
                if trouble != nil { NSWorkspace.shared.open([w.url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil); return }
                // Yours was open already: it has the page now, and the copy just started is gone. It comes to the front.
                guard !behind else { return }
                try? await Task.sleep(for: .seconds(0.5))
                copies(app).first { !$0.isTerminated && !hidden(ProcStats.args($0.processIdentifier)) }?.activate()
            }
        }
    }

    /// In the side panel's own browser, beside the chat.
    static func openBuiltIn(_ url: URL, fromPreview: Bool = false) {
        if let insteadBuiltIn { insteadBuiltIn(url); return }
        let m = AppModel.shared, browser = m.browser, key = browser.panelKey
        if fromPreview { browser.openPreview(url) }
        withAnimation(.snappy(duration: 0.2)) { m.openDock(.browser) }
        // From a chat in a window of its own: the panel is in the main one.
        if ChatWindows.shared.chat(of: NSApp.keyWindow) != nil {
            NSApp.windows.first { $0.isVisible && !($0 is NSPanel) && $0.canBecomeMain && ChatWindows.shared.chat(of: $0) == nil }?.makeKeyAndOrderFront(nil)
        }
        if !fromPreview { Task { await browser.open(url, in: key) } }
    }

    /// For the checks: gets a right-click's menu, which then doesn't open.
    static var insteadMenu: ((NSMenu) -> Void)?
    static func shown(_ m: NSMenu) -> NSMenu? {
        guard let insteadMenu else { return m }
        insteadMenu(m)
        return NSMenu()         // none at all, and the press would go on to what is behind, which it never does here
    }

    static func copy(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    /// A line of a menu that runs something.
    static func item(_ title: String, _ icon: NSImage? = nil, _ run: @escaping () -> Void) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: ""), target = MenuAction(run)
        (it.target, it.representedObject) = (target, target)
        icon?.size = NSSize(width: 16, height: 16)
        it.image = icon
        return it
    }

    /// A link's right-click: your first browser, the built-in one, and the others under Open In.
    static func items(for url: URL) -> [NSMenuItem] {
        func icon(_ a: App) -> NSImage? { NSWorkspace.shared.icon(forFile: a.url.path).copy() as? NSImage }
        let all = all
        var out: [NSMenuItem] = []
        if let first = all.first { out.append(item("Open in \(first.name)", icon(first)) { open(url, in: first) }) }
        else { out.append(item("Open", nil) { open(url) }) }
        out.append(item("Open in Built-in Browser", NSImage(systemSymbolName: "globe", accessibilityDescription: nil)) { openBuiltIn(url) })
        if all.count > 1 {
            let more = NSMenuItem(title: "Open In", action: nil, keyEquivalent: ""), sub = NSMenu()
            for a in all.dropFirst() { sub.addItem(item(a.name, icon(a)) { open(url, in: a) }) }
            more.submenu = sub
            out.append(more)
        }
        if LinkPicker.saved != nil {
            out.append(item("Ask Every Time") { LinkPicker.saved = nil })
        }
        return out
    }
}

/// Keep the table's own copy commands, including in cells with several links.
struct CellLinks: NSViewRepresentable {
    struct Link: Equatable { let name: String; let url: URL }
    let links: [Link]
    let table: MarkdownTable
    let words: AttributedString
    let font: NSFont
    let marked: Bool
    let alignment: NSTextAlignment
    let find: String
    let current: Bool

    /// The web links of a cell in order, each address once.
    static func find(_ words: AttributedString) -> [Link] {
        var out: [Link] = []
        for r in words.runs {
            guard let u = r.link, ["http", "https"].contains(u.scheme?.lowercased() ?? ""), !out.contains(where: { $0.url == u }) else { continue }
            out.append(Link(name: String(words[r.range].characters), url: u))
        }
        return out
    }

    final class V: LinkTextView {
        var links: [Link] = []
        var table: MarkdownTable?
        override func menu(for event: NSEvent) -> NSMenu? {
            let m = NSMenu()
            func add(_ l: Link, to m: NSMenu) {
                Browsers.items(for: l.url).forEach(m.addItem)
                m.addItem(.separator())
                m.addItem(Browsers.item("Copy Link") { Browsers.copy(l.url) })
            }
            // Several in one cell: each by its words.
            if links.count == 1 { add(links[0], to: m) } else {
                for l in links { let i = NSMenuItem(title: l.name, action: nil, keyEquivalent: ""), sub = NSMenu(); add(l, to: sub); i.submenu = sub; m.addItem(i) }
            }
            if let table {
                m.addItem(.separator())
                m.addItem(Browsers.item("Copy Table") { table.copy() })
                m.addItem(Browsers.item("Copy as CSV") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(table.csv, forType: .string) })
            }
            return Browsers.shown(m)
        }
    }
    func makeNSView(context: Context) -> V {
        let v = V(frame: .zero)
        v.configureLinks()
        return v
    }

    func updateNSView(_ v: V, context: Context) {
        (v.links, v.table) = (links, table)
        let text = NSMutableAttributedString(attributedString: SelectableBlocks.inline(words, font: font))
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2
        style.alignment = alignment
        let all = NSRange(location: 0, length: text.length)
        text.addAttribute(.paragraphStyle, value: style, range: all)
        if marked { text.addAttribute(.foregroundColor, value: NSColor.systemGreen, range: all) }
        if v.textStorage?.isEqual(to: text) != true {
            v.textStorage?.setAttributedString(text)
            v.invalidateIntrinsicContentSize()
            v.textChanged()
        }
        v.setFind(find, current: current)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView v: V, context: Context) -> CGSize? {
        guard let storage = v.textStorage else { return nil }
        let width = max(1, proposal.width ?? ceil(storage.size().width))
        return CGSize(width: width, height: FittingTextView.measure(storage, width: width))
    }
}
