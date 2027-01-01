import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

// Your icon at the rail's foot (docs/quiet/SPEC.md, Sidebar): made from your name, a drawn face or a picture of your
// own, in a thin ring that shows how much room your accounts have left. A click opens the menu that holds what the full
// rail had buttons for: accounts, workspaces, activity, the browser, hiding the rail, a bug report and the settings.

extension Prefs {
    static let userIcon = "userIcon"         // "initials", "picture" or a YouFace's id
    static let userPicture = "userPicture"   // the picture's file: a small copy in the app's own folder
}

// MARK: - The icon

/// The drawn ones, which the first run offers too: quiet faces, two eyes and a mouth. Another one is a line here: what stands inside its SVG, on a grid of 28 by 28, in one color.
struct YouFace: Identifiable {
    let id: String, title: String, shape: String

    /// How many stand in a row in the first run.
    static let across = 4

    static let all: [YouFace] = [
        YouFace(id: "face-01", title: "Awake", shape: #"<circle cx="8.5" cy="11.5" r="2.5"/><circle cx="19.5" cy="11.5" r="2.5"/><rect x="11" y="17" width="6" height="2" rx="1"/>"#),
        YouFace(id: "face-02", title: "Happy", shape: #"<circle cx="8.5" cy="10.5" r="2.5"/><circle cx="19.5" cy="10.5" r="2.5"/><path d="M7.961 17.221A7.2 7.2 0 0 0 20.039 17.221A1 1 0 0 0 18.361 16.132A5.2 5.2 0 0 1 9.639 16.132A1 1 0 0 0 7.961 17.221Z"/>"#),
        YouFace(id: "face-03", title: "Winking", shape: #"<circle cx="8.5" cy="11.5" r="2.5"/><path d="M16.5 12.161A4 4 0 0 0 22.5 12.161A1 1 0 0 0 21 10.839A2 2 0 0 1 18 10.839A1 1 0 0 0 16.5 12.161Z"/><path d="M10.422 18.091A4.6 4.6 0 0 0 17.578 18.091A1 1 0 0 0 16.022 16.834A2.6 2.6 0 0 1 11.978 16.834A1 1 0 0 0 10.422 18.091Z"/>"#),
        YouFace(id: "face-04", title: "Calm", shape: #"<path d="M5.5 12.161A4 4 0 0 0 11.5 12.161A1 1 0 0 0 10 10.839A2 2 0 0 1 7 10.839A1 1 0 0 0 5.5 12.161Z"/><path d="M16.5 12.161A4 4 0 0 0 22.5 12.161A1 1 0 0 0 21 10.839A2 2 0 0 1 18 10.839A1 1 0 0 0 16.5 12.161Z"/><rect x="12" y="17" width="4" height="2" rx="1"/>"#),
        YouFace(id: "face-05", title: "Laughing", shape: #"<path d="M5.5 11.439A4 4 0 0 1 11.5 11.439A1 1 0 0 1 10 12.761A2 2 0 0 0 7 12.761A1 1 0 0 1 5.5 11.439Z"/><path d="M16.5 11.439A4 4 0 0 1 22.5 11.439A1 1 0 0 1 21 12.761A2 2 0 0 0 18 12.761A1 1 0 0 1 16.5 11.439Z"/><path d="M10.775 16H17.225A0.7 0.7 0 0 1 17.909 16.848A4 4 0 0 1 10.091 16.848A0.7 0.7 0 0 1 10.775 16Z"/>"#),
        YouFace(id: "face-06", title: "Astonished", shape: #"<circle cx="8.5" cy="10.5" r="2.5"/><circle cx="19.5" cy="10.5" r="2.5"/><path d="M11.25 18.25A2.75 2.75 0 1 1 16.75 18.25A2.75 2.75 0 1 1 11.25 18.25ZM13 18.25A1 1 0 1 0 15 18.25A1 1 0 1 0 13 18.25Z"/>"#),
        YouFace(id: "face-07", title: "Cheerful", shape: #"<rect x="7" y="8" width="3.5" height="7" rx="1.75"/><rect x="17.5" y="8" width="3.5" height="7" rx="1.75"/><path d="M10.422 18.691A4.6 4.6 0 0 0 17.578 18.691A1 1 0 0 0 16.022 17.434A2.6 2.6 0 0 1 11.978 17.434A1 1 0 0 0 10.422 18.691Z"/>"#),
        YouFace(id: "face-08", title: "Cool", shape: #"<path d="M6.048 10H10.952A0.7 0.7 0 0 1 11.625 10.892A3.25 3.25 0 0 1 5.375 10.892A0.7 0.7 0 0 1 6.048 10Z"/><path d="M17.048 10H21.952A0.7 0.7 0 0 1 22.625 10.892A3.25 3.25 0 0 1 16.375 10.892A0.7 0.7 0 0 1 17.048 10Z"/><path d="M10.422 18.291A4.6 4.6 0 0 0 17.578 18.291A1 1 0 0 0 16.022 17.034A2.6 2.6 0 0 1 11.978 17.034A1 1 0 0 0 10.422 18.291Z"/>"#),
        YouFace(id: "face-09", title: "Glancing", shape: #"<circle cx="12.5" cy="11.5" r="2.5"/><circle cx="21.5" cy="11.5" r="2.5"/><path d="M13.922 18.091A4.6 4.6 0 0 0 21.078 18.091A1 1 0 0 0 19.522 16.834A2.6 2.6 0 0 1 15.478 16.834A1 1 0 0 0 13.922 18.091Z"/>"#),
        YouFace(id: "face-10", title: "Round glasses", shape: #"<path d="M3.5 13.5A4.5 4.5 0 1 1 12.5 13.5A4.5 4.5 0 1 1 3.5 13.5ZM5.5 13.5A2.5 2.5 0 1 0 10.5 13.5A2.5 2.5 0 1 0 5.5 13.5Z"/><path d="M15.5 13.5A4.5 4.5 0 1 1 24.5 13.5A4.5 4.5 0 1 1 15.5 13.5ZM17.5 13.5A2.5 2.5 0 1 0 22.5 13.5A2.5 2.5 0 1 0 17.5 13.5Z"/><rect x="11.5" y="12.5" width="5" height="2" rx="1"/>"#),
        YouFace(id: "face-11", title: "Nose", shape: #"<circle cx="8.5" cy="10.5" r="2.5"/><circle cx="19.5" cy="10.5" r="2.5"/><path fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" d="M14 10V18H16.8"/>"#),
        YouFace(id: "face-12", title: "Brow", shape: #"<circle cx="8.5" cy="15.5" r="2.5"/><circle cx="19.5" cy="15.5" r="2.5"/><rect x="5.5" y="8" width="17" height="2" rx="1"/>"#),
    ]
    static func named(_ id: String) -> YouFace? { all.first { $0.id == id } }

    /// The icon that was saved, as it is called today: twelve drawings that could be picked until build 123 are gone, and the face that
    /// looks most like each took its place.
    static func today(_ saved: String?) -> String? {
        guard let id = saved, id.hasPrefix("kitten-") else { return saved }
        return ["02": "face-03", "03": "face-04", "10": "face-10", "11": "face-06"][String(id.suffix(2))] ?? You.start
    }

    /// Drawn once at any size, in the color of the text around it.
    @MainActor var image: NSImage? {
        if let i = Self.drawn[id] { return i }
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 28 28" width="28" height="28">"# + shape + "</svg>"
        guard let i = NSImage(data: Data(svg.utf8)) else { return nil }
        i.isTemplate = true
        Self.drawn[id] = i
        return i
    }
    @MainActor private static var drawn: [String: NSImage] = [:]
}

/// What your icon is, and your own picture once it is read.
@MainActor
final class You: ObservableObject {
    static let shared = You()
    static let initialsStyle = "initials", pictureStyle = "picture"
    /// Until you pick one.
    static let start = "face-01"

    @Published var style: String { didSet { UserDefaults.standard.set(style, forKey: Prefs.userIcon) } }
    @Published private(set) var picture: NSImage?

    private init() {
        style = YouFace.today(UserDefaults.standard.string(forKey: Prefs.userIcon)) ?? Self.start
        read()
    }

    private func read() {
        guard let path = UserDefaults.standard.string(forKey: Prefs.userPicture) else { return }
        Task.detached(priority: .utility) {
            let data = FileManager.default.contents(atPath: path)
            await MainActor.run { You.shared.picture = data.flatMap(NSImage.init(data:)) }
        }
    }

    /// A picture of yours becomes the icon: a small copy of it is kept, so the file itself can go.
    func use(_ file: URL) {
        let to = Paths.support.appendingPathComponent("you.png")
        Task.detached(priority: .userInitiated) {
            guard let img = NSImage(contentsOf: file), img.size.width > 0, let png = ProjectIcons.iconPNG(img), (try? png.write(to: to, options: .atomic)) != nil else { return }
            await MainActor.run {
                UserDefaults.standard.set(to.path, forKey: Prefs.userPicture)
                You.shared.picture = NSImage(data: png)
                You.shared.style = Self.pictureStyle
            }
        }
    }

    func choose() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.prompt = "Use Picture"
        if p.runModal() == .OK, let u = p.url { use(u) }
    }

    /// "Alex" → "A", "Minas Marios Kontis" → "MK".
    nonisolated static func initials(_ name: String) -> String {
        let firsts = name.split(whereSeparator: \.isWhitespace).compactMap { $0.first { $0.isLetter || $0.isNumber } }
        guard let a = firsts.first else { return "" }
        return (firsts.count > 1 ? String([a, firsts[firsts.count - 1]]) : String(a)).uppercased()
    }

    /// The name you gave, else the one macOS knows.
    static func name(_ saved: String) -> String { saved.trimmed.isEmpty ? NSFullUserName() : saved.trimmed }
}

/// Your icon at any size: `style` shows another than the one picked (the sheet's choices).
struct YouIcon: View {
    var size: CGFloat = 28
    var style: String? = nil
    @ObservedObject private var you = You.shared
    @AppStorage(Prefs.userName) private var name = ""

    static let paper = Theme.adaptive(light: NSColor(white: 0, alpha: 0.1), dark: NSColor(white: 1, alpha: 0.15))

    var body: some View {
        let style = style ?? you.style
        ZStack {
            Circle().fill(Self.paper)
            if style == You.pictureStyle, let img = you.picture {
                Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else if let face = YouFace.named(style)?.image {
                Image(nsImage: face).resizable().foregroundStyle(Theme.text1)
            } else if style == You.pictureStyle {
                Image(systemName: "photo").font(.system(size: size * 0.38)).foregroundStyle(Theme.text2)
            } else {
                let letters = You.initials(You.name(name))
                if letters.isEmpty { Image(systemName: "person.fill").font(.system(size: size * 0.46)).foregroundStyle(Theme.text1) }
                else { Text(letters).font(.system(size: size * (letters.count > 1 ? 0.39 : 0.46), weight: .semibold)).foregroundStyle(Theme.text1) }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

// MARK: - The room your accounts have left

/// Worked out when an account or a limit changes, once for however many changes come together: the rail only listens to
/// the answer.
@MainActor
final class AccountRoom: ObservableObject {
    static let shared = AccountRoom()

    struct Part: Equatable { var provider: Provider; var ready = 0, count = 0 }
    struct Shown: Equatable {
        /// The room left, averaged over your accounts; one at its limit counts as none.
        var left = 0.0
        var parts: [Part] = []
        /// The same for each CLI by itself, in both kinds of limit (AccountStrip.swift).
        var rooms: [CLIRoom] = []
        var free: Date?
        var ready: Int { parts.map(\.ready).reduce(0, +) }
        var count: Int { parts.map(\.count).reduce(0, +) }

        enum Level { case none, out, low, fine }
        var level: Level { count == 0 ? .none : ready == 0 ? .out : left < 0.2 ? .low : .fine }

        /// The accounts have been looked at since the app opened.
        var known = false
        /// Said on a new chat when nothing can run it.
        func missing(_ p: Provider) -> String? {
            guard known, !(parts.contains { $0.provider == p && $0.ready > 0 }) else { return nil }
            return parts.contains { $0.provider == p } ? "Every \(p.name) account is at its limit" : "No \(p.name) account is signed in"
        }

        /// Beside Accounts in the menu.
        var note: String { count == 0 ? "None yet" : "\(ready) of \(count) ready" }
        /// The same for the tooltip, one provider to a line.
        var words: String {
            switch level {
            case .none: return "No account yet"
            case .out: return (count == 1 ? "Your account is" : "All your accounts are") + " at the limit" + (free.map { ". Free again at \(Dates.clock($0))" } ?? "")
            case .low, .fine:
                let all = "\(Int((left * 100).rounded()))% left on your account" + (count == 1 ? "" : "s")
                return ([all] + parts.map { "\($0.provider.name): \($0.ready) of \($0.count) ready" }).joined(separator: "\n")
            }
        }
    }
    @Published private(set) var shown = Shown()
    private var bag: Set<AnyCancellable> = [], queued = false, looked = false, later: DispatchWorkItem?

    private init() {
        let m = AppModel.shared
        for p in [m.accounts.objectWillChange, m.usage.objectWillChange] { p.sink { [weak self] _ in MainActor.assumeIsolated { self?.note() } }.store(in: &bag) }
        note()
    }

    private func note() {
        guard !queued else { return }
        queued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            MainActor.assumeIsolated { self?.queued = false; self?.look() }
        }
    }

    func look() {
        let store = AppModel.shared.accounts
        if store.refreshing { looked = true }
        var now = Self.work(Router.outlooks(provider: nil))
        now.known = shown.known || !store.refreshing && (looked || !store.auth.isEmpty)
        if now != shown { shown = now }
        // A limit that resets gives room back though nothing is read then.
        later?.cancel()
        later = nil
        guard let next = now.rooms.flatMap({ [$0.five?.next, $0.week?.next, $0.back] }).compactMap({ $0 }).min() else { return }
        let again = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.look() } }
        later = again
        DispatchQueue.main.asyncAfter(deadline: .now() + max(60, next.timeIntervalSinceNow + 40), execute: again)
    }

    /// A second profile of an account has no room of its own, and one signed out has none.
    static func mine(_ all: [Outlook]) -> [Outlook] { all.filter { $0.state != .signedOut && !$0.reason.hasPrefix("Same account") } }

    /// The numbers over every provider, and those the row at the sidebar's foot shows of each.
    static func work(_ all: [Outlook]) -> Shown {
        let mine = mine(all)
        guard !mine.isEmpty else { return Shown() }
        let parts = Provider.allCases.compactMap { p -> Part? in
            let here = mine.filter { $0.account.provider == p }
            return here.isEmpty ? nil : Part(provider: p, ready: here.filter { [.best, .ready, .low].contains($0.state) }.count, count: here.count)
        }
        let left = mine.map { $0.state == .limited ? 0 : ($0.binding?.left ?? 100) }.reduce(0, +) / Double(mine.count) / 100
        return Shown(left: min(1, max(0, left)), parts: parts, rooms: CLIRoom.all(mine), free: mine.compactMap(\.freesAt).min())
    }
}

/// The ring: gray for the room left, orange when it is nearly gone, and whole and red when no account can run.
struct RoomRing: View {
    let room: AccountRoom.Shown
    var width: CGFloat = 1.5

    var body: some View {
        let level = room.level
        ZStack {
            Circle().stroke(Theme.text1.opacity(0.1), lineWidth: width)
            if level != .none {
                Circle().trim(from: 0, to: level == .out ? 1 : max(0.02, room.left))
                    .stroke(level == .out ? Theme.failed : level == .low ? Theme.needsYou : Theme.text2, style: StrokeStyle(lineWidth: width, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .padding(width / 2)
    }
}

// MARK: - At the rail's foot

struct YouButton: View {
    /// The column's: a gear that opens the settings. Its right-click has the same menu, which begins with you.
    var gear = false
    /// How wide it is, when it doesn't stand on the rail.
    var room: CGFloat? = nil
    /// The settings are the page now open.
    var on = false
    @ObservedObject private var account = AccountRoom.shared
    @AppStorage(Prefs.userName) private var name = ""
    @State private var hovering = false
    @State private var picking = false
    @State private var place = CGRect.zero
    static let ring: CGFloat = 35

    var body: some View {
        Button(action: gear ? { SettingsTab.open() } : open) {
            Group {
                if gear {
                    Image(systemName: "gearshape").font(.system(size: 14)).foregroundStyle(on || hovering ? Theme.text1 : Theme.text2)
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? Theme.rowSelected : hovering ? Theme.hover : .clear))
                } else {
                    YouIcon(size: 28)
                        .overlay { if hovering { Circle().fill(Theme.hover) } }
                        .frame(width: Self.ring, height: Self.ring)
                        .overlay(RoomRing(room: account.shown))
                }
            }
            .frame(width: room ?? RailView.width, height: gear ? 30 : 40)
            .contentShape(Rectangle())
        }
            .buttonStyle(.plain)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { place = $0 }
            .onDrop(of: [.fileURL], isTargeted: nil) { items in
                _ = items.first?.loadObject(ofClass: NSURL.self) { u, _ in if let u = u as? URL { Task { @MainActor in You.shared.use(u) } } }
                return !items.isEmpty
            }
            .rightClickMenu { entries }
            .onHover { hovering = $0 }
            .help(gear ? "Settings (⌘,)\nRight-click for more" : You.name(name) + "\n" + account.shown.words)
            .accessibilityLabel(gear ? "Settings" : "You: accounts, settings and more")
            .accessibilityValue(gear ? "" : account.shown.words)
            .sheet(isPresented: $picking) { YouSheet { picking = false }.modifier(AsWindow()) }
            .onReceive(NotificationCenter.default.publisher(for: SidebarShots.open)) {
                if $0.object as? String == "you" { open() }
                if $0.object as? String == "settings" { SettingsTab.open() }
                picking = $0.object as? String == "you-sheet"
            }
    }

    /// The menu opens upward from the icon, its foot just over it.
    private func open() {
        guard let w = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }), let h = w.contentView?.bounds.height else { return }
        let tall = NSHostingView(rootView: FloatingMenuView(entries: entries, close: {})).fittingSize.height
        let top = w.convertPoint(toScreen: NSPoint(x: place.minX + 7, y: h - place.minY))
        FloatingMenu.shared.show(entries, at: NSPoint(x: top.x, y: top.y + tall + 2), in: w)
    }

    var entries: [MenuEntry] {
        let m = AppModel.shared, off = SlimPlaces.now.off
        func page(_ p: NavItem) -> MenuEntry { .item(p.name, p.sign) { RailView.pick(p, model: m) } }
        // On the rail the button is your icon itself.
        var e: [MenuEntry] = gear ? [.view(AnyView(YouMenuRow { picking = true })), .divider] : []
        e += [
            .view(AnyView(NotedMenuRow(title: "Accounts", symbol: "person.2", note: account.shown.note, tint: account.shown.level == .out ? Theme.failed : Theme.text3) { m.selection = .accounts })),
            .view(AnyView(NotedMenuRow(title: "Analytics", symbol: "chart.bar", note: UsageMenu.note) { UsageMenu.open() })),
            .item("Projects", "folder") { m.selection = .workspaces },
        ]
        // Activity, and the pages you took off the rail.
        e += off.reversed().map(page)
        e += [
            .item("Browser", "globe") { m.toggleDockTab(.browser) },
            .divider,
        ]
        if !gear { e += [.item("Change Icon…", "face.smiling") { picking = true }, .divider] }
        e += RailWay.menu + [
            .divider,
            .item("Report a Bug…", "ladybug") { BugReporter.shared.open() },
            .item("Settings…", "gearshape") { SettingsTab.open() },
        ]
        return e
    }
}

extension SlimPlaces {
    /// As saved now, for what isn't a view.
    @MainActor static var now: SlimPlaces {
        let d = UserDefaults.standard
        func s(_ k: String) -> String { d.string(forKey: k) ?? "" }
        return SlimPlaces.read(s(key), nav: s(NavOrder.key), list: s(NavPlaces.listKey), unpinned: s(RailUnpinned.key))
    }
}

/// A row of the app's menu with a few faint words at its end.
struct NotedMenuRow: View {
    let title: String, symbol: String, note: String
    var tint: Color = Theme.text3
    let action: () -> Void

    var body: some View {
        FloatingMenuRow(title: title, symbol: symbol) { FloatingMenu.shared.hide(); action() }
            .overlay(alignment: .trailing) { Text(note).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(tint).padding(.trailing, 9).allowsHitTesting(false) }
            // The menu gives a row of our own a margin the others don't have.
            .padding(.horizontal, -8).padding(.vertical, -5)
            .accessibilityElement(children: .combine)
    }
}

/// You at the head of the gear's menu: your icon and your name, which a click changes.
struct YouMenuRow: View {
    let action: () -> Void
    @AppStorage(Prefs.userName) private var name = ""
    @State private var hovering = false

    var body: some View {
        Button { FloatingMenu.shared.hide(); action() } label: {
            HStack(spacing: 8) {
                YouIcon(size: 20)
                Text(You.name(name)).font(.system(size: 13)).foregroundStyle(Theme.text1).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, 7).padding(.trailing, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(hovering ? 0.09 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .padding(.horizontal, -8).padding(.vertical, -5)
        .help("Change your icon and your name")
    }
}

// MARK: - Change Icon…

struct YouSheet: View {
    var done: () -> Void
    @ObservedObject private var you = You.shared
    @AppStorage(Prefs.userName) private var name = ""

    var body: some View {
        VStack(spacing: 20) {
            YouIcon(size: 72)
            TextField("Your name", text: $name)
                .textFieldStyle(.plain).multilineTextAlignment(.center).font(.system(size: 15, weight: .medium))
                .frame(width: 200)
                .onSubmit(done)
            VStack(spacing: 10) {
                let all = [You.initialsStyle] + YouFace.all.map(\.id) + [You.pictureStyle]
                ForEach(Array(stride(from: 0, to: all.count, by: 5)), id: \.self) { row in
                    HStack(spacing: 12) { ForEach(all[row..<min(row + 5, all.count)], id: \.self) { choice($0) } }
                }
            }
            Button(action: done) {
                Text("Done").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.onInk)
                    .frame(width: 96, height: 28).background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.ink))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 28).padding(.top, 30).padding(.bottom, 24)
        .background(Theme.canvas)
        .onExitCommand(perform: done)
    }

    private func choice(_ style: String) -> some View {
        let on = you.style == style
        let help = YouFace.named(style)?.title ?? (style == You.initialsStyle ? "Your initials" : you.picture == nil ? "Choose a picture" : "Your picture. Click it again for another")
        return Button {
            if style == You.pictureStyle, on || you.picture == nil { you.choose() } else { you.style = style }
        } label: {
            YouIcon(size: 42, style: style)
                .padding(4)
                .overlay { if on { Circle().strokeBorder(Theme.ink, lineWidth: 1.5) } }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help).accessibilityLabel(help).accessibilityAddTraits(on ? .isSelected : [])
    }
}
