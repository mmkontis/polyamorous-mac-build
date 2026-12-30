import SwiftUI
import AppKit
import CryptoKit

/// A project folder (usually a repo) that sessions are grouped under in the sidebar. New sessions in a workspace start
/// in its folder and get its instructions.
struct RecentFolder: Hashable, Identifiable {
    var id: String { path }
    var path: String
    var used: Date
}

struct Workspace: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var path: String
    var instructions = ""      // added to every new session started in this workspace
    var collapsed = false
    var added = Date()
    var assistant: Bool? = nil // the general Assistant section (pinned first, not a project)
    var linearProject: String? = nil // its Linear project (P-THE-3), or "personal" for your tasks in no project
    var color: String? = nil   // ProjectColor: a dot by its name in the sidebar and the session header
    var site: String? = nil    // its live website: the favicon shows instead of the color dot, and Open Website
    var archived: Bool? = nil  // archived: off the rail and out of the Chats list, back from its Archived section
    var icon: String? = nil    // a library icon picked in Icon and Color… ("sym:bolt.fill"; ProjectStyle.swift)

    var isAssistant: Bool { assistant == true }
    var isArchived: Bool { archived == true }
    func contains(_ p: String) -> Bool { p == path || p.hasPrefix(path.hasSuffix("/") ? path : path + "/") }
}

@MainActor
final class WorkspaceStore: ObservableObject {
    @Published private(set) var workspaces: [Workspace] = [] { didSet { byFolder = [:] } }
    /// Which project a folder belongs to, worked out once per folder: every row, count and list asks for every chat.
    private var byFolder: [String: UUID?] = [:]
    /// Where ⌘N starts a session: the workspace of the session opened last, or the one picked last.
    /// A project being dragged to a new place: that one shows folded (only its header) until the button is up.
    @Published private(set) var dragging: UUID?

    func beginDrag(_ id: UUID) {
        guard dragging == nil, NSEvent.pressedMouseButtons & 1 != 0 else { return }
        withAnimation(.snappy(duration: 0.18)) { dragging = id }
        // No end-of-drag callback for a drop outside a header: unfold once the mouse button is up.
        func watch() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, self.dragging != nil else { return }
                if NSEvent.pressedMouseButtons & 1 == 0 { withAnimation(.snappy(duration: 0.2)) { self.dragging = nil } } else { watch() }
            }
        }
        watch()
    }

    /// Not announced: it follows every chat you open, and every view that lists projects drew itself again for it.
    /// Setting it by hand is (makeCurrent).
    var currentId: UUID? {
        didSet { UserDefaults.standard.set(currentId?.uuidString, forKey: "currentWorkspace") }
    }
    @Published var recent: [RecentFolder] = []
    private let file = Paths.support.appendingPathComponent("workspaces.json")
    private(set) var firstRun = false

    init() {
        load()
        ensureAssistant()
        currentId = UserDefaults.standard.string(forKey: "currentWorkspace").flatMap(UUID.init)
    }

    static let assistantFolder = Paths.home + "/.coworker-code/assistant"
    static let assistantInstructions = "You are a general assistant in Coworker Code, not working inside a code project. Help with questions, research, writing, planning and everyday tasks. Use web search, files and the shell when they help. Save files you make in this folder unless asked to put them somewhere else."
    static let dragPrefix = "coworker-workspace:"

    /// The general Assistant section: chats not tied to a project, run in a folder of their own. Always first.
    private func ensureAssistant() {
        try? FileManager.default.createDirectory(atPath: Self.assistantFolder, withIntermediateDirectories: true)
        guard !workspaces.contains(where: \.isAssistant) else { return }
        var w = Workspace(name: "Assistant", path: Self.assistantFolder)
        w.instructions = Self.assistantInstructions
        w.assistant = true
        workspaces.insert(w, at: 0)
        save()
    }

    /// Drag and drop: puts a workspace where another one is (after it when dragged down, before it when dragged up).
    @discardableResult
    func move(_ id: UUID, onto target: UUID) -> Bool {
        guard id != target, let from = workspaces.firstIndex(where: { $0.id == id }),
              let to = workspaces.firstIndex(where: { $0.id == target }), !workspaces[from].isAssistant else { return false }
        let w = workspaces.remove(at: from)
        let dest = workspaces.firstIndex(where: { $0.id == target }) ?? to
        workspaces.insert(w, at: from < to ? dest + 1 : dest)
        sort()
        save()
        return true
    }

    /// Archive Project and Unarchive (11 Dec 2026).
    func setArchived(_ id: UUID, _ on: Bool) {
        update(id) { $0.archived = on ? true : nil }
        if on, AppModel.shared.projectFocus == id { AppModel.shared.projectFocus = nil }
        SidebarOrder.shared.noteActivity()
    }

    /// Move Up / Move Down in a workspace's menu.
    func step(_ id: UUID, by delta: Int) {
        guard let i = workspaces.firstIndex(where: { $0.id == id }), !workspaces[i].isAssistant else { return }
        let j = i + delta
        guard j >= 0, j < workspaces.count, !workspaces[j].isAssistant else { return }
        workspaces.swapAt(i, j)
        save()
    }

    /// Where ⌘N and New start: a project, never the Assistant (it is one thread).
    var current: Workspace? {
        workspaces.first { $0.id == currentId && !$0.isAssistant } ?? workspaces.first { !$0.isAssistant }
    }

    var assistant: Workspace? { workspaces.first(where: \.isAssistant) }

    /// Where New Project puts a folder: ~/Projects when there is one, else the home folder.
    static var projectsFolder: String {
        var dir: ObjCBool = false
        let p = Paths.home + "/Projects"
        return FileManager.default.fileExists(atPath: p, isDirectory: &dir) && dir.boolValue ? p : Paths.home
    }

    /// A folder name from what the user typed: slashes and colons out, spaces kept.
    static func folderName(_ typed: String) -> String {
        typed.trimmed.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }

    /// New Project: makes the folder (a git repository, so forks and diffs work), adds it as a workspace and makes
    /// it the current one. A folder that already exists is added as it is.
    func createProject(_ typed: String) async throws -> Workspace {
        let name = Self.folderName(typed)
        guard !name.isEmpty else { throw EngineError("Type a name for the project.") }
        let path = Self.projectsFolder + "/" + name
        let fm = FileManager.default
        if !fm.fileExists(atPath: path) {
            do { try fm.createDirectory(atPath: path, withIntermediateDirectories: true) }
            catch { throw EngineError("Could not make \(Paths.tilde(path)): \(error.localizedDescription)") }
            _ = await Git.run(["init", "-q"], in: path, timeout: 20)
        }
        let w = add(path, name: name)
        currentId = w.id
        return w
    }

    func workspace(_ id: UUID?) -> Workspace? { workspaces.first { $0.id == id } }

    /// The workspace a folder belongs to: the one whose folder is the longest match.
    func makeCurrent(_ id: UUID) {
        objectWillChange.send()
        currentId = id
    }

    func workspace(for path: String) -> Workspace? {
        if let known = byFolder[path] { return known.flatMap { id in workspaces.first { $0.id == id } } }
        func at(_ p: String) -> Workspace? {
            let p = (p as NSString).standardizingPath
            return workspaces.filter { $0.contains(p) }.max { $0.path.count < $1.path.count }
        }
        // A worktree is its project's wherever it stands (~/.codex/worktrees/…): not a second project of the same name.
        let w = at(path) ?? GitPlace.info(path).flatMap { $0.worktree ? at($0.mainRoot) : nil }
        byFolder[path] = .some(w?.id)
        return w
    }

    @discardableResult
    func add(_ path: String, name: String? = nil) -> Workspace {
        let clean = (path as NSString).standardizingPath
        if let w = workspaces.first(where: { $0.path == clean }) { return w }
        let w = Workspace(name: name ?? (clean as NSString).lastPathComponent, path: clean)
        workspaces.append(w)
        sort()
        save()
        recent.removeAll { w.contains($0.path) }
        return w
    }

    /// Gives a session folder a workspace when it has none: its git repository's top folder, else the folder.
    @discardableResult
    func ensure(for folder: String) async -> Workspace? {
        if let w = workspace(for: folder) { return w }
        guard FileManager.default.fileExists(atPath: folder), !Self.isScratch(folder) else { return nil }
        let top = await Git.root(of: folder)?.root ?? folder
        return add(top)
    }

    func update(_ id: UUID, _ f: (inout Workspace) -> Void) {
        guard let i = workspaces.firstIndex(where: { $0.id == id }) else { return }
        f(&workspaces[i])
        sort()
        save()
    }

    /// Removes a workspace from the sidebar; its sessions stay and show under Other folders. The Assistant stays.
    func remove(_ id: UUID) {
        workspaces.removeAll { $0.id == id && !$0.isAssistant }
        if currentId == id { currentId = nil }
        save()
        Task { await loadRecent() }
    }

    /// First launch: a workspace for the default folder and for every folder existing sessions use.
    func seed(sessionFolders: [String], defaultFolder: String) async {
        guard firstRun else { return }
        firstRun = false
        for f in [defaultFolder] + sessionFolders { await ensure(for: f) }
        save()
    }

    func loadRecent() async {
        let known = workspaces
        let found = await Task.detached(priority: .utility) { Self.recentFolders(limit: 30) }.value
        recent = Array(found.filter { f in !known.contains { $0.contains(f.path) } }.prefix(12))
    }

    /// Your own order (drag to change it), with the Assistant always first.
    private func sort() {
        workspaces = workspaces.filter(\.isAssistant) + workspaces.filter { !$0.isAssistant }
    }

    nonisolated static func isScratch(_ p: String) -> Bool {
        ["/private/tmp", "/tmp/", "/var/folders/", "/.coworker-code/", "/.claude/worktrees/", "/Library/Application Support/",
         "/.Trash/", "/node_modules/", "/.orca/"].contains { p.contains($0) } || p == Paths.home
    }

    /// Folders used recently with Claude Code on this Mac, newest first: each profile's transcript folders hold the
    /// exact working folder in their first lines (the folder names themselves are lossy).
    nonisolated static func recentFolders(limit: Int) -> [RecentFolder] {
        let fm = FileManager.default
        var best: [String: Date] = [:]
        let homes = ((try? fm.contentsOfDirectory(atPath: Paths.home)) ?? []).filter { $0 == ".claude" || $0.hasPrefix(".claude-") }
        for h in homes {
            let projects = Paths.home + "/" + h + "/projects"
            for dir in (try? fm.contentsOfDirectory(atPath: projects)) ?? [] {
                let d = projects + "/" + dir
                guard let files = try? fm.contentsOfDirectory(atPath: d) else { continue }
                var newest: (String, Date)?
                for f in files where f.hasSuffix(".jsonl") {
                    let m = ((try? fm.attributesOfItem(atPath: d + "/" + f))?[.modificationDate] as? Date) ?? .distantPast
                    if newest == nil || m > newest!.1 { newest = (f, m) }
                }
                guard let (f, when) = newest, let cwd = firstCwd(d + "/" + f) else { continue }
                guard !isScratch(cwd), fm.fileExists(atPath: cwd) else { continue }
                if when > (best[cwd] ?? .distantPast) { best[cwd] = when }
            }
        }
        return best.sorted { $0.value > $1.value }.prefix(limit).map { RecentFolder(path: $0.key, used: $0.value) }
    }

    nonisolated static func firstCwd(_ path: String) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let data = (try? h.read(upToCount: 65536)) ?? Data()
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n").prefix(40) {
            if let j = JSONText.decode(String(line)), let cwd = j.s("cwd"), !cwd.isEmpty { return cwd }
        }
        return nil
    }

    private func load() {
        guard let data = try? Data(contentsOf: file) else { firstRun = true; return }
        workspaces = (try? JSONDecoder.iso.decode([Workspace].self, from: data)) ?? []
        sort()
        seedColors()
        seedSites()
    }

    /// Minas's live sites, once: humanlike.co, theunivation.com, founderlike.com, dikio.gr.
    private func seedSites() {
        guard !UserDefaults.standard.bool(forKey: "projectSitesSeeded") else { return }
        UserDefaults.standard.set(true, forKey: "projectSitesSeeded")
        var changed = false
        for i in workspaces.indices where workspaces[i].site == nil {
            if let u = ProjectSite.suggested(for: workspaces[i].name + " " + workspaces[i].path) { workspaces[i].site = u; changed = true }
        }
        if changed { save() }
    }

    /// Minas's colors, once: Univation blue, Humanlike black, Founderlike green, research red.
    private func seedColors() {
        guard !UserDefaults.standard.bool(forKey: "projectColorsSeeded") else { return }
        UserDefaults.standard.set(true, forKey: "projectColorsSeeded")
        var changed = false
        for i in workspaces.indices where workspaces[i].color == nil {
            if let c = ProjectColor.suggested(for: workspaces[i].name + " " + workspaces[i].path) { workspaces[i].color = c.rawValue; changed = true }
        }
        if changed { save() }
    }

    private func save() {
        if let data = try? JSONEncoder.iso.encode(workspaces) { try? data.write(to: file, options: .atomic) }
    }

    static func chooseFolder(start: String?) -> String? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.prompt = "Add Project"
        p.message = "Choose a project folder. Its chats are grouped under it, and new ones start there."
        if let start { p.directoryURL = URL(fileURLWithPath: start) }
        return p.runModal() == .OK ? p.url?.path : nil
    }
}

// MARK: - Sidebar pieces

/// The last line of the sidebar's workspaces: a new project (type a name, the folder is made), a folder already on
/// this Mac, or one used recently with Claude Code.
struct AddWorkspaceRow: View {
    @EnvironmentObject var workspaces: WorkspaceStore
    @EnvironmentObject var model: AppModel
    @State private var open = false
    @State private var hovering = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 7) {
                Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).frame(width: 14)
                Text("Add project")
            }
            .font(.callout)
            .foregroundStyle(hovering || open ? Color.primary : Color.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("A new project, or a folder already on this Mac; its chats get their own section")
        .task { await workspaces.loadRecent() }
        .popover(isPresented: $open, arrowEdge: .trailing) {
            AddWorkspacePanel { open = false }.modifier(AsWindow())
        }
    }
}

/// What Add project opens: one box (25 Dec 2026, Minas: the old panel had too much in it). Typing filters the
/// folders used recently; Enter opens the one picked, or makes a new project with the typed name. The folder button
/// opens a folder already on this Mac. Paths show only on hover.
struct AddWorkspacePanel: View {
    var done: () -> Void
    var typed = ""
    @EnvironmentObject var workspaces: WorkspaceStore
    @EnvironmentObject var model: AppModel
    @State private var name = ""
    @State private var picked = 0
    @State private var error: String?
    @State private var working = false
    @FocusState private var focused: Bool

    /// Recent folders whose name holds the typed text, five at most.
    nonisolated static func matches(_ all: [RecentFolder], _ typed: String) -> [RecentFolder] {
        let t = typed.trimmingCharacters(in: .whitespaces).lowercased()
        return Array((t.isEmpty ? all : all.filter { ($0.path as NSString).lastPathComponent.lowercased().contains(t) }).prefix(5))
    }
    var matches: [RecentFolder] { Self.matches(workspaces.recent, name) }
    var canCreate: Bool { !WorkspaceStore.folderName(name).isEmpty }
    var rows: Int { matches.count + (canCreate ? 1 : 0) }

    var body: some View {
        let list = matches
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Theme.text3)
                TextField("", text: $name, prompt: Text(""))
                    .textFieldStyle(.plain).font(.system(size: 13)).hint("New or open project…", name.isEmpty)
                    .focused($focused)
                    .onSubmit(go)
                    .onKeyPress(.downArrow) { step(1); return .handled }
                    .onKeyPress(.upArrow) { step(-1); return .handled }
                if working { ProgressView().controlSize(.small) }
                Button(action: openFolder) {
                    Image(systemName: "folder").font(.system(size: 13)).frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Open a folder already on this Mac")
            }
            .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.accentColor.opacity(focused ? 0.6 : 0), lineWidth: 1))
            .padding(.bottom, list.isEmpty && !canCreate ? 0 : 5)

            ForEach(Array(list.enumerated()), id: \.element.id) { i, f in
                let title = (f.path as NSString).lastPathComponent
                PickRow(on: picked == i, hover: { picked = i }, action: { open(f) }) {
                    InitialBadge(text: title)
                    Text(title).font(.callout).lineLimit(1).truncationMode(.middle)
                }
                .help(Paths.tilde(f.path))
            }
            if canCreate {
                let n = name.trimmingCharacters(in: .whitespaces)
                PickRow(on: picked == list.count, hover: { picked = list.count }, action: create) {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).frame(width: 22, height: 22)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.08)))
                    Text("New project “\(n)”").font(.callout).lineLimit(1).truncationMode(.middle)
                }
                .help("Makes \(Paths.tilde(WorkspaceStore.projectsFolder + "/" + WorkspaceStore.folderName(name))), a git repository, and opens a chat in it")
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal, 10).padding(.top, 4).fixedSize(horizontal: false, vertical: true) }

            Divider().opacity(0.5).padding(.vertical, 5)
            HStack {
                Text(canCreate && list.isEmpty ? "↵ create" : "↵ open  ·  ↑↓ pick")
                Spacer()
                Button { done(); model.selection = .workspaces } label: { Text("All projects").contentShape(Rectangle()) }
                    .buttonStyle(.plain)
            }
            .font(.caption).foregroundStyle(Theme.text3).padding(.horizontal, 10).padding(.bottom, 2)
        }
        .padding(8)
        .frame(width: 270)
        .onAppear { if name.isEmpty { name = typed }; DispatchQueue.main.async { focused = true } }
        .onChange(of: name) { picked = 0; error = nil }
    }

    func step(_ d: Int) { guard rows > 0 else { return }; picked = (picked + d + rows) % rows }

    func go() {
        let list = matches
        if picked < list.count { open(list[picked]) } else { create() }
    }

    func open(_ f: RecentFolder) {
        workspaces.currentId = workspaces.add(f.path).id
        done()
    }

    func openFolder() {
        done()
        if let p = WorkspaceStore.chooseFolder(start: workspaces.current?.path) {
            workspaces.currentId = workspaces.add(p).id
        }
    }

    func create() {
        guard !WorkspaceStore.folderName(name).isEmpty, !working else { return }
        working = true
        Task {
            do {
                let w = try await workspaces.createProject(name)
                working = false
                done()
                model.newSession(workspace: w)
            } catch {
                working = false
                self.error = error.localizedDescription
            }
        }
    }

    /// --add-project-shot DIR: the panel empty and with "ai" typed, light and dark, on made-up recent folders.
    static func shot(dir: String) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let model = AppModel.shared
            let now = Date()
            model.workspaces.recent = ["nearby", "wartime-strategy", "ai-greece", "syncode", "cf-realtime-rooms", "hyperframes", "ai-tools"]
                .enumerated().map { RecentFolder(path: Paths.home + "/Projects/" + $1, used: now.addingTimeInterval(Double(-$0) * 3600)) }
            for (typed, tag) in [("", "empty"), ("ai", "typed"), ("zebra", "new")] {
                for (look, mode) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
                    let view = NSHostingView(rootView: AddWorkspacePanel(done: {}, typed: typed)
                        .environmentObject(model.workspaces).environmentObject(model)
                        .background(Color(nsColor: .windowBackgroundColor)))
                    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 270, height: 320), styleMask: [.borderless], backing: .buffered, defer: false)
                    w.appearance = NSAppearance(named: look)
                    w.contentView = view
                    w.setContentSize(view.fittingSize)
                    w.orderFront(nil)
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    w.setContentSize(view.fittingSize)
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                        view.cacheDisplay(in: view.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/add-project-\(tag)-\(mode).png"))
                    }
                    w.orderOut(nil)
                }
            }
            // And the composer's quote: one line, cut with …
            let long = "The cure works: painted from the body with our finished head, the hair runs through from the crown to the tips without a step, and even the hands look real.\nNow the rebuild has to show it in 3D."
            for (look, mode) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
                let view = NSHostingView(rootView: VStack(alignment: .leading, spacing: 8) {
                    QuoteStrip(quotes: .constant([long, "A short one"]))
                    Text("Can you explain me how the new way will work?").font(.body)
                }.padding(10).frame(width: 700).background(Color(nsColor: .windowBackgroundColor)))
                let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
                w.appearance = NSAppearance(named: look)
                w.contentView = view
                w.setContentSize(view.fittingSize)
                w.orderFront(nil)
                try? await Task.sleep(nanoseconds: 500_000_000)
                if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/composer-quote-\(mode).png"))
                }
                w.orderOut(nil)
            }
            let hits = Self.matches(model.workspaces.recent, "ai").map { ($0.path as NSString).lastPathComponent }
            let ok = hits == ["ai-greece", "ai-tools"] && Self.matches(model.workspaces.recent, "").count == 5
            SelfTest.log("add project panel: \(ok ? "pass" : "FAIL") matches \(hits)")
            exit(ok ? 0 : 1)
        }
    }
}

/// A row of the Add project panel: lit while picked with the arrows or under the pointer.
private struct PickRow<Content: View>: View {
    var on: Bool
    var hover: () -> Void
    var action: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) { content; Spacer(minLength: 0) }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(on ? Theme.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { hover() } }
    }
}

/// A folder's first letter in a small colored square; the same name always gets the same color.
private struct InitialBadge: View {
    var text: String
    var body: some View {
        let palette: [ProjectColor] = [.blue, .purple, .orange, .green, .red, .gray]
        let c = ProjectColor.suggested(for: text).flatMap { $0 == .black ? nil : $0 }
            ?? palette[text.unicodeScalars.reduce(0) { $0 &+ Int($1.value) } % palette.count]
        Text(String(text.first(where: { $0.isLetter || $0.isNumber }) ?? "·").uppercased())
            .font(.system(size: 10.5, weight: .bold)).foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(c.color))
    }
}

/// A small icon in a rounded square, for the rows of a menu panel.
struct PanelIcon: View {
    var symbol: String
    var faint = false
    var body: some View {
        Image(systemName: symbol).font(.system(size: 12, weight: .medium))
            .foregroundStyle(faint ? Color.secondary : Color.primary)
            .frame(width: 26, height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(faint ? 0.04 : 0.07)))
    }
}

/// A workspace's header, as in Claude Code: its name with a chevron that folds it, a + on hover for a new session in
/// its folder, drag onto another header to reorder, and a menu for the rest.
struct WorkspaceHeader: View {
    let workspace: Workspace
    @EnvironmentObject var workspaces: WorkspaceStore
    @EnvironmentObject var model: AppModel
    @ObservedObject private var jobStore = AppModel.shared.jobs
    @State private var editing = false
    @State private var hovering = false
    @State private var targeted = false

    var body: some View {
        let header = HStack(spacing: 5) {
            // A click folds it; not a Button: a button takes the mouse-down, so a drag (to reorder) never started.
            Group {
                HStack(spacing: 5) {
                    if workspace.isAssistant {
                        Image(systemName: "sparkles").font(.system(size: 10, weight: .semibold))
                    } else {
                        ProjectMark(workspace: workspace, size: 12)
                    }
                    Text(workspace.name).lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(workspace.collapsed ? -90 : 0))
                        .opacity(0.6)
                }
                .contentShape(Rectangle())
                .onTapGesture { withAnimation(.snappy(duration: 0.2)) { workspaces.update(workspace.id) { $0.collapsed.toggle() } } }
            }
            .help(workspace.collapsed ? "Show this section's chats" : "Fold this section")
            Spacer()
            // The project's recurring jobs: their runs are no longer sessions in the list; this opens them all.
            JobsClock(workspace: workspace, jobs: jobStore)
            // One click, one new session with the defaults (Claude Code, the newest Opus, High). The model chip in the
            // composer switches it to Codex or Antigravity; the right-click menu starts one directly.
            if !workspace.isAssistant {
                Button { FloatingMenu.shared.showAtPointer(menuEntries()) } label: {
                    Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold)).frame(width: 18, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)
                .help("Color, name, Linear project")
            }
            Button { model.newSession(workspace: workspace) } label: {
                Image(systemName: "plus").font(.system(size: 12, weight: .semibold))
                    .frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hovering ? 1 : 0)
            .allowsHitTesting(hovering)
            .help(workspace.isAssistant ? "New chat" : "New chat in \(Paths.tilde(workspace.path))")
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .overlay(alignment: .bottom) {
            if targeted { Rectangle().fill(Theme.ink).frame(height: 2) }
        }
        .rightClickMenu { menuEntries() }
        .sheet(isPresented: $editing) { WorkspaceEditor(workspace: workspace).modifier(AsWindow()) }
        .dropDestination(for: String.self) { items, _ in
            if SessionDrag.shared.chat != nil { return SessionDrag.shared.drop(on: workspace) }
            guard let item = items.first, item.hasPrefix(WorkspaceStore.dragPrefix),
                  let id = UUID(uuidString: String(item.dropFirst(WorkspaceStore.dragPrefix.count))) else { return false }
            return workspaces.move(id, onto: workspace.id)
        } isTargeted: { targeted = $0 }

        if workspace.isAssistant {
            header.help("General chats, not tied to a project")
        } else {
            header
                .help(Paths.tilde(workspace.path) + " · drag onto another project to reorder")
                // The fold starts when this header's own drag starts. It used to start while the drag picture was
                // built, which SwiftUI also does while redrawing during other drags (a rail icon): every project folded.
                .onDrag {
                    workspaces.beginDrag(workspace.id)
                    return NSItemProvider(object: (WorkspaceStore.dragPrefix + workspace.id.uuidString) as NSString)
                } preview: {
                    // The header as it looks in the sidebar (same mark, font and gray), with nothing around it.
                    HStack(spacing: 5) {
                        ProjectMark(workspace: workspace, size: 12)
                        Text(workspace.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
        }
    }
}

extension WorkspaceHeader {
    /// The project's drop-down (FloatingMenu): new session, color, website, name; the rest under More.
    func menuEntries() -> [MenuEntry] {
        Self.entries(for: workspace, store: workspaces, model: model) { editing = true }
    }

    /// The same drop-down for any project: `edit` opens its name and instructions (the Chats list's head shows it
    /// for the project shown alone, which has no header of its own).
    @MainActor static func entries(for w: Workspace, store: WorkspaceStore, model m: AppModel, edit: @escaping () -> Void) -> [MenuEntry] {
        let runs = ProjectRuns.entries(w)
        if w.isAssistant {
            let few: [MenuEntry] = [.item("New Chat", "plus") { m.newSession(workspace: w) },
                    .item("Instructions", "text.alignleft") { edit() },
                    .item("Show in Finder", "folder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: w.path) }]
            return runs + few
        }
        let icon: [MenuEntry] = [ProjectStyle.submenu(w)]
        let first: [MenuEntry] = [
            .item("New Chat", "plus") { m.newSession(workspace: w) },
            .item("New Employee", SlimHire.sign) { HireDesk.shared.open(w) },
            .item("Roadmap", SlimRoadmap.sign) { RoadmapView.show(w.id) },
        ]
        // What works in it goes on on the Agents VPS, or its next message does (CloudNext.swift).
        let cloud = CloudHandoff.shared.menu(w)
        let rest: [MenuEntry] = [
            .view(AnyView(ProjectColorDots(workspace: w, store: store))),
            .item(w.site == nil ? "Set Website" : "Website", "globe") { ProjectSite.edit(w, store: store) },
        ] + icon + [
            .item("Rename and Instructions", "pencil") { edit() },
            .item("Show in Finder", "folder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: w.path) },
            .more([
                .item("New Codex Chat", "chevron.left.forwardslash.chevron.right") { m.newSession(.codex, workspace: w) },
                .item("New Antigravity Chat", "sparkle") { m.newSession(.antigravity, workspace: w) },
                .item("Link a Linear Project", "checklist") { withAnimation(.snappy) { m.openDock(.tasks) } },
                .item("Move Up", "arrow.up") { store.step(w.id, by: -1) },
                .item("Move Down", "arrow.down") { store.step(w.id, by: 1) },
                .item("All Projects", "square.grid.2x2") { m.selection = .workspaces },
            ]),
            .divider,
            .item(w.isArchived ? "Unarchive Project" : "Archive Project", w.isArchived ? "tray.and.arrow.up" : "archivebox") {
                store.setArchived(w.id, !w.isArchived)
            },
            .item("Remove from Sidebar", "minus.circle", destructive: true) { store.remove(w.id) },
        ]
        return runs + first + cloud + rest
    }
}

struct WorkspaceEditor: View {
    let workspace: Workspace
    @EnvironmentObject var workspaces: WorkspaceStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var instructions = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Project").font(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder)
            Text(Paths.tilde(workspace.path)).font(.caption.monospaced()).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text("Instructions").font(.callout.weight(.medium))
                Text("Added to every new chat in this project, on top of the folder's own CLAUDE.md or AGENTS.md.")
                    .font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $instructions)
                    .font(.body)
                    .frame(minHeight: 120)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    workspaces.update(workspace.id) {
                        $0.name = name.trimmed.isEmpty ? $0.name : name.trimmed
                        $0.instructions = instructions
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 440)
        .onAppear { name = workspace.name; instructions = workspace.instructions }
    }
}

// MARK: - Workspaces tab

/// What git says about a workspace folder: branch, uncommitted files, and fan-out copies of the repo still on disk.
struct RepoInfo: Hashable {
    var isRepo = false
    var branch: String?
    var changes = 0
    var copies = 0
}

@MainActor
final class WorkspaceGit: ObservableObject {
    @Published var info: [UUID: RepoInfo] = [:]

    func refresh(_ list: [Workspace]) async {
        for w in list { info[w.id] = await Self.read(w.path) }
    }

    nonisolated static func read(_ path: String) async -> RepoInfo {
        guard let root = await Git.root(of: path) else { return RepoInfo() }
        let branch = await Git.run(["symbolic-ref", "--short", "-q", "HEAD"], in: path, timeout: 10).out.trimmed      // nothing when it is on none
        let status = await Git.run(["status", "--porcelain"], in: path, timeout: 60).out
        let worktrees = await Git.run(["worktree", "list", "--porcelain"], in: root.root, timeout: 10).out
        let copies = worktrees.split(separator: "\n").filter { $0.hasPrefix("worktree ") && $0.contains("/fan-") }.count
        return RepoInfo(isRepo: true, branch: branch.isEmpty ? nil : branch,
                        changes: status.split(separator: "\n").count, copies: copies)
    }
}

/// The Workspaces tab: every project folder with its git state, sessions and instructions, and folders from Claude
/// Code's history to add.
struct WorkspacesView: View {
    @EnvironmentObject var workspaces: WorkspaceStore
    @StateObject private var git = WorkspaceGit()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHead(title: "Projects", help: "Folders on this Mac. Their chats are grouped under them in the sidebar, new chats start in their folder, and their instructions go to every new chat there.") {
                    Button("Add folder") {
                        if let p = WorkspaceStore.chooseFolder(start: workspaces.current?.path) {
                            workspaces.currentId = workspaces.add(p).id
                            Task { await git.refresh(workspaces.workspaces) }
                        }
                    }
                    .buttonStyle(InkButtonStyle(height: 28))
                }
                if workspaces.workspaces.isEmpty {
                    Card {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("No projects yet").font(.headline)
                            Text("Add a project folder, or pick one you used with Claude Code below.").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                if !workspaces.workspaces.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(workspaces.workspaces.enumerated()), id: \.element.id) { i, w in
                            WorkspaceCard(workspace: w, info: git.info[w.id], isCurrent: workspaces.current?.id == w.id)
                            if i < workspaces.workspaces.count - 1 { Divider().padding(.leading, 14) }
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
                }
                if !workspaces.recent.isEmpty { RecentFolders(onAdd: { Task { await git.refresh(workspaces.workspaces) } }) }
            }
            .pageBody()
        }
        .task {
            await workspaces.loadRecent()
            await git.refresh(workspaces.workspaces)
        }
    }
}

/// One workspace on the Workspaces page, as one row: its name, how many sessions, its instructions (edited in a
/// sheet) and a ⋯ menu. The sessions themselves are in the sidebar; git is in each session's branch chip.
struct WorkspaceCard: View {
    let workspace: Workspace
    let info: RepoInfo?
    let isCurrent: Bool
    @EnvironmentObject var sessions: SessionStore
    @EnvironmentObject var workspaces: WorkspaceStore
    @EnvironmentObject var model: AppModel
    @State private var editing = false
    @State private var hovering = false

    var body: some View {
        let list = sessions.roots.filter { workspaces.workspace(of: $0)?.id == workspace.id }
        let running = list.filter { $0.state.busy || $0.background > 0 }.count
        let hasInstructions = !workspace.instructions.trimmed.isEmpty
        HStack(spacing: 10) {
            Text(workspace.isAssistant ? "Assistant" : workspace.name).font(.body.weight(.medium)).lineLimit(1)
            Text(["\(list.count) chat\(list.count == 1 ? "" : "s")", running > 0 ? "\(running) running" : nil, isCurrent ? "default" : nil]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.callout).foregroundStyle(Theme.text3).lineLimit(1)
            Spacer(minLength: 8)
            Button(hasInstructions ? "Instructions" : "Add instructions") { editing = true }
                .buttonStyle(.plain).font(.callout).foregroundStyle(hasInstructions ? Theme.text2 : Theme.text3)
                .help(hasInstructions ? workspace.instructions.trimmed : "Instructions added to every new chat here")
            Menu {
                Button("New Chat") { model.newSession(workspace: workspace) }
                Menu("New Chat With") {
                    ForEach(Provider.allCases) { p in Button(p.name) { model.newSession(p, workspace: workspace) } }
                }
                Divider()
                Button("Rename and Instructions…") { editing = true }
                if !isCurrent { Button("Start ⌘N Chats Here") { workspaces.makeCurrent(workspace.id) } }
                Button("Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: workspace.path) }
                if !workspace.isAssistant {
                    Divider()
                    Button("Remove from Sidebar") { workspaces.remove(workspace.id) }
                }
            } label: { Image(systemName: "ellipsis").frame(width: 18, height: 18) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .opacity(hovering ? 1 : 0.5)
            .help("Project actions")
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(tooltip)
        .sheet(isPresented: $editing) { WorkspaceEditor(workspace: workspace).modifier(AsWindow()) }
    }

    var tooltip: String {
        var lines = [Paths.tilde(workspace.path)]
        if let info, info.isRepo {
            lines.append((info.branch.map { "Branch " + $0 } ?? BranchWords.offName) + (info.changes > 0 ? ", \(info.changes) uncommitted" : ""))
            if info.copies > 0 { lines.append("\(info.copies) fan-out cop\(info.copies == 1 ? "y" : "ies")") }
        }
        return lines.joined(separator: "\n")
    }
}

/// Folders from Claude Code's history on this Mac that are not workspaces yet.
struct RecentFolders: View {
    var onAdd: () -> Void
    @EnvironmentObject var workspaces: WorkspaceStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Used recently with Claude Code").font(.headline)
                Text("Folders from your Claude Code history on this Mac that aren't projects yet.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                ForEach(Array(workspaces.recent.enumerated()), id: \.element.id) { i, r in
                    HStack(spacing: 10) {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text((r.path as NSString).lastPathComponent).font(.callout.weight(.medium))
                            Text(Paths.tilde(r.path)).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Text(Dates.ago(r.used)).font(.caption).foregroundStyle(Theme.text3)
                        Button("Add") {
                            workspaces.add(r.path)
                            onAdd()
                        }
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    if i < workspaces.recent.count - 1 { Divider().padding(.leading, 40) }
                }
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke))
        }
    }
}

/// A project's jobs on its header row: a clock and how many, with an orange dot when a last run found something.
struct JobsClock: View {
    let workspace: Workspace
    @ObservedObject var jobs: JobStore
    @EnvironmentObject var model: AppModel

    var body: some View {
        let mine = jobs.jobs(in: workspace)
        if !mine.isEmpty {
            let needs = mine.contains { jobs.runs($0).first?.needsYou == true }
            Button {
                model.jobsFilter = workspace.id
                model.selection = .jobs
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 10.5, weight: .medium))
                    Text("\(mine.count)").font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    if needs { Circle().fill(Color.orange).frame(width: 5, height: 5) }
                }
                .padding(.horizontal, 5).frame(height: 18)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("\(mine.count) recurring job\(mine.count == 1 ? "" : "s") in \(workspace.name): every run" + (needs ? ". A last run found something." : ""))
        }
    }
}

/// A project's color: a dot by its name in the sidebar and in the session header (and the phone app's background).
enum ProjectColor: String, CaseIterable {
    case blue, black, green, red, orange, purple, yellow, gray

    var color: Color {
        switch self {
        case .blue: return Color(red: 0.04, green: 0.52, blue: 1)
        case .black: return Color.primary
        case .green: return Color(red: 0.19, green: 0.78, blue: 0.35)
        case .red: return Color(red: 1, green: 0.27, blue: 0.23)
        case .orange: return Color(red: 1, green: 0.62, blue: 0.04)
        case .purple: return Color(red: 0.69, green: 0.32, blue: 0.87)
        case .yellow: return Color(red: 1, green: 0.84, blue: 0.04)
        case .gray: return Color.gray
        }
    }

    /// From a project's name or folder: Univation blue, Humanlike black, Founderlike green, research red.
    static func suggested(for text: String) -> ProjectColor? {
        let t = text.lowercased()
        if t.contains("univation") { return .blue }
        if t.contains("founderlike") { return .green }
        if t.contains("research") { return .red }
        if t.contains("humanlike") { return .black }
        return nil
    }
}

struct ProjectColorMenu: View {
    let workspace: Workspace
    @EnvironmentObject var workspaces: WorkspaceStore
    var body: some View {
        Menu("Color") {
            ForEach(ProjectColor.allCases, id: \.self) { c in
                Button((workspace.color == c.rawValue ? "✓ " : "") + c.rawValue.capitalized) {
                    workspaces.update(workspace.id) { $0.color = c.rawValue }
                }
            }
            Divider()
            Button((workspace.color == nil ? "✓ " : "") + "None") { workspaces.update(workspace.id) { $0.color = nil } }
        }
    }
}

/// A project's live website.
enum ProjectSite {
    static func suggested(for text: String) -> String? {
        let t = text.lowercased()
        if t.contains("univation") { return "https://theunivation.com" }
        if t.contains("founderlike") { return "https://founderlike.com" }
        if t.contains("dikio") { return "https://dikio.gr" }
        if t.contains("humanlike") { return "https://humanlike.co" }
        return nil
    }

    static func host(_ site: String?) -> String? {
        guard let s = site?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        return URL(string: s.contains("://") ? s : "https://" + s)?.host
    }
}

/// The project's mark: its site's favicon, else its color dot, else nothing.
struct ProjectMark: View {
    let workspace: Workspace
    var size: CGFloat = 12
    @ObservedObject private var meta = LinkMeta.shared
    @ObservedObject private var icons = ProjectIcons.shared

    var body: some View {
        let _ = (meta.version, icons.version)
        if !icons.hasCustom(workspace), let sym = workspace.symbol {
            Image(systemName: sym).font(.system(size: size * 0.85, weight: .semibold))
                .foregroundStyle(ProjectColor(rawValue: workspace.color ?? "")?.color ?? Theme.text2)
                .frame(width: size, height: size)
        } else if let icon = icons.icon(for: workspace) {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                .help(ProjectSite.host(workspace.site) ?? workspace.name)
        } else if let c = ProjectColor(rawValue: workspace.color ?? "") {
            Circle().fill(c.color).frame(width: size * 0.58, height: size * 0.58)
        }
    }
}

/// A project's icon, kept where it can't be lost: its website's favicon when the site gives one, else the last one
/// it gave (saved in the app's own folder, never expired), else a favicon file in the project's folder (Next's
/// app/favicon.ico, public/favicon.png and the like). The favicons in ~/Library/Caches went when macOS cleared caches
/// on a full disk, and founderlike.com and dikio.gr answer 402 now, so those projects showed a dot (10 Dec 2026).
@MainActor
final class ProjectIcons: ObservableObject {
    static let shared = ProjectIcons()
    @Published private(set) var version = 0
    private var images: [UUID: NSImage] = [:]
    private var saved: Set<UUID> = []           // the site's icon written down this run
    private var searched: Set<UUID> = []        // the project folder looked through this run
    private let dir: URL = {
        let u = Paths.support.appendingPathComponent("project-icons", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    // MARK: custom icons (11 Dec 2026: "set up custom icons", "images as logos")

    private var custom: [UUID: NSImage] = [:]
    private var customLooked: Set<UUID> = []

    /// Where a project's own icon is kept: chosen in its menu, dropped on its rail icon, or set by an agent
    /// (set_project_icon in Coworker Code's MCP, which runs in another process and writes the same file).
    nonisolated static func customURL(_ id: UUID) -> URL {
        Paths.support.appendingPathComponent("project-icons/custom-\(id.uuidString).png")
    }

    /// A tile's picture from any image: at most 128 pt (256 px), as PNG.
    nonisolated static func iconPNG(_ img: NSImage) -> Data? { img.downscaled(to: 128).pngData }

    /// The same from a file's bytes, without AppKit: the MCP helper (CoworkerMCP.swift) is this app's own program, and macOS
    /// puts it in the Dock as a second app once it draws with AppKit. nil for what isn't made of pixels (SVG, PDF).
    nonisolated static func iconPNG(_ data: Data) -> Data? {
        guard let file = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        func wide(_ i: Int) -> Int { (CGImageSourceCopyPropertiesAtIndex(file, i, nil) as? [CFString: Any])?[kCGImagePropertyPixelWidth] as? Int ?? 0 }
        // Upright as the camera held it, and the largest one of an icon file.
        let upright = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1024] as CFDictionary
        guard let best = (0..<CGImageSourceGetCount(file)).max(by: { wide($0) < wide($1) }), let img = CGImageSourceCreateThumbnailAtIndex(file, best, upright),
              let c = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.draw(img, in: CGRect(x: 0, y: 0, width: 256, height: 256))
        let png = NSMutableData()
        guard let out = c.makeImage(), let to = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, out, nil)
        return CGImageDestinationFinalize(to) ? png as Data : nil
    }

    func hasCustom(_ w: Workspace) -> Bool { customImage(w) != nil }

    private func customImage(_ w: Workspace) -> NSImage? {
        if let i = custom[w.id] { return i }
        guard !customLooked.contains(w.id) else { return nil }
        customLooked.insert(w.id)
        if let i = NSImage(contentsOf: Self.customURL(w.id)) { custom[w.id] = i; return i }
        return nil
    }

    /// The image at `url` becomes the project's icon, before its site's favicon.
    @discardableResult func setCustom(_ w: Workspace, from url: URL) -> Bool {
        guard let img = NSImage(contentsOf: url), img.size.width > 0, let png = Self.iconPNG(img) else { return false }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard (try? png.write(to: Self.customURL(w.id), options: .atomic)) != nil else { return false }
        reloadCustom()
        return true
    }

    func clearCustom(_ w: Workspace) {
        try? FileManager.default.removeItem(at: Self.customURL(w.id))
        reloadCustom()
    }

    /// Custom icons read again (one changed, here or from set_project_icon).
    func reloadCustom() { custom = [:]; customLooked = []; version &+= 1 }

    func icon(for w: Workspace) -> NSImage? {
        if let c = customImage(w) { return c }
        // The website's icon, or the one found in the project's folder. That one has a name of its own since build 50, so the folder
        // is looked through once more: earlier builds kept Next.js's standard icon as a logo.
        let file = dir.appendingPathComponent(w.id.uuidString + (ProjectSite.host(w.site) == nil ? "-folder.png" : ".png"))
        // The live site's icon: shown, and written down once per run for when the site is away.
        if let host = ProjectSite.host(w.site), let live = LinkMeta.shared.icon(for: host) {
            if !saved.contains(w.id) {
                saved.insert(w.id)
                images[w.id] = live
                if let png = live.pngData { try? png.write(to: file, options: .atomic) }
            }
            return live
        }
        if let i = images[w.id] { return i }
        if let i = NSImage(contentsOf: file) { images[w.id] = i; return i }
        // Nothing yet: a favicon in the project's own folder, looked for once, off the main thread.
        guard !searched.contains(w.id) else { return nil }
        searched.insert(w.id)
        let id = w.id, path = w.path
        Task.detached(priority: .utility) {
            guard let png = Self.localIcon(in: path) else { return }
            await MainActor.run {
                guard ProjectIcons.shared.images[id] == nil, let img = NSImage(data: png) else { return }
                ProjectIcons.shared.images[id] = img
                try? png.write(to: file, options: .atomic)
                ProjectIcons.shared.version &+= 1
            }
        }
        return nil
    }

    /// Where web projects keep their icon, best first.
    nonisolated static let candidates = ["app/favicon.ico", "src/app/favicon.ico", "public/favicon.ico", "public/favicon.png", "public/favicon.svg",
                                         "app/icon.png", "src/app/icon.png", "app/apple-icon.png", "src/app/apple-icon.png",
                                         "public/apple-touch-icon.png", "static/favicon.ico", "static/favicon.png", "favicon.ico", "favicon.png",
                                         "app/icon.svg", "src/app/icon.svg", "public/icon.svg", "public/icon.png"]

    /// The favicon every new Next.js site starts with, a black disc: it is nobody's logo.
    nonisolated static func isStarter(_ path: String) -> Bool {
        guard (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int == 25_931, let d = FileManager.default.contents(atPath: path) else { return false }
        return Insecure.MD5.hash(data: d).map { String(format: "%02x", $0) }.joined() == "c30c7d42707a47a3f4591831641e50dc"
    }

    /// A favicon in the project folder or one folder down (a site in next/ or frontend/), as 64 px PNG data.
    nonisolated static func localIcon(in root: String) -> Data? {
        let fm = FileManager.default
        var places = [root]
        let skip: Set<String> = ["node_modules", "build", "dist", "out", "Pods", "DerivedData", "vendor"]
        let subs = ((try? fm.contentsOfDirectory(atPath: root)) ?? [])
            .filter { !$0.hasPrefix(".") && !skip.contains($0) }
            .map { root + "/" + $0 }
            .filter { var d: ObjCBool = false; return fm.fileExists(atPath: $0, isDirectory: &d) && d.boolValue }
            // The folder worked on last first (a project keeps old versions of its site beside the new one).
            .sorted { ((try? fm.attributesOfItem(atPath: $0)[.modificationDate] as? Date) ?? .distantPast)
                    > ((try? fm.attributesOfItem(atPath: $1)[.modificationDate] as? Date) ?? .distantPast) }
        places += subs
        for place in places {
            for c in candidates {
                let p = place + "/" + c
                guard fm.fileExists(atPath: p), !isStarter(p), let img = NSImage(contentsOfFile: p), img.size.width > 0 else { continue }
                let small = img.downscaled(to: 64)      // fills a 34 pt rail tile, sharp
                // An SVG that takes its colors from light and dark rules comes out empty here.
                if let drawn = small.cgImage(forProposedRect: nil, context: nil, hints: nil), OneColor.drawn(drawn) > 0.04, let png = small.pngData { return png }
            }
        }
        return nil
    }
}

struct ProjectSiteMenu: View {
    let workspace: Workspace
    @EnvironmentObject var workspaces: WorkspaceStore
    var body: some View {
        Menu("Website") {
            if let s = workspace.site, let u = URL(string: s.contains("://") ? s : "https://" + s) {
                Button("Open \(u.host ?? s)") { Browsers.open(u) }
                Divider()
            }
            Button(workspace.site == nil ? "Set Website…" : "Change Website…") { ProjectSite.edit(workspace, store: workspaces) }
            if workspace.site != nil {
                Button("Remove Website") { workspaces.update(workspace.id) { $0.site = nil } }
            }
        }
    }
}

extension ProjectSite {
    @MainActor static func edit(_ workspace: Workspace, store workspaces: WorkspaceStore) {
                let a = NSAlert()
                a.messageText = "Website for \(workspace.name)"
                a.informativeText = "Its favicon shows next to the project's name."
                let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
                f.placeholderString = "https://example.com"
                f.stringValue = workspace.site ?? ""
                a.accessoryView = f
                a.addButton(withTitle: "Save")
                a.addButton(withTitle: "Cancel")
                a.window.initialFirstResponder = f
                guard a.runModal() == .alertFirstButtonReturn else { return }
                let v = f.stringValue.trimmingCharacters(in: .whitespaces)
                workspaces.update(workspace.id) { $0.site = v.isEmpty ? nil : (v.contains("://") ? v : "https://" + v) }
    }
}

/// The color choice as one row of dots (in the project drop-down).
struct ProjectColorDots: View {
    let workspace: Workspace
    let store: WorkspaceStore
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "paintpalette").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.secondary).frame(width: 18)
            ForEach(ProjectColor.allCases, id: \.self) { c in
                Button { store.update(workspace.id) { $0.color = workspace.color == c.rawValue ? nil : c.rawValue } } label: {
                    Circle().fill(c.color).frame(width: 13, height: 13)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(workspace.color == c.rawValue ? 0.9 : 0), lineWidth: 2).padding(-3))
                }
                .buttonStyle(.plain)
                .help(c.rawValue.capitalized + (workspace.color == c.rawValue ? " (click to remove)" : ""))
            }
        }
    }
}
