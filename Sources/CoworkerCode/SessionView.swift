import SwiftUI
import AppKit

struct SessionView: View {
    // Not observed: each part of the page listens to what it shows.
    let session: AgentSession
    @AppStorage(CompactChat.key) private var compactChat = false
    /// Nothing was sent yet: the message box is in the middle of the page (NewChat.swift).
    @State private var middle: Bool

    init(session: AgentSession) {
        self.session = session
        _middle = State(initialValue: NewChat.inMiddle(session))
    }

    var body: some View {
        ChatPage(middle: middle) {
            // The header floats over the transcript with no bar or line under it: the text scrolls beneath, fading
            // out under the title.
            TranscriptView(session: session)
                // Compact chat on or off: a fresh transcript, opened the way any chat opens (at the end, or where
                // CompactChat.toggle noted you were reading). Rebuilding the rows in place kept the old distance from
                // the top and showed some other part of the chat, often its start (10 Dec 2026).
                .id(compactChat)
                // Nothing painted behind the title (Minas, 10 Dec 2026: the frosted band read as a gray bar): the chat
                // fades out as it scrolls up under the title instead, so the title stays readable over the page.
                // Drawn as the page's own color fading in over the text, not as a mask on the whole transcript: a mask
                // made every scroll and every step of a resize draw all of it off screen first.
                .overlay(alignment: .top) { HeaderFade().frame(height: SessionHeader.height).allowsHitTesting(false) }
                .overlay(alignment: .top) { SessionHeader(session: session) }
            VStack(spacing: 0) { EmployeeBar(session: session); BannerArea(session: session) }.layoutValue(key: ChatPage.Key.self, value: .banner)
            ZStack { if middle { SessionWelcome(session: session, onPage: true) } }
                .animation(.easeOut(duration: 0.12), value: middle).layoutValue(key: ChatPage.Key.self, value: .question)
            ZStack { if middle { if HireDesk.shared.hires(session) { HireLines(session: session) } else { NextStepLines(session: session) } } }
                .animation(.easeOut(duration: 0.12), value: middle).layoutValue(key: ChatPage.Key.self, value: .steps)
            Composer(session: session, middle: middle)
                .geometryGroup().animation(.snappy(duration: 0.4), value: middle)
                .layoutValue(key: ChatPage.Key.self, value: .box)
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.35))
        .onReceive(session.feed.objectWillChange) { _ in let now = NewChat.inMiddle(session); if now != middle { middle = now } }
    }
}

/// The page's color over the top of the transcript, from full behind the title to nothing under it: the chat fades out
/// as it scrolls up under the header.
struct HeaderFade: View {
    @ObservedObject private var look = Look.shared
    var body: some View {
        // Full behind the title, gone where the chat's first message begins, so that one is never washed out.
        let full = look.divide.joined ? 0.4 : 0.45
        PageFill(chat: true)
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: full),
                                         .init(color: .clear, location: 0.76)], startPoint: .top, endPoint: .bottom))
    }
}

struct SessionHeader: View {
    @ObservedObject var session: AgentSession
    @AppStorage(CompactChat.key) private var compactChat = false
    @EnvironmentObject var sessions: SessionStore
    @EnvironmentObject var model: AppModel
    @Environment(\.topLineRoom) private var room
    @State private var hovering = WindowShots.on("header")
    @FocusState private var renaming: Bool

    /// The title's line (Theme.topLine) and the fade under it.
    static let height: CGFloat = 60

    /// The chats above this one, root first (a sub-session of a sub-session has two).
    var ancestors: [AgentSession] {
        var out: [AgentSession] = []
        var p = session.parentId.flatMap { sessions.session($0) }
        while let x = p, out.count < 6 { out.insert(x, at: 0); p = x.parentId.flatMap { sessions.session($0) } }
        return out
    }

    /// How wide the title's words are, from the font itself. It was measured by a hidden copy of the title whose answer
    /// never arrived: every title was given the same 142 points, so what comes after it sat on top of a longer title's
    /// end, or far from a short one.
    static func titleWidth(_ t: String) -> CGFloat { wide(t.isEmpty ? "Title" : t, 13.5, .semibold) }
    static func wide(_ t: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular) -> CGFloat {
        ceil((t as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).width)
    }

    var body: some View {
        // One line: the title, then the chats it sits under in faint words (its folder and branch are under the message
        // box). What can be done with the chat is in its ⋯ menu, which a right-click on the title opens too.
        HStack(spacing: 0) {
            // The title is as wide as its words (up to a point), so the words after it follow right on.
            TextField("Title", text: $session.title)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5, weight: .semibold))
                .focused($renaming)
                .onSubmit { session.titleBy = "user"; sessions.save(); renaming = false }
                // Room for the words and the text cursor; the last to give way when the page is narrow.
                .frame(minWidth: 40, idealWidth: min(Self.titleWidth(session.title) + 8, 460), maxWidth: min(Self.titleWidth(session.title) + 8, 460),
                       alignment: .leading)
                .rightClickMenu { entries }
                .layoutPriority(1)
            // When there is room for them.
            if !ancestors.isEmpty {
                ViewThatFits(in: .horizontal) { place; Color.clear.frame(width: 0, height: 1) }.layoutPriority(0.5)
            }
            Spacer(minLength: 4)
            SiblingStrip(session: session)
            CloudButton(session: session)
            // Under the pointer, or always while the sidebar (whose rows have the same menu) is hidden. Its place is
            // kept, so nothing on the line moves when it comes.
            QuietIcon(symbol: "ellipsis", help: "What you can do with this chat") { FloatingMenu.shared.showAtPointer(entries) }
                .opacity(hovering || !model.showSidebar ? 1 : 0)
        }
        .padding(.leading, max(20, room.left)).padding(.trailing, max(12, room.right))
        .modifier(TopLine())
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    /// The chat's own menu, with Compact Chat in it.
    private var entries: [MenuEntry] {
        var e = SessionMenu.entries(session, rename: { renaming = true }, panel: true)
        // Before the Advanced submenu (Show in Finder, which it stood before, is in there since 25 Dec 2026).
        let advanced = e.firstIndex { if case .submenu = $0 { return true } else { return false } }
        e.insert(.item(compactChat ? "Show Every Turn" : "Compact Chat", "list.bullet.rectangle") { CompactChat.toggle() }, at: advanced ?? e.count)
        return e
    }

    /// The chats it sits under: a click opens that one.
    private var place: some View {
        HStack(spacing: 0) {
            ForEach(ancestors, id: \.id) { a in
                CrumbWord(text: a.title, up: true, help: "Open “\(a.title)”, which this sits under") { model.selection = .session(a.id) }
            }
        }
    }
}

/// A faint word on the chat's top line, a chat over it: plain text until the pointer is on it.
struct CrumbWord: View {
    /// A long name keeps its beginning and its end.
    static func short(_ t: String) -> String { t.count > 30 ? t.prefix(17).trimmingCharacters(in: .whitespaces) + "…" + t.suffix(12).trimmingCharacters(in: .whitespaces) : t }
    let text: String
    /// A chat this one sits under: a small arrow up before its name.
    var up = false
    var help = ""
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if up { Image(systemName: "arrow.turn.left.up").font(.system(size: 8.5, weight: .medium)) }
                Text(Self.short(text)).lineLimit(1).fixedSize()
            }
            .headerChip(hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(text)
    }
}

extension View {
    /// A faint word in the chat's header line, on a soft fill under the pointer.
    func headerChip(_ hovering: Bool) -> some View {
        font(.system(size: 12)).foregroundStyle(hovering ? Theme.text1 : Theme.text3)
            .padding(.horizontal, 6).padding(.vertical, 3.5)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Theme.hover : .clear))
            .contentShape(Rectangle())
    }
}

/// The parallel runs of a fan-out (or the parent's children) as words, the open one in ink, so they can be compared.
struct SiblingStrip: View {
    @ObservedObject var session: AgentSession
    @EnvironmentObject var sessions: SessionStore
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var accounts: AccountStore

    var body: some View {
        let group: [AgentSession] = {
            if session.kind == .fan, let p = session.parentId { return sessions.sessions.filter { $0.parentId == p && $0.kind == .fan } }
            return sessions.children(of: session).filter { $0.kind == .fan }
        }()
        if group.count > 1 {
            HStack(spacing: 0) {
                // By number: two copies on one account had the same name.
                ForEach(Array(group.enumerated()), id: \.element.id) { n, k in
                    let on = k.id == session.id
                    Button { model.selection = .session(k.id) } label: {
                        HStack(spacing: 4) {
                            if k.pinnedWinner { Image(systemName: "star.fill").font(.system(size: 8)) }
                            Text("\(n + 1)").font(.system(size: 12, weight: on ? .medium : .regular)).monospacedDigit()
                            BusySign(session: k) { EmptyView() }
                        }
                        .foregroundStyle(on ? Theme.text1 : Theme.text2)
                        .padding(.horizontal, 6).padding(.vertical, 3.5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Version \(n + 1)\(k.pinnedWinner ? ", picked as the best" : ""): \(RunInfo.made(k, accounts))")
                    .accessibilityLabel("Version \(n + 1)")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }
}

/// Which part of a chat is drawn. A chat opens with its newest rows, a screen or two of them; the ones before them are
/// added as you scroll up to them, with no button and no end to it. Every row drawn is laid out at its real height.
/// The part has an end too: a message found far up is drawn with a few screens around it, and the rows you have left far
/// behind, above or below, are let go. Going to a chat's first day drew every row since, seconds of it.
///
/// It used to be all rows of the chat (1,500) in a lazy stack, which builds only the ones in view and guesses the
/// height of the others. The guesses were behind the blank pages, the jumps and the chats that opened somewhere in
/// the middle, and walking all the rows was half of the time a switch took.
enum TranscriptWindow {
    /// How much is drawn, in points of estimated height: when a chat opens, once it has settled, and added each time
    /// you come near the top.
    static let opening: CGFloat = 1500, settled: CGFloat = 2600, more: CGFloat = 1800
    /// How much is drawn over a row the page goes to.
    static let lead: CGFloat = 900
    /// Past this many rows, the ones far from what you look at go: each one drawn makes every scroll step slower.
    static let most = 90
    /// A few large answers can span dozens of screens without ever reaching the row limit. Once that end
    /// is far enough away, let go up to the normal two-screen buffer, still only at a safe row boundary.
    static func limit(distance: CGFloat, view: CGFloat) -> Int {
        view > 0 && distance > max(settled * 2, view * 5) ? 1 : most
    }
    /// The space between two rows.
    static let gap: CGFloat = 14
    /// About how tall a finished turn is when it is folded: your question, the answer's gist, and Show more.
    static let foldedTurn: CGFloat = 84

    /// About how tall a row will be: only to know how many to draw, never where to put them.
    static func height(_ it: TItem) -> CGFloat {
        switch it.kind {
        case .assistant where it.meta["replaced"] == "1": return 34
        case .user, .assistant:
            var lines = it.text.utf8.count / 95 + 1
            for b in it.text.utf8 where b == 10 { lines += 1 }
            return CGFloat(lines) * 20 + 30 + (it.text.contains("<artifact") ? FileGuess.height(it.text) : 0)
        case .permission: return it.status == "pending" ? 220 : 30
        case .thinking: return it.text.isEmpty ? 0 : 30
        case .tool, .note, .error, .result: return Checklist.hides(it) ? 0 : 34
        }
    }

    /// Where a part about `tall` points high ending before `end` begins in `items`: always at a message of yours or a
    /// reply, never inside a run of tool calls (they fold into one line) or a subagent's steps.
    static func start(_ items: [TItem], tall: CGFloat, before end: Int? = nil) -> Int {
        var i = min(end ?? items.count, items.count), have: CGFloat = 0, inTools = false
        while i > 0 {
            i -= 1
            let it = items[i]
            guard it.parent == nil else { continue }
            if it.kind == .tool || it.kind == .thinking {
                if !inTools { have += 34; inTools = true }
                continue
            }
            inTools = false
            have += height(it)
            if have >= tall, it.kind == .user || it.kind == .assistant { return i }
        }
        return 0
    }

    /// The same in a compact chat, where a finished turn is folded to a few lines (CompactEntry.entries), so many more
    /// of them fill the page. What isn't folded counts in full: the newest turn, the ones you opened, and rows with no
    /// message of yours before them. It used to be 400 rows whatever they were, and a chat of the last kind drew 400
    /// replies at once, a page 176,000 points tall.
    static func folded(_ items: [TItem], tall: CGFloat, before end: Int? = nil, open: Set<String> = []) -> Int {
        var i = min(end ?? items.count, items.count), have: CGFloat = 0
        // Whether a message of yours comes after what is looked at: the turn before it is over.
        var over = i < items.count && items[i...].contains { $0.parent == nil && $0.kind == .user }
        while i > 0, have < tall {
            var q = i - 1
            while q >= 0, items[q].parent != nil || items[q].kind != .user { q -= 1 }
            if q >= 0, over, i - q > 1, !open.contains(items[q].id) {
                have += foldedTurn
                i = q
                continue
            }
            // In full, as far back as the page needs, at most to the message it began with.
            let from = start(items, tall: tall - have, before: i)
            guard from <= max(q, 0) else { return from }
            for k in max(q, 0)..<i where items[k].parent == nil && items[k].kind != .tool && items[k].kind != .thinking { have += height(items[k]) }
            i = max(q, 0)
            over = over || q >= 0
        }
        return i
    }

    /// Where a part about `tall` points high that begins at `from` ends: the first row after it, always a message of
    /// yours or a reply, so a run of tool calls and an agent's steps stay with the rows they belong to.
    static func end(_ items: [TItem], tall: CGFloat, from: Int, before limit: Int? = nil) -> Int {
        let stop = min(limit ?? items.count, items.count)
        var i = from, have: CGFloat = 0, inTools = false
        while i < stop {
            let it = items[i]
            i += 1
            guard it.parent == nil else { continue }
            if it.kind == .tool || it.kind == .thinking {
                if !inTools { have += 34; inTools = true }
                continue
            }
            inTools = false
            if have >= tall, i - 1 > from, it.kind == .user || it.kind == .assistant { return i - 1 }
            have += height(it)
        }
        return stop
    }

    /// Where such a part ends in a compact chat: never inside a turn that is folded, which would lose its answer.
    static func foldedEnd(_ items: [TItem], tall: CGFloat, from: Int, open: Set<String> = []) -> Int {
        var i = from, have: CGFloat = 0
        while i < items.count {
            if have >= tall, i > from { return i }
            var next = i + 1
            while next < items.count, items[next].parent != nil || items[next].kind != .user { next += 1 }
            let it = items[i]
            if next < items.count, next - i > 1, it.parent == nil, it.kind == .user, !open.contains(it.id) {
                have += foldedTurn
                i = next
                continue
            }
            // In full: up to your next message, or as much of it as the page needs.
            let to = end(items, tall: tall - have, from: i, before: next)
            guard to >= next else { return to }
            for k in i..<next where items[k].parent == nil && items[k].kind != .tool && items[k].kind != .thinking { have += height(items[k]) }
            i = next
        }
        return items.count
    }

    /// Which of the rows drawn stay when there are more than `most`: the ones at one end go, no more than `spare`
    /// points of them, and only up to one the drawn part may begin at (`edge`: a message of yours or a reply).
    static func keep(_ rows: [(tall: CGFloat, edge: Bool)], dropping last: Bool, spare: CGFloat, most: Int = most) -> Range<Int> {
        var gone: CGFloat = 0, lo = 0, hi = rows.count
        if last {
            for j in rows.indices.dropFirst().reversed() where hi > most {
                gone += rows[j].tall + gap
                if gone > spare { break }
                if rows[j].edge { hi = j }
            }
        } else {
            for j in rows.indices.dropFirst() where rows.count - lo > most {
                gone += rows[j - 1].tall + gap
                if gone > spare { break }
                if rows[j].edge { lo = j }
            }
        }
        return lo..<hi
    }

    /// Every top-level row of `items` that draws something, with the checklists' own lines (`lists`, by the row they follow).
    static func rows(_ items: [TItem], lists: [String: TItem] = [:]) -> [TranscriptRow] {
        var over = false
        return TranscriptRow.rows(Checklist.placed(lists, in: items.filter { $0.parent == nil })).filter { row in
            // A row that draws nothing (a thought still being thought, an empty reply) would still take the row
            // spacing: gaps in the page.
            guard case .item(let i) = row else { over = false; return true }
            return TranscriptView.draws(i, over: &over)
        }
    }
}

struct TranscriptView: View {
    private static let sampleRowSpans = ProcessInfo.processInfo.arguments.contains("--render-torture")
    /// The render tests can compare with the lazy stack of before: CC_STACK=lazy.
    static let lazyStack = ProcessInfo.processInfo.environment["CC_STACK"] == "lazy"
    /// CC_ROWS=all draws every row, to compare.
    static let drawAll = ProcessInfo.processInfo.environment["CC_ROWS"] == "all"
    @ObservedObject var session: AgentSession
    /// The chat's rows changed (ChatRows.swift): the chat itself says nothing about them.
    @ObservedObject private var feed: RowFeed
    /// A side chat in the side panel: only its own rows (not the conversation it was opened on), narrower margins,
    /// no header over it.
    var compact = false
    @StateObject private var follow: ScrollFollow
    /// The first row drawn (its item's id); nil until the view is up, which means the newest rows. And the first row
    /// after the drawn ones; nil when they go on to the chat's end.
    @State private var first: String?
    @State private var last: String?
    /// How tall each row drawn is.
    @State private var sizes = RowSizes()
    /// The reading column's width, from the transcript's own width: it changes with the window and the panels, never
    /// with what the rows hold, and in steps (Column), so a window being dragged wraps the text again now and then
    /// instead of on every pixel.
    @State private var column: CGFloat
    @ObservedObject private var breaker = LoopBreaker.shared
    /// A link or Search has first say. Otherwise reopen the part of the chat you were reading.
    @State private var savedTop: String?
    @State private var savedPlace: ScrollMemory.Place?
    /// ⌘F: the find bar, what it looks for, what it found in the whole chat, and which hit it is on.
    @ObservedObject private var findBus = FindBus.shared
    @State private var findOpen = false
    @State private var findQuery = ""
    @State private var findIndex = 0
    @State private var findReads = false
    @State private var hits: [String] = []
    @State private var ticks: [(id: String, at: CGFloat)] = []
    /// Compact chat: finished turns folded to your question and a few plain points (turns you open stay open).
    @AppStorage("compactChat") private var compactChat = false
    @State private var openTurns: Set<String> = []
    @State private var book = PageBook()

    init(session: AgentSession, compact: Bool = false) {
        self.session = session
        self.compact = compact
        _feed = ObservedObject(wrappedValue: session.feed)
        _column = State(initialValue: Column.last(compact))
        let reading = !compact && ScrollMemory.reading.contains(session.id)
        let target = reading ? ScrollMemory.top[session.id] : nil
        let place = target == nil ? session.readingPlace : nil
        _savedTop = State(initialValue: target ?? place?.row)
        _savedPlace = State(initialValue: place)
        _follow = StateObject(wrappedValue: ScrollFollow(follow: target == nil && place == nil))
    }

    /// The text column: 880 points at most with its margins, in steps of 12.
    enum Column {
        static let most: CGFloat = 880, step: CGFloat = 12
        static func pad(_ compact: Bool) -> CGFloat { compact ? 16 : 28 }
        static func width(for page: CGFloat, compact: Bool) -> CGFloat {
            let room = min(page, most) - 2 * pad(compact)
            // At its widest it is exactly that; narrower, down to the step below.
            return max(40, page >= most ? room : (room / step).rounded(.down) * step)
        }
        /// The width the last transcript had: a chat opens at it, so its rows are measured once and not twice.
        @MainActor static var lastWide: CGFloat = 824
        @MainActor static var lastSide: CGFloat = 368
        @MainActor static func last(_ compact: Bool) -> CGFloat { compact ? lastSide : lastWide }
        @MainActor static func note(_ w: CGFloat, compact: Bool) { if compact { lastSide = w } else { lastWide = w } }
    }

    /// The items drawn: a side chat leaves out the conversation it inherited.
    /// Nor the note that it is one: the line over it says so already, and that its chat goes on.
    var drawn: [TItem] { compact ? session.items.filter { $0.meta["inherited"] != "1" && !($0.kind == .note && $0.text.hasPrefix("Side chat on the conversation so far")) } : session.items }

    /// Where the drawn part begins in `items`.
    func begin(_ items: [TItem]) -> Int {
        if Self.drawAll { return 0 }
        if let first {
            if let i = items.lastIndex(where: { $0.id == first }) { return i }
            // That row is gone: the ones before the end of the part.
            if let last, let i = items.lastIndex(where: { $0.id == last }) { return earlier(items, TranscriptWindow.settled, before: i) }
        }
        // Opened at a message: it is the first row, and the ones before it come in above it (showEarlier).
        if first == nil, let id = savedTop, let i = index(ofRow: id, in: items) {
            return savedPlace == nil ? i : earlier(items, TranscriptWindow.lead, before: i)
        }
        return earlier(items, TranscriptWindow.opening)
    }

    /// Where it ends: the first row after it.
    func stop(_ items: [TItem], from at: Int) -> Int {
        if Self.drawAll { return items.count }
        if first == nil {
            guard let id = savedTop, let i = index(ofRow: id, in: items) else { return items.count }
            return savedPlace == nil ? later(items, TranscriptWindow.settled, from: at) : later(items, TranscriptWindow.opening, from: i + 1)
        }
        guard let last else { return items.count }
        if let i = items.lastIndex(where: { $0.id == last }), i > at { return i }
        return later(items, TranscriptWindow.settled, from: at)
    }

    /// Draws the rows from one place up to another; up to the chat's end, `to` is their count.
    func draw(_ items: [TItem], from at: Int, to: Int) {
        first = items.indices.contains(at) ? items[at].id : nil
        last = to < items.count ? items[to].id : nil
        follow.cut = to < items.count
    }

    /// Where the part `tall` points high that ends before `end` begins, as this chat is shown now.
    func earlier(_ items: [TItem], _ tall: CGFloat, before end: Int? = nil) -> Int {
        compactChat && !compact ? TranscriptWindow.folded(items, tall: tall, before: end, open: openTurns)
            : TranscriptWindow.start(items, tall: tall, before: end)
    }

    /// Where the part `tall` points high that begins at `from` ends.
    func later(_ items: [TItem], _ tall: CGFloat, from: Int) -> Int {
        compactChat && !compact ? TranscriptWindow.foldedEnd(items, tall: tall, from: from, open: openTurns)
            : TranscriptWindow.end(items, tall: tall, from: from)
    }

    /// The item a row's id names: its own, the first call of a run ("tools-…"), or a folded turn's question ("fold-…").
    func itemKey(_ id: String) -> String {
        ["tools-", "fold-", "list-"].first { id.hasPrefix($0) }.map { String(id.dropFirst($0.count)) } ?? id
    }

    func index(ofRow id: String, in items: [TItem]) -> Int? {
        let key = itemKey(id)
        return items.lastIndex { $0.id == key }
    }

    /// The rows before the drawn ones, added above them; what is on screen stays where it is.
    func showEarlier() {
        let items = drawn, at = begin(items), to = stop(items, from: at)
        guard !simplified else { return }
        guard at > 0 else {
            // The first one in memory: the ones before it are read from disk, and then it goes on.
            if session.hasEarlier, !compact { Task { if await session.loadEarlier() { showEarlier() } } }
            return
        }
        let from = earlier(items, TranscriptWindow.more, before: at)
        letGo(items, at..<to, below: true, adding: from..<at)
        follow.keepPlace { first = items[from].id }
        // Shorter than it was taken for, and still nothing to scroll: on to the next ones.
        if follow.fits { fillAhead() }
    }

    /// The rows after the drawn ones, when those don't go on to the chat's end.
    func showLater() {
        let items = drawn, at = begin(items), to = stop(items, from: at)
        guard to < items.count, !simplified else { return }
        let end = later(items, TranscriptWindow.more, from: to)
        follow.keepPlace(under: true) { draw(items, from: at, to: end) }
        letGo(items, at..<end, below: false)
    }

    /// Rows far below or above what you look at go once there are too many; never within two screens of it, so what is
    /// let go of isn't asked for again at once.
    func letGo(_ items: [TItem], _ part: Range<Int>, below: Bool, adding more: Range<Int> = 0..<0) {
        guard !Self.drawAll, !CrossSelect.shared.active else { return }
        let room = follow.room, distance = below ? room.under : room.over
        let limit = TranscriptWindow.limit(distance: distance, view: room.view)
        guard distance > 2 * room.view, part.count + more.count > limit else { return }
        let rows = laidOut(items, part), new = more.isEmpty ? 0 : laidOut(items, more).count
        guard rows.count + new > limit else { return }
        let stay = TranscriptWindow.keep(rows.map { ($0.tall, $0.edge) }, dropping: below, spare: distance - 2 * room.view,
                                         most: limit - new)
        if below, stay.upperBound < rows.count, let i = index(ofRow: rows[stay.upperBound].id, in: items) {
            follow.keepPlace(under: true) { draw(items, from: part.lowerBound, to: i) }
        }
        if !below, stay.lowerBound > 0, let i = index(ofRow: rows[stay.lowerBound].id, in: items) {
            follow.keepPlace { draw(items, from: i, to: part.upperBound) }
        }
    }

    /// Some of the rows as they are drawn: each one's id, how tall it is, and whether the drawn part may begin at it.
    func laidOut(_ items: [TItem], _ part: Range<Int>) -> [(id: String, tall: CGFloat, edge: Bool)] {
        let rows = TranscriptWindow.rows(Array(items[part]), lists: Checklist.folded(session)), folds = compactChat && !compact
        func one(_ r: TranscriptRow) -> (id: String, tall: CGFloat, edge: Bool) {
            guard case .item(let i) = r else { return (r.id, sizes.tall[r.id] ?? 34, false) }
            return (r.id, sizes.tall[r.id] ?? TranscriptWindow.height(i), i.kind == .user || i.kind == .assistant && !folds)
        }
        guard folds else { return rows.map(one) }
        return CompactEntry.entries(rows, open: openTurns, more: part.upperBound < items.count).map { e in
            switch e {
            case .turn(let f): return (f.id, sizes.tall[f.id] ?? TranscriptWindow.foldedTurn, true)
            case .row(let r): return one(r)
            }
        }
    }

    /// The safety valve shows the last rows only: there is nothing to add to.
    var simplified: Bool { breaker.tripped.contains(session.id) }

    /// A moment after a chat opened: a couple of screens more above, so scrolling up starts on rows that are there. And
    /// more yet while they don't fill the window: with nothing to scroll, nothing would ask for them.
    func fillAhead() {
        let items = drawn, at = begin(items)
        guard last == nil, !simplified else { return }
        let to = earlier(items, TranscriptWindow.settled)
        if to < at { follow.keepPlace { first = items[to].id } }
        if follow.fits, to > 0 || session.hasEarlier && !compact { showEarlier() }
    }

    /// Makes sure a row is among the drawn ones, with a screen or so of others on either side, before going to it.
    func reach(_ id: String) {
        let items = drawn, at = begin(items), to = stop(items, from: at)
        guard let i = index(ofRow: id, in: items) else { return }
        let from = earlier(items, TranscriptWindow.lead, before: i)
        if at <= from, i < to, to == items.count || later(items, TranscriptWindow.lead, from: i) <= to { return }
        draw(items, from: from, to: later(items, TranscriptWindow.settled - TranscriptWindow.lead, from: i))
    }

    /// Opens at a message, or goes to one that find or Search names: its rows are read from disk first when they are
    /// there, and nothing happens when you have moved on by then.
    func open(at id: String, place: ScrollMemory.Place? = nil) {
        let was = follow.touches
        Task {
            if index(ofRow: id, in: drawn) == nil, !compact { await session.loadEarlier(until: itemKey(id)) }
            // A page just made isn't in the window yet.
            for _ in 0..<50 where follow.transcriptScrollView() == nil { try? await Task.sleep(for: .milliseconds(10)) }
            guard follow.touches == was, follow.transcriptScrollView() != nil else { return }
            let items = drawn
            guard let i = index(ofRow: id, in: items) else { toEnd(); return }
            follow.jump {
                // In a compact chat a turn that is over folds once all of it is there: the one it is in stays open.
                if compactChat, !compact, !id.hasPrefix("fold-"), let t = CompactEntry.turn(containing: id, in: TranscriptRow.rows(items.filter { $0.parent == nil })),
                   items.last(where: { $0.parent == nil && $0.kind == .user })?.id != t { openTurns.insert(t) }
                if place != nil {
                    // Room on both sides, even if the row itself spans many screens.
                    draw(items, from: earlier(items, TranscriptWindow.lead, before: i), to: later(items, TranscriptWindow.opening, from: i + 1))
                } else {
                    draw(items, from: i, to: later(items, TranscriptWindow.settled, from: i))
                }
            } _: {
                follow.restore(place)
            }
            follow.release()
            // One of the newest: the rows before it are what fills the window.
            if follow.follow { fillAhead() }
        }
    }

    /// Home, or the scroll bar at its top: the chat's first message, however far up it is.
    func toStart() {
        let was = follow.touches
        Task {
            if session.hasEarlier, !compact { await session.loadEarlier(until: nil) }
            guard follow.touches == was, !simplified else { return }
            let items = drawn
            follow.jumpToTop { if begin(items) > 0 { draw(items, from: 0, to: later(items, TranscriptWindow.settled, from: 0)) } }
            follow.release()
        }
    }

    /// The chat's end, and following it: Latest, End, the scroll bar at its foot, a message of yours.
    func toEnd() {
        guard last != nil else { follow.follow = true; return }
        // Once the click is over: the rows are laid out right here.
        DispatchQueue.main.async {
            let items = drawn
            follow.keepPlace {
                draw(items, from: earlier(items, TranscriptWindow.settled), to: items.count)
                follow.follow = true
            }
        }
    }

    /// Sitting at the end of a chat that goes on for hours: the rows far above are let go again.
    func trimBehind() {
        guard follow.follow, last == nil, !findOpen, !Self.drawAll, !CrossSelect.shared.active else { return }
        let items = drawn, at = begin(items), room = follow.room
        let limit = TranscriptWindow.limit(distance: room.over, view: room.view)
        guard items.count - at > limit else { return }
        let rows = laidOut(items, at..<items.count)
        guard rows.count > limit else { return }
        if limit == TranscriptWindow.most {
            let from = earlier(items, TranscriptWindow.settled)
            if from > at { first = items[from].id }
        } else {
            // Use measured heights here: one short file tag may stand several screens tall.
            let keep = TranscriptWindow.keep(rows.map { ($0.tall, $0.edge) }, dropping: false,
                                             spare: room.over - 2 * room.view, most: limit)
            if keep.lowerBound > 0, let i = index(ofRow: rows[keep.lowerBound].id, in: items) { first = items[i].id }
        }
    }

    var body: some View {
        if session.rowCount == 0 && !compact {
            // Nothing asked yet: the welcome sits in the middle of the page.
            ScrollView {
                SessionWelcome(session: session)
                    .padding(.horizontal, 28).padding(.vertical, 22)
                    .frame(maxWidth: .infinity)
                    .containerRelativeFrame(.vertical, alignment: .center)
            }
        } else {
            transcript
        }
    }

    /// What a row needs besides its own items, worked out once per change of the chat: rows only redraw when their
    /// own part changes (every row redrawing on every streamed word, each scanning the whole chat, froze long chats).
    struct RowInfo: Equatable {
        var busy = false        // the chat is working and this is the last row, the newest reply or your newest message
        var newest = false      // the newest reply (its suggestions) or the newest footer (its buttons)
        var isLast = false
        var hasReply = true     // a footer whose turn has a written reply (Copy and Read aloud)
        var pages: PagesOfRun?  // the pages a run of calls had open (PageShots.swift)
    }

    struct Facts { var newestAsk: String?; var newestAnswer: String?; var newestResult: String?; var noReply: Set<String> = [] }

    /// One pass over the top-level items: the newest reply (nothing you sent and no other reply after it), the newest
    /// footer, and the footers whose turn wrote nothing.
    static func facts(_ top: [TItem]) -> Facts {
        var f = Facts()
        var lastTalk: TItem?
        var replied = false, over = false
        for it in top {
            defer { if !Checklist.hides(it) { _ = draws(it, over: &over) } }
            switch it.kind {
            case .user:
                replied = false; lastTalk = it
                if it.meta["queued"] == nil { f.newestAsk = it.id }
            case .assistant:
                if it.text.contains(where: { !$0.isWhitespace }) { replied = true }
                lastTalk = it
            // The end of a goal's check that found nothing, or of a turn that left nothing: the answer before it keeps its buttons.
            case .result where over || drawsNothing(it): replied = false
            case .result:
                if !replied { f.noReply.insert(it.id) }
                replied = false
                f.newestResult = it.id
            default: break
            }
        }
        if let t = lastTalk, t.kind == .assistant { f.newestAnswer = t.id }
        return f
    }

    /// Rows with nothing to show: a thought still being thought (the working line says so) or an empty finished one,
    /// and a finished reply with no text.
    static func drawsNothing(_ i: TItem) -> Bool {
        switch i.kind {
        case .thinking: return i.live || i.text.allSatisfy(\.isWhitespace)
        case .assistant: return !i.live && i.text.allSatisfy(\.isWhitespace)
        case .result: return i.meta["quiet"] == "1"
        default: return false
        }
    }

    /// Whether a row shows in its place. `over`: nothing has since a turn ended. Each helper that is done wakes the chat for a moment, and
    /// mostly it says nothing: every such turn left an empty line with its time (93 in four days, up to seven in a row).
    static func draws(_ i: TItem, over: inout Bool) -> Bool {
        if i.kind == .result { defer { over = true }; return !over && !drawsNothing(i) }
        if drawsNothing(i) { return false }
        over = false
        return true
    }

    /// The children a row draws (an agent's steps, and theirs), so a row compares only its own.
    static func kids(of row: TranscriptRow, in children: [String: [TItem]]) -> [String: [TItem]] {
        guard !children.isEmpty else { return [:] }
        var out: [String: [TItem]] = [:]
        var stack: [String]
        switch row {
        case .item(let i): stack = [i.id]
        case .tools(let list): stack = list.map(\.id)
        }
        while let id = stack.popLast() {
            guard out[id] == nil, let k = children[id] else { continue }
            out[id] = k
            stack += k.map(\.id)
        }
        return out
    }

    /// The run of calls that nothing but the turn's end came after.
    static func halted(_ rows: [TranscriptRow]) -> String? {
        guard let l = rows.last(where: { if case .item(let i) = $0 { return i.kind != .result && i.meta[Checklist.noteKey] == nil && i.meta[SubSessionLink.noteKey] == nil }; return true }), case .tools = l else { return nil }
        return l.id
    }

    /// The drawn part of the chat, ready to lay out.
    struct Page {
        var rows: [TranscriptRow]
        var children: [String: [TItem]]
        var facts: Facts
        var busy: Bool
        var onlyNotes: Bool
        /// It begins with the first row in memory, and there are more on disk.
        var earlier = false
        /// The chat goes on after it: what is newest, and what is being written, isn't among these rows.
        var more = false
        var lastId: String? { more ? nil : rows.last?.id }
        /// The run of calls the work ended at: nothing came after it, and the chat isn't working.
        var halted: String?
        var pages: [String: PagesOfRun] = [:]
    }

    var page: Page {
        let items = drawn, at = begin(items), to = stop(items, from: at), more = to < items.count
        let part = Checklist.placed(Checklist.folded(session), in: Array(items[at..<to]))
        let top = part.filter { $0.parent == nil }
        let children = Dictionary(grouping: part.filter { $0.parent != nil }, by: { $0.parent! })
        var facts = Self.facts(top)
        if more { (facts.newestAnswer, facts.newestResult) = (nil, nil) }
        var page = Page(rows: TranscriptWindow.rows(Array(part)), children: children, facts: facts, busy: session.state.busy && !more,
                    onlyNotes: compact && items.allSatisfy { $0.kind == .note }, earlier: at == 0 && !compact && session.hasEarlier, more: more)
        if !more, !session.state.busy, !session.goesOnSoon { page.halted = Self.halted(page.rows) }
        page.pages = book.runs(page.rows, in: session.items, session.cwd) { GivenPage.used($0, session.id) }
        return page
    }

    private var cell: TranscriptCell { TranscriptCell(pad: Column.pad(compact)) }

    /// One row in its place, redrawn only when its own part changes; find marks its hits.
    func rowCell(_ row: TranscriptRow, _ page: Page, currentHit: String?) -> some View {
        // One view whatever it holds: a row whose number of views SwiftUI can't tell from its type is built just to be
        // counted, each time the list is laid out.
        VStack(alignment: .leading, spacing: 0) {
            TranscriptRowView(row: row, kids: Self.kids(of: row, in: page.children), session: session,
                              info: RowInfo(busy: page.busy && (row.id == page.lastId || row.id == page.facts.newestAnswer || row.id == page.facts.newestAsk),
                                            newest: row.id == page.facts.newestAnswer || row.id == page.facts.newestResult || row.id == page.halted,
                                            isLast: row.id == page.lastId, hasReply: !page.facts.noReply.contains(row.id), pages: page.pages[row.id]))
                .equatable()
        }
        .environment(\.findCurrent, row.id == currentHit)
        .modifier(cell)
        .modifier(RowTracking(sessionId: session.id, rowId: row.id, track: !compact, spans: Self.sampleRowSpans && !compact, sizes: sizes))
        .id(row.id)
    }

    /// What find finds, in the whole chat (folded turns and rows not drawn yet too), and each hit's place among its rows.
    func lookUp(_ proxy: ScrollViewProxy? = nil) {
        guard findOpen, !compact else { hits = []; ticks = []; return }
        let rows = TranscriptWindow.rows(drawn, lists: Checklist.folded(session))
        let found = FindInChat.hits(rows, query: findQuery)
        // Older rows came in front, or new ones after: still on the hit you were on, whatever its number is now.
        findIndex = FindInChat.sameHit(findIndex, of: hits, in: found)
        hits = found
        // The part of a long chat that is still on disk is looked through too: here once it has been read.
        if session.hasEarlier, !findReads, findQuery.trimmed.count > 1 {
            findReads = true
            Task {
                await session.loadEarlier(until: nil)
                findReads = false
                guard findOpen else { return }
                // Nothing in the rows that were here: the newest of those found now is where the search starts.
                let none = hits.isEmpty
                lookUp(proxy)
                if none, let last = hits.last, let proxy { goToHit(last, proxy: proxy) }
            }
        }
        guard !hits.isEmpty else { ticks = []; return }
        let index = Dictionary(rows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let last = CGFloat(max(1, rows.count - 1))
        ticks = hits.compactMap { id in index[id].map { (id, CGFloat($0) / last) } }
    }

    /// To a hit: its folded turn opened, the row in the middle of the view.
    func goToHit(_ id: String, proxy: ScrollViewProxy) {
        // Not inside the update that asks for it: the rows are laid out right here.
        DispatchQueue.main.async {
            follow.jump {
                if compactChat {
                    let rows = TranscriptRow.rows(drawn.filter { $0.parent == nil })
                    if let t = CompactEntry.turn(containing: id, in: rows) { openTurns.insert(t) }
                }
                reach(id)
            } _: {
                proxy.scrollTo(id, anchor: .center)
            }
        }
    }

    func closeFind() {
        findOpen = false
        findQuery = ""
        lookUp()
        follow.release()
        DispatchQueue.main.async { if follow.follow { follow.keepPlace { trimBehind() } } }
    }

    func stepFind(_ d: Int, proxy: ScrollViewProxy) {
        guard !hits.isEmpty else { return }
        findIndex = ((findIndex + d) % hits.count + hits.count) % hits.count
        goToHit(hits[findIndex], proxy: proxy)
    }

    /// The rows and what goes around them (header room, the working line, the end marker).
    @ViewBuilder
    func rowsContent(_ page: Page, entries: [CompactEntry]? = nil, currentHit: String? = nil) -> some View {
        // Room for the see-through header over the top (a scroll content margin left lazy rows undrawn: the page
        // went blank in long sessions).
        Color.clear.frame(height: compact ? 1 : SessionHeader.height - 36 + 8)
        if page.earlier {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Earlier messages").font(.caption).foregroundStyle(.secondary) }
                .frame(maxWidth: .infinity).frame(height: 24)
        }
        if page.onlyNotes {
            Text(session.parentId == nil ? "Ask anything." : "Ask anything about this chat. It knows the conversation so far; the chat itself isn't interrupted.")
                .font(.callout).foregroundStyle(.secondary).padding(.top, 16).frame(maxWidth: .infinity)
                .modifier(cell)
        }
        if let entries {
            ForEach(entries) { e in
                VStack(alignment: .leading, spacing: 0) {
                    switch e {
                    case .turn(let f):
                        CompactTurnView(fold: f) { openTurns.insert(String(f.id.dropFirst(5))) }
                            .modifier(cell)
                            .modifier(RowTracking(sessionId: session.id, rowId: f.id, track: !compact, spans: false, sizes: sizes))
                            .id(f.id)
                    case .row(let row):
                        // A turn you opened: Show less on its top folds it again.
                        if case .item(let i) = row, i.kind == .user, openTurns.contains(row.id) {
                            HStack { CompactFoldButton(title: "Show less", symbol: "chevron.up") { openTurns.remove(row.id) }; Spacer() }
                                .padding(.top, 4).padding(.bottom, 14)
                                .modifier(cell)
                        }
                        rowCell(row, page, currentHit: currentHit)
                    }
                }
            }
        } else {
            ForEach(page.rows) { row in rowCell(row, page, currentHit: currentHit) }
        }
        if !page.more, let list = Checklist.live(session) { ChecklistCard(list: list).equatable().modifier(cell).id("checklist") }
        if !page.more, session.state.busy || session.background > 0 || session.goesOnSoon || CloudHandoff.shared.answering(session) || CloudMarks.way(session) != nil {
            VStack(alignment: .leading, spacing: 0) { CloudRunLine(session: session); WorkingLine(session: session) }.modifier(cell).id("working")
        } else if !page.more, !session.servers.isEmpty || GPURuns.may(session) {
            VStack(alignment: .leading, spacing: 0) {
                // A job on a cluster goes on while the chat rests.
                if GPURuns.may(session) { CloudRunLine(session: session) }
                if !session.servers.isEmpty { KeptServerLine(session: session) }
            }
            .modifier(cell).id("servers")
        }
        // The chats its agent started go on while it rests: their screens stay in sight.
        if !page.more, !session.state.busy, session.background == 0, ScreenAtWork.started(session) { ScreensBelow(session: session).modifier(cell).id("screens") }
        Color.clear.frame(height: compact ? 8 : 16)
    }

    var transcript: some View {
        let page = self.page
        let currentHit = hits.isEmpty ? nil : hits[min(max(0, findIndex), hits.count - 1)]
        let entries: [CompactEntry]? = compactChat && !compact ? CompactEntry.entries(page.rows, open: openTurns, more: page.more) : nil
        return ScrollViewReader { proxy in
            ScrollView {
                VStack {
                    if simplified {
                        // After a layout that never settled: the last rows in a plain stack (nothing estimated).
                        LoopBreaker.SafeNote { breaker.reset(session.id) }
                        TranscriptStack(lazy: false) {
                            rowsContent({ var p = page; p.rows = page.more ? Array(page.rows.prefix(40)) : Array(page.rows.suffix(40)); return p }(), currentHit: currentHit)
                        }
                    } else {
                        TranscriptStack(lazy: Self.lazyStack) { rowsContent(page, entries: entries, currentHit: currentHit) }
                    }
                }
                .coordinateSpace(name: "transcriptPage")
                // Around both: a chat opened in its simple view had no scroll view to follow, and Latest did nothing.
                .background(alignment: .top) {
                    ScrollFinder { [weak follow] in follow?.adopt($0) }.frame(width: 1, height: 1)
                        .onReceive(ScrollMemory.go) { to in if to.chat == session.id, !compact { open(at: to.row) } }
                }
            }
            .environment(\.readingWidth, column)
            .environment(\.findQuery, findOpen && !compact ? findQuery.trimmingCharacters(in: .whitespaces) : "")
            .coordinateSpace(name: "transcript")
            // The room there is, not what the rows take: a picture or a film has the column's width, a scroll view is as wide as
            // what is in it, and so the chat never heard that the side panel had opened or the window got narrower. It stayed as
            // wide as before, cut off at the panel (26 Dec 2026).
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { f in
                follow.frame = f
                guard f.width > 80 else { return }
                let w = Column.width(for: f.width, compact: compact)
                guard w != column else { return }
                // Another width (the side panel or the sidebar opened, the window resized): every row is as tall as
                // it now needs, and the end, or the text you were reading, stays where it was (ScrollFollow).
                if !compact { ScrollMemory.settle(session.id) }
                column = w
                Column.note(w, compact: compact)
            }
            .modifier(RowSpanReader(on: Self.sampleRowSpans && !compact, sessionId: session.id))
            .onChange(of: session.rowCount) { _, _ in
                trimBehind()
                // Reading further up while the chat goes on: what comes in far below isn't drawn for ever either.
                if !follow.follow, last == nil {
                    DispatchQueue.main.async { let items = drawn; if last == nil { letGo(items, begin(items)..<items.count, below: true) } }
                }
                if findOpen { lookUp(proxy) }
            }
            .onChange(of: session.unread) { _, away in
                // Its file can be read again: the rows before the few that stood in for it, which nothing scrolls to.
                if !away { DispatchQueue.main.async { fillAhead() } }
            }
            .onChange(of: follow.follow) { _, on in
                // Back at the end after reading further up: with as many rows as a chat has when it is opened.
                guard on else { return }
                if last != nil { toEnd(); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { if follow.follow { follow.keepPlace { trimBehind() }; fillAhead() } }
            }
            .onChange(of: session.items.last?.kind == .user ? session.items.last?.id : nil) { _, id in
                // Your own message: back to the end. Only one typed just now: a queued one going out by itself must
                // not pull the reader down.
                guard id != nil, ComposerBus.shared.typedRecently(session.id) else { return }
                toEnd()
            }
            // Opens at the end, and keeps the end in the same pass as the page grows (ScrollFollow is the net under it).
            .bottomAnchors(following: follow.follow)
            .onAppear {
                // The part drawn stays the same part while the chat goes on: rows are added at its end, not dropped
                // from its top under your eyes.
                let items = drawn, at = begin(items)
                if first == nil { draw(items, from: at, to: stop(items, from: at)) }
                follow.install(primary: !compact, session: session, sizes: sizes)
                follow.nearTop = { showEarlier() }
                follow.nearBottom = { showLater() }
                follow.toStart = { toStart() }
                follow.toEnd = { toEnd() }
                if !compact { ScrollMemory.settle(session.id) }
                if let id = savedTop {
                    if !compact {
                        ScrollMemory.reading.remove(session.id)
                        ScrollMemory.top[session.id] = id
                    }
                    open(at: id, place: savedPlace)
                    return
                }
                // First visit, or left at the end.
                follow.follow = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { fillAhead() }
            }
            .onDisappear {
                follow.uninstall()
                (follow.nearTop, follow.nearBottom, follow.toStart, follow.toEnd) = (nil, nil, nil, nil)
            }
            // The pill alone animates in and out: an animation on the whole transcript moved every row with it.
            .overlay(alignment: .bottom) {
                ZStack {
                    if !follow.follow {
                        JumpPill(session: session) { toEnd() }
                        .padding(.bottom, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.snappy(duration: 0.2), value: follow.follow)
            }
            // ⌘F: the find bar at the top right, its hits as marks on the right edge.
            .overlay(alignment: .topTrailing) {
                if findOpen && !compact {
                    FindBar(query: $findQuery, index: min(findIndex, max(0, hits.count - 1)), count: hits.count,
                            step: { d in stepFind(d, proxy: proxy) }, close: { closeFind() })
                        .padding(.top, SessionHeader.height + 2).padding(.trailing, 20)
                }
            }
            .overlay(alignment: .trailing) {
                if findOpen && !ticks.isEmpty {
                    FindTicks(ticks: ticks, current: currentHit) { id in
                        if let i = hits.firstIndex(of: id) { findIndex = i }
                        goToHit(id, proxy: proxy)
                    }
                    .padding(.top, SessionHeader.height).padding(.bottom, 10)
                }
            }
            .onChange(of: findBus.openTick) { _, _ in
                guard !compact, ScrollFollow.current === follow else { return }
                findOpen = true
                if let q = findBus.pendingQuery { findQuery = q; findBus.pendingQuery = nil }
                lookUp(proxy)
            }
            .onChange(of: findBus.stepTick) { _, _ in
                guard !compact, findOpen, ScrollFollow.current === follow else { return }
                stepFind(findBus.step, proxy: proxy)
            }
            .onChange(of: findQuery) { _, _ in
                // A new search starts at the newest hit (the bottom of the chat); ↑ goes back in time.
                lookUp(proxy)
                findIndex = max(0, hits.count - 1)
                if let last = hits.last { goToHit(last, proxy: proxy) }
            }
            .onChange(of: compactChat) { _, _ in openTurns = [] }
        }
    }
}

/// One row's place in the transcript: the reading column (880 points at most with its margins), centered.
/// At most that wide, never exactly: a row that insisted on its width held the page as wide as it was when the side
/// panel took half of it, and the page then never learned that it had become narrower.
struct TranscriptCell: ViewModifier {
    @Environment(\.readingWidth) private var column
    let pad: CGFloat
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: column, alignment: .leading)
            .padding(.horizontal, pad)
            .frame(maxWidth: .infinity)
    }
}

/// Hands over the scroll view it sits in, as soon as it is in a window.
struct ScrollFinder: NSViewRepresentable {
    let found: @MainActor (NSScrollView) -> Void

    final class Probe: NSView {
        var found: (@MainActor (NSScrollView) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, let sv = enclosingScrollView { found?(sv) }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Probe {
        let v = Probe()
        v.found = found
        return v
    }
    func updateNSView(_ v: Probe, context: Context) {}
}

/// Only for the render tests: each row's place, read from the rows' preferences.
struct RowSpanReader: ViewModifier {
    let on: Bool
    let sessionId: UUID
    func body(content: Content) -> some View {
        if on { content.onPreferenceChange(RowSpanKey.self) { spans in RowSpanDebug.spans[sessionId] = spans } }
        else { content }
    }
}

/// A safety valve for a layout that never settles (SwiftUI's lazy list re-placing rows forever froze the app, with
/// nothing to do but force quit). Code that runs during layout asks `check()`; once it has been asking for 3 s while
/// the main thread is stuck, the open chat switches to a plain stack of its last rows, which ends the loop, and
/// exits.log says so.
@MainActor
final class LoopBreaker: ObservableObject {
    static let shared = LoopBreaker()
    @Published private(set) var tripped: Set<UUID> = []
    private var lastTrip = 0.0

    /// One stretch without a ping, and how long layout has been asking in it. A layout that loops asks many times a second,
    /// so a long gap between two asks is a wait for something else and counts for 1 s at most, and what came before the
    /// first ask doesn't count: on a full disk a start waited a minute for the Mac's fonts, and the first row drawn after
    /// it was called stuck (24 Dec 2026).
    struct Stall {
        private var ping = -1.0, last = 0.0, spent = 0.0

        /// Layout asks, `stalled` seconds into the stall that began with the ping at `ping`: has it been at it for 3 s?
        mutating func loops(ping: Double, stalled: Double) -> Bool {
            if ping != self.ping { self.ping = ping; last = stalled; spent = 0 }
            spent += min(stalled - last, 1)
            last = stalled
            return spent > 3
        }
    }
    private var stall = Stall()

    static func check() {
        let stalled = Diagnostics.mainStalled
        guard stalled > 0, shared.stall.loops(ping: Diagnostics.lastPing, stalled: stalled) else { return }
        shared.trip()
    }

    static func pendingChats(selection: SidebarItem?, visibleDock: DockTab?, alreadySimplified: Set<UUID>) -> Set<UUID> {
        var visible: Set<UUID> = []
        if case .session(let id) = selection { visible.insert(id) }
        if case .chat(let id) = visibleDock { visible.insert(id) }
        return visible.subtracting(alreadySimplified)
    }

    private func trip() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastTrip > 10 else { return }
        let model = AppModel.shared
        let pending = Self.pendingChats(selection: model.selection, visibleDock: model.showDock ? model.dockTab : nil,
                                        alreadySimplified: tripped)
        guard !pending.isEmpty else { return }
        lastTrip = now
        tripped.formUnion(pending)
        let titles = pending.compactMap { model.sessions.session($0)?.title }.sorted().joined(separator: ", ")
        Diagnostics.write("Layout stalled for \(Int(Diagnostics.mainStalled)) s. Requested simplified view for: \(titles)")
    }

    func reset(_ id: UUID) { tripped.remove(id) }
    /// The tests: as if its layout had got stuck.
    func simplify(_ id: UUID) { tripped.insert(id) }

    /// The line over the simple view: why, and the way back.
    struct SafeNote: View {
        var showAll: () -> Void
        var body: some View {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle").font(.caption)
                Text("Simplified: this chat's layout got stuck").font(.caption)
                Button("Show all", action: showAll).buttonStyle(.plain).font(.caption.weight(.semibold)).foregroundStyle(Theme.text1)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, SessionHeader.height - 30)
        }
    }
}

/// The transcript's stack: lazy (rows built as they come near) or eager (every row built), with the same spacing.
struct TranscriptStack<Content: View>: View {
    let lazy: Bool
    @ViewBuilder let content: () -> Content
    var body: some View {
        if lazy { LazyVStack(alignment: .leading, spacing: TranscriptWindow.gap, content: content) }
        else { VStack(alignment: .leading, spacing: TranscriptWindow.gap, content: content) }
    }
}

/// One row of the transcript, redrawn only when its items, its children or its facts change (not on every word
/// streamed into another row).
struct TranscriptRowView: View, Equatable {
    let row: TranscriptRow
    let kids: [String: [TItem]]
    let session: AgentSession
    let info: TranscriptView.RowInfo

    static func == (a: Self, b: Self) -> Bool {
        a.session === b.session && a.info == b.info && a.row == b.row && a.kids == b.kids
    }

    var body: some View {
        // A layout that never settles builds rows over and over: the safety valve looks here too, not only inside
        // text views (a freeze on 9 Dec went on for minutes without passing through one, and nothing stopped it).
        let _ = LoopBreaker.check()
        switch row {
        case .item(let item): ItemView(item: item, session: session, children: kids, info: info).environment(\.fromOutside, session.config.outside != nil)
        case .tools(let list): ToolGroup(items: list, session: session, children: kids, isLast: info.isLast, busy: info.busy, halted: info.newest, pages: info.pages)
        }
    }
}

/// How tall each row is on the page, to know which ones are far from what you look at. Not observed: nothing is drawn
/// from it.
final class RowSizes {
    var tall: [String: CGFloat] = [:]
    /// Only rows on this page. Their positions in the document stay constant while you scroll.
    var starts: [String: CGFloat] = [:]
}

/// How tall a row is, where you are in a chat (the row crossing the reading line, for ScrollMemory), and for the render
/// tests each row's place.
struct RowTracking: ViewModifier {
    let sessionId: UUID
    let rowId: String
    let track: Bool
    let spans: Bool
    let sizes: RowSizes

    private struct Place: Equatable { var atTop: Bool, tall: CGFloat, start: CGFloat }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: Place.self) { g in
                LoopBreaker.check()
                let f = g.frame(in: .named("transcript"))
                return Place(atTop: track && f.minY - 14 <= SessionHeader.height && f.maxY > SessionHeader.height,
                             tall: f.height, start: g.frame(in: .named("transcriptPage")).minY)
            } action: { p in
                sizes.tall[rowId] = p.tall
                sizes.starts[rowId] = p.start
                if p.atTop, !ScrollMemory.isSettling(sessionId) { ScrollMemory.top[sessionId] = rowId }
            }
            .onDisappear { sizes.starts[rowId] = nil }
            .background {
                if spans {
                    GeometryReader { g in
                        let f = g.frame(in: .named("transcript"))
                        Color.clear.preference(key: RowSpanKey.self, value: [RowSpan(id: rowId, minY: f.minY, maxY: f.maxY)])
                    }
                }
            }
    }
}

/// The question of a chat with nothing in it: over the message box in a new one (`onPage`), and alone in the middle of the
/// Assistant's empty thread, whose box is at the foot.
struct SessionWelcome: View {
    @ObservedObject var session: AgentSession
    var onPage = false
    @EnvironmentObject var workspaces: WorkspaceStore
    @EnvironmentObject var sessions: SessionStore

    var body: some View {
        Group {
            if onPage {
                HStack(spacing: 6) { Text(HireDesk.shared.hires(session) ? "What should they watch in" : "What's next in"); projectMenu }
            } else if session.id == AppModel.shared.assistantThread?.id {
                Text("What's next?")
            }
        }
        .font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.text1)
        .frame(maxWidth: .infinity)
    }

    /// The project name is a dropdown of every workspace: picking one moves this new session there.
    var projectMenu: some View {
        let here = workspaces.workspace(for: session.cwd)
        let name = here.map { $0.isAssistant ? "the Assistant" : $0.name } ?? (session.cwd as NSString).lastPathComponent
        return Menu {
            ForEach(workspaces.workspaces) { w in
                Button {
                    move(to: w.path)
                } label: {
                    if w.id == here?.id { Label(w.isAssistant ? "Assistant" : w.name, systemImage: "checkmark") }
                    else { Text(w.isAssistant ? "Assistant" : w.name) }
                }
            }
            Divider()
            Button("Other Folder…") { pick() }
        } label: {
            HStack(spacing: 5) {
                Text(name)
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text2).padding(.top, 3)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .disabled(session.engineId != nil)
        .help(Paths.tilde(session.cwd))
    }

    func move(to path: String) {
        guard session.engineId == nil, path != session.cwd else { return }
        session.cwd = path
        if let w = workspaces.workspace(for: path) {
            workspaces.currentId = w.id
            if !w.instructions.trimmed.isEmpty, session.config.appendSystemPrompt.trimmed.isEmpty { session.config.appendSystemPrompt = w.instructions }
        }
        UserDefaults.standard.set(path, forKey: Prefs.defaultFolder)
        sessions.save()
    }

    func pick() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.directoryURL = URL(fileURLWithPath: session.cwd)
        guard p.runModal() == .OK, let u = p.url else { return }
        move(to: u.path)
        // A folder outside every workspace gets one, so the session shows under it.
        Task { await workspaces.ensure(for: u.path) }
    }
}

struct ItemView: View {
    let item: TItem
    /// Not observed: the transcript redraws a row when its item or facts change, not on every change of the chat.
    let session: AgentSession
    var children: [String: [TItem]]
    var info = TranscriptView.RowInfo()

    var body: some View {
        switch item.kind {
        case .user: UserBubble(item: item, session: session, atWork: info.busy)
        case .assistant where item.meta["replaced"] == "1": EarlierAnswer(item: item, session: session)
        case .assistant: AssistantBlock(item: item, session: session, busy: info.busy, newest: info.newest).contextMenu { SideChatMenu(session: session, item: item) }
        case .thinking: ThinkingRow(item: item)
        case .tool:
            if let id = SubSessionLink.id(item), let sub = AppModel.shared.sessions.session(id) {
                SubSessionCard(session: sub)
            } else {
                ToolColumn(items: [item], session: session, children: children)
            }
        case .permission:
            if item.meta["ask"] != nil { QuestionCard(item: item, session: session) } else { PermissionCard(item: item, session: session) }
        case .note where item.meta[Checklist.noteKey] != nil: ChecklistLine(note: item.meta[Checklist.noteKey] ?? "")
        case .note where item.meta["started"] != nil: StartedRow(item: item)
        case .note where item.meta[SubSessionLink.noteKey] != nil:
            if let id = SubSessionLink.noted(item), let sub = AppModel.shared.sessions.session(id) { SubSessionCard(session: sub) } else { NoteRow(text: item.text, symbol: "arrow.turn.down.right") }
        case .note where item.meta[NapRow.key] != nil: NapRow(text: item.text, from: item.meta[NapRow.key] ?? "")
        case .note: NoteRow(text: item.transcriptText, symbol: item.meta["goal"].map(GoalLine.noteSymbol) ?? "info.circle", oneLine: item.meta["goal"] != nil, done: item.meta["goal"] == "reached")
        case .error: ErrorRow(text: item.text)
        case .result: AnswerFooter(item: item, session: session, newest: info.newest, hasReply: info.hasReply)
        }
    }
}

struct UserBubble: View {
    @AppStorage(Prefs.textSize) private var textSize = 15.0
    @Environment(\.findQuery) private var findQuery
    @Environment(\.findCurrent) private var findCurrent
    let item: TItem
    var session: AgentSession? = nil
    /// The newest message, and the chat works on it.
    var atWork = false
    @State private var hovering = false
    @State private var working = false
    @State private var note: String?

    var queued: Bool { item.meta["queued"] != nil }
    @ObservedObject private var linkMeta = LinkMeta.shared
    @Environment(\.fromOutside) private var fromOutside

    /// A message as typed: one paragraph per blank-line break, with markdown's marks escaped so they show as typed.
    /// The chats it names (`tags`) are links to them.
    static func blocks(_ text: String, tags: [ChatTags.Tag] = []) -> [MarkdownText.Block] {
        let marks: Set<Character> = ["\\", "`", "*", "_", "[", "]", "<", ">", "~", "#", "!"]
        func plain(_ s: String) -> String { String(s.flatMap { marks.contains($0) ? ["\\", $0] : [$0] }) }
        var escaped = "", from = 0
        let ns = text as NSString
        for (r, id) in tags.isEmpty ? [] : ChatTags.find(text, Dictionary(tags.map { ($0.title, $0.id) }) { $1 }) {
            escaped += plain(ns.substring(with: NSRange(location: from, length: r.location - from))) + ChatTags.tag(String(ns.substring(with: r).dropFirst()), id)
            from = NSMaxRange(r)
        }
        escaped += plain(ns.substring(from: from))
        return escaped.components(separatedBy: "\n\n").filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map { .para($0) }
    }

    var body: some View {
        let images = Attachments.paths(item)
        HStack {
            Spacer(minLength: 80)
            VStack(alignment: .trailing, spacing: 6) {
                if !images.isEmpty { MessageImages(paths: images) }
                let (quotes, rest) = QuotedText.split(item.text)
                ForEach(Array(quotes.enumerated()), id: \.offset) { _, q in QuoteCard(text: q).frame(maxWidth: 520) }
                if !rest.isEmpty {
                    // The same native text as the replies: a selection can start here and run on into the answers
                    // (a SwiftUI Text selected only itself, and a drag that began on it went nowhere). Plain text:
                    // what you typed is shown as typed, stars and underscores included.
                    SelectableBlocks(blocks: Self.blocks(rest, tags: ChatTags.kept(item)), size: textSize, marksVersion: fromOutside ? LinkMeta.still : linkMeta.version,
                                     find: findQuery, findCurrent: findCurrent, hug: true)
                        .padding(.horizontal, 13).padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.soft))
                        .opacity(queued ? 0.6 : 1)
                }
                actions
            }
            .opacity(item.meta["inherited"] == "1" ? 0.55 : 1)
        }
        .onHover { hovering = $0 }
    }

    /// Sent while it worked and not read yet: the bent arrow, which starts a sub-chat with it, and a ×, which takes it back
    /// into the text box. Both are always there.
    /// Read since: a check. Any sent message on hover: edit from here (a new branch) and restore files, as icons.
    @ViewBuilder var actions: some View {
        if let s = session, item.meta["inherited"] != "1" {
            HStack(spacing: 2) {
                if let note { Text(note).font(.caption).foregroundStyle(.secondary).padding(.trailing, 4) }
                if queued {
                    if s.canSpinOff {
                        bubbleIcon("arrow.turn.down.right", "Not read yet: start a sub-chat with it now, beside this one") { pull(s) { await $0.takeAside(s, item) } }
                    }
                    // Into the text box, pictures too.
                    bubbleIcon("xmark", "Not read yet: take it back into the text box") { pull(s) { await $0.takeBack(s, item) } }
                } else {
                    aside(s)
                    if hovering, !s.state.busy {
                        bubbleIcon("pencil", "Edit from here: a new branch of the conversation from just before this message, with it in the text box. This one stays as it is.") {
                            AppModel.shared.sessions.editFrom(s, item)
                        }
                        if s.provider == .claude, let u = item.meta["msg"], s.engineId != nil, AppModel.shared.accounts.account(s.accountId)?.host == nil {
                            bubbleIcon("clock.arrow.circlepath", "Restore files to before this: undo the agent's file changes made after it") {
                                Task { await restoreFiles(s, u) }
                            }
                        }
                    }
                    if item.meta["read"] == "1" {
                        Image(systemName: "checkmark").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.tertiary)
                            .frame(width: 20, height: 18).help("Read by the agent while it worked")
                    }
                }
            }
            .disabled(working)
            .frame(minHeight: 18)
        }
    }

    /// The bent arrow, a sub-chat as everywhere: the work on this message goes on in one (there to see as long as it works),
    /// or a new one begins at an earlier message.
    @ViewBuilder private func aside(_ s: AgentSession) -> some View {
        let store = AppModel.shared.sessions
        if atWork || hovering && s.state.busy && store.atWork(s, on: item) {
            if store.canMoveWork(s) {
                bubbleIcon("arrow.turn.down.right", "Move this work into a sub-chat: it goes on there without a break, and this chat is free for something else") { store.moveWorkAside(s) }
            }
        } else if hovering, s.canSpinOff {
            bubbleIcon("arrow.turn.down.right", "Fork into a sub-chat from here: this message and its answer, without what came after. This chat stays as it is.") { store.forkAfter(s, item) }
        }
    }

    func bubbleIcon(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .medium)).frame(width: 22, height: 18).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary).help(help)
    }

    /// Out of the agent's queue, one way or the other; it says so when the agent was faster.
    func pull(_ s: AgentSession, _ way: @escaping @MainActor (SessionStore) async -> Bool) {
        working = true
        Task {
            let ok = await way(AppModel.shared.sessions)
            working = false
            if !ok { note = "Already read" }
        }
    }

    @MainActor func restoreFiles(_ s: AgentSession, _ u: String) async {
        // Its CLI may have been ended for lack of work; it can still undo what it did once it runs again.
        working = true
        defer { working = false }
        let e: ClaudeEngine
        do {
            guard let got = try await AppModel.shared.sessions.claude(s) else { return }
            e = got
        } catch { note = "Couldn't restore: " + error.localizedDescription.clipped(100); return }
        let preview = await e.rewindFiles(to: u, dryRun: true)
        if let err = preview.s("error") ?? (preview["canRewind"] as? Bool == false ? "Nothing to restore for this message." : nil) {
            note = err.clipped(120); return
        }
        let files = (preview.a("filesChanged") as? [String]) ?? []
        let a = NSAlert()
        a.messageText = "Restore files to before this message?"
        a.informativeText = files.isEmpty ? "The agent's file changes after this message are undone. The conversation stays as it is."
            : "\(files.count) file\(files.count == 1 ? "" : "s") go back: " + files.prefix(6).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ") + (files.count > 6 ? ", …" : "")
        a.addButton(withTitle: "Restore")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let r = await e.rewindFiles(to: u, dryRun: false)
        note = r.s("error").map { "Couldn't restore: " + $0.clipped(100) } ?? "Files restored"
        s.append(.note("Files restored to before “\(SessionStore.titleFrom(item.text))”"))
    }
}

/// An answer that was written anew after the goal's check (Goals.oneAnswer): one gray line, a click shows it.
struct EarlierAnswer: View {
    let item: TItem
    let session: AgentSession
    @State private var open = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.snappy(duration: 0.2)) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Text("Earlier answer").font(.system(size: 12))
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0))
                }
                .foregroundStyle(Theme.text3).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open { AssistantBlock(item: item, session: session).opacity(0.7) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct AssistantBlock: View {
    let item: TItem
    let session: AgentSession
    /// The chat is working (only passed to the newest reply) and this is the newest reply: its suggestions show
    /// once the turn is done.
    var busy = false
    var newest = false
    var body: some View {
        // A fan-out run ends its reply with a <run-summary> block for the compare screen: shown as a small card.
        let (summary, rest) = RunSummary.split(item.text)
        // Next steps the agent offers (<suggest>…</suggest>) become buttons under the newest answer.
        let (text, steps, sites) = NextSteps.split(rest, live: item.live)
        // Files the agent made (<artifact path=…/>) show as cards where it put them, instead of opening elsewhere.
        let pieces = Artifacts.pieces(text)
        let texts = pieces.map { p -> String in if case .text(_, let t) = p { return t }; return "" }
        let done = !item.live && !busy && item.meta["inherited"] != "1" && newest
        // A choice it needs from you (Ways.swift): its ways are pills, in the newest answer, once it is done.
        let choice = done ? texts.indices.reversed().lazy.compactMap { i in Ways.split(texts[i]).map { (i, $0) } }.first : nil
        VStack(alignment: .leading, spacing: 8) {
            ForEach(pieces) { piece in
                switch piece {
                case .text(let i, let t):
                    if item.live { MarkdownText(text: t.isEmpty ? "…" : t, live: true) }
                    else if let choice, choice.0 == i {
                        ReadableMarkdown(text: choice.1.before, itemId: item.id, before: Array(texts.prefix(i)))
                        WayRows(ways: choice.1.ways) { NextSteps.send(session, $0) }
                        if !choice.1.after.isEmpty { ReadableMarkdown(text: choice.1.after, itemId: item.id, before: Array(texts.prefix(i)) + [choice.1.before, choice.1.list]) }
                    }
                    else { ReadableMarkdown(text: t, itemId: item.id, before: Array(texts.prefix(i))) }
                case .file(_, let ref): ArtifactCard(ref: ref, place: FilePlace(chat: session.id, item: item.id, file: ref.id))
                }
            }
            // Remote desktop links in a finished reply open right here, live (unless a desktop tag already shows them).
            if !item.live {
                let shown = Set(pieces.compactMap { p -> String? in if case .file(_, let r) = p, r.widget == .desktop { return r.options["url"] }; return nil })
                ForEach(RemoteDesktop.links(in: text).filter { !shown.contains($0) }, id: \.self) { link in
                    ArtifactCard(ref: ArtifactRef(path: "", title: nil, widget: .desktop, paths: [], options: ["url": link], source: link),
                                 place: FilePlace(chat: session.id, item: item.id, file: link))
                }
            }
            if let summary, !summary.title.isEmpty { RunSummaryCard(summary: summary) }
            if done {
                let yes = steps.isEmpty && choice == nil && NextSteps.asksToGoOn(text)
                if !steps.isEmpty || yes { SuggestionList(steps: steps, sites: sites, abouts: NextSteps.abouts(rest), yes: yes, filled: choice == nil, session: session) }
            }
        }
        .opacity(item.meta["inherited"] == "1" ? 0.55 : 1)
    }
}

struct RunSummaryCard: View {
    let summary: RunSummary
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(summary.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text1)
            if !summary.description.isEmpty { Text(summary.description).font(.system(size: 12)).foregroundStyle(Theme.text2) }
            ForEach(Array(summary.points.enumerated()), id: \.offset) { _, p in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Circle().fill(Theme.text3).frame(width: 3.5, height: 3.5).offset(y: -3)
                    Text(p).font(.system(size: 12)).foregroundStyle(Theme.text1).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.soft))
        .help("This run's summary, shown on its compare card")
    }
}

struct ThinkingRow: View {
    let item: TItem
    @State private var open = false
    var body: some View {
        // While it thinks, the working line at the bottom says so (with its brain): a second "Thinking" row was a
        // double. The row shows once the thought is done, as "Thought", and how long it takes to read when that is a minute or more.
        let words = item.text.split(whereSeparator: \.isWhitespace).count
        if item.answersYou, !item.live {
            // What it said to you while it worked: words like any other.
            MarkdownText(text: item.text)
        } else if words > 0, !item.live {
            VStack(alignment: .leading, spacing: 6) {
                Button { withAnimation(.snappy) { open.toggle() } } label: {
                    HStack(spacing: 6) {
                        if item.live { PulsingSymbol(symbol: "brain.fill", tint: .secondary, size: 12).frame(width: 16, height: 14) }
                        else { Image(systemName: "brain").font(.system(size: 12)) }
                        Text(item.live ? "Thinking" : "Thought").font(.callout).shimmer(item.live)
                        if words >= 150 {
                            Text("· \(words / 150) min read")
                                .font(.caption).foregroundStyle(Theme.text3)
                        }
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0))
                            .opacity(item.text.isEmpty ? 0 : 1)
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if open {
                    // A quiet column with a rule on its left, like Claude Code's thinking block.
                    Text(item.text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        .padding(.leading, 12)
                        .overlay(alignment: .leading) { Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 2) }
                        .padding(.leading, 6)
                }
            }
        }
    }
}

enum ToolStyle {
    /// The driver works in browsers and in apps of the Mac: which it was, only the call says.
    static func symbol(_ t: TItem) -> String {
        t.toolName?.contains("driver") == true && t.toolInput.flatMap(JSONText.decode)?.s("browser") == "desktop" ? "desktopcomputer" : symbol(t.toolName)
    }
    static func symbol(_ name: String?) -> String {
        let n = (name ?? "").lowercased()
        if n == "task" || n == "agent" || n == "workflow" { return "person.2" }
        if isPlumbing(name) { return "magnifyingglass" }
        if let place = words(name, nil)?.place {
            switch place {
            case "Safari": return "safari"
            case "Chrome", "Browser", "Browser Harness": return "globe"
            case "This Mac": return "desktopcomputer"
            case "Terminal": return "terminal"
            case CloudComputer.name: return "cloud"
            case "Gmail": return "envelope"
            case "Calendar": return "calendar"
            case AppInfo.name: return "bubble.left.and.bubble.right"
            default: return "puzzlepiece.extension"
            }
        }
        if own(name, nil) != nil {
            if n == "skill" { return "sparkles" }
            if n.contains("todo") || n.contains("plan") || n.hasPrefix("task") && n != "taskstop" { return "checklist" }
            if n.contains("message") || n.contains("question") { return "bubble.left" }
            if n.contains("cron") || n.contains("wakeup") { return "clock" }
            if n.contains("notification") { return "bell" }
            if n.contains("stop") || n.contains("kill") { return "stop.circle" }
            if n.contains("image") { return "photo" }
            if n == "monitor" { return "eye" }
            return "wrench.and.screwdriver"
        }
        if n.hasPrefix("bash") || n == "shell" || n.contains("command") || n == "exec" { return "terminal" }
        if n == "read" || n.contains("view") { return "doc.text" }
        if n == "edit" || n == "write" || n.contains("edit") || n.contains("patch") { return "pencil" }
        if n.hasPrefix("web") || n == "fetch" { return "globe" }
        if n == "grep" || n == "glob" || n.contains("search") { return "magnifyingglass" }
        return "wrench.and.screwdriver"
    }

    /// A tool by a name for people: "Safari: run a script on the page", "Command", "Web search".
    static func title(_ item: TItem) -> String {
        let n = item.toolName ?? "Tool"
        if kind(item) == .agent { return AgentRun.what(item) }
        if let (place, deed) = words(n, item.toolInput.flatMap(JSONText.decode)) { return place + ": " + deed.ask }
        if let d = own(n, nil) { return d.ask.prefix(1).uppercased() + d.ask.dropFirst() }
        switch n {
        case "Bash", "Shell": return "Command"
        case "Grep", "Glob": return "Search"
        case "WebFetch", "Fetch": return "Web page"
        case "WebSearch": return "Web search"
        case "NotebookEdit": return "Edit"
        case _ where isPlumbing(n): return "Tools"
        default: return n.contains("_") ? n.split(separator: "_").joined(separator: " ").capitalized : n
        }
    }

    static func summary(_ item: TItem) -> String {
        if !item.text.isEmpty { return item.text }
        guard let input = item.toolInput else { return "" }
        if let j = JSONText.decode(input) {
            // An MCP call's words are in its title already.
            if serverTool(item.toolName) != nil, j.s("description") == nil { return "" }
            for k in ["description", "command", "file_path", "path", "pattern", "url", "query", "prompt", "skill", "notebook_path"] {
                if let v = j.s(k), !v.isEmpty { return k.contains("path") ? Paths.tilde(v) : v.replacingOccurrences(of: "\n", with: " ") }
            }
            return ""
        }
        return input.replacingOccurrences(of: "\n", with: " ")
    }
}

struct StatusGlyph: View {
    var status: String?
    var isError: Bool
    var body: some View {
        switch status ?? "" {
        case "running": ProgressView().controlSize(.mini)
        case "failed": Image(systemName: "xmark.circle.fill").font(.caption).foregroundStyle(.red)
        case "stopped": Image(systemName: "stop.circle").font(.caption).foregroundStyle(.secondary)
        case "denied": Image(systemName: "hand.raised.slash").font(.caption).foregroundStyle(.secondary)
        default:
            Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill").font(.caption)
                .foregroundStyle(isError ? Color.orange : Color.green.opacity(0.8))
        }
    }
}

struct PermissionCard: View {
    /// What it is about to do, in plain words; a tool of another program by its name.
    static func asks(_ item: TItem) -> String {
        switch ToolStyle.kind(item) {
        case .command: return "Run this command?"
        case .edit: return "Change this file?"
        case .read: return "Read this file?"
        case .web: return "Go online for this?"
        default: return "Allow \(ToolStyle.title(item))?"
        }
    }

    let item: TItem
    @AppStorage(Prefs.textSize) private var textSize = 15.0
    @ObservedObject var session: AgentSession
    @EnvironmentObject var sessions: SessionStore
    @ObservedObject private var bus = ComposerBus.shared

    var body: some View {
        if item.status == "pending" {
            let plan = item.meta["plan"]
            // With something in the message box its keys are the box's: ⌘Return meant to queue a message allowed the command
            // instead, and Esc said no to it (26 Dec 2026).
            let keys = !bus.typing(beside: session.id)
            AskBlock {
                // The plan first, then what to do with it; a call by its name, then what it would do.
                if let plan { MarkdownText(text: plan).padding(.top, 2) }
                Text(plan != nil ? "Carry out this plan?" : Self.asks(item)).font(.system(size: textSize, weight: .semibold)).foregroundStyle(Theme.text1)
                if let p = item.meta["path"] { Text(Paths.tilde(p)).font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.middle).help(p) }
                if !item.text.isEmpty { Text(item.text).font(.system(size: 13)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true) }
                if let input = item.toolInput, !input.isEmpty { CodeBlock(text: input, maxHeight: 180) }
                VStack(spacing: 0) {
                    AskRow(title: plan != nil ? "Carry it out" : "Allow", strong: true, key: keys ? "⌘↩" : "") { session.engine?.respond(permission: item.id, allow: true, always: false) }
                        .keyboardShortcut(keys ? KeyboardShortcut(.return, modifiers: .command) : nil)
                    if item.meta["canAlways"] == "1" {
                        AskRow(title: "Allow this every time", help: "This one, whenever it comes up in this chat") { session.engine?.respond(permission: item.id, allow: true, always: true) }
                    }
                    AskRow(title: plan != nil ? "Carry it out, and allow everything" : "Allow everything in this chat", help: "This chat never asks again (Bypass in the model picker, ⇧⌘M)") {
                        PermissionModes.set(PermissionModes.list(session.provider)[0], on: session, sessions: sessions)
                        session.engine?.respond(permission: item.id, allow: true, always: false)
                    }
                    AskRow(title: plan != nil ? "Keep planning" : "Don't allow", key: keys ? "esc" : "") { session.engine?.respond(permission: item.id, allow: false, always: false) }
                        .keyboardShortcut(keys ? KeyboardShortcut(.escape, modifiers: []) : nil)
                }
            }
        } else {
            let label: String = {
                switch item.status {
                case _ where item.meta["plan"] != nil: return item.status == "denied" ? "Kept planning" : "Plan approved"
                case "allowed": return item.meta["auto"] == "1" ? "Allowed \(ToolStyle.title(item)) by itself: Bypass is on" : "Allowed \(ToolStyle.title(item))"
                case "always": return "Allowed \(ToolStyle.title(item)), every time in this chat"
                case "denied": return "Denied \(ToolStyle.title(item))"
                default: return "\(ToolStyle.title(item)) request closed"
                }
            }()
            NoteRow(text: label, symbol: item.status == "denied" ? "hand.raised.slash" : "hand.thumbsup")
        }
    }
}

/// What the app has to say between the replies: a plain faint line. Its mark only where it says something of its own (a
/// goal reached, a call that was allowed).
struct NoteRow: View {
    var text: String
    var symbol: String
    /// What it says about the goal takes one line; the whole of it shows under the pointer.
    var oneLine = false
    /// The goal is reached: its sign and its first words are green.
    var done = false

    /// The words up to the colon in green, the goal itself in the line's gray.
    static func words(_ text: String, done: Bool) -> AttributedString {
        let line = text.replacingOccurrences(of: "\n", with: " ")
        guard done, let colon = line.firstIndex(of: ":") else { return AttributedString(line) }
        var lead = AttributedString(String(line[..<colon]))
        lead.foregroundColor = Theme.doneInk
        return lead + AttributedString(String(line[colon...]))
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if symbol != "info.circle" { Image(systemName: done ? "checkmark.circle.fill" : symbol).font(.system(size: 11)).foregroundStyle(done ? Theme.done : Theme.text3) }
            if oneLine {
                Text(Self.words(text, done: done)).font(.system(size: 12)).lineLimit(1).truncationMode(.tail).help(text)
            } else {
                Text(text).font(.system(size: 12)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(Theme.text3)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ErrorRow: View {
    var text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "exclamationmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.failed).accessibilityLabel("Error")
            Text(text).font(.system(size: 13)).foregroundStyle(Theme.text1).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

/// Limit warnings and routing advice for this session's account.
struct BannerArea: View {
    @ObservedObject var session: AgentSession
    @EnvironmentObject var usage: UsageMonitor
    @EnvironmentObject var sessions: SessionStore
    @EnvironmentObject var accounts: AccountStore

    var body: some View {
        let _ = usage.snapshots.count
        // With automatic switching the app moves the session itself between turns: no advice to show.
        let auto = UserDefaults.standard.bool(forKey: Prefs.autoRoute) && session.autoAccount
        let advice = session.accountId.isEmpty || auto ? nil : Router.advice(for: session.accountId, provider: session.provider)
        if sessions.limitRest(session) != nil {
            LimitNotice(session: session)
        } else if session.queued == nil, let place = CloudHandoff.shared.place(session), place != .mac, ![.next, .here].contains(place) || session.banner == nil {
            // Where it runs stands under the text box (CloudPlace.swift).
            if let said = CloudPlace.news(place, session.banner) { CloudNews(place: place, said: said, mark: CloudMarks.news(session, place)) }
        } else if let text = session.banner ?? advice?.text {
            HStack(spacing: 10) {
                Image(systemName: "gauge.with.dots.needle.67percent").foregroundStyle(.orange)
                Text(text).font(.callout)
                Spacer()
                if let alt = advice?.switchTo, !session.state.busy {
                    Button("Continue on \(alt.account.label)") {
                        Task { await sessions.handoff(session, to: alt.account.id, reason: "switched by you", resend: nil) }
                    }
                    .buttonStyle(InkButtonStyle(height: 28))
                }
                if session.queued != nil {
                    Button("Cancel") { session.queued = nil; session.banner = nil }.controlSize(.small)
                } else if session.banner != nil {
                    Button { session.banner = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.08)))
            .padding(.horizontal, 20).padding(.bottom, 6)
            .frame(maxWidth: 880)
        }
    }
}


extension View {
    /// Opens at the bottom; while following the end, size changes keep the bottom where it is (a narrower column, rows
    /// measured, text streaming in), so the end stays in view instead of the top's distance staying the same. Not while
    /// you read further up: a plain bottom anchor pulled the page back down whenever the text grew.
    /// The first one too: built with a newer SDK, SwiftUI goes by it at every change of size until you scroll.
    @ViewBuilder func bottomAnchors(following: Bool) -> some View {
        if #available(macOS 15.0, *) {
            self.defaultScrollAnchor(following ? .bottom : nil, for: .initialOffset)
                .defaultScrollAnchor(following ? .bottom : nil, for: .sizeChanges)
        } else { self }
    }
}


/// A session remembers a row and its position, independent of how many earlier rows are in memory.
/// Explicit jumps (Search, a link to a message or the compact toggle) use top and reading once.
@MainActor
enum ScrollMemory {
    struct Place {
        var row: String
        var offset: CGFloat
        var line: Line?
    }
    struct Line {
        var character: Int
        var prefix: String
        var at: CGFloat
    }
    static var top: [UUID: String] = [:]
    static var reading: Set<UUID> = []
    /// While a chat is put back in place (opened, or its width changed), the rows passing the reading line are not
    /// where you are: they don't move the saved place.
    private static var settlingUntil: [UUID: Double] = [:]
    static func settle(_ id: UUID, for seconds: Double = 0.8) { settlingUntil[id] = ProcessInfo.processInfo.systemUptime + seconds }
    static func isSettling(_ id: UUID) -> Bool { (settlingUntil[id] ?? 0) > ProcessInfo.processInfo.systemUptime }
}

struct RowSpan: Equatable { var id: String; var minY: CGFloat; var maxY: CGFloat }

struct RowSpanKey: PreferenceKey {
    static let defaultValue: [RowSpan] = []
    static func reduce(value: inout [RowSpan], nextValue: () -> [RowSpan]) { value += nextValue() }
}


/// Compact chat on or off (⌥⌘K, the header's list icon). Before it flips, the open chat's place is noted: at its end,
/// it opens at the end again; reading further up, at the message you were on, or turning compact on, the folded turn
/// that message is now in (the newest turn never folds). The transcript is then built fresh (SessionView's id).
@MainActor
enum CompactChat {
    static let key = "compactChat"

    static func toggle() {
        let d = UserDefaults.standard
        let on = !d.bool(forKey: key)
        if case .session(let id)? = AppModel.shared.selection, let follow = ScrollFollow.current {
            if follow.follow || ScrollMemory.top[id] == nil {
                ScrollMemory.reading.remove(id)
            } else if let row = ScrollMemory.top[id] {
                // Out of compact chat, a folded turn is your message and what came after it again.
                var target = !on && row.hasPrefix("fold-") ? String(row.dropFirst(5)) : row
                if on, let s = AppModel.shared.sessions.session(id) {
                    let rows = TranscriptRow.rows(s.items.filter { $0.parent == nil })
                    if let t = CompactEntry.turn(containing: row, in: rows),
                       CompactEntry.entries(rows, open: []).contains(where: { $0.id == "fold-" + t }) { target = "fold-" + t }
                }
                ScrollMemory.top[id] = target
                ScrollMemory.reading.insert(id)
            }
        }
        d.set(on, forKey: key)
    }
}
