import Foundation
import os

/// Search inside chats (⌘K): every message you sent and every reply, folded for case and accents ("καλημερα" finds
/// "Καλημέρα") into one UTF-8 buffer per chat, built and searched on a background queue. The main thread only hands
/// over each changed chat's items (an array copy that shares its storage) and gets the hits back.
///
/// Built when Search opens and let go of a while after it closes: held all the time it was a second copy of every
/// chat's words. A chat whose rows are not in memory is read from its words file (ChatFiles.writeWords), which leaves
/// out the tool output that makes up most of a chat; while Search is open a chat is read again only when it changed.
@MainActor
final class ChatSearch: ObservableObject {
    static let shared = ChatSearch()

    /// Bumped each time the index changes, so an open Search runs its query again.
    @Published private(set) var version = 0
    /// False until the first build is done (Search says "Searching chats…" meanwhile).
    @Published private(set) var ready = false

    private var signatures: [UUID: Int] = [:]
    private let core = Core()
    private var pending = 0

    /// One chat's hit: the message (its transcript row id), how many messages match, and a snippet around the match.
    struct Hit: Equatable, Sendable {
        let sessionId: UUID
        let itemId: String
        let fromUser: Bool
        let count: Int
        let snippet: String
        let highlight: Range<Int>       // in Characters of `snippet`
    }

    /// What a chat is read from: its rows, or its words on disk.
    enum Source: Sendable { case rows([TItem], older: Bool), disk }

    /// Lets the index go; the next `refresh` builds it again.
    func forget() {
        signatures = [:]
        ready = false
        core.queue.async { [core] in core.chats = [:] }
    }

    private var closing: DispatchWorkItem?
    /// Search opened: builds the index, or keeps the one from a moment ago up to date.
    func open(_ sessions: [AgentSession]) {
        closing?.cancel()
        closing = nil
        refresh(sessions)
    }
    /// Search closed: the index goes in a minute, so closing and opening again costs nothing.
    func close() {
        closing?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.forget() } }
        closing = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: w)
    }

    /// Reads the chats that changed since the last call; the work happens off the main thread.
    func refresh(_ sessions: [AgentSession]) {
        var changed: [(UUID, Source)] = []
        var keep = Set<UUID>()
        // Side chats too, by what was said in them (not what they took over from their chat: ChatText.searched).
        for s in sessions where !s.isDraft {
            keep.insert(s.id)
            let sig = s.revision &* 1_000_003 &+ s.rowCount
            if signatures[s.id] != sig {
                signatures[s.id] = sig
                changed.append((s.id, s.rowsLoaded ? .rows(s.items, older: s.past.count > 0) : .disk))
            }
        }
        let gone = signatures.keys.filter { !keep.contains($0) }
        for id in gone { signatures[id] = nil }
        guard !changed.isEmpty || !gone.isEmpty || !ready else { return }
        pending += 1
        core.queue.async { [core] in
            for (id, from) in changed {
                autoreleasepool {
                    switch from {
                    case .rows(let items, let older):
                        let mine = ChatFiles.words(items), ids = older ? Set(mine.map(\.i)) : []
                        core.chats[id] = ChatText(words: (older ? SessionStore.files.loadOlderWords(id).filter { !ids.contains($0.i) } : []) + mine)
                    case .disk: core.chats[id] = ChatText(words: SessionStore.files.loadWords(id))
                    }
                }
            }
            for id in gone { core.chats[id] = nil }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pending -= 1
                    if self.pending == 0 { self.ready = true }
                    self.version &+= 1
                }
            }
        }
    }

    /// The chats that contain `query` (2 characters or more), one hit each with its newest matching message.
    func search(_ query: String) async -> [Hit] {
        let q = query.trimmed
        guard q.count >= 2 else { return [] }
        let gen = core.newGeneration()
        return await withCheckedContinuation { cont in
            core.queue.async { [core] in cont.resume(returning: core.search(q, generation: gen) ?? []) }
        }
    }

    /// One look for an agent (list_sessions): the index is built when it isn't there, and goes a while later unless Search is open.
    /// It doesn't end what an open Search is looking for.
    func once(_ query: String, in sessions: [AgentSession]) async -> [Hit] {
        let q = query.trimmed
        guard q.count >= 2 else { return [] }
        let keep = Set(sessions.map(\.id))
        return await reading { [core] _ in (core.search(q, generation: nil) ?? []).filter { keep.contains($0.sessionId) } }
    }

    /// The index as it is now, read once in the background: built when it isn't there, and let go of a minute later unless Search is open.
    func reading<T: Sendable>(_ look: @escaping @Sendable ([UUID: ChatText]) -> T) async -> T {
        if closing != nil || signatures.isEmpty { open(AppModel.shared.sessions.sessions); close() } else { refresh(AppModel.shared.sessions.sessions) }
        return await withCheckedContinuation { cont in
            core.queue.async { [core] in cont.resume(returning: look(core.chats)) }
        }
    }

    // MARK: for the self-tests (they may wait; the app never does)

    func waitForIndex() { core.queue.sync {} }
    func searchNow(_ query: String) -> [Hit] {
        let q = query.trimmed
        guard q.count >= 2 else { return [] }
        let gen = core.newGeneration()
        return core.queue.sync { core.search(q, generation: gen) ?? [] }
    }
    var indexedChats: Int { core.queue.sync { core.chats.count } }

    // MARK: the background half

    final class Core: @unchecked Sendable {
        let queue = DispatchQueue(label: "co.humanlike.coworker-code.chat-search", qos: .userInitiated)
        var chats: [UUID: ChatText] = [:]          // only touched on `queue`
        private let latest = OSAllocatedUnfairLock(initialState: 0)

        func newGeneration() -> Int { latest.withLock { $0 += 1; return $0 } }
        private func stale(_ g: Int) -> Bool { latest.withLock { $0 } != g }

        /// nil when a newer query came in meanwhile (its answer would be thrown away).
        func search(_ q: String, generation: Int?) -> [Hit]? {
            let needle = Array(ChatText.fold(q).utf8)
            guard !needle.isEmpty else { return [] }
            var out: [Hit] = []
            for (id, chat) in chats {
                if let generation, stale(generation) { return nil }
                guard let (entry, count) = chat.find(needle) else { continue }
                let (snippet, range) = ChatSearch.snippet(chat.texts[entry], query: q)
                out.append(Hit(sessionId: id, itemId: chat.ids[entry], fromUser: chat.fromUser[entry], count: count,
                               snippet: snippet, highlight: range))
            }
            return out
        }
    }

    // MARK: snippets

    /// A short line around the first place `query` is in `text`: about 40 characters before it (from a word start),
    /// the match, and what follows, on one line. The match's place in the snippet is given in Characters.
    nonisolated static func snippet(_ text: String, query: String, before: Int = 40, length: Int = 150) -> (String, Range<Int>) {
        guard let r = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return (oneLine(String(text.prefix(length))), 0..<0)
        }
        var start = text.index(r.lowerBound, offsetBy: -before, limitedBy: text.startIndex) ?? text.startIndex
        if start > text.startIndex {
            // From the next word, so the snippet doesn't open on half a word.
            if let space = text[start..<r.lowerBound].firstIndex(where: { $0 == " " || $0 == "\n" }) { start = text.index(after: space) }
        }
        let head = oneLine(String(text[start..<r.lowerBound]))
        let match = oneLine(String(text[r]))
        let room = max(20, length - head.count - match.count)
        let tailEnd = text.index(r.upperBound, offsetBy: room, limitedBy: text.endIndex) ?? text.endIndex
        let tail = oneLine(String(text[r.upperBound..<tailEnd]))
        let lead = start > text.startIndex ? "…" : ""
        let trail = tailEnd < text.endIndex ? "…" : ""
        let from = lead.count + head.count
        return (lead + head + match + tail + trail, from..<(from + match.count))
    }

    /// Line breaks, tabs and runs of spaces as one space (a leading or trailing space is kept: it joins the parts).
    nonisolated static func oneLine(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        var lastSpace = false
        for c in s {
            if c.isWhitespace || c.isNewline {
                if !lastSpace { out.append(" ") }
                lastSpace = true
            } else {
                out.append(c)
                lastSpace = false
            }
        }
        return out
    }
}

/// One chat's messages and replies, ready to search: the folded text of each in one buffer, separated by a zero byte.
struct ChatText: Sendable {
    var buffer: [UInt8] = []
    var starts: [Int] = []          // where each message begins in `buffer`
    var ids: [String] = []          // its transcript row (the item's id)
    var fromUser: [Bool] = []
    var texts: [String] = []        // the text as written, for the snippet (shares the item's storage)

    /// A message longer than this is searched in its first part only.
    static let maxBytes = 200_000

    /// What Search reads of a chat: your messages and the replies, not what a fork inherited.
    static func searched(_ it: TItem) -> Bool {
        it.parent == nil && (it.kind == .user || it.kind == .assistant) && it.meta["inherited"] != "1"
            && it.text.contains { !$0.isWhitespace }
    }

    init(items: [TItem]) { self.init(words: ChatFiles.words(items)) }

    init(words: [ChatFiles.Word]) {
        for w in words {
            let t = w.t
            starts.append(buffer.count)
            ids.append(w.i)
            fromUser.append(w.u)
            texts.append(t)
            let folded = Self.fold(t.utf8.count > Self.maxBytes ? String(t.prefix(Self.maxBytes)) : t)
            buffer.append(contentsOf: folded.utf8)
            buffer.append(0)
        }
    }

    /// Lowercase without accents, the same for the text and the query.
    static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    /// The newest message that contains `needle`, and how many messages do.
    func find(_ needle: [UInt8]) -> (entry: Int, count: Int)? {
        guard !buffer.isEmpty, needle.count <= buffer.count else { return nil }
        var count = 0
        var last = -1
        buffer.withUnsafeBytes { hay in
            needle.withUnsafeBytes { n in
                guard let base = hay.baseAddress, let nb = n.baseAddress else { return }
                var from = 0
                while from < hay.count {
                    guard let p = memmem(base + from, hay.count - from, nb, n.count) else { break }
                    let entry = Self.entry(of: base.distance(to: p), in: starts)
                    count += 1
                    last = entry
                    // On to the next message: each counts once.
                    from = entry + 1 < starts.count ? starts[entry + 1] : hay.count
                }
            }
        }
        return last >= 0 ? (last, count) : nil
    }

    /// The message an offset in the buffer belongs to.
    static func entry(of offset: Int, in starts: [Int]) -> Int {
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= offset { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }
}
