import SwiftUI
import AppKit

// Report a bug in two seconds without leaving what you're doing: a one-line input opens right at the cursor, Enter
// files it in Linear with the context attached (page, session, model, account, folder, repo and branch, the text that
// was clicked, a picture of the window), Esc closes it. Ways in:
//   - ⌥ right-click anywhere in the window (always on);
//   - Bug Mode (the ladybug in the top bar, ⌃⌘B): every right-click opens it, the window gets a faint red edge;
//   - Report Bug… in a session's ⋯ menu and an answer's right-click menu; ⌥⌘B at the mouse.
// Without Linear connected (Settings › Linear) a report is kept here and sent once it is.

struct BugReport: Codable, Identifiable, Hashable {
    struct Field: Codable, Hashable { var name: String; var value: String }

    var id = UUID()
    var created = Date()
    var text: String
    var context: [Field]
    var cwd: String?
    var shot: String?            // the window's picture, a PNG in Application Support/Coworker Code/BugShots
    var issue: Linear.Issue?
    var error: String?

    var title: String {
        let first = text.split(separator: "\n").first.map(String.init)?.trimmed ?? ""
        return first.isEmpty ? "Bug from \(AppInfo.name)" : first.clipped(90)
    }

    /// The issue's description: what was typed after the first line, the context, then the picture.
    func markdown(shotURL: String?) -> String {
        let rest = text.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().joined(separator: "\n").trimmed
        var out = rest.isEmpty ? "" : rest + "\n\n"
        out += "---\n**Reported from \(AppInfo.name)**\n"
        out += context.map { "- **\($0.name):** \($0.value.replacingOccurrences(of: "\n", with: " "))" }.joined(separator: "\n")
        if let shotURL { out += "\n\n![Window](\(shotURL))" }
        return out
    }
}

@MainActor
final class BugInbox: ObservableObject {
    static let shared = BugInbox()
    @Published private(set) var reports: [BugReport] = []
    private let file = Paths.support.appendingPathComponent("bug-reports.json")
    static let shots = Paths.support.appendingPathComponent("BugShots", isDirectory: true)

    init() {
        if let d = try? Data(contentsOf: file), let r = try? JSONDecoder.iso.decode([BugReport].self, from: d) { reports = r }
    }

    var unsent: [BugReport] { reports.filter { $0.issue == nil } }

    private func upsert(_ r: BugReport) {
        if let i = reports.firstIndex(where: { $0.id == r.id }) { reports[i] = r } else { reports.insert(r, at: 0) }
        if reports.count > 300 { reports.removeLast(reports.count - 300) }
        if let d = try? JSONEncoder.iso.encode(reports) { try? d.write(to: file, options: .atomic) }
    }

    /// Keeps the report, adds the repo line, then files it in Linear when connected.
    func file(_ report: BugReport) async -> BugReport {
        var r = report
        upsert(r)
        if let cwd = r.cwd, !r.context.contains(where: { $0.name == "Repo" }), let g = await GitInfo.load(cwd) {
            var repo = "\(g.repo) · \(g.branch == "HEAD" ? "detached" : g.branch) at \(g.head)"
            if g.isWorktree { repo += " (worktree)" }
            if g.changed > 0 { repo += " · \(g.changed) uncommitted" }
            if let a = g.ahead, a > 0 { repo += " · \(a) not pushed" }
            r.context.insert(.init(name: "Repo", value: repo), at: min(r.context.count, 3))
            upsert(r)
        }
        guard let team = Linear.team, Linear.key != nil else { return await fileThroughHumanlike(r) }
        do {
            var shotURL: String?
            if let p = r.shot, let png = try? Data(contentsOf: URL(fileURLWithPath: p)) {
                shotURL = try? await Linear.upload(png: png, name: "coworker-bug-\(r.id.uuidString.prefix(8)).png")
            }
            r.issue = try await Linear.createIssue(title: r.title, description: r.markdown(shotURL: shotURL), team: team)
            r.error = nil
        } catch {
            r.error = error.localizedDescription
        }
        upsert(r)
        return r
    }

    /// Files it in the project linked to its workspace, through the Humanlike MCP (Linear connected in Humanlike).
    /// The window's picture stays on this Mac: its path goes in the description.
    private func fileThroughHumanlike(_ report: BugReport) async -> BugReport {
        var r = report
        let hub = LinearHub.shared
        await hub.connect()
        guard hub.connected == true else { return r }
        let w = r.cwd.flatMap { AppModel.shared.workspaces.workspace(for: $0) }
        guard let scope = hub.scope(for: w) ?? hub.scope(for: AppModel.shared.workspaces.assistant) else { return r }
        var md = r.markdown(shotURL: nil)
        if let p = r.shot { md += "\n\nPicture of the window (on the reporter's Mac): `\(p)`" }
        do {
            let i = try await hub.add(r.title, scope: scope, description: md, labels: ["Bug"])
            r.issue = Linear.Issue(identifier: i.id, url: i.url ?? "https://linear.app")
            r.error = nil
        } catch {
            r.error = error.localizedDescription
        }
        upsert(r)
        return r
    }

    /// Sends every report kept while Linear wasn't connected (or failed). Returns how many went.
    private var sending = false

    func sendUnsent() async -> Int {
        guard !sending else { return 0 }
        sending = true
        defer { sending = false }
        var sent = 0
        for r in unsent.reversed() { if await file(r).issue != nil { sent += 1 } }
        return sent
    }

    func remove(_ r: BugReport) {
        reports.removeAll { $0.id == r.id }
        if let p = r.shot { try? FileManager.default.removeItem(atPath: p) }
        if let d = try? JSONEncoder.iso.encode(reports) { try? d.write(to: file, options: .atomic) }
    }
}

// MARK: - What the report says about where it came from

enum BugContext {
    @MainActor static func fields(session: AgentSession?, clicked: String?) -> [BugReport.Field] {
        let model = AppModel.shared
        var f: [BugReport.Field] = []
        f.append(.init(name: "Page", value: page(model.selection)))
        if let s = session {
            var line = "\(s.title) (\(s.provider.name)"
            if !s.config.model.isEmpty { line += ", \(ModelCatalog.name(s.config.model))" }
            if !s.config.effort.isEmpty { line += ", \(s.config.effort)" }
            line += ")"
            if s.kind != .root { line += " · \(s.kind.title)" }
            f.append(.init(name: "Session", value: line))
            if let a = model.accounts.account(s.accountId) { f.append(.init(name: "Account", value: a.name)) }
            f.append(.init(name: "Folder", value: Paths.tilde(s.cwd)))
            f.append(.init(name: "State", value: stateText(s)))
            if let v = s.appVersion { f.append(.init(name: "Session made on", value: v)) }
            if let last = AppInfo.turnBuilds(s.items).last { f.append(.init(name: "Last turn ran on", value: last)) }
        }
        if let c = clicked?.trimmed, !c.isEmpty { f.append(.init(name: "Clicked", value: c.clipped(400))) }
        f.append(.init(name: "App", value: "\(AppInfo.name) \(AppInfo.label) · macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"))
        f.append(.init(name: "When", value: ISO8601DateFormatter().string(from: Date())))
        return f
    }

    @MainActor static func page(_ s: SidebarItem?) -> String {
        guard let s else { return "None" }
        switch s {
        case .session: return "Session"
        default: return String(describing: s).components(separatedBy: "(").first?.capitalized ?? "Page"
        }
    }

    @MainActor static func stateText(_ s: AgentSession) -> String {
        switch s.state {
        case .idle: return "idle"
        case .starting: return "starting"
        case .running: return "running"
        case .waiting: return "waiting for approval"
        case .failed(let m): return "failed: " + m.clipped(160)
        }
    }

    /// The words under the pointer, from the accessibility tree (SwiftUI's text has no NSTextView to read).
    @MainActor static func textUnder(_ window: NSWindow, screenPoint: NSPoint) -> String? {
        guard let content = window.contentView else { return nil }
        var el: Any? = content.accessibilityHitTest(screenPoint)
        for _ in 0..<4 {
            guard let e = el as? NSAccessibilityProtocol else { break }
            let words = [e.accessibilityValue() as? String, e.accessibilityLabel(), e.accessibilityTitle()]
                .compactMap { $0?.trimmed }.first { !$0.isEmpty }
            if let words { return words }
            el = e.accessibilityParent()
        }
        return nil
    }

    /// A picture of the app's own window (no Screen Recording grant needed), at most 1800 px wide, saved as PNG.
    @MainActor static func picture(of window: NSWindow, id: UUID) -> String? {
        let cg: CGImage? = Shots.windowImage(window) ?? {
            guard let v = window.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
            v.cacheDisplay(in: v.bounds, to: rep)
            return rep.cgImage
        }()
        guard let cg else { return nil }
        let scale = min(1, 1800 / CGFloat(cg.width))
        let w = Int(CGFloat(cg.width) * scale), h = Int(CGFloat(cg.height) * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = ctx.makeImage(), let png = NSBitmapImageRep(cgImage: small).representation(using: .png, properties: [:]) else { return nil }
        try? FileManager.default.createDirectory(at: BugInbox.shots, withIntermediateDirectories: true)
        let url = BugInbox.shots.appendingPathComponent("\(id.uuidString).png")
        return (try? png.write(to: url)) != nil ? url.path : nil
    }
}

// MARK: - The input at the cursor

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class BugDraft: ObservableObject {
    @Published var text = ""
    @Published var fields: [BugReport.Field] = []
    @Published var shot: String?
    @Published var image: NSImage?
    var id = UUID()
    var cwd: String?
}

@MainActor
final class BugReporter {
    static let shared = BugReporter()
    private var panel: KeyPanel?
    private let draft = BugDraft()
    private var resignObserver: Any?
    private var lastPoint = NSPoint.zero
    private weak var origin: NSWindow?

    var isOpen: Bool { panel?.isVisible == true }

    /// Opens the input at `point` (screen coordinates). `clicked`: words to attach; nil reads what's under the point.
    func open(at point: NSPoint = NSEvent.mouseLocation, window: NSWindow? = nil, session: AgentSession? = nil, clicked: String? = nil) {
        let win = window ?? NSApp.windows.first { $0.isVisible && !($0 is NSPanel) && $0.frame.width > 600 }
        let s = session ?? AppModel.shared.selectedSession
        draft.id = UUID()
        draft.text = ""
        draft.shot = nil
        draft.image = nil
        draft.cwd = s?.cwd
        draft.fields = BugContext.fields(session: s, clicked: clicked ?? win.flatMap { BugContext.textUnder($0, screenPoint: point) })
        origin = win
        lastPoint = point
        let p = panel ?? make()
        p.setContentSize(p.contentView?.fittingSize ?? NSSize(width: 380, height: 80))
        place(p, at: point)
        p.alphaValue = 1
        p.makeKeyAndOrderFront(nil)
        // The picture is taken after the input is up, so opening stays instant (the input is its own window, not in it).
        if let win {
            let id = draft.id
            DispatchQueue.main.async { [draft] in
                guard draft.id == id, let path = BugContext.picture(of: win, id: id) else { return }
                draft.shot = path
                draft.image = NSImage(contentsOfFile: path)
            }
        }
    }

    private func make() -> KeyPanel {
        let p = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 80), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.hidesOnDeactivate = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.transient, .ignoresCycle]
        let host = NSHostingView(rootView: BugInputView(draft: draft, submit: { [weak self] in self?.submit() }, cancel: { [weak self] in self?.close() }))
        host.sizingOptions = [.preferredContentSize]
        p.contentView = host
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: p, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        panel = p
        return p
    }

    private func place(_ p: NSPanel, at point: NSPoint) {
        let size = p.frame.size
        var origin = NSPoint(x: point.x + 6, y: point.y - size.height - 6)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main {
            let v = screen.visibleFrame
            origin.x = min(max(v.minX + 8, origin.x), v.maxX - size.width - 8)
            if origin.y < v.minY + 8 { origin.y = point.y + 6 }
            origin.y = min(origin.y, v.maxY - size.height - 8)
        }
        p.setFrameOrigin(origin)
    }

    func close() {
        guard let p = panel, p.isVisible else { return }
        p.orderOut(nil)
        // Back to the window it opened over, unless the user just clicked another one.
        if NSApp.keyWindow == nil || NSApp.keyWindow === p { origin?.makeKey() }
    }

    func submit() {
        let t = draft.text.trimmed
        guard !t.isEmpty else { close(); return }
        let report = BugReport(id: draft.id, text: t, context: draft.fields, cwd: draft.cwd, shot: draft.shot)
        ReportUploader.shared.bugFiled(report)      // to the developer's bug inbox too, when allowed (ReportUploader.swift)
        let point = lastPoint
        draft.text = ""
        close()
        Task {
            let r = await BugInbox.shared.file(report)
            if let i = r.issue {
                Toast.show("Filed \(i.identifier)", symbol: "checkmark.circle.fill", tint: .green, url: URL(string: i.url), near: point)
            } else if (Linear.key == nil || Linear.team == nil) && LinearHub.shared.connected != true {
                Toast.show("Saved. Connect Linear in Settings to send it", symbol: "tray.and.arrow.down.fill", tint: .secondary, url: nil, near: point)
            } else {
                Toast.show("Saved, not sent: \(r.error ?? "Linear failed")", symbol: "exclamationmark.triangle.fill", tint: .orange, url: nil, near: point)
            }
        }
    }
}

struct BugInputView: View {
    @ObservedObject var draft: BugDraft
    var submit: () -> Void
    var cancel: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "ladybug.fill").font(.system(size: 11)).foregroundStyle(.red.opacity(0.75))
                TextField("What's wrong?", text: $draft.text, prompt: Text(""), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13)).hint("What's wrong?", draft.text.isEmpty)
                    .lineLimit(1...5)
                    .focused($focused)
                    .onSubmit(submit)
                Text(Linear.team?.key ?? "Saved").font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.text3)
                    .help(Linear.team.map { "Files an issue in \($0.name). Enter to file, Esc to close." } ?? "Linear isn't connected: the report is kept on this Mac (Settings › Linear).")
            }
            HStack(spacing: 4) {
                if let img = draft.image {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fill).frame(width: 26, height: 16)
                        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
                        .help("A picture of the window goes with it")
                }
                ForEach(chips, id: \.self) { c in
                    Text(c).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                }
                Spacer(minLength: 0)
            }
            .help(draft.fields.map { "\($0.name): \($0.value)" }.joined(separator: "\n"))
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(width: 380, alignment: .leading)
        .background(VisualEffect(material: .popover))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        .onExitCommand(perform: cancel)
        .onAppear { focused = true }
        .onChange(of: draft.id) { _, _ in focused = true }
    }

    /// The context in a few words: the session, the clicked words.
    var chips: [String] {
        var out: [String] = []
        if let s = draft.fields.first(where: { $0.name == "Session" })?.value { out.append(s.components(separatedBy: " (").first?.clipped(28) ?? s) }
        else if let p = draft.fields.first(where: { $0.name == "Page" })?.value { out.append(p) }
        if let c = draft.fields.first(where: { $0.name == "Clicked" })?.value { out.append("“" + c.clipped(30) + "”") }
        return out
    }
}

// MARK: - The confirmation near the cursor

@MainActor
enum Toast {
    private static var panel: NSPanel?
    private static var url: URL?
    private static var serial = 0

    static func show(_ text: String, symbol: String, tint: Color, url: URL?, near point: NSPoint) {
        serial += 1
        let mine = serial
        Toast.url = url
        let p = panel ?? {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.level = .floating
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.transient, .ignoresCycle]
            panel = p
            return p
        }()
        let view = Button { if let u = Toast.url { Browsers.open(u) } } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(tint)
                Text(text).font(.system(size: 12, weight: .medium)).lineLimit(1)
                if url != nil { Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(VisualEffect(material: .popover))
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1)))
        }
        .buttonStyle(.plain)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = [.preferredContentSize]
        p.contentView = host
        let size = host.fittingSize
        p.setContentSize(size)
        p.setFrameOrigin(NSPoint(x: point.x + 8, y: point.y - size.height - 8))
        p.alphaValue = 1
        p.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + (url == nil ? 2.2 : 3.5)) {
            guard mine == serial else { return }
            NSAnimationContext.runAnimationGroup({ c in c.duration = 0.35; p.animator().alphaValue = 0 }) {
                MainActor.assumeIsolated { if mine == serial { p.orderOut(nil) } }
            }
        }
    }
}

// MARK: - Right-click

/// ⌥ right-click (or Control-⌥-click) opens the bug input anywhere in the window; in Bug Mode every right-click does.
@MainActor
final class BugClicks {
    static let shared = BugClicks()
    private var monitor: Any?

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown, .keyDown]) { e in
            MainActor.assumeIsolated { BugClicks.shared.handle(e) ? nil : e }
        }
    }

    /// True when the click opened the input (and is swallowed).
    private func handle(_ e: NSEvent) -> Bool {
        // Esc leaves Bug Mode (when the input isn't open; there Esc closes the input).
        if e.type == .keyDown {
            guard e.keyCode == 53, AppModel.shared.bugMode, !BugReporter.shared.isOpen, AppModel.shared.fullArtifact == nil else { return false }
            AppModel.shared.bugMode = false
            return true
        }
        let right = e.type == .rightMouseDown || (e.type == .leftMouseDown && e.modifierFlags.contains(.control))
        guard right, let w = e.window, !(w is NSPanel), w.contentView != nil else { return false }
        guard AppModel.shared.bugMode || e.modifierFlags.contains(.option) else { return false }
        BugReporter.shared.open(at: NSEvent.mouseLocation, window: w)
        return true
    }
}

// MARK: - Settings › Linear

struct LinearSettings: View {
    @State private var key = ""
    @State private var teams: [Linear.Team] = []
    @State private var team: Linear.Team? = Linear.team
    @State private var status = ""
    @State private var busy = false
    @ObservedObject private var inbox = BugInbox.shared

    var body: some View {
        Section("Linear (bug reports)") {
            if Linear.key == nil || teams.isEmpty && team == nil {
                SecureField("Personal API key (lin_api_…)", text: $key)
                HStack {
                    Button(busy ? "Connecting…" : "Connect") { Task { await connect() } }.disabled(busy || key.trimmed.isEmpty)
                    Link("Make a key", destination: URL(string: "https://linear.app/settings/account/security")!).font(.caption)
                }
            }
            if !teams.isEmpty || team != nil {
                Picker("File bugs in", selection: $team) {
                    if let t = team, !teams.contains(t) { Text("\(t.name) (\(t.key))").tag(Optional(t)) }
                    ForEach(teams) { t in Text("\(t.name) (\(t.key))").tag(Optional(t)) }
                }
                .onChange(of: team) { _, t in Linear.team = t }
                HStack {
                    Button("Disconnect") { SecretStore.delete(Linear.keyName); Linear.team = nil; team = nil; teams = []; status = "" }

                }
            }
            if !inbox.unsent.isEmpty && (Linear.connected || LinearHub.shared.connected == true) {
                Button("Send \(inbox.unsent.count) saved report\(inbox.unsent.count == 1 ? "" : "s")") {
                    Task { busy = true; let n = await inbox.sendUnsent(); busy = false; status = "Sent \(n)." }
                }.disabled(busy)
            }
            if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
            Text("⌥ right-click anywhere, or turn on Bug Mode (⌃⌘B) to report with a plain right-click. \(inbox.reports.count) reports so far, \(inbox.unsent.count) not sent.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task { if Linear.key != nil, teams.isEmpty { teams = (try? await Linear.teams()) ?? [] } }
    }

    func connect() async {
        busy = true
        defer { busy = false }
        do {
            let k = key.trimmed
            let list = try await Linear.teams(key: k)
            SecretStore.set(Linear.keyName, k)
            key = ""
            teams = list
            if team == nil || !list.contains(team!) { team = list.first; Linear.team = list.first }
            status = "Connected: \(list.count) team\(list.count == 1 ? "" : "s")."
        } catch {
            status = error.localizedDescription
        }
    }
}
