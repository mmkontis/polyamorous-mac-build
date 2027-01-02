import Foundation
import Combine

/// One row of a transcript, shared by Claude and Codex.
struct TItem: Identifiable, Codable, Hashable {
    enum Kind: String, Codable { case user, assistant, thinking, tool, permission, note, error, result }

    var id: String
    var kind: Kind
    var text: String = ""
    var toolName: String?
    var toolInput: String?
    var toolOutput: String?
    var isError = false
    var status: String?          // running, done, failed, pending, allowed, denied, stopped
    var parent: String?          // tool-use id of the subagent this row belongs to
    var meta: [String: String] = [:]
    var live = false
    var at = Date()

    init(id: String = UUID().uuidString, kind: Kind, text: String = "") {
        self.id = id
        self.kind = kind
        self.text = text
    }

    static func note(_ t: String) -> TItem { TItem(kind: .note, text: t) }
    static func error(_ t: String) -> TItem { TItem(kind: .error, text: t) }
}

/// Launch options a user can edit in the inspector. Applied when the agent (re)starts.
struct SessionConfig: Codable, Hashable {
    var model = ""
    var effort = ""
    // Defaults: agents act without asking (Settings › Ask before acting turns prompts back on for new sessions).
    var permissionMode = "bypassPermissions" // Claude: default, acceptEdits, plan, bypassPermissions
    var approval = "never"                   // Codex: untrusted, on-request, never
    var sandbox = "danger-full-access"       // Codex: read-only, workspace-write, danger-full-access
    var appendSystemPrompt = ""            // Claude --append-system-prompt / Codex developerInstructions
    var allowedTools = ""
    var disallowedTools = ""
    var agentsJSON = ""                    // Claude --agents
    var mcpConfig = ""                     // Claude --mcp-config
    var addDirs = ""                       // Claude --add-dir, comma separated
    var strictMCP: Bool? = nil             // Claude --strict-mcp-config: only mcpConfig's servers (MCP tests)
    var effortBefore: String? = nil        // the effort Ultra took the place of (Ultra is gone: read only to turn an old chat's Ultra into Max)
    var agents: Bool? = nil                // Agents: Claude Code's `ultracode` on every message, Codex's Ultra level (PersistentPicker)
    var outside: Outside? = nil            // other people's words start its runs: what it may do by itself (JobTriggers.swift)
}

/// What the running agent reported about itself (Claude's system/init, Codex's thread/start).
struct InitInfo: Codable, Hashable {
    var model: String?
    var tools: [String] = []
    var mcp: [String: String] = [:]
    var commands: [String] = []
    var agents: [String] = []
    var models: [String] = []
    var version: String?
    var permissionMode: String?
    var cwd: String?
    var outputStyle: String?
    var skills: [String] = []
    var plugins: [String] = []

    /// Without its lists of names (a thousand tools, commands and skills, the same in every chat: 30 KB each): what a
    /// chat out of use keeps. The lists come back with its rows. Its MCP servers stay, a few hundred bytes: the MCPs page
    /// reads from every chat which of them failed or need a sign-in.
    var slim: InitInfo {
        var i = InitInfo()
        i.model = model; i.version = version; i.permissionMode = permissionMode; i.cwd = cwd; i.outputStyle = outputStyle; i.mcp = mcp
        return i
    }
}

enum SessionKind: String, Codable {
    case root, fork, sub, fan, handoff

    var title: String {
        switch self {
        case .root: return "Chat"
        case .fork: return "Fork"
        case .sub: return "Sub-chat"
        case .fan: return "Fan-out run"
        case .handoff: return "Handoff"
        }
    }
}

enum SessionState: Equatable {
    case idle, starting, running, waiting
    case failed(String)

    var busy: Bool { self == .starting || self == .running || self == .waiting }
}

@MainActor
protocol Engine: AnyObject {
    var isAlive: Bool { get }
    func start(resume: String?, fork: Bool) async throws
    func send(_ text: String, images: [String])
    func interrupt()
    func respond(permission itemId: String, allow: Bool, always: Bool)
    /// The answer to a question (AskForm), by field; nil when you skip it.
    func answer(_ itemId: String, _ answers: [String: [String]]?)
    func setMode(_ mode: String)
    func stop()
    /// Ends the CLI now (quitting, a mid-turn move); engines without a harder stop just stop.
    func terminate()
    /// The CLI's process on this Mac (the activity monitor reads its CPU and memory); nil when there is none.
    var pid: Int32? { get }
    /// When the next alarm goes off that it set itself (a wake-up, a schedule): only a running CLI can answer it.
    var wakesAt: Date? { get }
    /// That is within the next half hour: a chat at work toward a goal goes on with it.
    var expectsWake: Bool { get }
    /// "Always Allow" was said for as long as it runs: ended for lack of work, it would ask again.
    var holdsGrants: Bool { get }
}

extension Engine {
    func send(_ text: String) { send(text, images: []) }
    /// A CLI paused with SIGSTOP (the activity monitor's Pause, a memory tool) reads nothing and can't end: it goes on
    /// first, and with it all that it started (Codex is a child of the program this app starts).
    func wakeUp() {
        guard let pid, ProcStats.info(pid)?.stopped == true || PausedAgents.all.contains(pid) else { return }
        PausedAgents.remove(pid)
        ProcStats.signalTree(pid, SIGCONT)
    }
    /// Ends the CLI now (quitting): closing its input alone lets a working CLI finish its turn after the app is gone.
    func terminate() { stop() }
    var pid: Int32? { nil }
    var wakesAt: Date? { nil }
    var expectsWake: Bool { wakesAt.map { $0.timeIntervalSinceNow < 1800 } ?? false }
    var holdsGrants: Bool { false }
    func answer(_ itemId: String, _ answers: [String: [String]]?) {}
}

@MainActor
final class AgentSession: ObservableObject, Identifiable {
    let id: UUID
    /// Where you left this transcript during this run of the app. Nil follows the newest reply.
    var readingPlace: ScrollMemory.Place?
    /// Only this chat's local MCP process gets the binding for its PTY. Never saved with the chat.
    let terminalBinding = UUID()
    @Published var provider: Provider
    /// The chat it stands under, and as what: they change only when its work moves into a sub-chat (WorkAside.swift).
    @Published private(set) var parentId: UUID?
    @Published private(set) var kind: SessionKind
    let created: Date

    @Published var title: String
    @Published var titleBy: String?           // "ai": a short name was written (Names.swift); "user": renamed, kept as is
    @Published var accountId: String          // empty until routed
    @Published var autoAccount = true         // routing picks and changes the account
    @Published var cwd: String
    @Published var engineId: String?          // Claude session_id or Codex thread id
    @Published var forkFrom: String?          // engine id to fork from on first start
    /// Claude: the session id a fresh CLI was started with (--session-id), until the CLI confirms it. A CLI cut off
    /// before it said so (the app froze or quit, Stop or a restart right after sending) still wrote its transcript
    /// under this id, so the next start resumes it instead of starting blank (SessionStore.claimClaudeTranscript).
    @Published var startedId: String?
    /// Its rows. A chat opened from its head file (ChatRows.swift) reads them the first time something asks, so only
    /// what works on one chat may touch this; what looks at every chat uses `outline`, `rowCount` or `recent()`.
    var items: [TItem] {
        get { if !rowsLoaded { loadRows() }; return rows }
        _modify {
            // In place: a published array was copied whole for every streamed word.
            if !rowsLoaded { loadRows() }
            yield &rows
            rowsChanged()
        }
        set { rowsLoaded = true; rows = newValue; rowsChanged() }
    }
    private var rows: [TItem] = []
    /// What came before `rows` (they begin there), and what came before the rows in the chat's own file: the rows
    /// between the two are in files of their own (ChatFiles.Part) and in memory because you scrolled up to them.
    private(set) var past = Past()
    private var filed = Past()
    /// Its beginning was dropped by an older build, and may be in the CLI's own transcript (ChatRecovery). Until that
    /// has been looked at, its file doesn't claim that nothing came before (`told`), so it is looked at again.
    private(set) var cut = false
    private var told = true
    private(set) var recovering = false
    private var noEarlier = false
    /// Its file is there but couldn't be opened just now: what is shown in its place (`stub`) is never saved over it.
    private(set) var unread = false
    private var stub = Set<String>()
    /// A message of yours that isn't on disk yet: saved at once, however recently the chat was written.
    var unsavedAsk = false
    /// Its rows are in memory. A new chat's always are.
    private(set) var rowsLoaded = true
    /// Tells what draws rows that they changed; the chat itself (`objectWillChange`) speaks only for its title, state
    /// and settings.
    let feed = RowFeed()
    /// The same, twice a second at most: for a line about the chat somewhere else (a sub-session's card in its
    /// parent's transcript), which six working sub-sessions redrew a hundred times a second.
    let pulse = RowFeed(pace: 0.5)
    /// Since when it stands still for your answer or your OK.
    private(set) var waitingSince: Date?
    @Published var state: SessionState = .idle {
        // The Chats list's Recent Activity order (SidebarSort.swift) moves when a chat starts or stops working.
        didSet {
            // It stops for an answer, or has it: at work all the while, but its place in the list is another (Finished.swift).
            if (oldValue == .waiting) != (state == .waiting) {
                waitingSince = state == .waiting ? Date() : nil
                SidebarOrder.shared.noteActivity()
            }
            guard oldValue.busy != state.busy else { return }
            lastWorked = Date()
            SidebarOrder.shared.noteActivity()
            AppModel.shared.sessions.noteWorking(self)
            guard state.busy else { return }
            turnTold = false
            // It works again, whoever started it: sleep or a lost network holds it no longer. The mark stayed when you
            // wrote in it before the app did, and its goal stood still behind it.
            if netPaused { netPaused = false; _ = SleepGuard.shared.takePaused(id) }
        }
    }
    @Published var config = SessionConfig()
    var info: InitInfo? {
        get { reported }
        set { objectWillChange.send(); reported = newValue }
    }
    private var reported: InitInfo?
    @Published var cost: Double = 0
    /// What Claude Code last said its whole conversation cost: each turn adds what came on top of that (ClaudeEngine.spent).
    var costSeen: Double? { didSet { if oldValue != costSeen { headRevision &+= 1 } } }
    @Published var tokens: Int = 0
    @Published var contextTokens = 0          // size of the current context (last request), for handoff cost
    @Published var routeNote: String?
    @Published var banner: String?
    /// When anything in it last changed, and how many times its rows have (`revision`) and the rest of it (`headRevision`).
    var updated: Date
    private(set) var revision = 0
    private(set) var headRevision = 0
    @Published var pinnedWinner = false
    /// Made with New Subsession: in the sidebar and saved from the start, though nothing was sent in it yet (isDraft).
    @Published var listed = false
    @Published var side = false               // a side chat on its parent (SideChat.swift)
    @Published var startedByAgent = false     // a sub-session its parent's agent started (SubSessions.swift)
    /// You wrote in it (madeYours). One an agent started stayed that agent's all the same: no card when it was done, nothing on Needs
    /// you, and a question there was answered with "nobody is watching" (26 Dec 2026).
    @Published var yours = false
    /// It works for the program that started it and not for you: nothing on Needs you, no notification or sound, no unread
    /// mark and no dot that asks for you (SessionRequest.quiet). Until you write in it yourself, or give it a goal.
    @Published var quiet = false
    @Published var wasInterrupted = false {   // its last turn was cut off by the app quitting (SessionStore.resumeInterrupted)
        didSet { if !wasInterrupted { wasLeft = false } }
    }
    /// With `wasInterrupted`: its turn had ended, and what the quit ended is the work it had left running (leftRunning).
    private(set) var wasLeft = false
    /// Saved by a build before 64, which didn't say so: its rows do (SessionStore.findLeft).
    var leftUnknown = false
    /// Between two turns with work of its own still running, or an alarm set: it would have gone on by itself. A quit ends all
    /// of that with the agent, and nobody told the chat: it stood still for good after an update (25 Dec 2026).
    var leftRunning: Bool { !state.busy && !netPaused && held == nil && (background > 0 || engine?.wakesAt != nil) }
    func markLeft() { wasInterrupted = true; wasLeft = true }
    /// Servers of its pages which the app runs since a restart (KeptServers.swift).
    @Published var servers: [KeptServer] = []
    /// Looked at just before a quit: all it leaves running is this, so the next launch starts it and lets the chat sleep.
    var leftServers: [KeptServer]? { didSet { headRevision &+= 1 } }
    func sleepsOn(_ k: [KeptServer]) { (wasInterrupted, inLine, servers) = (false, nil, k) }
    @Published var resuming = false           // continuing after a restart; cleared when that turn ends
    /// Cut off by a quit, and since when it stands in line to go on by itself (SessionStore.lineUp).
    @Published var inLine: Date?
    /// It goes on by itself in a moment, and nothing about it asks for you: its row and its page say so from the launch on.
    var goesOnSoon: Bool { wasInterrupted && state == .idle && (inLine != nil || resuming) }
    @Published var pinnedAt: Date?            // pinned to the top of the sidebar
    /// The project it was moved to (MoveChat.swift); nil: the one its folder is in.
    var project: UUID?
    @Published var archivedAt: Date?          // archived: out of the sidebar, back from its Archived section
    /// archive_session was called for it: it goes to the archive once its work is over (PutAway.swift).
    var archiveWhenDone = false { didSet { if oldValue != archiveWhenDone { headRevision &+= 1 } } }
    @Published var openedBy: UUID?            // the chat whose agent opened it in a project (open_session)
    @Published var turnStart: Date?           // when the turn running now began (the working line's clock)
    @Published var background = 0 {
        // Background work starting or ending moves the Chats list too (its parents' spinner and number).
        didSet {
            guard (oldValue > 0) != (background > 0) else { return }
            lastWorked = Date()
            SidebarOrder.shared.noteActivity()
            AppModel.shared.sessions.noteWorking(self)
        }
    }
    @Published var upNext: [QueuedMessage] = []   // ⌘Return while it works: all sent together after this turn (Queue.swift)
    @Published var upNextPaused = false {          // a turn failed or was stopped: the queue waits for Resume
        didSet { if !upNextPaused { upNextFailed = false } }
    }
    /// Not stopped by you: the queue goes on by itself once a turn ends well again (SessionStore.upNextAfterTurn).
    var upNextFailed = false { didSet { if oldValue != upNextFailed { headRevision &+= 1 } } }
    /// What it works toward, and whether it goes on by itself until that is reached: nil follows the setting (Goals.swift).
    @Published var goal: Goal?
    @Published var persistent: Bool?
    /// Next goals: once its goal is reached, the agent chooses another by itself, up to three in a row (Goals.choose). Off until you
    /// switch it on in the goal's panel.
    @Published var nextGoals = false
    /// The agent has been told how goals work, in the conversation it has now.
    var briefed = false { didSet { headRevision &+= 1 } }
    /// Its agent has the rule about tables (AgentPrompts.tables): a new conversation gets it with the system prompt, one begun
    /// before build 74 keeps the prompt it began with and hears it once with a message.
    var tablesTold = true { didSet { if oldValue != tablesTold { headRevision &+= 1 } } }
    /// It heard that rule with a message, not with its system prompt: what goes with the messages goes with them.
    var tablesSaid = false { didSet { if oldValue != tablesSaid { headRevision &+= 1 } } }
    /// Up to when it has heard of its side chats and your sub-chats (Beside.news).
    var asidesTold = Date() { didSet { headRevision &+= 1 } }
    /// What the app told the agent with a message may be gone: a message that never arrived, or a chat cut down to a summary.
    /// Said twice does no harm.
    func forgot() {
        briefed = false
        if tablesSaid { tablesTold = false }
    }
    /// Questions the agent asked without stopping for them, still open (AgentSession.reply).
    var asksLater: Set<String> = [] { didSet { if oldValue != asksLater, !reading { objectWillChange.send() } } }
    /// When you last picked or typed something in the card of a question.
    var answering: Date?
    var hasOpenQuestion: Bool { rowsLoaded ? !asksLater.isEmpty : parked.recent.contains(where: \.asksLater) }

    /// The card to show when opening the chat. A specific choice in Needs you takes precedence.
    func pendingCard(_ id: String? = nil) -> TItem? {
        guard state == .waiting || hasOpenQuestion else { return nil }
        return lastRow {
            $0.kind == .permission && $0.status == "pending" && $0.parent == nil && $0.meta["inherited"] != "1"
                && (id == nil || $0.id == id)
        }
    }

    /// Keep a question in the index even while the agent writes hundreds of rows after it.
    func pendingRows(recent: ArraySlice<TItem>) -> [TItem] {
        let scan = rowsLoaded && (hasOpenQuestion || state == .waiting) ? rows[...] : recent
        return scan.filter { ($0.blocks || $0.asksLater || $0.wantsPassword) && $0.meta["inherited"] != "1" }
    }
    /// Its rows are coming in from disk, often while a view that shows it is being drawn: nothing is announced then.
    private var reading = false
    var goalSaid: Goals.Said?                 // what this turn's replies said about the goal so far
    /// The goal's next turn is on its way: `sends` as it was then, so whatever is sent after that ends it (Goals.goOn).
    var goalStarting: Int?
    /// The message in whose turn you stopped it from choosing its next goal: one it names in that turn isn't taken up.
    var goalsHeld: Int?
    /// Stopped after 10 failed API tries, or by sleep: continues on wake, network back or reopen.
    @Published var netPaused = false { didSet { if !netPaused { (unbegun, unsaid) = (false, nil) } } }
    /// It was stopped before the agent had read a word of that turn: there is nothing to continue. What you had written is back
    /// in the queue; what the app had sent (a job's run, a goal's next turn) stands in no row and is kept here.
    var unbegun = false, unsaid: QueuedMessage?
    /// What went to the agent beyond its row in the chat, by the id it went with: the app's own words have no row at all.
    var carried: [String: QueuedMessage] = [:]
    /// Sent, and not read by the agent yet, oldest first. Saved with the chat: an agent can take half a minute to start, and what
    /// you had written was gone for it when an update restarted the app meanwhile (25 Dec 2026, SessionStore.resumeInterrupted).
    var onItsWay: [OnItsWay] = [] { didSet { if oldValue != onItsWay { headRevision &+= 1 } } }
    /// Cut off by the quit of a build that didn't save them: whether its last message was read has to be found out.
    private(set) var waysUnknown = false
    var nextMessageUUID: String?              // the id the next message goes with (SessionStore.send → its engine)             // agents, commands and monitors it runs in the background (ClaudeEngine)
    var pinned: Bool { pinnedAt != nil }
    /// A new session nothing was sent in yet: not listed in the sidebar and not saved; leaving it empty drops it.
    /// (One whose first message was taken back by Stop has it in its queue.)
    var isDraft: Bool { !listed && rowCount == 0 && engineId == nil && forkFrom == nil && queued == nil && upNext.isEmpty && !state.busy && !side }
    var resumeAt: String? { didSet { headRevision &+= 1 } }   // Claude: fork the transcript at this message (--resume-session-at)
    var forkTurn: String? { didSet { headRevision &+= 1 } }   // Codex: fork the thread up to this turn (thread/fork lastTurnId)

    var engine: Engine?
    /// One at a time starts its agent or sends to it, in the order they came: a message written while the agent still
    /// starts waits here for its turn (SessionStore.send).
    let gate = Turnstile()
    /// One at a time moves its conversation or brings it to its account (SessionStore.carryOver, bringContext): no agent starts
    /// before all of it is there.
    let road = Turnstile()
    /// The process of the agent it was let go of last: it writes its last lines on its way out (SessionStore.ended).
    var ending: Int32?
    /// How many messages were sent, and how many of them Stop has taken back before they reached the agent.
    var sends = 0, stopped = 0
    /// The end of its turn has been told. A CLI that dies can be noticed in two places (SessionStore.turnDied).
    var turnTold = false
    var lastPrompt: String?
    var lastMove: Date?
    /// When you last wrote in this chat: the sidebar's order. It used to be the last change of any kind, which moved
    /// on every streamed word, so working chats kept swapping places.
    var lastAsked: Date
    /// When it last started or stopped working (else your last message): the Chats list's Recent Activity order.
    var lastWorked: Date
    var turnPrompt: String?                   // what started the turn running now (nil for a turn the CLI started itself)
    var turnImages: [String] = []
    var limitMoving = false                   // moving to another account, after a usage limit or for pace (SessionStore.limitHit, carryOver)
    var lastLimitMove: Date?
    /// For the agent, with the next message: its conversation moved, and what it had running ended with that (GoesOn.swift).
    var movedNote: String?
    /// When its agent was ended from outside, in the last hour (SessionStore.endedOutside).
    var outsideEnds: [Date] = []
    /// Waiting for an account to free up: every one was at its limit when it was sent (SessionStore.sendHeld).
    @Published var held: HeldMessage?
    var queued: String? { get { held?.text } set { if newValue == nil { held = nil } } }
    /// Its last turn ended at a usage limit: from when there is room for it again. Until its next turn (AutoContinue.swift).
    @Published var atLimit: Date?
    var recap: String?                        // context carried into a fresh agent (cross-account Codex handoff)
    var appVersion: String?                   // the Coworker Code build it was made on, "0.1.0 (2)" (AppVersion.swift); nil for older sessions

    /// What a chat is called until its first message names it.
    nonisolated static let unnamed = "New chat"
    nonisolated static let unnamedSub = "New subsession"
    /// ("New sub-chat" until build 69.)
    var isUnnamed: Bool { title == Self.unnamed || title == Self.unnamedSub || title == "New sub-chat" }

    /// Where an answer goes that comes in after its chat was deleted: a chat in no list, never saved.
    static let gone = AgentSession(provider: .claude, title: "", accountId: "", cwd: "/")

    init(id: UUID = UUID(), provider: Provider, title: String, accountId: String, cwd: String,
         parentId: UUID? = nil, kind: SessionKind = .root, created: Date = Date()) {
        self.id = id
        self.provider = provider
        // "New session" until build 48, and in the files from then.
        self.title = title == "New session" ? Self.unnamed : title
        self.accountId = accountId
        self.cwd = cwd
        self.parentId = parentId
        self.kind = kind
        self.created = created
        self.updated = created
        self.lastAsked = created
        self.lastWorked = created
        self.appVersion = AppInfo.label
        // Any change of a published part: what a save looks at to see whether the chat needs one.
        headWatch = objectWillChange.sink { [weak self] _ in self?.headRevision &+= 1 }
    }
    private var headWatch: AnyCancellable?

    // MARK: its rows

    /// Rows come and go at the end: the place found last is looked at first (a streamed word asked for it in 1,500).
    private var lastIndex = 0

    func index(of itemId: String) -> Int? {
        if !rowsLoaded { loadRows() }
        if rows.indices.contains(lastIndex), rows[lastIndex].id == itemId { return lastIndex }
        guard let i = rows.lastIndex(where: { $0.id == itemId }) else { return nil }
        lastIndex = i
        return i
    }

    func append(_ item: TItem) {
        if !rowsLoaded { loadRows() }
        rows.append(AppInfo.stamped(item))
        if item.kind == .user, item.meta["inherited"] != "1" { lastAsked = item.at; unsavedAsk = true }
        if item.kind == .error { DelayWatch.shared.failed(self, item) }
        rowsChanged()
    }

    func mutate(_ itemId: String, _ f: (inout TItem) -> Void) {
        guard let i = index(of: itemId) else { return }
        f(&rows[i])
        rowsChanged()
    }

    /// Words arriving in a row that is being written: shown a few times a second (RowFeed.streamed), not one by one.
    func stream(_ itemId: String, _ f: (inout TItem) -> Void) {
        guard let i = index(of: itemId) else { return }
        f(&rows[i])
        revision &+= 1
        updated = Date()
        feed.streamed()
        pulse.streamed()
        LiveWords.wrote(self, rows[i])
    }

    /// Nothing in it runs or is being written any more, `except` what goes on without its turn; a chat that is out of
    /// memory has nothing running.
    func settleRows(except: (TItem) -> Bool = { _ in false }) {
        guard rowsLoaded else { return }
        var any = false
        for i in rows.indices where rows[i].live || rows[i].status == "running" || rows[i].blocks {
            if except(rows[i]) { continue }
            if rows[i].status == "running" || rows[i].blocks { rows[i].status = "stopped"; any = true }
            if rows[i].live { rows[i].live = false; any = true }
        }
        // A password window is gone with the agent that opened it.
        asksLater = asksLater.filter { id in index(of: id).map { rows[$0].asksLater || rows[$0].wantsPassword } ?? true }
        if any { rowsChanged() }
    }

    private func rowsChanged() {
        revision &+= 1
        updated = Date()
        feed.changed()
        pulse.streamed()
    }

    func touch() { rowsChanged() }

    /// The turn is over: a question it left open stands last, where you see it. Its rows had gone on under it.
    func openQuestionsLast() {
        guard rowsLoaded, !asksLater.isEmpty, let first = rows.firstIndex(where: \.asksLater), rows[first...].contains(where: { !$0.asksLater }) else { return }
        let open = rows[first...].filter(\.asksLater)
        rows.removeAll(where: \.asksLater)
        rows += open
        rowsChanged()
    }

    /// You wrote in it: from now on it is a chat like any other, whichever program started it.
    func madeYours() {
        guard quiet || !yours else { return }
        quiet = false
        yours = true
        AppModel.shared.sessions.save()
    }

    /// The agent's memory of the chat was cut down to a summary: what the app told it once may be gone from it.
    func compacted(_ row: TItem = .note("Context compacted")) {
        forgot()
        if index(of: row.id) == nil { append(row) }
    }

    /// Reads its rows from disk (3 ms for a usual chat, 30 for the longest).
    func loadRows() {
        guard !rowsLoaded else { return }
        rowsLoaded = true
        // Its older rows are in files of their own, whatever becomes of this one.
        past = filed
        switch SessionStore.files.loadRows(id) {
        case .rows(let got): take(got)
        // What the head kept, and a line that says so.
        case .gone: rows = parked.recent + (parked.count > 0 ? [.note("The rest of this chat could not be read from this Mac.")] : [])
        case .busy:
            rows = parked.recent + [.note("The rest of this chat can't be opened just now. It comes back by itself.")]
            stub = Set(rows.map(\.id))
            unread = true
            readAgainSoon()
        }
        lastIndex = max(0, rows.count - 1)
        outlined = parked.count == past.count + rows.count ? revision : -1
        AppModel.shared.sessions.used(id)
        tellListsCame()
    }

    /// Until its file can be opened, every two seconds: nothing else looks at a chat that nobody writes in.
    private func readAgainSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.readAgain) { [weak self] in
            MainActor.assumeIsolated { if let self, !self.rejoin() { self.readAgainSoon() } }
        }
    }
    static var readAgain = 2.0

    /// Its file couldn't be opened before: tries again, and puts what came in meanwhile after its rows. False while it
    /// still can't be.
    func rejoin() -> Bool {
        guard unread else { return true }
        let new = rows.filter { !stub.contains($0.id) }
        switch SessionStore.files.loadRows(id) {
        case .busy: return false
        case .gone: break           // it was read after all, and made no sense: set aside
        case .rows(let got):
            take(got)
            let have = Set(rows.suffix(60).map(\.id))
            rows += new.filter { !have.contains($0.id) }
        }
        (unread, stub) = (false, [])
        lastIndex = max(0, rows.count - 1)
        let was = updated
        rowsChanged()
        if new.isEmpty { updated = was }        // read, not worked in
        return true
    }

    private func take(_ got: ChatFiles.Rows) {
        rows = asRead(got.items)
        reported = got.info ?? reported
        past = got.past ?? Past()
        filed = past
        cut = got.cut && provider == .claude && engineId != nil
        told = !cut
        reading = true
        asksLater = Set(rows.lazy.filter(\.asksLater).map(\.id))
        reading = false
        noEarlier = false
    }

    // MARK: its older rows

    /// The chat began before the rows in memory, and those rows can be had.
    /// Not while its file can't be read: put before the few rows that stand in for it, they were saved after its own.
    var hasEarlier: Bool { rowsLoaded && !unread && !noEarlier && (past.count > 0 || cut) }
    private(set) var earlierLoading = false

    /// Puts the 500 rows before the ones in memory in front of them. False when there are none.
    @discardableResult
    func loadEarlier() async -> Bool {
        guard hasEarlier, !earlierLoading else { return false }
        earlierLoading = true
        defer { earlierLoading = false }
        if cut { await recover() }
        // The launch looks for its beginning just now (SessionStore.recoverCut): it is there in a moment.
        while recovering { do { try await Task.sleep(for: .milliseconds(50)) } catch { return false } }
        let id = self.id, end = past.count
        guard end > 0 else { noEarlier = true; feed.changed(); return false }
        let read = await Task.detached(priority: .userInitiated) { SessionStore.files.part(id, endingAt: end).map { ($0.past, Self.settled($0.items)) } }.value
        guard rowsLoaded, !unread, past.count == end else { return false }
        guard let (before, got) = read else { noEarlier = true; feed.changed(); return false }
        // A fork's older rows are its parent's: before a row that was handed down, all of them were.
        let handed = rows.first?.meta["inherited"] == "1"
        rows.insert(contentsOf: handed ? got.map { var i = $0; i.meta["inherited"] = "1"; return i } : got, at: 0)
        past = handed ? before.inherited : before
        lastIndex += got.count
        feed.changed()
        return true
    }

    /// Until a row is among them (a found message), or all of them.
    func loadEarlier(until itemId: String?) async {
        if !rowsLoaded { loadRows() }
        while itemId == nil || index(of: itemId!) == nil {
            // Another read of them is on its way: after it, the rest.
            if earlierLoading { do { try await Task.sleep(for: .milliseconds(30)) } catch { return }; continue }
            guard await loadEarlier() else { return }
        }
    }

    /// The beginning an older build dropped, from the CLI's own transcript. Done once it was found, or there is none to
    /// find; when a file couldn't be read or written, it stays to be done.
    func recover() async {
        guard cut, !recovering, !unread, let engine = engineId, past.count == 0, filed.count == 0, Lifecycle.ownsData else { return }
        recovering = true
        defer { recovering = false }
        let homes = AppModel.shared.accounts.accounts.filter { $0.provider == .claude && $0.host == nil }.map(\.home)
        let mine = rows, id = self.id, made = kind == .root ? nil : created, files = SessionStore.files
        let found = await Task.detached(priority: .utility) { ChatRecovery.find(before: mine, transcript: engine, homes: homes, inheritedBefore: made) }.value
        var before = Past()
        switch found {
        case .failed: return
        case .none: break
        case .rows(let list):
            // In line with the saves, so a chat deleted meanwhile isn't put back.
            let put = await withCheckedContinuation { c in SessionStore.saveQueue.async { c.resume(returning: ChatRecovery.putAway(list, id, files)) } }
            guard let put else { return }
            guard AppModel.shared.sessions.session(id) === self else { SessionStore.saveQueue.async { files.remove(id) }; return }
            before = put
        }
        guard rowsLoaded, cut, past.count == 0, filed.count == 0 else { return }
        (cut, told) = (false, true)
        (past, filed, noEarlier) = (before, before, false)
        if let at = before.lastAskedAt, at > lastAsked { lastAsked = at }
        // Saved either way: its file then says what came before it, and nobody looks again.
        let was = updated
        rowsChanged()
        updated = was
        AppModel.shared.sessions.save()
    }

    /// Its beginning may have been dropped, as far as its head says.
    var mayBeCut: Bool { provider == .claude && engineId != nil && !told && rowCount >= ChatFiles.oldLimit }

    /// A fork of a chat whose older rows are on disk: they are its older rows too.
    func inheritOlder(from s: AgentSession) {
        guard s.past.count > 0, past.count == 0, SessionStore.files.cloneOlder(from: s.id, to: id, upTo: s.past.count) else { return }
        past = s.past.inherited
        filed = past
        rowsChanged()
    }

    /// The chat takes `s`'s place up to a message (WorkAside.swift): the older rows are its own, not a fork's.
    func takeOlder(from s: AgentSession) {
        guard s.past.count > 0, past.count == 0, SessionStore.files.cloneOlder(from: s.id, to: id, upTo: s.past.count) else { return }
        past = s.past
        filed = past
        rowsChanged()
    }

    /// The other way round: it goes on as a sub-chat, and its rows before `cut` are what it was handed.
    func becomeSub(of p: AgentSession, from cut: Int, note: TItem) {
        (parentId, kind) = (p.id, .sub)
        if !rowsLoaded { loadRows() }
        for i in rows.indices.prefix(cut) { rows[i].meta["inherited"] = "1" }
        (past, filed) = (past.inherited, filed.inherited)
        if cut >= filed.count - past.count, cut <= rows.count { rows.insert(AppInfo.stamped(note), at: cut) }
        rowsChanged()
    }
    func stand(under p: UUID?, as k: SessionKind) { (parentId, kind) = (p, k) }

    /// For a save: once there are many, the oldest rows of the chat's file go to files of their own.
    func fileOldRows() -> [ChatFiles.Part] {
        // Not before it is known what came before them: numbered from the wrong place, they would be taken for the
        // chat's first rows.
        guard !cut, !recovering else { return [] }
        var out: [ChatFiles.Part] = []
        while rows.count - (filed.count - past.count) > Self.mostRows {
            let from = filed.count - past.count, part = Array(rows[from..<from + Self.partRows])
            // One of them still runs: next time.
            guard part.allSatisfy({ !$0.live && $0.status != "running" && !$0.blocks && !$0.asksLater }) else { break }
            out.append(ChatFiles.Part(past: filed, items: part))
            filed.add(part)
        }
        return out
    }
    /// The disk refused them: they stay in the chat's own file.
    func unfile(_ p: Past) { if p.count < filed.count, p.count >= past.count { filed = p } }
    /// A chat's own file holds up to 1,500 rows, then the oldest 500 go: never more than an older build keeps of it.
    static let mostRows = ChatFiles.oldLimit, partRows = 500

    /// The agent's tools, servers and skills came back with the rows: what shows them (the session panel) looks again.
    /// Not in the same breath: this is often called while a view is being drawn.
    private func tellListsCame() {
        guard reported != nil else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let was = self.headRevision
                self.objectWillChange.send()
                self.headRevision = was         // nothing to save
            }
        }
    }

    private var warming = false
    /// Reads its rows ahead of being opened, away from the main thread.
    func warm() {
        guard !rowsLoaded, !warming else { return }
        Task { @MainActor [weak self] in await self?.readRows() }
    }

    func readRows(_ priority: TaskPriority = .userInitiated) async {
        guard !rowsLoaded, !warming else { return }
        warming = true
        let id = self.id
        let read = await Task.detached(priority: priority) { SessionStore.files.loadRows(id) }.value
        warming = false
        guard !rowsLoaded, case .rows(let read) = read else { return }
        take(read)
        rowsLoaded = true
        lastIndex = max(0, rows.count - 1)
        outlined = parked.count == past.count + rows.count ? revision : -1
        AppModel.shared.sessions.used(id)
        tellListsCame()
    }

    /// Lets go of its rows, keeping their outline. Only once they are on disk (SessionStore.letGo).
    func unloadRows() {
        guard rowsLoaded else { return }
        parked = outline
        rows = []
        past = filed
        reported = reported?.slim
        rowsLoaded = false
        lastIndex = 0
    }

    /// Rows as they come back: nothing is being written or run any more.
    nonisolated static func settled(_ items: [TItem]) -> [TItem] {
        items.map { var i = $0; i.live = false; if i.status == "running" || i.blocks { i.status = "stopped" }; return i }
    }

    /// What ran on this Mac ended with the app. In the cloud it went on: eight helpers at work there stood in their chat as stopped.
    private func asRead(_ items: [TItem]) -> [TItem] {
        guard CloudHandoff.shared.inCloud(self) else { return Self.settled(items) }
        return items.map { var i = $0; i.live = false; return i }
    }

    /// The outline while the rows are away, and the last one worked out while they are here.
    private var parked = Outline()
    private var outlined = -1

    var outline: Outline {
        guard rowsLoaded else { return parked }
        if outlined != revision { parked = Outline(rows, past: past); outlined = revision }
        return parked
    }

    var rowCount: Int { rowsLoaded ? past.count + rows.count : parked.count }

    /// Its newest rows, whether or not they are in memory: enough for what the last turn ended with (Outline.recent).
    func recent(_ n: Int = 400) -> [TItem] { rowsLoaded ? (rows.count > n ? Array(rows[(rows.count - n)...]) : rows) : parked.recent }

    /// The same without a copy: for what looks at every chat again and again, by index, reading only the parts it needs.
    /// Handing 400 rows over touched each of them, and on a Mac short of memory each had to be fetched back first.
    func latest(_ n: Int) -> ArraySlice<TItem> { rowsLoaded ? rows.suffix(n) : parked.recent[...] }

    /// The newest row that fits, whether or not the rows are in memory (the lists ask only for what an outline keeps).
    func lastRow(where fits: (TItem) -> Bool) -> TItem? { rowsLoaded ? rows.last(where: fits) : parked.recent.last(where: fits) }

    /// Anything said in this chat (by the user or the agent) that a new agent would need to know.
    var hasHistory: Bool {
        outline.asks > 0 || items.contains { $0.parent == nil && ($0.kind == .user || $0.kind == .assistant) && !$0.text.trimmed.isEmpty }
    }

    /// The agent has this one, and with it all that went before; without an id, nothing is on its way any more.
    func heard(_ id: String? = nil) {
        guard !onItsWay.isEmpty else { return }
        if let id {
            guard let i = onItsWay.firstIndex(where: { $0.id == id }) else { return }
            onItsWay.removeSubrange(...i)
        } else { onItsWay = [] }
        AppModel.shared.sessions.save()
    }

    /// What was on its way when the app quit, once that is known (SessionStore.findUnread).
    func foundOnItsWay(_ m: [OnItsWay]) { (onItsWay, waysUnknown) = (m, false) }

    /// On its way, in its place among the others: what begins the turn is read before those that go out again after a quit.
    func sending(_ m: OnItsWay) {
        if let i = onItsWay.firstIndex(where: { $0.id == m.id }) { onItsWay[i] = m } else { onItsWay.insert(m, at: m.opens ? 0 : onItsWay.count) }
    }

    /// A short plain-text recap of the conversation, for continuing it in a different agent. `without`: what that agent is sent
    /// anyway. A new chat's first message came as "a conversation that started in another session" too, and the agent went
    /// looking for that session's work.
    func recapText(limit: Int = 12000, without: [OnItsWay] = []) -> String {
        var lines: [String] = []
        let coming = Set(without.flatMap(\.rows))
        for it in items where it.parent == nil && !coming.contains(it.id) {
            switch it.kind {
            case .user:
                let pictures = Attachments.paths(it)
                lines.append("User: " + it.text + (pictures.isEmpty ? "" : " (attached: " + pictures.joined(separator: ", ") + ")"))
            case .assistant: lines.append("Assistant: " + it.text)
            case .tool: lines.append("[tool \(it.toolName ?? "") \((it.toolInput ?? "").clipped(200))]")
            default: break
            }
        }
        var out = ""
        for l in lines.reversed() {
            if out.count + l.count > limit { break }
            out = l + "\n" + out
        }
        return out
    }

    /// Saved by a build that didn't mark cut-off turns: a message in the last 2 hours with no end of turn after it.
    static func looksCutOff(_ items: [TItem], updated: Date, now: Date = Date()) -> Bool {
        guard now.timeIntervalSince(updated) < 7200 else { return false }
        let top = items.filter { $0.parent == nil && $0.meta["inherited"] != "1" }
        guard let lastUser = top.lastIndex(where: { $0.kind == .user }) else { return false }
        return !top[lastUser...].contains { $0.kind == .result || $0.kind == .error }
    }

    /// All of it, rows included.
    var record: SessionRecord { record(rows: true) }

    /// What is saved of it; without `rows`, only its head (ChatFiles).
    func record(rows withRows: Bool) -> SessionRecord {
        // Going on, but not at work yet (it moves to another account first): closed there, it is as cut off as before.
        let asleep = leftRunning ? leftServers : nil
        let kept: [KeptServer] = servers + (asleep ?? [])
        let cut = state.busy || leftRunning && asleep == nil || (wasInterrupted && !(resuming && state.isFailed))
        return SessionRecord(id: id, provider: provider, parentId: parentId, kind: kind, created: created, updated: updated,
                      title: title, accountId: accountId, cwd: cwd, engineId: engineId, forkFrom: forkFrom,
                      items: withRows ? Array(items[(filed.count - past.count)...]) : [], config: config, info: withRows ? info : info?.slim, cost: cost, tokens: tokens,
                      routeNote: routeNote, pinnedWinner: pinnedWinner, autoAccount: autoAccount, contextTokens: contextTokens,
                      side: side, resumeAt: resumeAt, forkTurn: forkTurn, byAgent: startedByAgent ? true : nil,
                      interrupted: cut ? true : nil, pinnedAt: pinnedAt, openedBy: openedBy, titleBy: titleBy,
                      upNext: upNext.isEmpty ? nil : upNext, upNextPaused: upNextPaused ? true : nil, netPaused: netPaused ? true : nil, appVersion: appVersion, atLimit: atLimit,
                      startedId: startedId, archivedAt: archivedAt, archiveWhenDone: archiveWhenDone ? true : nil, project: project, held: held,
                      goal: goal, persistent: persistent, nextGoals: nextGoals ? true : nil, briefed: briefed ? true : nil, tablesTold: tablesTold ? true : nil, rules: tablesTold ? AgentPrompts.rulesStamp : nil, tablesSaid: tablesSaid ? true : nil, upNextFailed: upNextFailed ? true : nil,
                      // Also said when nothing came before them, so a chat of 1,500 rows isn't taken for a cut one.
                      past: told && (rowCount >= ChatFiles.oldLimit || filed.count > 0) ? filed : nil, quiet: quiet ? true : nil, unbegun: unbegun ? true : nil, unsaid: unsaid,
                      onItsWay: cut && !waysUnknown ? onItsWay : nil, left: leftUnknown ? nil : cut && !state.busy && (leftRunning || wasLeft),
                      listed: listed ? true : nil, costSeen: costSeen, yours: yours ? true : nil, asidesTold: asidesTold,
                      servers: kept.isEmpty ? nil : kept)
    }

    /// A saved chat with its rows.
    convenience init(record r: SessionRecord) {
        self.init(head: r, outline: Outline(r.items, past: r.past ?? Past()))
        rows = asRead(r.items)
        asksLater = Set(rows.lazy.filter(\.asksLater).map(\.id))
        past = r.past ?? Past()
        filed = past
        told = true
        rowsLoaded = true
        outlined = revision
        lastIndex = max(0, rows.count - 1)
    }

    /// A saved chat from its head; its rows are read when something asks for them.
    convenience init(head r: SessionRecord, outline o: Outline) {
        self.init(id: r.id, provider: r.provider, title: r.title, accountId: r.accountId, cwd: r.cwd,
                  parentId: r.parentId, kind: r.kind, created: r.created)
        parked = o
        rowsLoaded = false
        filed = r.past ?? Past()
        told = r.past != nil || o.count < ChatFiles.oldLimit
        updated = r.updated
        engineId = r.engineId
        forkFrom = r.forkFrom
        startedId = r.startedId
        lastAsked = o.lastAskedAt ?? r.created
        lastWorked = max(lastAsked, o.lastEndAt ?? r.created)
        config = r.config
        info = r.info
        cost = r.cost
        costSeen = r.costSeen ?? (r.cost > 0 ? r.cost : nil)
        tokens = r.tokens
        routeNote = r.routeNote
        pinnedWinner = r.pinnedWinner ?? false
        listed = r.listed ?? false
        autoAccount = r.autoAccount ?? true
        contextTokens = r.contextTokens ?? 0
        side = r.side ?? false
        startedByAgent = r.byAgent ?? false
        quiet = r.quiet ?? false
        yours = r.yours ?? false
        let recent = Date().timeIntervalSince(r.updated) < 86_400
        // A server left running in a chat nobody touched for a day is no reason to wake it, nor to ask you about it.
        wasInterrupted = r.left == true && !recent ? false : r.interrupted ?? (o.looksCut && Date().timeIntervalSince(r.updated) < 7200)
        wasLeft = wasInterrupted && r.left == true
        leftUnknown = r.left == nil && !wasInterrupted && recent && r.archivedAt == nil
        servers = recent && r.archivedAt == nil ? r.servers ?? [] : []
        onItsWay = r.onItsWay ?? []
        waysUnknown = wasInterrupted && r.onItsWay == nil
        pinnedAt = r.pinnedAt
        openedBy = r.openedBy
        titleBy = r.titleBy
        upNext = r.upNext ?? []
        upNextPaused = r.upNextPaused ?? false
        upNextFailed = r.upNextFailed ?? false
        netPaused = r.netPaused ?? false
        unbegun = r.unbegun ?? false
        unsaid = r.unsaid
        resumeAt = r.resumeAt
        forkTurn = r.forkTurn
        appVersion = r.appVersion
        archivedAt = r.archivedAt
        archiveWhenDone = r.archiveWhenDone ?? false
        project = r.project
        held = r.held
        atLimit = r.atLimit
        goal = r.goal
        // Builds before 74 counted the minutes that were planned: it can't have waited longer than the goal is old.
        if let g = r.goal, let w = g.waited { goal?.waited = min(w, max(0, Int(max(r.updated, g.nextAt ?? r.updated).timeIntervalSince(g.began) / 60))) }
        // Off is the slider's word now (Persistent is its last stop): it stays as it was saved.
        persistent = r.persistent
        nextGoals = r.nextGoals ?? false
        // Ultra (gone 25 Dec 2026) was Max, agents and going on: a chat saved on it keeps all three.
        if config.effort == ModelCatalog.ultra {
            config.effort = "max"
            config.agents = ModelCatalog.hasAgents(r.provider) ? true : nil
            config.effortBefore = nil
        }
        briefed = r.briefed ?? false
        // Told other rules than this build has, by an earlier one: it hears them anew (AgentPrompts.rulesStamp).
        tablesTold = r.engineId == nil && r.forkFrom == nil && r.startedId == nil || r.tablesTold == true && r.rules == AgentPrompts.rulesStamp
        tablesSaid = r.tablesSaid ?? false
        if let t = r.asidesTold { asidesTold = t }
        if let held { banner = held.say ?? SessionStore.heldBanner(r.provider, held.until) }
    }
}

/// A message between the app and its agent.
struct OnItsWay: Codable, Hashable {
    var id: String                         // the id it goes with (Claude Code and Codex say it back when they read it)
    var row: String?                       // its row in the chat; the app's own words have none
    var more: [String]? = nil              // and the rows after it, of several messages that went out together
    var text: String
    var images: [String] = []
    var opens = false                      // it begins a turn: while that is unread, there is nothing to continue
    var rows: [String] { (row.map { [$0] } ?? []) + (more ?? []) }
}

struct SessionRecord: Codable {
    var id: UUID
    var provider: Provider
    var parentId: UUID?
    var kind: SessionKind
    var created: Date
    var updated: Date
    var title: String
    var accountId: String
    var cwd: String
    var engineId: String?
    var forkFrom: String?
    var items: [TItem]
    var config: SessionConfig
    var info: InitInfo?
    var cost: Double
    var tokens: Int
    var routeNote: String?
    var pinnedWinner: Bool?
    var autoAccount: Bool?
    var contextTokens: Int?
    var side: Bool? = nil
    var resumeAt: String? = nil
    var forkTurn: String? = nil
    var byAgent: Bool? = nil
    var interrupted: Bool? = nil           // saved while a turn ran: the app went away before it ended
    var pinnedAt: Date? = nil
    var openedBy: UUID? = nil
    var titleBy: String? = nil
    var upNext: [QueuedMessage]? = nil
    var upNextPaused: Bool? = nil
    var netPaused: Bool? = nil
    var appVersion: String? = nil          // the build the session was made on (older sessions have none)
    var atLimit: Date? = nil               // its last turn ended at a usage limit
    var startedId: String? = nil           // Claude: the id a fresh CLI was started with, not yet confirmed
    var archivedAt: Date? = nil            // archived from the sidebar (still searchable, back with Unarchive)
    var archiveWhenDone: Bool? = nil       // archive_session: goes there once its work is over
    var project: UUID? = nil               // moved to another project than its folder's
    var held: HeldMessage? = nil           // waiting for an account to free up
    var goal: Goal? = nil
    var persistent: Bool? = nil
    var nextGoals: Bool? = nil
    var briefed: Bool? = nil
    var tablesTold: Bool? = nil
    /// Which rules it was told (AgentPrompts.rulesStamp).
    var rules: String? = nil
    var tablesSaid: Bool? = nil
    var upNextFailed: Bool? = nil
    var past: Past? = nil                  // what came before `items` (ChatFiles.Part)
    var quiet: Bool? = nil
    var unbegun: Bool? = nil
    var unsaid: QueuedMessage? = nil       // what the app had sent it, not yet read when sleep stopped it
    var onItsWay: [OnItsWay]? = nil        // with `interrupted`: what it was sent and hadn't read; nil from builds before 58
    var left: Bool? = nil                  // with `interrupted`: not a turn, but what it had left running; nil from builds before 64
    var listed: Bool? = nil                // made with New Subsession: kept while it is still empty
    var costSeen: Double? = nil            // the CLI's own running total when it was last heard
    var yours: Bool? = nil                 // you wrote in it: one an agent started is yours from then on
    var asidesTold: Date? = nil
    var servers: [KeptServer]? = nil       // pages' servers the app starts again itself (KeptServers.swift)
}

struct HeldMessage: Codable, Hashable {
    var text: String
    var images: [String] = []
    var until: Date
    /// Not a message of yours that waits, but a chat that goes on by itself then, and what its page says until it does (GoesOn.swift).
    var say: String? = nil
    /// It waits for you instead: Auto-continue is off (AutoContinue.swift).
    var paused: Bool? = nil
}

/// The agent was let go of while it was still starting: the chat was moved, restarted or switched to another agent.
struct EngineRetired: LocalizedError { var errorDescription: String? { "The chat went to another agent meanwhile." } }

/// Its conversation can't be opened, here or from any other account: the chat goes on with a recap of it.
struct ThreadLost: LocalizedError { var errorDescription: String? { "The conversation could not be opened." } }

struct EngineError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}
