import SwiftUI
import AppKit

// The admin bug inbox: everyone's bug reports, crashes, freezes and kills (sent by ReportUploader.swift to the
// coworker-code-reports Worker), plus this Mac's own exits.log and hang samples. Only a copy that holds the admin key
// shows it: the key sits in the Keychain (Settings › Reports to the developer › Admin, or found once by the
// access-tokens `tok` tool as COWORKER_REPORTS_ADMIN_KEY), and the top bar gets a ladybug that opens the inbox window.
// Design: docs/admin-inbox/index.html, option A (one list, counts in a line).

enum AdminKey {
    static let name = "reports-admin-key"
    static let tokName = "COWORKER_REPORTS_ADMIN_KEY"
    static var tokPath: String { NSHomeDirectory() + "/.agents/skills/access-tokens/bin/tok" }

    /// COWORKER_CODE_ADMIN_KEY (screenshot runs) or the Keychain.
    static func read() -> String? {
        if let k = ProcessInfo.processInfo.environment["COWORKER_CODE_ADMIN_KEY"], !k.isEmpty { return k }
        return SecretStore.get(name).flatMap { $0.trimmed.isEmpty ? nil : $0.trimmed }
    }

    /// Asks tok for the key (Minas's Mac only has it). Never logged.
    static func fromTok() async -> String? {
        guard FileManager.default.isExecutableFile(atPath: tokPath) else { return nil }
        return await Task.detached { () -> String? in
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = ["python3", tokPath, "get", tokName]
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
            p.environment = env
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            p.standardInput = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return nil }
            let d = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let k = String(decoding: d, as: UTF8.self).trimmed
            return p.terminationStatus == 0 && k.count >= 16 && !k.contains("\n") ? k : nil
        }.value
    }
}

@MainActor
final class AdminState: ObservableObject {
    static let shared = AdminState()
    @Published private(set) var key: String? = AdminKey.read()
    @Published var unseen = 0
    private var triedTok = false
    static let seenKey = "reports.adminSeen"

    var hasKey: Bool { key != nil }

    func save(_ k: String) { SecretStore.set(AdminKey.name, k); key = k }
    func remove() { SecretStore.delete(AdminKey.name); key = nil; unseen = 0 }

    /// Once per launch, on a Mac with tok and no key yet: a matching key found there unlocks the inbox.
    func autoFind() async {
        guard key == nil, !triedTok, !Lifecycle.developerRun, FileManager.default.fileExists(atPath: AdminKey.tokPath) else { return }
        triedTok = true
        if let k = await AdminKey.fromTok(), await AdminAPI.check(k) { save(k) }
    }

    /// How many reports came in since the inbox was last opened (for the dot on the ladybug).
    func pollUnseen() async {
        guard let key, let list = try? await AdminAPI.list(key: key, limit: 100) else { return }
        let seen = UserDefaults.standard.double(forKey: Self.seenKey)
        unseen = list.reports.filter { $0.created > seen && $0.install != ReportUploader.installId }.count
    }

    func markSeen() {
        UserDefaults.standard.set(Date().timeIntervalSince1970 * 1000, forKey: Self.seenKey)
        unseen = 0
    }
}

// MARK: - The server

struct RemoteReport: Codable, Identifiable, Hashable {
    var id: String
    var created: Double
    var at: Double?
    var install: String
    var kind: String
    var version: String?
    var os: String?
    var title: String?
    var text: String?
    var page: String?
    var fields: [BugReport.Field]
    var frames: [String]
    var hasShot: Bool

    var when: Date { Date(timeIntervalSince1970: (at ?? created) / 1000) }
    var heading: String { (title?.trimmed).flatMap { $0.isEmpty ? nil : $0 } ?? AdminInboxModel.kindName(kind) }
}

struct RemoteVersion: Codable, Hashable {
    var version: String?
    var bug = 0, crash = 0, freeze = 0, kill = 0, total = 0
    var last: Double = 0
}

struct RemoteList: Codable {
    var reports: [RemoteReport]
    var versions: [RemoteVersion]
    var installs: Int
}

enum AdminAPI {
    struct Failure: LocalizedError { var errorDescription: String? }

    private static func request(_ path: String, key: String, query: [URLQueryItem] = [], method: String = "GET") -> URLRequest {
        var c = URLComponents(url: ReportUploader.base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query }
        var r = URLRequest(url: c.url!)
        r.httpMethod = method
        r.timeoutInterval = 20
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return r
    }

    static func list(key: String, kind: String? = nil, version: String? = nil, install: String? = nil, limit: Int = 300) async throws -> RemoteList {
        var q = [URLQueryItem(name: "limit", value: String(limit))]
        if let kind { q.append(.init(name: "kind", value: kind)) }
        if let version { q.append(.init(name: "version", value: version)) }
        if let install { q.append(.init(name: "install", value: install)) }
        let (d, resp) = try await URLSession.shared.data(for: request("v1/reports", key: key, query: q))
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw Failure(errorDescription: "The server refused the admin key.") }
        guard status == 200 else { throw Failure(errorDescription: "The server answered \(status).") }
        return try JSONDecoder().decode(RemoteList.self, from: d)
    }

    static func check(_ key: String) async -> Bool { (try? await list(key: key, limit: 1)) != nil }

    static func shot(key: String, id: String) async -> NSImage? {
        guard let (d, resp) = try? await URLSession.shared.data(for: request("v1/reports/\(id)/shot", key: key)),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return NSImage(data: d)
    }

    static func delete(key: String, id: String) async -> Bool {
        guard let (_, resp) = try? await URLSession.shared.data(for: request("v1/reports/\(id)", key: key, method: "DELETE")) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }
}

// MARK: - This Mac

struct LocalHang: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var date: Date
    var frames: [String]
}

enum LocalDiagnostics {
    /// The newest exits.log lines first.
    static func lines(limit: Int = 60) -> [String] {
        let text = (try? String(contentsOf: Diagnostics.log, encoding: .utf8)) ?? ""
        return Array(text.split(separator: "\n").map(String.init).suffix(limit).reversed())
    }

    static func hangs(limit: Int = 10) -> [LocalHang] {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: Diagnostics.hangs, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.pathExtension == "txt" }.sorted { $0.lastPathComponent > $1.lastPathComponent }.prefix(limit).map { u in
            let date = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let frames = (try? String(contentsOf: u, encoding: .utf8)).map { ExitRecords.topFrames(sample: $0, max: 8) } ?? []
            return LocalHang(name: u.lastPathComponent, date: date, frames: frames)
        }
    }

    /// "2026-12-06T21:14:02+02:00  [0.1.0 (8)]  text" → "6 Dec 21:14  [0.1.0 (8)]  text".
    static func short(_ line: String) -> String {
        guard let l = ExitRecords.parse(line) else { return line }
        let f = DateFormatter(); f.dateFormat = "d MMM HH:mm"
        return "\(f.string(from: l.at))  [\(l.version)]  \(l.text)"
    }
}

// MARK: - The model

@MainActor
final class AdminInboxModel: ObservableObject {
    enum Scope: String, CaseIterable { case everyone = "Everyone", thisMac = "This Mac" }

    @Published var list: RemoteList?
    @Published var error: String?
    @Published var loading = false
    @Published var kind: String? { didSet { if kind != oldValue { Task { await load() } } } }
    @Published var version: String? { didSet { if version != oldValue { Task { await load() } } } }
    @Published var scope: Scope = .everyone { didSet { if scope != oldValue { Task { await load() } } } }
    @Published var open: String?
    @Published var shots: [String: NSImage] = [:]
    @Published var note = ""
    @Published var logLines: [String] = []
    @Published var hangs: [LocalHang] = []
    @Published var openHang: String?
    @Published var allLines = false

    static let kinds: [(key: String, name: String)] = [("bug", "Bugs"), ("crash", "Crashes"), ("freeze", "Freezes"), ("kill", "Kills")]

    nonisolated static func kindName(_ k: String) -> String {
        switch k { case "bug": return "Bug report"; case "crash": return "Crash"; case "freeze": return "Freeze"; case "kill": return "Killed"; default: return k.capitalized }
    }

    /// Counts per kind over the versions shown (all, or the one picked).
    func count(_ kind: String?) -> Int {
        let vs = (list?.versions ?? []).filter { version == nil || $0.version == version }
        switch kind {
        case "bug": return vs.reduce(0) { $0 + $1.bug }
        case "crash": return vs.reduce(0) { $0 + $1.crash }
        case "freeze": return vs.reduce(0) { $0 + $1.freeze }
        case "kill": return vs.reduce(0) { $0 + $1.kill }
        default: return vs.reduce(0) { $0 + $1.total }
        }
    }

    /// "0.1.0 (8): 2 bugs, 9 freezes, 3 kills".
    static func versionLine(_ v: RemoteVersion) -> String {
        let parts = [(v.bug, "bug", "bugs"), (v.crash, "crash", "crashes"), (v.freeze, "freeze", "freezes"), (v.kill, "kill", "kills")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.0 == 1 ? $0.1 : $0.2)" }
        return parts.joined(separator: ", ")
    }

    func load() async {
        refreshLocal()
        guard let key = AdminState.shared.key else { error = "No admin key on this Mac."; return }
        loading = true
        defer { loading = false }
        do {
            list = try await AdminAPI.list(key: key, kind: kind, version: version, install: scope == .thisMac ? ReportUploader.installId : nil)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func refreshLocal() {
        logLines = LocalDiagnostics.lines()
        hangs = LocalDiagnostics.hangs()
    }

    func toggle(_ r: RemoteReport) {
        open = open == r.id ? nil : r.id
        if open == r.id, r.hasShot, shots[r.id] == nil, let key = AdminState.shared.key {
            Task { if let img = await AdminAPI.shot(key: key, id: r.id) { shots[r.id] = img } }
        }
    }

    func copyAsIssue(_ r: RemoteReport) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("# \(r.heading)\n\n" + Self.issueBody(r), forType: .string)
        note = "Copied \"\(r.heading.clipped(40))\" as an issue."
    }

    func openInLinear(_ r: RemoteReport) {
        if let team = Linear.team, Linear.key != nil {
            Task {
                do {
                    let i = try await Linear.createIssue(title: r.heading, description: Self.issueBody(r), team: team)
                    note = "Filed \(i.identifier)."
                    if let u = URL(string: i.url) { Browsers.open(u) }
                } catch {
                    note = "Linear: \(error.localizedDescription)"
                }
            }
        } else if let u = Self.linearNewURL(r) {
            Browsers.open(u)
        }
    }

    func delete(_ r: RemoteReport) {
        guard let key = AdminState.shared.key else { return }
        Task { if await AdminAPI.delete(key: key, id: r.id) { await load() } }
    }

    /// The issue's description: the report's words, then where it came from, then the app frames.
    static func issueBody(_ r: RemoteReport) -> String {
        var out = ""
        if let t = AdminInboxView.body(r) { out += t + "\n\n" }
        out += "**From \(AppInfo.name)'s bug inbox**\n"
        out += "- Kind: \(kindName(r.kind))\n"
        if let v = r.version, !v.isEmpty { out += "- Version: \(v)\n" }
        if let o = r.os, !o.isEmpty { out += "- System: \(o)\n" }
        if let p = r.page, !p.isEmpty { out += "- Page: \(p)\n" }
        for f in r.fields where f.name != "Page" && f.name != "App" { out += "- \(f.name): \(f.value)\n" }
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]
        out += "- When: \(f.string(from: r.when))\n"
        out += "- Install: \(r.install.prefix(8))\n"
        if !r.frames.isEmpty { out += "\nTop app frames:\n```\n" + r.frames.joined(separator: "\n") + "\n```\n" }
        if r.hasShot { out += "\nA picture of the window is in the bug inbox (report \(r.id.prefix(8))).\n" }
        return out
    }

    /// linear.new opens a new issue form with the title and description filled in.
    static func linearNewURL(_ r: RemoteReport) -> URL? {
        var c = URLComponents(string: "https://linear.new")!
        c.queryItems = [.init(name: "title", value: r.heading), .init(name: "description", value: issueBody(r).clipped(3000))]
        return c.url
    }
}

// MARK: - The top bar button

/// The ladybug in the top bar, only on a copy that holds the admin key. A dot when reports came in since last opened.
struct AdminInboxButton: View {
    @ObservedObject var state = AdminState.shared

    var body: some View {
        Group {
            if state.hasKey {
                TopBarButton(symbol: "ladybug", tint: state.unseen > 0 ? Color(red: 0.85, green: 0.47, blue: 0.34) : nil,
                             help: state.unseen > 0 ? "Bug inbox: \(state.unseen) new" : "Bug inbox (admin)") { AdminInboxWindow.show() }
                    .overlay(alignment: .topTrailing) {
                        if state.unseen > 0 {
                            Circle().fill(Color(red: 0.85, green: 0.47, blue: 0.34)).frame(width: 6, height: 6).offset(x: -4, y: 3)
                                .allowsHitTesting(false)
                        }
                    }
            }
        }
        .task { await state.autoFind() }
        .task(id: state.hasKey) {
            while state.hasKey && !Task.isCancelled {
                await state.pollUnseen()
                try? await Task.sleep(nanoseconds: 900 * 1_000_000_000)
            }
        }
    }
}

@MainActor
enum AdminInboxWindow {
    private static var window: NSWindow?

    static func show() {
        AdminState.shared.markSeen()
        if let w = window { w.makeKeyAndOrderFront(nil); return }
        let model = AdminInboxModel()
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 760),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "Bug Inbox"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 560, height: 420)
        w.contentView = NSHostingView(rootView: AdminInboxView(model: model))
        w.center()
        w.setFrameAutosaveName("CoworkerCodeBugInbox")
        window = w
        w.makeKeyAndOrderFront(nil)
    }
}

// MARK: - The view (design A: one list, counts in a line)

struct AdminInboxView: View {
    @ObservedObject var model: AdminInboxModel
    var autoLoad = true

    static let orange = Color(red: 0.85, green: 0.47, blue: 0.34)
    static let red = Color(red: 1, green: 0.41, blue: 0.38)
    static let blue = Color(red: 0.56, green: 0.72, blue: 1)

    static func icon(_ kind: String) -> (String, Color) {
        switch kind {
        case "bug": return ("ladybug", orange)
        case "crash": return ("exclamationmark.triangle", red)
        case "freeze": return ("snowflake", blue)
        default: return ("xmark", .secondary)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                filters
                versions
                if let e = model.error {
                    Label(e, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary).padding(.vertical, 4)
                }
                reports
                if !model.note.isEmpty { Text(model.note).font(.caption).foregroundStyle(.secondary) }
                thisMac.padding(.top, 10)
            }
            .padding(.horizontal, 28).padding(.top, 34).padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task { if autoLoad { await model.load() } }
    }

    // Kind filters with their counts, the version menu, Everyone or This Mac, refresh.
    var filters: some View {
        HStack(spacing: 14) {
            kindButton(nil, "All")
            ForEach(AdminInboxModel.kinds, id: \.key) { k in kindButton(k.key, k.name) }
            Spacer(minLength: 8)
            Menu {
                Button("All versions") { model.version = nil }
                Divider()
                ForEach((model.list?.versions ?? []).compactMap(\.version), id: \.self) { v in Button(v) { model.version = v } }
            } label: {
                Text(model.version ?? "All versions").font(.system(size: 12))
            }
            .menuStyle(.borderlessButton).fixedSize()
            Picker("", selection: $model.scope) {
                ForEach(AdminInboxModel.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            Button { Task { await model.load() } } label: {
                Image(systemName: "arrow.clockwise").font(.system(size: 12))
            }
            .buttonStyle(.plain).foregroundStyle(.secondary).help("Refresh")
            .opacity(model.loading ? 0.4 : 1)
        }
    }

    func kindButton(_ key: String?, _ name: String) -> some View {
        let on = model.kind == key
        return Button { model.kind = key } label: {
            HStack(spacing: 3) {
                Text(name).fontWeight(on ? .semibold : .regular).foregroundStyle(on ? .primary : .secondary)
                Text("\(model.count(key))").foregroundStyle(Theme.text3).monospacedDigit()
            }
            .font(.system(size: 12))
        }
        .buttonStyle(.plain)
    }

    // Counts by version, as plain text.
    var versions: some View {
        HStack(spacing: 18) {
            ForEach((model.list?.versions ?? []).prefix(4), id: \.self) { v in
                (Text(v.version ?? "unknown").foregroundColor(.secondary) + Text("  " + AdminInboxModel.versionLine(v)))
                    .font(.system(size: 11.5)).foregroundStyle(Theme.text3).lineLimit(1)
            }
            if let n = model.list?.installs, n > 0 {
                Text("\(n) install\(n == 1 ? "" : "s")").font(.system(size: 11.5)).foregroundStyle(Theme.text3)
            }
        }
    }

    @ViewBuilder var reports: some View {
        let rows = model.list?.reports ?? []
        if rows.isEmpty && model.error == nil {
            Text(model.loading ? "Loading…" : "Nothing reported yet.").font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
        }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                if i > 0 { Divider().opacity(0.6) }
                row(r)
                if model.open == r.id { detail(r) }
            }
        }
    }

    func row(_ r: RemoteReport) -> some View {
        let (symbol, tint) = Self.icon(r.kind)
        let mine = r.install == ReportUploader.installId
        return Button { model.toggle(r) } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 11.5)).foregroundStyle(tint).frame(width: 16)
                Text(r.heading).font(.system(size: 13)).lineLimit(1).truncationMode(.tail)
                if r.hasShot { Image(systemName: "photo").font(.system(size: 10)).foregroundStyle(.tertiary) }
                Spacer(minLength: 12)
                Group {
                    Text(r.version ?? "")
                    Text(mine ? "this Mac" : String(r.install.prefix(6)))
                    Text(AppUpdater.ago(r.when)).frame(minWidth: 62, alignment: .trailing)
                }
                .font(.system(size: 11.5)).foregroundStyle(Theme.text3).monospacedDigit().lineLimit(1)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    func detail(_ r: RemoteReport) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if let t = Self.body(r) {
                Text(t).font(.system(size: 12.5)).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 3) {
                ForEach(detailRows(r), id: \.0) { k, v in
                    GridRow {
                        Text(k).foregroundStyle(Theme.text3)
                        Text(v).foregroundStyle(.primary).textSelection(.enabled)
                    }
                }
            }
            .font(.system(size: 11.5))
            if !r.frames.isEmpty {
                Text(r.frames.joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if r.hasShot {
                if let img = model.shots[r.id] {
                    let size = Self.fit(img.size, width: 360, height: 220)
                    Image(nsImage: img).resizable().frame(width: size.width, height: size.height)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
                        .onTapGesture { Self.openImage(img, id: r.id) }
                        .help("Open the picture")
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)).frame(width: 220, height: 124)
                        .overlay(ProgressView().controlSize(.small))
                }
            }
            HStack(spacing: 8) {
                Button { model.copyAsIssue(r) } label: { Label("Copy as issue", systemImage: "doc.on.doc") }
                Button { model.openInLinear(r) } label: { Label("Open in Linear", systemImage: "arrow.up.right.square") }
                Button("Delete", role: .destructive) { model.delete(r) }.buttonStyle(.borderless)
            }
            .controlSize(.small)
        }
        .padding(.leading, 26).padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The report's words without the first line when that is already the heading.
    static func body(_ r: RemoteReport) -> String? {
        guard var t = r.text?.trimmed, !t.isEmpty else { return nil }
        if let title = r.title?.trimmed, !title.isEmpty, t.hasPrefix(title) {
            t = String(t.dropFirst(title.count)).trimmed
        }
        return t.isEmpty ? nil : t
    }

    static func fit(_ s: CGSize, width: CGFloat, height: CGFloat) -> CGSize {
        guard s.width > 0, s.height > 0 else { return CGSize(width: width, height: height) }
        let k = min(width / s.width, height / s.height)
        return CGSize(width: s.width * k, height: s.height * k)
    }

    func detailRows(_ r: RemoteReport) -> [(String, String)] {
        var out: [(String, String)] = []
        if let p = r.page, !p.isEmpty { out.append(("Page", p)) }
        for f in r.fields where f.name != "Page" && f.name != "App" { out.append((f.name, f.value)) }
        out.append(("Version", [r.version, r.os].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")))
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short
        out.append(("When", f.string(from: r.when)))
        out.append(("Install", String(r.install.prefix(8)) + (r.install == ReportUploader.installId ? " (this Mac)" : "")))
        return out
    }

    static func openImage(_ img: NSImage, id: String) {
        guard let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("bug-\(id.prefix(8)).png")
        if (try? png.write(to: u)) != nil { NSWorkspace.shared.open(u) }
    }

    // This Mac's own exits.log and hang samples.
    var thisMac: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("THIS MAC").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text3)
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Diagnostics.log]) }
                    .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            if model.logLines.isEmpty {
                Text("exits.log is empty: no freezes, kills or crashes written down here.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text(model.logLines.prefix(model.allLines ? 60 : 8).map(LocalDiagnostics.short).joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineSpacing(3)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if model.logLines.count > 8 {
                    Button(model.allLines ? "Fewer lines" : "All \(model.logLines.count) lines") { model.allLines.toggle() }
                        .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(model.hangs) { h in
                    Divider().opacity(0.6)
                    Button { model.openHang = model.openHang == h.name ? nil : h.name } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "snowflake").font(.system(size: 11)).foregroundStyle(Self.blue).frame(width: 16)
                            Text(h.name).font(.system(size: 12, design: .monospaced)).lineLimit(1)
                            Spacer(minLength: 12)
                            Text(h.frames.first ?? "no app frames").font(.system(size: 11.5)).foregroundStyle(Theme.text3).lineLimit(1)
                            Text(AppUpdater.ago(h.date)).font(.system(size: 11.5)).foregroundStyle(Theme.text3).frame(minWidth: 62, alignment: .trailing)
                        }
                        .padding(.vertical, 7).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if model.openHang == h.name {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(h.frames.isEmpty ? "No \(AppInfo.name) frames on the main thread." : h.frames.joined(separator: "\n"))
                                .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                            Button("Open Sample") { NSWorkspace.shared.open(Diagnostics.hangs.appendingPathComponent(h.name)) }.controlSize(.small)
                        }
                        .padding(.leading, 26).padding(.bottom, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }
}

// MARK: - Settings: the admin key

struct AdminKeyRow: View {
    @ObservedObject var state = AdminState.shared
    @State private var open = false
    @State private var key = ""
    @State private var status = ""
    @State private var busy = false

    var body: some View {
        if state.hasKey {
            HStack {
                Label("Bug inbox unlocked on this Mac", systemImage: "ladybug").font(.callout)
                Spacer()
                Button("Open") { AdminInboxWindow.show() }
                Button("Remove Key") { state.remove() }
            }
        } else {
            DisclosureGroup("Admin", isExpanded: $open) {
                SecureField("Admin key", text: $key)
                HStack {
                    Button(busy ? "Checking…" : "Save Key") { Task { await save(key.trimmed) } }.disabled(busy || key.trimmed.count < 16)
                    if FileManager.default.fileExists(atPath: AdminKey.tokPath) {
                        Button("Find with tok") {
                            Task {
                                busy = true
                                let k = await AdminKey.fromTok()
                                busy = false
                                if let k { await save(k) } else { status = "tok has no \(AdminKey.tokName)." }
                            }
                        }.disabled(busy)
                    }
                }
                if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func save(_ k: String) async {
        busy = true
        defer { busy = false }
        if await AdminAPI.check(k) {
            state.save(k)
            key = ""
            status = ""
        } else {
            status = "The server refused that key."
        }
    }
}

// MARK: - Screenshots and checks

/// `CoworkerCode --admin-shot DIR`: renders the inbox, dark and light, from the server in COWORKER_CODE_REPORTS_URL
/// with COWORKER_CODE_ADMIN_KEY. With `--seed` it first sends this data folder's exits.log records and a bug report
/// through the real upload path.
@MainActor
enum AdminInboxShot {
    static func run(dir: String, seed: Bool) {
        Task {
            if seed {
                let text = (try? String(contentsOf: Diagnostics.log, encoding: .utf8)) ?? ""
                for line in text.split(separator: "\n") {
                    guard let l = ExitRecords.parse(String(line)),
                          let r = ExitRecords.record(l, hangs: Diagnostics.hangs, readFile: { try? String(contentsOfFile: $0, encoding: .utf8) }) else { continue }
                    print("sent \(r.kind) \(r.title): \(await ReportUploader.shared.send(r) ?? 0)")
                }
                for b in BugInbox.shared.reports.prefix(3) {
                    print("sent bug \(b.title): \(await ReportUploader.shared.send(.bug(b, withShot: true)) ?? 0)")
                }
            }
            let model = AdminInboxModel()
            await model.load()
            if let e = model.error { print("load: \(e)") }
            print("reports: \(model.list?.reports.count ?? 0), versions: \(model.list?.versions.count ?? 0)")
            if let r = model.list?.reports.first(where: { $0.kind == "bug" && $0.hasShot }) ?? model.list?.reports.first {
                model.toggle(r)
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
            if let h = model.hangs.first { model.openHang = h.name }
            for (mode, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", NSAppearance.Name.aqua)] {
                await Shots.render(AnyView(AdminInboxView(model: model, autoLoad: false).frame(width: 860, height: 980)), appearance, "\(dir)/admin-inbox-\(mode).png")
            }
            model.open = nil
            model.kind = "freeze"
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await Shots.render(AnyView(AdminInboxView(model: model, autoLoad: false).frame(width: 860, height: 620)), .darkAqua, "\(dir)/admin-inbox-freezes.png")
            exit(0)
        }
    }
}

@MainActor
enum AdminInboxTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        func ok(_ name: String, _ pass: Bool, _ detail: String = "") { check(name, pass, detail) }
        let r = RemoteReport(id: "abcdef1234567890", created: 1_796_000_000_000, at: 1_796_000_000_000, install: "3f2a9c91-0000-4000-8000-000000000000",
                             kind: "freeze", version: "0.1.0 (8)", os: "macOS 26.1", title: "Main thread blocked 7 s", text: "The main thread has been blocked for 7 s",
                             page: "", fields: [], frames: ["SessionStore.saveNow()", "AppModel.reload()"], hasShot: false)
        let body = AdminInboxModel.issueBody(r)
        ok("inbox: an issue has the kind, version, frames and install", body.contains("Kind: Freeze") && body.contains("Version: 0.1.0 (8)")
              && body.contains("SessionStore.saveNow()\nAppModel.reload()") && body.contains("Install: 3f2a9c91"), body)
        ok("inbox: issues have no long dashes", !body.contains("\u{2014}") && !body.contains("\u{2013}"))
        let u = AdminInboxModel.linearNewURL(r)?.absoluteString ?? ""
        ok("inbox: Open in Linear fills linear.new", u.hasPrefix("https://linear.new?title=Main%20thread%20blocked%207%20s&description="), u)
        let v = RemoteVersion(version: "0.1.0 (8)", bug: 2, crash: 0, freeze: 9, kill: 1, total: 12, last: 0)
        ok("inbox: a version's counts read as words", AdminInboxModel.versionLine(v) == "2 bugs, 9 freezes, 1 kill", AdminInboxModel.versionLine(v))
        ok("inbox: exits.log lines are shortened", LocalDiagnostics.short("2026-12-06T21:14:02+02:00  [0.1.0 (8)]  Quit: x").hasSuffix("  [0.1.0 (8)]  Quit: x"))
    }
}
