import SwiftUI
import Combine
import AppKit
import UserNotifications

enum AppInfo {
    static let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.1.0"
}

enum Prefs {
    static let autoRoute = "autoRoute"
    static let selectionPopup = "selectionPopup"
    static let autoContinue = "autoContinue"   // at a limit, go on with another account
    static let goOnAfterLimit = "goOnAfterLimit" // with none left, go on by itself once a limit resets (AutoContinue.swift)
    static let reserve = "reservePercent"
    static let pollMinutes = "pollMinutes"
    static let defaultFolder = "defaultFolder"
    static let notify = "notify"
    static let decisionModel = "decisionModel"
    static let askBeforeActing = "askBeforeActing"
    static let judgeModel = "judgeModel"
    static let resumeInterrupted = "resumeInterrupted"
    static let lidGrace = "lidGrace"
    static let lidUntilDone = "lidUntilDone"   // with lidGrace: as long as the work takes, not 3 minutes (LidGuard.swift)
    static let textSize = "transcriptTextSize"
    static let idleMinutes = "endIdleAgentsAfter"   // minutes; 0 keeps them running
    static let memoryShare = "memoryShare"     // the part of the Mac's memory a chat's command may use; 0 is all of it (MemoryGuard.swift)
    static let userName = "userName"           // what the user is called (set in the onboarding, Onboarding.swift)

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            resumeInterrupted: true,
            idleMinutes: 10.0,
            memoryShare: MemoryGuard.usualShare,
            CloudPrefs.keepAwake: true,
            CloudPrefs.reachable: true,
            textSize: 15.0,
            autoRoute: true, autoContinue: true, goOnAfterLimit: true, reserve: 1.0, pollMinutes: 5.0, notify: true,
            defaultFolder: Paths.home + "/Projects/HumanlikeAI", decisionModel: "rules", askBeforeActing: false,
        ])
    }
}

enum SidebarItem: Hashable {
    case accounts, analytics, apps, skills, mcps, plugins, jobs, workspaces, needsYou, session(UUID), fan(UUID), roadmap(UUID), settings(SettingsTab)

    /// A chat, or a fan-out's chats side by side. All others are pages.
    var isChat: Bool {
        switch self { case .session, .fan: return true; default: return false }
    }

    /// How the open page is remembered across launches.
    var key: String {
        switch self {
        case .accounts: return "accounts"
        case .analytics: return "analytics"
        case .apps: return "apps"
        case .skills: return "skills"
        case .mcps: return "mcps"
        case .plugins: return "plugins"
        case .jobs: return "jobs"
        case .workspaces: return "workspaces"
        case .needsYou: return "needsYou"
        case .session(let id): return "session:" + id.uuidString
        case .fan(let id): return "fan:" + id.uuidString
        case .roadmap(let id): return "roadmap:" + id.uuidString
        case .settings(let t): return "settings:" + t.rawValue
        }
    }

    init?(key: String) {
        switch key {
        case "accounts": self = .accounts
        case "analytics": self = .analytics
        case "apps": self = .apps
        case "skills": self = .skills
        case "mcps": self = .mcps
        case "plugins": self = .plugins
        case "jobs": self = .jobs
        case "workspaces": self = .workspaces
        case "needsYou": self = .needsYou
        default:
            if key.hasPrefix("session:"), let id = UUID(uuidString: String(key.dropFirst(8))) { self = .session(id) }
            else if key.hasPrefix("fan:"), let id = UUID(uuidString: String(key.dropFirst(4))) { self = .fan(id) }
            else if key.hasPrefix("roadmap:"), let id = UUID(uuidString: String(key.dropFirst(8))) { self = .roadmap(id) }
            else if key.hasPrefix("settings:"), let t = SettingsTab(rawValue: String(key.dropFirst(9))) { self = .settings(t) }
            else { return nil }
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let accounts = AccountStore()
    let usage = UsageMonitor()
    let sessions = SessionStore()
    let vps = AgentsVPS()
    let skills = SkillStore()
    let mcps = MCPStore()
    let plugins = PluginStore()
    let jobs = JobStore()
    let browsers = BrowserModes()
    var browser: BrowserController { browsers.shown }
    let workspaces = WorkspaceStore()
    let subs = SubSessionBridge()

    @Published var selection: SidebarItem? = .accounts {
        willSet {
            if newValue != selection, case .session(let id) = selection {
                ScrollFollow.leaving(id)
            }
        }
        didSet {
            // A picture opened full page belongs to the chat it came from: another chat or page closes it.
            if oldValue != selection, fullArtifact != nil { fullArtifact = nil }
            // Opening a session makes its workspace the one ⌘N starts in (the Assistant has one thread, so never it).
            if case .session(let id) = selection, let s = sessions.session(id), let w = workspaces.sidebarProject(of: s, sessions), !w.isAssistant {
                if workspaces.currentId != w.id { workspaces.currentId = w.id }
                // The rail's project icons (RailProjects.swift): the chat it opens next time, and the project the Chats
                // list shows when it shows one project (a chat of another project switches it there, as in Discord).
                if !s.isDraft { lastChat[w.id.uuidString] = id.uuidString }
                if projectFocus != nil, projectFocus != w.id { projectFocus = w.id }
            }
            // The sidebar's back and forward arrows.
            if !navigating, let old = oldValue, old != selection {
                back.append(old)
                if back.count > 60 { back.removeFirst() }
                forward = []
            }
            RowMarks.shared.select(selection, in: sessions)
            if case .session(let id) = selection { sessions.used(id) }
            if case .session(let id) = oldValue { sessions.used(id) }
            // The side panel shows the side chats of the session now open (each session keeps its own).
            if oldValue != selection { switchLayout() }
            // A new session left without sending anything was never really made: drop it.
            if oldValue != selection, case .session(let old) = oldValue, let s = sessions.session(old), s.isDraft,
               s.id != assistantThread?.id, sessions.children(of: s).isEmpty, sessions.fans(of: s).isEmpty {
                sessions.delete(s)
            }
            canBack = !back.isEmpty
            canForward = !forward.isEmpty
            // Remembered for the next launch (a draft isn't: it is gone by then).
            if let sel = selection, !restoring {
                if case .session(let id) = sel, sessions.session(id)?.isDraft == true {} else {
                    UserDefaults.standard.set(sel.key, forKey: "lastSelection")
                }
            }
        }
    }
    private var restoring = false

    /// The page open when the app last quit: a session that still exists (its parent if it was a draft), else the
    /// Assistant, else Accounts.
    func restoreSelection() {
        restoring = true
        defer { restoring = false }
        // After a freeze that ended in a force quit, the chat that was open isn't opened again by itself.
        let saved = Diagnostics.lastRunFroze ? nil : UserDefaults.standard.string(forKey: "lastSelection").flatMap(SidebarItem.init(key:))
        switch saved {
        case .session(let id)?:
            if let s = sessions.session(id) {
                selection = .session((s.side ? s.parentId : nil) ?? s.id)
                return
            }
        case .fan(let id)?:
            if sessions.fans.contains(where: { $0.id == id }) { selection = .fan(id); return }
        case let other?:
            selection = other
            return
        case nil:
            break
        }
        if let a = assistantThread { selection = .session(a.id) }
    }
    @Published var showAddAccount = false
    @Published var showSidebar = UserDefaults.standard.object(forKey: "showSidebar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showSidebar, forKey: "showSidebar") }
    }
    /// The projects' column at the window's far left (RailView): its button on the window's top line, or ⌃⌘R, hides it
    /// and brings it back. While it is hidden the list's head has the project's logo, and its foot the pages (SlimFoot).
    @Published var showRail = UserDefaults.standard.bool(forKey: "railKept") {
        didSet { UserDefaults.standard.set(showRail, forKey: "railKept") }
    }
    /// While it is hidden, the pointer at the window's left edge brings it out for as long as it stays there (RailWay).
    @Published var railAtEdge = UserDefaults.standard.object(forKey: "railAtEdge") as? Bool ?? true {
        didSet { UserDefaults.standard.set(railAtEdge, forKey: "railAtEdge") }
    }
    /// It is out over the list now.
    @Published var railOut = false
    var railHides: Bool { railAtEdge && !showRail }
    func toggleRail() { withAnimation(.snappy(duration: 0.2)) { railOut = false; showRail.toggle() } }
    /// The project the Chats list shows alone, picked with its icon on the rail (RailProjects.swift); nil shows them all.
    @Published var projectFocus: UUID? = UserDefaults.standard.string(forKey: "projectFocus").flatMap(UUID.init(uuidString:)) {
        didSet { UserDefaults.standard.set(projectFocus?.uuidString, forKey: "projectFocus") }
    }
    /// The project whose Icon and Color… is open (ProjectStyle.swift), nil when none.
    @Published var iconPickerFor: UUID?
    /// The project whose Cloud Keys are open (CloudKeysPage.swift), nil when none.
    @Published var cloudKeys: CloudKeysOpen?
    /// Each project's last open chat: its rail icon opens it again.
    var lastChat: [String: String] = UserDefaults.standard.dictionary(forKey: "projectLastChat") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(lastChat, forKey: "projectLastChat") }
    }
    /// The page the rail shows in the list panel beside it (RailView.swift): Chats, Needs you, Jobs and so on.
    @Published var railPage: NavItem = NavItem(rawValue: UserDefaults.standard.string(forKey: "railPage") ?? "") ?? .chats {
        didSet { UserDefaults.standard.set(railPage.rawValue, forKey: "railPage") }
    }
    /// The rail's + on the Jobs page: the Jobs page opens with a new job's form.
    @Published var newJobRequested = false
    /// The sidebar's width while two fingers drag it from its edge (DockSwipe); nil when no swipe is under way.
    @Published var sidebarDrag: CGFloat? = nil
    @Published var showSearch = false
    /// Full screen hides the window's close, minimize and zoom buttons, so the top bar starts at the edge.
    @Published var fullScreen = false
    /// Sessions whose sub-sessions are folded away in the sidebar (while sub-sessions show).
    @Published var foldedSessions: Set<UUID> = Set((UserDefaults.standard.stringArray(forKey: "foldedSessions") ?? []).compactMap(UUID.init(uuidString:))) {
        didSet { UserDefaults.standard.set(foldedSessions.map(\.uuidString), forKey: "foldedSessions"); RowMarks.shared.foldsChanged() }
    }
    /// Main sessions only: every session's sub-sessions, forks and runs folded under it, new ones too (Minas, 8 Dec
    /// 2026: "toggle main tasks to not see the subtasks inside"). The branch button in the Chats header and ⌥⌘U.
    @Published var hideSubSessions = UserDefaults.standard.bool(forKey: "hideSubSessions") {
        didSet { UserDefaults.standard.set(hideSubSessions, forKey: "hideSubSessions"); unfoldedSessions = []; RowMarks.shared.foldsChanged() }
    }
    /// While sub-sessions are hidden: the sessions you opened anyway with their chevron.
    @Published var unfoldedSessions: Set<UUID> = Set((UserDefaults.standard.stringArray(forKey: "unfoldedSessions") ?? []).compactMap(UUID.init(uuidString:))) {
        didSet { UserDefaults.standard.set(unfoldedSessions.map(\.uuidString), forKey: "unfoldedSessions"); RowMarks.shared.foldsChanged() }
    }

    /// Whether the sidebar folds this session's sub-sessions away.
    func isFolded(_ id: UUID) -> Bool { hideSubSessions ? !unfoldedSessions.contains(id) : foldedSessions.contains(id) }
    /// Bug Mode: every right-click opens the bug input at the cursor (BugReport.swift).
    @Published var bugMode = false
    /// The Jobs page shows only this workspace's jobs (opened from a project's clock in the sidebar).
    @Published var jobsFilter: UUID?
    /// A file the agent made, shown over the whole window (Artifacts.swift).
    @Published var fullArtifact: ArtifactRef?
    @Published var quitConfirm = false             // ⌘Q pressed once: the "Quit Coworker Code?" card (QuitGuard)
    /// The widget or file shown in the side panel's artifact tab: each chat has its own, until the app quits.
    @Published var dockArtifact: ArtifactRef? { didSet { if !restoringLayout { panelFiles[layoutKey] = dockArtifact.map { ($0, dockArtifactOwner) } } } }
    private var panelFiles: [String: (ref: ArtifactRef, owner: UUID?)] = [:]
    /// The chat a widget was put in the side panel from, also while another chat is open.
    /// Goes up with every file put in the panel, also the one that is there already: a carousel paged since begins at its picture again.
    @Published var dockArtifactTurn = 0
    func panelOwner(_ ref: ArtifactRef) -> UUID? { ref == dockArtifact ? dockArtifactOwner : panelFiles.values.first { $0.ref == ref }?.owner }
    var dockArtifactOwner: UUID?                  // the chat it was in: its answers go there, whichever is open by then
    /// The side panel at the right of the window (Dock.swift): tabs of side chats, the browser, the session's
    /// settings, skills and files. Each session keeps its own (DockLayout below).
    @Published var dockTabs: [DockTab] = [] { didSet { keepLayout() } }
    @Published var dockTab: DockTab? {
        willSet {
            if newValue != dockTab, case .chat(let id) = dockTab { ScrollFollow.leaving(id) }
        }
        didSet { keepLayout() }
    }
    @Published var showDock = false { didSet { keepLayout() } }
    @Published var dockSkill: String?          // the skill open in the panel's Skills tab
    @Published private(set) var canBack = false
    @Published private(set) var canForward = false
    private var back: [SidebarItem] = []
    private var forward: [SidebarItem] = []
    private var navigating = false
    private var authTimer: Timer?
    private var menuWatch: AnyCancellable?

    private init() {
        Prefs.registerDefaults()
        signal(SIGPIPE, SIG_IGN)
        if Lifecycle.isPrimary { Lifecycle.handleTerminate(); Diagnostics.start(); MemoryGuard.shared.start() }
        usage.accounts = accounts
        menuWatch = objectWillChange.sink { _ in MainActor.assumeIsolated { MenuState.shared.note() } }
        RowMarks.shared.folds = { [weak self] in self?.isFolded($0) ?? false }
        // Back where you were: the session (or page) open when the app last quit. Developer runs choose their own.
        if !Lifecycle.developerRun { restoreSelection() }
        sessions.lineUp()
        Task {
            await workspaces.seed(sessionFolders: sessions.roots.map(\.cwd), defaultFolder: UserDefaults.standard.string(forKey: Prefs.defaultFolder) ?? Paths.home)
            if Lifecycle.isPrimary { ProfileSeed.follow() }
            await accounts.refresh()
            // Sessions cut off mid-turn when the app quit, crashed or was killed pick up where they were, without
            // waiting for the limits to be read (that can take a while on a slow network).
            NetWatch.shared.goOn("\(AppInfo.name) reopened") { [sessions] in await sessions.resumeInterrupted() }
            NetWatch.shared.start()
            LidGuard.shared.start()
            SleepGuard.shared.start()
            SafeCam.shared.start()
            CloudHandoff.shared.start()
            if !Lifecycle.developerRun { DockIcon.shared.start() }
            LinearHub.tellAtLaunch()
            if Lifecycle.isPrimary { AppUpdater.shared.start() }   // Sparkle, silent: installs when the app quits (Updater.swift)
            if Lifecycle.isPrimary { CLIUpdater.shared.start() }   // keeps the Claude Code CLI current (CLIUpdater.swift)
            // Sessions saved before short names get theirs, a little after the resumed ones are on their way.
            if Lifecycle.isPrimary {
                Task { try? await Task.sleep(nanoseconds: 20_000_000_000); SessionNamer.shared.backfill(sessions.sessions) }
                Task { try? await Task.sleep(nanoseconds: 45_000_000_000); await sessions.recoverCut() }
            }
            sessions.startLimitWatch()
            if Lifecycle.isPrimary { UsageRecorder.shared.start() }   // every request and what it is worth (UsageRecorder.swift)
            if Lifecycle.isPrimary { DelayWatch.shared.start() }   // what slows the work down (DelayWatch.swift)
            await usage.refreshAll()
            usage.startPolling()
            // Jobs and the agents' inboxes belong to the app that owns the data folder.
            if Lifecycle.ownsData { jobs.start(); subs.start(); OutsideQuestions.shared.start() }
            if Lifecycle.isPrimary { RoadmapStore.shared.start() }   // each project's roadmap (Roadmap.swift)
            if Lifecycle.isPrimary { UploadCenter.shared.start() }   // goes on with what was on its way (Uploads.swift)
            PRStore.shared.start()
            SelectionPopup.shared.start()
            if browser.enabled { await browser.start() }
        }
        // Sign-ins expire or get revoked while the app runs: re-check them every 10 minutes (a local CLI call each).
        authTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.accounts.refresh() }
        }
        // Full screen: the title bar the menu bar brings down shows only the window buttons (SidebarNav.swift).
        FullScreenChrome.install()
        for (name, on) in [(NSWindow.didEnterFullScreenNotification, true), (NSWindow.didExitFullScreenNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.fullScreen = on }
            }
        }
    }

    /// A direct request or a second click goes to the pending card. On the way back, keep the reader's place.
    func pickChat(_ id: UUID, request: String? = nil) {
        guard !ScrollMemory.reading.contains(id), let chat = sessions.session(id),
              request != nil || selection == .session(id) || chat.readingPlace == nil,
              let card = chat.pendingCard(request) else {
            selection = .session(id)
            return
        }
        ScrollMemory.open(id, at: card.id) { selection = .session(id) }
    }

    func toggleFold(_ id: UUID) {
        if hideSubSessions {
            if unfoldedSessions.contains(id) { unfoldedSessions.remove(id) } else { unfoldedSessions.insert(id) }
        } else {
            if foldedSessions.contains(id) { foldedSessions.remove(id) } else { foldedSessions.insert(id) }
        }
    }

    /// Opens every chat a sub-session sits under, so its row shows in the sidebar.
    func unfold(above s: AgentSession) {
        var cur = s.parentId.flatMap { sessions.session($0) }
        while let c = cur {
            if isFolded(c.id) { toggleFold(c.id) }
            cur = c.parentId.flatMap { sessions.session($0) }
        }
    }

    /// New Subsession in a chat's menu: an empty chat under it, open and in the sidebar at once (it used to show only
    /// after its first message, and was gone when you left it before that).
    @discardableResult
    func newSubsession(under s: AgentSession) -> AgentSession {
        let new = sessions.create(provider: s.provider, cwd: s.cwd, parent: s, kind: .sub, title: AgentSession.unnamedSub, listed: true)
        unfold(above: new)
        if let w = workspaces.sidebarProject(of: new, sessions), w.collapsed { workspaces.update(w.id) { $0.collapsed = false } }
        selection = .session(new.id)
        return new
    }

    /// Main sessions only, or every sub-session shown again.
    func foldAll(_ fold: Bool) {
        foldedSessions = []
        hideSubSessions = fold
    }

    /// Where a new session starts: the current workspace's folder, else the folder last picked.
    var defaultFolder: String {
        workspaces.current?.path ?? UserDefaults.standard.string(forKey: Prefs.defaultFolder) ?? Paths.home
    }

    /// `p`: the CLI asked for by name; none: what new chats start on (StartOn.swift).
    func newSession(_ p: Provider? = nil, workspace: Workspace? = nil) {
        if workspace?.isAssistant == true { openAssistant(); return }
        let w = workspace ?? workspaces.current
        let s = sessions.start(p, cwd: w?.path)
        if let w {
            workspaces.currentId = w.id
            if !w.instructions.trimmed.isEmpty {
                s.config.appendSystemPrompt = ([s.config.appendSystemPrompt, w.instructions].filter { !$0.trimmed.isEmpty }).joined(separator: "\n\n")
            }
        }
        selection = .session(s.id)
    }

    /// The chats whose transcripts are on screen: the page's, the side panel's, a fan-out's runs, those in a window of their own.
    var chatsOnScreen: Set<UUID> {
        var out = ChatWindows.shared.open
        switch selection {
        case .session(let id): out.insert(id)
        case .fan(let id): out.formUnion(sessions.fan(id)?.runIds ?? [])
        default: break
        }
        if showDock, case .chat(let id)? = dockTab { out.insert(id) }
        return out
    }

    var selectedSession: AgentSession? {
        if case .session(let id) = selection { return sessions.session(id) }
        return nil
    }
    /// The chats in front of you: the open one, the one in the side panel, and those in windows of their own.
    var chatsInView: [UUID] {
        var ids = [selectedSession?.id].compactMap { $0 }
        if showDock, case .chat(let id) = dockTab { ids.append(id) }
        return ids + ChatWindows.shared.open.filter { !ids.contains($0) }
    }

    // MARK: back and forward

    func goBack() { step(back: true) }
    func goForward() { step(back: false) }

    /// No inout here: `selection`'s didSet reads `back` and `forward`, and an inout access held across setting it was
    /// an exclusivity violation that crashed the app on Back or Forward (5 Dec 2026).
    private func step(back isBack: Bool) {
        // Skip places that are gone (a deleted session or fan-out).
        while let item = isBack ? back.popLast() : forward.popLast() {
            if case .session(let id) = item, sessions.session(id) == nil { continue }
            if case .fan(let id) = item, !sessions.fans.contains(where: { $0.id == id }) { continue }
            if let cur = selection { if isBack { forward.append(cur) } else { back.append(cur) } }
            navigating = true
            selection = item
            navigating = false
            break
        }
        canBack = !back.isEmpty
        canForward = !forward.isEmpty
    }

    /// ⌘W on a chat or a page (CloseKey.swift): to where you were before it that is still in the list, else the newest other chat.
    /// False when there is nowhere else to go. `toChat`: past the pages in between.
    func leavePage(toChat: Bool = false) -> Bool {
        let from = selection
        func there(_ i: SidebarItem) -> Bool {
            if case .session(let id) = i { return sessions.session(id).map { $0.archivedAt == nil } ?? false }
            if case .fan(let id) = i { return sessions.fans.contains { $0.id == id } }
            return true
        }
        while let item = back.popLast() {
            guard item != from, there(item), !toChat || item.isChat else { continue }
            navigating = true
            selection = item
            navigating = false
            return true
        }
        let next = sessions.roots.first { $0.archivedAt == nil && !$0.side && !$0.isDraft && !jobs.owns($0) && .session($0.id) != from }
        guard let next else { return false }
        navigating = true
        selection = .session(next.id)
        navigating = false
        return true
    }

    /// The open page has an × in the window's corner (SidePanelButton): every page but a chat and a fan-out. A file over the
    /// whole page has its own.
    var pageCloses: Bool { fullArtifact == nil && selection?.isChat != true }

    /// That ×: back to the chat you were in, past the other pages and tabs you went through since. The list beside it goes back to
    /// the chats too where it showed the page that closed.
    func closePage() {
        guard pageCloses else { return }
        let list: NavItem?
        switch selection {
        case .jobs: list = .jobs
        case .needsYou: list = .needsYou
        case .apps, .skills, .mcps, .plugins: list = .library
        default: list = nil
        }
        if !leavePage(toChat: true) { newSession() }
        if railPage == list { railPage = .chats }
    }

    // MARK: the Assistant's one thread

    /// The Assistant is one long thread for anything that is not a project: the one opened last, else the newest
    /// chat in its folder, else a new one.
    var assistantThread: AgentSession? {
        if let id = UserDefaults.standard.string(forKey: "assistantThread").flatMap(UUID.init), let s = sessions.session(id) { return s }
        guard let w = workspaces.assistant else { return nil }
        let jobRuns = Set(jobs.jobs.compactMap(\.lastSession))
        return sessions.roots.first { project(of: $0)?.id == w.id && !$0.side && !jobRuns.contains($0.id) }
    }

    func openAssistant() {
        if let s = assistantThread {
            UserDefaults.standard.set(s.id.uuidString, forKey: "assistantThread")
            selection = .session(s.id)
        } else {
            newAssistantThread()
        }
    }

    /// Starts the thread over: a new chat becomes the Assistant (the old one stays, found with Search).
    func newAssistantThread() {
        guard let w = workspaces.assistant else { return }
        let s = sessions.create(provider: .claude, cwd: w.path, title: "Assistant")
        if !w.instructions.trimmed.isEmpty { s.config.appendSystemPrompt = w.instructions }
        UserDefaults.standard.set(s.id.uuidString, forKey: "assistantThread")
        selection = .session(s.id)
    }

    var isAssistantOpen: Bool {
        guard let s = selectedSession, let a = assistantThread else { return false }
        return s.id == a.id
    }

    // MARK: the side panel

    func openDock(_ t: DockTab) {
        if t != .empty, dockTab == .empty, let at = dockTabs.firstIndex(of: .empty) {
            // From a new empty tab, what is opened takes its place.
            if dockTabs.contains(t) { dockTabs.remove(at: at) } else { dockTabs[at] = t }
        } else if !dockTabs.contains(t) { dockTabs.append(t) }
        dockTab = t
        showDock = true
    }

    /// Closing a side chat's tab only hides it: the chat stays saved under its session (+ › Side Chats reopens it).
    func closeDockTab(_ t: DockTab) {
        let terminal = t == .terminal ? TerminalStore.currentKey : nil
        let had = dockTabs.contains(t), at = dockTabs.firstIndex(of: t) ?? 0
        dockTabs.removeAll { $0 == t }
        // The one after it takes its place, else the one before; the last one closed closes the panel too (25 Dec 2026, Minas).
        if dockTab == t { dockTab = dockTabs.isEmpty ? nil : dockTabs[min(at, dockTabs.count - 1)] }
        if had, dockTabs.isEmpty { showDock = false }
        // Removing the first responder can update its host immediately. Retire the tab before removing its view.
        if let terminal { TerminalStore.shared.close(terminal) }
    }

    /// A tab pulled to a new place in the row (DockTabs.swift).
    func moveDockTab(_ t: DockTab, to place: Int) {
        guard let at = dockTabs.firstIndex(of: t), place != at, dockTabs.indices.contains(place) else { return }
        var all = dockTabs
        all.remove(at: at)
        all.insert(t, at: place)
        dockTabs = all
    }

    // MARK: one side panel per session

    struct DockLayout: Codable, Equatable {
        var tabs: [String]
        var current: String?
        var shown: Bool
    }

    /// Each session's side panel (its tabs, the one showing, open or hidden), kept across launches. Pages that aren't
    /// a session share one layout. Files follow the folder. Browser tabs belong to the panel that opened them.
    private var layouts: [String: DockLayout] = {
        guard let d = UserDefaults.standard.data(forKey: "dockLayouts"),
              let l = try? JSONDecoder().decode([String: DockLayout].self, from: d) else { return [:] }
        return l
    }()
    private var restoringLayout = false

    private var layoutKey: String { selectedSession.map { $0.id.uuidString } ?? "pages" }

    private func keepLayout() {
        guard !restoringLayout else { return }
        layouts[layoutKey] = DockLayout(tabs: dockTabs.map(\.key), current: dockTab?.key, shown: showDock)
        layoutsDirty = true
        guard !layoutsQueued else { return }
        layoutsQueued = true
        // Written a moment later, once: every switch encoded all of them (one per chat) on the spot.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated { self?.layoutsQueued = false; self?.writeLayouts() }
        }
    }
    private var layoutsDirty = false, layoutsQueued = false
    /// Another chat takes this one's place (WorkAside.swift): its side panel too.
    func handLayout(from a: UUID, to b: UUID) {
        layouts[b.uuidString] = layouts[a.uuidString]
        panelFiles[b.uuidString] = panelFiles[a.uuidString]
        layoutsDirty = true
    }

    /// Also called when the app quits.
    func writeLayouts() {
        guard layoutsDirty else { return }
        layoutsDirty = false
        if layouts.count > 400 { layouts = layouts.filter { k, _ in k == "pages" || UUID(uuidString: k).flatMap { sessions.session($0) } != nil } }
        if let d = try? JSONEncoder().encode(layouts) { UserDefaults.standard.set(d, forKey: "dockLayouts") }
    }

    /// Shows the side panel of the page now open. A session seen for the first time starts with the panel closed (a new chat
    /// opened a second, empty panel beside itself: "redundant", Minas, 25 Dec 2026), holding the previous page's tabs that
    /// follow the session (browser, files, settings, skills) for when it is opened, never another session's side chats.
    private func switchLayout() {
        restoringLayout = true
        defer { restoringLayout = false; keepLayout() }
        let valid: (DockTab) -> Bool = { t in
            if case .chat(let id) = t { return self.sessions.session(id) != nil }
            if case .agent(let id, _) = t { return self.sessions.session(id) != nil }
            if case .roadmap(let id) = t { return self.workspaces.workspaces.contains { $0.id == id } }
            return true
        }
        let file = panelFiles[layoutKey]
        dockArtifactOwner = file?.owner
        dockArtifact = file?.ref
        if let l = layouts[layoutKey] {
            let tab: (String) -> DockTab? = { $0 == DockTab.artifact.key ? (file == nil ? nil : .artifact) : DockTab(key: $0) }
            let tabs = l.tabs.compactMap(tab).filter(valid)
            dockTabs = tabs
            dockTab = l.current.flatMap(tab).flatMap { tabs.contains($0) ? $0 : nil } ?? tabs.last
            // Never an empty panel: not for a picture that is gone since the app was last open, nor the home a new chat
            // was given before (65 of 246 kept layouts on 25 Dec 2026).
            showDock = l.shown && !tabs.isEmpty
        } else {
            let carried = dockTabs.filter { if case .chat = $0 { return false }; if case .agent = $0 { return false }; return $0 != .artifact }
            dockTabs = carried
            if let t = dockTab, !carried.contains(t) { dockTab = carried.last }
            showDock = false
        }
        browsers.follow(layoutKey)
    }

    /// A background chat's panel is ready when you return, without switching the chat you are looking at.
    func keepDock(_ tab: DockTab, for chat: UUID) {
        var l = layouts[chat.uuidString] ?? DockLayout(tabs: [], current: nil, shown: false)
        if !l.tabs.contains(tab.key) { l.tabs.append(tab.key) }
        (l.current, l.shown) = (tab.key, true)
        layouts[chat.uuidString] = l
        layoutsDirty = true
    }

    /// An inactive chat's shell exited. Its saved tab must not launch another when the chat comes back.
    func forgetTerminal(_ key: String) {
        guard var l = layouts[key], let at = l.tabs.firstIndex(of: DockTab.terminal.key) else { return }
        l.tabs.remove(at: at)
        if l.current == DockTab.terminal.key { l.current = l.tabs.isEmpty ? nil : l.tabs[min(at, l.tabs.count - 1)] }
        if l.tabs.isEmpty { l.shown = false }
        layouts[key] = l
        layoutsDirty = true
    }

    /// A header button: shows the tab, or closes it when it is the one showing.
    func toggleDockTab(_ t: DockTab) {
        if showDock, dockTab == t { closeDockTab(t) } else { openDock(t) }
    }

    func toggleDock() {
        // Opening the panel shows its home (shortcuts, the tasks, the session's overview) or the tab last open.
        if showDock { showDock = false } else { showDock = true }
    }

    func viewSkill(_ name: String) {
        dockSkill = name
        openDock(.skills)
    }

    /// The side chat open for `s` in which nothing was asked yet.
    func unusedSide(of s: AgentSession) -> AgentSession? {
        for case .chat(let id) in dockTabs { if let c = sessions.session(id), c.parentId == s.id, c.side, c.title == "Side chat" { return c } }
        return nil
    }

    /// Ask on the side: a side chat on `s` in the panel. An empty one already open for it is reused.
    /// Opens a side chat on `s` (the open, unused one if there is one) and returns its id.
    @discardableResult
    func askOnSide(_ s: AgentSession, at item: String? = nil) -> UUID? {
        let c = item == nil ? unusedSide(of: s) ?? sessions.sideChat(s) : sessions.sideChat(s, at: item)
        openDock(.chat(c.id))
        ComposerBus.shared.putCursor(in: c.id)
        return c.id
    }

    // MARK: notifications

    func notifyWaiting(_ s: AgentSession) {
        guard !s.quiet else { return }
        let ask = s.lastRow { $0.kind == .permission && $0.status == "pending" }.flatMap(AskForm.read)
        // macOS shows nothing of an app that is in front: a card says it there.
        if isFront() { DoneToasts.shared.needs(s, ask.map(\.line) ?? "Waits for your OK", card: !FinishedChats.shared.tells(s)); return }
        post(title: ask == nil ? "Approval needed" : "\(s.title) asks", body: ask.map { $0.line.clipped(160) } ?? s.title)
    }

    /// Whether this app is the one in front. A test's never is, so tests answer for it.
    var isFront: () -> Bool = { NSApp.isActive }

    func notifyFinished(_ s: AgentSession) {
        guard !s.quiet else { return }
        // A job's run that found nothing stays quiet.
        // A round of an employee tells what it found by itself (JobStore.found).
        if let j = jobs.job(thread: s), JobStore.allClear(s) || j.employee != nil && j.inFlight != nil { return }
        // Once, when nothing of it goes on by itself.
        DoneNews.ended(s) { [self] in
            // The app is in front: a card in its window says so (DoneToasts.swift).
            // Not where its row comes up in the list, in Finished: the row says it.
            if isFront() { DoneToasts.shared.done(s, card: !FinishedChats.shared.tells(s)); return }
            // An agent's own chats tell that agent, and a comparison is done with its last run.
            guard s.kind == .fan ? sessions.group(ofRun: s).map({ g in !sessions.runs(g).contains { $0.state.busy } }) ?? true : DoneToasts.fits(s, open: nil, windows: []) else { return }
            let c = DoneToasts.card(s)
            post(title: s.title, body: c.line.isEmpty ? c.word : c.stopped ? "Stopped: " + c.line : c.line)
        }
    }

    /// A chat stopped on the way to its goal: it needs you, or it gave up.
    func notifyGoal(_ s: AgentSession, _ g: Goal) {
        guard !s.quiet, g.state == .blocked || g.state == .paused else { return }
        if isFront() { DoneToasts.shared.needs(s, g.word.isEmpty ? g.text : g.word, stopped: g.state == .paused, card: !FinishedChats.shared.tells(s)); return }
        post(title: g.state == .blocked ? "\(s.title) needs you" : "\(s.title) stopped", body: (g.word.isEmpty ? g.text : g.word).clipped(200))
    }

    /// A command was stopped before it filled the memory (MemoryGuard.swift).
    func notifyMemory(_ s: AgentSession?, _ x: MemoryGuard.Stopped) {
        guard s?.quiet != true, !NSApp.isActive || selectedSession?.id != s?.id || s == nil else { return }
        post(title: s.map { "\($0.title): a command was stopped" } ?? "A command was stopped", body: MemoryGuard.row(x).clipped(200))
    }

    /// What an employee saw or found, whatever is on screen (Employees.swift).
    func notifyEmployee(_ title: String, _ body: String) { post(title: title, body: body.clipped(200)) }
    /// A version of a roadmap is finished (Roadmap.swift).
    func notifyVersion(_ title: String, _ body: String) { post(title: title, body: body.clipped(200)) }

    /// Checks: what is said, whether or not macOS shows it.
    var postHook: ((String) -> Void)?
    private func post(title: String, body: String) {
        postHook?(title)
        guard UserDefaults.standard.bool(forKey: Prefs.notify), Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let c = UNMutableNotificationContent()
            c.title = title
            c.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// polyamorous://join: a guest's invite (GuestJoin.swift). Taken here and not with onOpenURL, for which SwiftUI makes another window.
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(openLink(_:reply:)), forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }
    @objc func openLink(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let u = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue.flatMap({ URL(string: $0) }) else { return }
        MainActor.assumeIsolated { GuestJoin.shared.open(u) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        // Ctrl+` opens the terminal in the side panel (Terminal.swift).
        MainActor.assumeIsolated { TerminalStore.installShortcut(); SideKeys.install(); CloseKey.install(); ShiftKey.install() }
        let handled = MainActor.assumeIsolated { SelfTest.handleArguments() }
        if !handled {
            NSApp.activate(ignoringOtherApps: true)
            MainActor.assumeIsolated { MediaPeek.shared.begin() }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { QuitGuard.shouldTerminate() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if Lifecycle.isPrimary { Diagnostics.cleanExit("quit") }
        MainActor.assumeIsolated {
            DelayWatch.shared.end()
            DraftStore.shared.flush(wait: true)
            UploadCenter.shared.flush()
            MachineStore.shared.quit()
            AppModel.shared.writeLayouts()
            AppModel.shared.sessions.stopAll(quitting: true)
            AppModel.shared.browsers.stopAll()   // close both app profiles, even the one out of view
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// The Dock icon while the launch's wizard runs brings the wizard up, never a second main window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated {
            let s = OnboardingState.shared
            guard s.holdsMain else { return true }
            s.present()
            return false
        }
    }
}

@main
struct CoworkerCodeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    /// Not observed here: the whole app would be described again on every change of it, every window's content, each of
    /// the objects handed to it and all the menus, and every view under them marked as changed (a third of what a
    /// switch cost, 23 Dec 2026). The menus listen to the few things they show (MenuState).
    /// Asked for, not kept: a stored one is made before `init` below runs, and every CLI's MCP server process read all the
    /// chats into memory for nothing, and could take the data folder's lock from the app.
    private var model: AppModel { AppModel.shared }

    init() {
        // Started by a CLI as its MCP server (CoworkerMCP.swift): answer on stdin and stdout, open no window.
        if CommandLine.arguments.contains(CoworkerMCP.flag) { CoworkerMCP.serve() }
        if CommandLine.arguments.contains(Permissions.flag) { Permissions.report() }
        if CommandLine.arguments.contains(UploadCheck.flag) { UploadCheck.serve() }
        if CommandLine.arguments.contains(MachineCheck.flag) { MachineCheck.serve() }
        // Before the first window asks for a font: it would stand in the same line (FontService.swift).
        if !Lifecycle.developerRun { FontService.begin() }
    }

    var body: some Scene {
        WindowGroup("\(AppInfo.name)", id: Onboarding.mainWindowId) {
            RootView()
                .environmentObject(model)
                .environmentObject(model.accounts)
                .environmentObject(model.usage)
                .environmentObject(model.sessions)
                .environmentObject(model.vps)
                .environmentObject(model.skills)
                .environmentObject(model.mcps)
                .environmentObject(model.plugins)
                .environmentObject(model.jobs)
                .environmentObject(model.browser)
                .environmentObject(model.workspaces)
                .frame(minWidth: 960, minHeight: 620)
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            AppCommands()
            ActivityCommands()
            MachineCommands()
            UploadCommands()
        }

        // The onboarding's own window (Onboarding.swift). At launch the main window waits for it.
        Window(Onboarding.windowTitle, id: Onboarding.windowId) {
            OnboardingView()
                .environmentObject(model)
                .environmentObject(model.accounts)
                .environmentObject(model.usage)
                .environmentObject(model.sessions)
                .environmentObject(model.workspaces)
                .environmentObject(model.jobs)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(Onboarding.windowSize)
        .defaultPosition(.center)
        .commandsRemoved()

        // Every agent CLI, its CPU, memory and work (ActivityMonitor.swift), from Window › Activity Monitor.
        Window("Activity Monitor", id: ActivityCommands.windowId) {
            ActivityWindow()
                .environmentObject(model)
                .environmentObject(model.sessions)
                .environmentObject(model.workspaces)
                .environmentObject(model.accounts)
        }
        .defaultSize(width: 980, height: 520)

        // The GPUs you reach over SSH, live (MachinesView.swift), from Window › Machines.
        Window("Machines", id: MachineCommands.windowId) { MachinesPanel(window: true).frame(minWidth: 380, minHeight: 320).background(Theme.canvas) }
            .defaultSize(width: 720, height: 620)

        // What goes to R2, S3, Drive or an API, and where to (Uploads.swift), from File › Uploads.
        Window("Uploads", id: UploadCommands.windowId) { UploadsWindow() }
            .defaultSize(width: 620, height: 520)

        MenuBarExtra {
            MenuBarPanel()
                .environmentObject(model)
                .environmentObject(model.accounts)
                .environmentObject(model.usage)
        } label: {
            MenuBarLabel().environmentObject(model.usage).environmentObject(model.accounts)
        }
        .menuBarExtraStyle(.window)
    }
}

/// What the menus show of the app: they are built again when one of these changes, and only then.
@MainActor
final class MenuState: ObservableObject {
    static let shared = MenuState()
    struct Shown: Equatable {
        var sidebar = true, rail = true, edge = true, back = false, forward = false, dock = false, mainOnly = false, canAsk = false, bugMode = false
    }
    @Published private(set) var shown = Shown()
    private var queued = false

    /// Something the menus may show changed: looked at once the change is over.
    func note() {
        guard !queued else { return }
        queued = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.queued = false
                let m = AppModel.shared
                let now = Shown(sidebar: m.showSidebar, rail: m.showRail, edge: m.railAtEdge, back: m.canBack, forward: m.canForward, dock: m.showDock,
                                mainOnly: m.hideSubSessions, canAsk: m.selectedSession?.engineId != nil, bugMode: m.bugMode)
                if now != self.shown { self.shown = now }
            }
        }
    }
}

struct AppCommands: Commands {
    @ObservedObject private var state = MenuState.shared
    /// The Chats list's sort (SidebarSort.swift), for View › Sort Chats By's checkmark.
    @AppStorage(SidebarSort.key) private var sidebarSort = SidebarSort.activity.rawValue
    private var model: AppModel { AppModel.shared }

    var body: some Commands {
        let menu = state.shown
        // A page of the main window (SettingsPage.swift), not a window of its own.
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { SettingsTab.open() }.keyboardShortcut(",")
            Button("Set Up \(AppInfo.name)…") { OnboardingState.shared.open(fromMenu: true) }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Chat") { model.newSession() }.keyboardShortcut("n")
            Button("New Claude Code Chat") { model.newSession(.claude) }
            Button("New Codex Chat") { model.newSession(.codex) }.keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New Antigravity Chat") { model.newSession(.antigravity) }.keyboardShortcut("n", modifiers: [.command, .option])
        }
        // In the place of macOS's Close, which took the main window away on ⌘W (CloseKey.swift).
        CommandGroup(replacing: .saveItem) {
            Button("Close Tab") { CloseKey.fromMenu() }.keyboardShortcut("w")
            Button("Reopen Closed Chat") { CloseKey.reopen() }.keyboardShortcut("t", modifiers: [.command, .option])
            Button("Close Window") { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut("w", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .textEditing) {
            Button("Find in Chat") { FindBus.shared.open() }.keyboardShortcut("f")
            Button("Find Next") { FindBus.shared.next() }.keyboardShortcut("g")
            Button("Find Previous") { FindBus.shared.previous() }.keyboardShortcut("g", modifiers: [.command, .shift])
        }
        CommandGroup(after: .sidebar) {
            Button("Compact Chat") { CompactChat.toggle() }
                .keyboardShortcut("k", modifiers: [.command, .option])
            Button("Search") { model.showSearch = true }.keyboardShortcut("k")
            // SideKeys catches these two before the menu, with the other keys they have.
            Button(menu.sidebar ? "Hide Left Sidebar" : "Show Left Sidebar") { SideKeys.toggle(.left) }.keyboardShortcut("b", modifiers: .control)
            Button(menu.dock ? "Hide Right Sidebar" : "Show Right Sidebar") { SideKeys.toggle(.right) }.keyboardShortcut("b", modifiers: [.control, .shift])
            Button(menu.rail ? "Hide Projects" : "Show Projects") { model.toggleRail() }
                .keyboardShortcut("r", modifiers: [.command, .control])
            // Hidden, they come out while the pointer is at the window's left edge.
            Toggle("Hidden Projects at the Left Edge", isOn: Binding(get: { menu.edge }, set: { model.railAtEdge = $0; model.railOut = false }))
            Button("Back") { model.goBack() }.keyboardShortcut("[").disabled(!menu.back)
            Button("Forward") { model.goForward() }.keyboardShortcut("]").disabled(!menu.forward)
            Button(menu.mainOnly ? "Show Sub-chats" : "Main Chats Only") { withAnimation(.snappy(duration: 0.2)) { model.foldAll(!model.hideSubSessions) } }
                .keyboardShortcut("u", modifiers: [.command, .option])
            Picker("Sort Chats By", selection: Binding(get: { SidebarSort(rawValue: sidebarSort) ?? .activity },
                                                       set: { m in withAnimation(.snappy(duration: 0.2)) { SidebarOrder.shared.setMode(m) } })) {
                ForEach(SidebarSort.allCases) { m in Text(m.title).tag(m) }
            }
            Button("Look…") { LookPanel.show() }
            Divider()
            Button("Assistant") { model.openAssistant() }.keyboardShortcut("0")
            Button("Accounts") { model.selection = .accounts }.keyboardShortcut("1")
            Button("Analytics") { model.selection = .analytics }.keyboardShortcut("5")
            // The full pages; the rail's list panel turns to the same page.
            Button("Skills") { model.railPage = .library; model.selection = .skills }.keyboardShortcut("2")
            Button("MCPs") { model.railPage = .library; model.selection = .mcps }.keyboardShortcut("3")
            Button("Jobs") { model.railPage = .jobs; model.selection = .jobs }.keyboardShortcut("4")
            Button("Needs You") { model.railPage = .needsYou; model.selection = .needsYou }.keyboardShortcut("y", modifiers: [.command, .shift])
            Divider()
            // Ctrl+` itself is caught before the menu (TerminalStore.installShortcut), on any keyboard layout.
            Button("Terminal") { TerminalStore.toggle() }.keyboardShortcut("`", modifiers: .control)
            Button("Ask on the Side") {
                if let s = model.selectedSession { model.askOnSide(s) }
            }
            .keyboardShortcut("k", modifiers: [.command, .shift])
            .disabled(!menu.canAsk)
            Button("Browser") { model.toggleDockTab(.browser) }.keyboardShortcut("b", modifiers: [.command, .shift])
            Button("Files") { model.toggleDockTab(.files) }.keyboardShortcut("e", modifiers: [.command, .shift])
            Button("Tasks") { model.toggleDockTab(.tasks) }.keyboardShortcut("t", modifiers: [.command, .shift])
            Button("Activity") { model.toggleDockTab(.activity) }
            Button("Machines") { model.toggleDockTab(.machines) }
            Divider()
            Button(menu.bugMode ? "Turn Off Bug Mode" : "Bug Mode") { model.bugMode.toggle() }.keyboardShortcut("b", modifiers: [.command, .control])
            Button("Report a Bug…") { BugReporter.shared.open() }.keyboardShortcut("b", modifiers: [.command, .option])
            Button("Continue All Paused Chats") { model.sessions.continueAll() }
            Button("Refresh Limits") { Task { await model.usage.refreshAll(force: true) } }.keyboardShortcut("r")
        }
    }
}
