import SwiftUI
import AppKit
import os

// A chat named in another one. You type @ in a message box and pick it from the list that opens over it; an agent writes it as
// [@Title](chat:ID). Either way it is a link with its project's icon, and one click opens that chat. (27 Dec 2026: an agent
// asked "what's their session?" had no way to answer with something to click.)

@MainActor
enum ChatTags {
    nonisolated static let scheme = "chat"
    /// In a sent row's `meta`: the chats its words name, so that they stay links when those chats get other titles.
    nonisolated static let key = "chats"

    struct Tag: Codable, Equatable { let title: String; let id: UUID }

    // MARK: the link

    nonisolated static func url(_ id: UUID) -> URL { URL(string: scheme + ":" + id.uuidString)! }

    nonisolated static func names(_ url: URL) -> Bool { url.scheme?.lowercased() == scheme }

    /// The chat a link means: by the app's id, or by the CLI's own, which is the one an agent finds on disk.
    static func chat(_ url: URL) -> AgentSession? {
        guard names(url), let id = UUID(uuidString: url.absoluteString.dropFirst(scheme.count + 1).trimmingCharacters(in: CharacterSet(charactersIn: "/ "))) else { return nil }
        let store = AppModel.shared.sessions
        return store.session(id) ?? store.sessions.first { $0.engineId?.lowercased() == id.uuidString.lowercased() }
    }

    /// A title as a tag has it: on one line.
    nonisolated static func name(_ title: String) -> String { title.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    /// The tag as an agent writes it, ready to be copied into an answer.
    nonisolated static func tag(_ title: String, _ id: UUID) -> String {
        let words = String(name(title).flatMap { c -> [Character] in "\\[]`*_<>~|".contains(c) ? ["\\", c] : [c] })
        return "[@" + words + "](" + scheme + ":" + id.uuidString + ")"
    }

    /// A text with its tags as their words, for where nothing can be clicked: a copy, a card, a notification.
    nonisolated static func plain(_ text: String) -> String {
        guard text.contains("](" + scheme + ":") else { return text }
        var out = "", rest = text[...]
        while let r = rest.range(of: #"\[(@(?:\\.|[^\]\\\n])+)\]\(chat:[^)\s]*\)"#, options: .regularExpression) {
            let words = rest[rest.index(after: r.lowerBound)..<(rest.range(of: "](" + scheme + ":", range: r)?.lowerBound ?? r.upperBound)]
            out += rest[..<r.lowerBound] + words.replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression)
            rest = rest[r.upperBound...]
        }
        return out + rest
    }

    /// Shows the chat where it lives: its project and the chats over it unfolded in the sidebar, a side chat beside its chat, one with a
    /// window of its own in that.
    static func open(_ s: AgentSession) {
        let m = AppModel.shared
        if ChatWindows.shared.window(s.id) != nil { ChatWindows.shared.show(s.id); return }
        SubSessionBridge.unfold(s)
        m.openSide(s)
        // Clicked in another chat's own window: the main one can be behind it, in the Dock or closed.
        if let main = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix(Onboarding.mainWindowId) == true }) {
            if main.isMiniaturized { main.deminiaturize(nil) }
            if !main.isKeyWindow { main.makeKeyAndOrderFront(nil) }
        } else { OnboardingState.shared.openWindow?(id: Onboarding.mainWindowId) }
        ComposerBus.shared.putCursor(in: s.id)
    }

    /// The project's icon in front of the name, as ProjectMark has it: its picture, its symbol in its color, else its first letter.
    static func mark(_ s: AgentSession, size: CGFloat) -> NSImage {
        let w = AppModel.shared.workspaces.sidebarProject(of: s)
        let color = w.flatMap { ProjectColor(rawValue: $0.color ?? "") }.map { NSColor($0.color) } ?? .secondaryLabelColor
        if let w, !ProjectIcons.shared.hasCustom(w), let sym = w.symbol,
           let i = NSImage(systemSymbolName: sym, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size * 0.8, weight: .semibold).applying(.init(paletteColors: [color]))) {
            return NSImage(size: NSSize(width: size + 3, height: size), flipped: false) { _ in
                let k = min(1, size / max(i.size.width, i.size.height)), z = NSSize(width: i.size.width * k, height: i.size.height * k)
                i.draw(in: NSRect(x: (size - z.width) / 2, y: (size - z.height) / 2, width: z.width, height: z.height))
                return true
            }
        }
        return LinkMeta.mark(image: w.flatMap { ProjectIcons.shared.icon(for: $0) }, letter: String((w?.name ?? "@").prefix(1)), color: color, size: size)
    }

    static func place(_ s: AgentSession) -> String { AppModel.shared.workspaces.sidebarProject(of: s).map { $0.isAssistant ? "Assistant" : $0.name } ?? Paths.tilde(s.cwd) }

    // MARK: in what you type

    /// The chats picked from the list, the last one last. Kept on disk: a draft or a message that waits is only its words, and after a
    /// restart they named another chat of that title, or none.
    static var picked: [Tag] = saved() {
        didSet { if picked != oldValue { try? JSONEncoder().encode(picked).write(to: file, options: .atomic) } }
    }
    private static var file: URL { Paths.support.appendingPathComponent("chat-tags.json") }
    static func saved() -> [Tag] { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Tag].self, from: $0) } ?? [] }

    static func remember(_ title: String, _ id: UUID) { picked = (picked.filter { $0.title != title } + [Tag(title: title, id: id)]).suffix(200) }

    /// What goes into the box for a chat: its title, with its project when that alone could mean another chat too (one of the same title,
    /// or whose title goes on where this one ends), and with a number when it still could.
    static func label(_ s: AgentSession) -> String {
        let n = name(s.asked), others = AppModel.shared.sessions.sessions.filter { !$0.isDraft && $0.id != s.id }
        guard others.contains(where: { let o = name($0.asked); return o == n || o.hasPrefix(n + " ") }) else { return n }
        let twins = (others.filter { name($0.asked) == n && place($0) == place(s) } + [s]).sorted { $0.created < $1.created }
        let i = twins.firstIndex { $0 === s } ?? 0
        return "\(n) (\(place(s))\(i == 0 ? "" : " \(i + 1)"))"
    }

    /// The chats a text names with "@Title". One that wasn't picked counts only when its title has two words or more: "@home" is no chat.
    /// `picks`: the ones you picked count too; not in what others wrote.
    static func find(_ text: String, known: [Tag] = [], picks: Bool = true) -> [(range: NSRange, id: UUID)] {
        // The letters behind an "@" that begins a word: most texts have none (a mail address), and few titles begin so.
        let ns = text as NSString
        var letters = Set<unichar>(), i = 0
        while i < ns.length - 1 {
            let at = ns.range(of: "@", range: NSRange(location: i, length: ns.length - i))
            guard at.location != NSNotFound, at.location + 1 < ns.length else { break }
            i = at.location + 1
            if opens(ns, at.location) { letters.insert(ns.character(at: i)) }
        }
        guard !letters.isEmpty else { return [] }
        var ids: [String: UUID] = [:], when: [String: Date] = [:]
        for s in AppModel.shared.sessions.sessions where s.asked.utf16.first(where: { $0 != 32 && $0 != 10 }).map(letters.contains) == true && !s.isDraft {
            let n = name(s.asked)
            if n.contains(" "), when[n].map({ $0 < s.updated }) != false { ids[n] = s.id; when[n] = s.updated }
        }
        for t in (picks ? picked : []) + known where t.title.utf16.first.map(letters.contains) == true && AppModel.shared.sessions.session(t.id) != nil { ids[t.title] = t.id }
        return find(text, ids)
    }

    /// The longest title that stands after each "@".
    nonisolated static func find(_ text: String, _ ids: [String: UUID]) -> [(range: NSRange, id: UUID)] {
        let s = text as NSString, titles = ids.keys.filter { !$0.isEmpty }.sorted { ($0 as NSString).length > ($1 as NSString).length }
        var out: [(NSRange, UUID)] = [], i = 0
        while i < s.length {
            let at = s.range(of: "@", range: NSRange(location: i, length: s.length - i))
            guard at.location != NSNotFound else { break }
            i = at.location + 1
            guard opens(s, at.location) else { continue }
            for t in titles {
                let n = (t as NSString).length
                guard i + n <= s.length, s.compare(t, options: .literal, range: NSRange(location: i, length: n)) == .orderedSame,
                      i + n == s.length || !word(s.character(at: i + n)) else { continue }
                out.append((NSRange(location: at.location, length: n + 1), ids[t]!))
                i += n
                break
            }
        }
        return out
    }

    /// An "@" that begins a word, and isn't the middle of a mail address.
    nonisolated private static func opens(_ s: NSString, _ at: Int) -> Bool { at == 0 || !word(s.character(at: at - 1)) && !".-+/@".utf16.contains(s.character(at: at - 1)) }
    nonisolated private static func word(_ c: unichar) -> Bool { c == 95 || Unicode.Scalar(c).map { CharacterSet.alphanumerics.contains($0) } ?? true }

    /// The words behind the "@" the cursor is at, and where that stands.
    nonisolated static func asked(_ text: NSString, caret: Int) -> (at: Int, words: String)? {
        var i = min(caret, text.length) - 1
        while i >= 0, caret - i <= 80 {
            let c = text.character(at: i)
            if c == 10 || c == 13 { return nil }
            if c == 64 {
                guard opens(text, i) else { return nil }
                let words = text.substring(with: NSRange(location: i + 1, length: caret - i - 1))
                return words.first?.isWhitespace == true || words.contains("  ") ? nil : (i, words)
            }
            i -= 1
        }
        return nil
    }

    /// The employees' standing chats (Employees.swift).
    static var staff: [AgentSession] { let jobs = AppModel.shared.jobs; return jobs.jobs.filter { $0.employee != nil }.compactMap(jobs.thread) }

    /// So many of them while nothing is typed yet: the chats are to be seen too.
    static let mostStaff = 4

    /// The chats those words can mean: each one begins a word of the title or of the project's name. Employees first, those of the
    /// project you write in before the others, then titles, then the newest.
    static func matches(_ words: String, besides: UUID?, most: Int = 7) -> [AgentSession] {
        func parts(_ s: String) -> [Substring] { ChatText.fold(s).split { !$0.isLetter && !$0.isNumber } }
        let asked = parts(words)
        // Words that are no letters at all ("@#") mean no chat.
        guard words.isEmpty || !asked.isEmpty else { return [] }
        let staff = Set(staff.map(\.id)), here = AppModel.shared.sessions.session(besides).map(place)
        var places: [String: [Substring]] = [:], out: [(s: AgentSession, rank: Int)] = []
        for s in AppModel.shared.sessions.sessions where !s.isDraft && !s.side && !s.quiet && s.id != besides {
            // "@employee" lists them all.
            let title = parts(s.title) + (staff.contains(s.id) ? ["employee"] : []), p = place(s)
            if places[p] == nil { places[p] = parts(p) }
            func fits(_ all: [Substring]) -> Bool { asked.allSatisfy { w in all.contains { $0.hasPrefix(w) } } }
            guard let r = fits(title) ? 0 : fits(title + places[p]!) ? 1 : nil else { continue }
            out.append((s, staff.contains(s.id) && s.archivedAt == nil ? (p == here ? -2 : -1) : r + (s.archivedAt == nil ? 0 : 2)))
        }
        let all = out.sorted { $0.rank != $1.rank ? $0.rank < $1.rank : $0.s.updated > $1.s.updated }, first = all.prefix { $0.rank < 0 }
        return (first.prefix(words.isEmpty ? mostStaff : most) + all.dropFirst(first.count)).prefix(most).map(\.s)
    }

    /// The chats that a description behind the "@" fits, with a line of each. One word that many chats have describes none of them.
    static func described(_ words: String, besides: UUID?, stale: @escaping @Sendable () -> Bool) async -> [(s: AgentSession, line: String)] {
        let store = AppModel.shared.sessions, all = store.sessions.filter { !$0.isDraft && !$0.side && !$0.quiet && $0.id != besides }
        let fits = await ChatSearch.shared.described(words, in: all, stale: stale)
        guard Described.words(words).count > 1 || fits.count <= 7 else { return [] }
        return fits.prefix(7).compactMap { f in store.session(f.sessionId).map { ($0, f.snippet) } }
    }

    // MARK: in a sent message

    /// Kept with the row: the chats it names.
    static func keep(_ it: inout TItem) {
        var seen = Set<UUID>()
        let s = it.text as NSString
        let tags = find(it.text).filter { seen.insert($0.id).inserted }.map { Tag(title: s.substring(with: $0.range).dropFirst().description, id: $0.id) }
        guard !tags.isEmpty, let d = try? JSONEncoder().encode(tags) else { return }
        it.meta[key] = String(decoding: d, as: UTF8.self)
    }

    static func kept(_ it: TItem) -> [Tag] { it.meta[key].flatMap { try? JSONDecoder().decode([Tag].self, from: Data($0.utf8)) } ?? [] }

    /// A message as its agent reads it: each chat it names as a tag with its id, in its own place (a command gets it too, and Claude Code
    /// doesn't take "@docs" for a file or an agent of its own), and what to know about them, to stand behind it. Strangers' words name no
    /// chat of yours.
    static func outgoing(_ text: String, known: [Tag] = [], in s: AgentSession) -> (text: String, note: String?) {
        let found = s.config.outside == nil ? find(text, known: known).filter { $0.id != s.id } : []
        guard !found.isEmpty else { return (text, nil) }
        let ns = text as NSString
        var out = "", from = 0, seen = Set<UUID>(), named: [AgentSession] = []
        for (r, id) in found {
            out += ns.substring(with: NSRange(location: from, length: r.location - from)) + tag(String(ns.substring(with: r).dropFirst()), id)
            from = NSMaxRange(r)
            if seen.insert(id).inserted, let c = AppModel.shared.sessions.session(id) { named.append(c) }
        }
        out += ns.substring(from: from)
        let jobs = AppModel.shared.jobs, hired = named.contains { jobs.employee($0) != nil }
        let lines = named.prefix(8).map { c in
            "- \(tag(c.asked, c.id)) in \(place(c))" + (jobs.employee(c).map { ", an employee. " + $0.summary } ?? "") + (said(c).map { ". All that was said there: " + $0 } ?? "")
        }
        return (out, "(From \(AppInfo.name), not from the user: the links with @ above are chats of theirs in this app, which they picked by name. get_session with the id "
            + "says what one is doing and what it said last; send_message only when they ask for it"
            + (hired ? ", and for an employee when the message asks something of them: pass it on to their chat, and say so" : "") + ".)\n" + lines.joined(separator: "\n"))
    }

    /// The files with all that was said in a chat, without its tools' output: a long one's beginning is in one of its own.
    static func said(_ s: AgentSession) -> String? {
        let all = [SessionStore.files.olderWords(s.id), SessionStore.files.words(s.id)].map(\.path).filter(FileManager.default.fileExists)
        return all.isEmpty ? nil : all.joined(separator: " and then ")
    }
}

// MARK: - the list over the box

/// One message box's list of chats. It takes no keyboard focus: you type on, and the arrows, Return, Tab and Esc are the box's own keys,
/// which it hands over while the list is open.
@MainActor
final class ChatPick: ObservableObject {
    @Published private(set) var rows: [AgentSession] = []
    /// Why a chat is there that isn't called so: what was said in it.
    @Published private(set) var lines: [UUID: String] = [:]
    /// The row Return takes; -1: none. What a description found is only offered, so Return sends what you wrote and the agent looks itself.
    @Published var index = 0
    private(set) var at = 0
    private let turn = OSAllocatedUnfairLock(initialState: 0)
    private var search: Task<Void, Never>?
    private var panel: NSPanel?
    /// Esc on this "@": it stays the words you typed.
    private var left: Int?
    /// Where chats were picked in this message, and their names: what is typed behind one is no more of its name.
    private var done: [Int: String] = [:]
    private var clicks: Any?
    /// Where the pointer rested when the list opened: only one that moves chooses a row.
    private var rested = NSPoint.zero
    private weak var view: NSTextView?
    private var last = ""

    var open: Bool { panel != nil }
    /// The arrows, Return, Tab and Esc are the list's. Not while a letter is still being put together (an accent, Japanese): they are part of it.
    var takesKeys: Bool { open && view?.hasMarkedText() != true }
    var takesReturn: Bool { takesKeys && rows.indices.contains(index) }

    /// After a change of the text. `typed`: by a letter more or less; a draft that comes back or a paste opens nothing.
    func look(in tray: ImageTray, chat: UUID?, typed: Bool) {
        guard open || typed, let v = BoxCursor.box(tray), v.window?.firstResponder === v, v.selectedRange().length == 0, !v.hasMarkedText(),
              let a = ChatTags.asked(v.string as NSString, caret: v.selectedRange().location) else { left = nil; return close() }
        if left == a.at { return close() }
        left = nil
        if let d = done[a.at], a.words.hasPrefix(d), a.words.count > d.count { return close() }
        let found = ChatTags.matches(a.words, besides: chat), more = found.count < Self.most && Described.can(a.words)
        guard !found.isEmpty || more else { return close() }
        let same = a.words == last && a.at == at
        if same, open { return }
        // Names that no longer fit go at once; what a description found stays until the next answer, a moment later.
        if found.isEmpty, lines.isEmpty { close() }
        (at, view, last) = (a.at, v, a.words)
        if !found.isEmpty {
            if !same { index = 0 }
            (rows, lines) = (found, [:])
            index = min(index, found.count - 1)
            show(v)
        } else { index = -1 }
        guard more else { return }
        search?.cancel()
        let mine = turn.withLock { $0 += 1; return $0 }, turn = turn
        search = Task { [weak self] in
            // Not for every letter of somebody who types on.
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            let fits = await ChatTags.described(a.words, besides: chat) { turn.withLock { $0 } != mine }
            guard let self, turn.withLock({ $0 }) == mine, self.left != a.at, v.window?.firstResponder === v, !v.hasMarkedText(),
                  let now = ChatTags.asked(v.string as NSString, caret: v.selectedRange().location), now.at == a.at, now.words == a.words else { return }
            let new = fits.filter { f in !found.contains { $0 === f.s } }.prefix(Self.most - found.count)
            guard !found.isEmpty || !new.isEmpty else { return self.close() }
            (self.rows, self.lines) = (found + new.map(\.s), Dictionary(new.map { ($0.s.id, $0.line) }) { a, _ in a })
            self.show(v)
        }
    }
    static let most = 7

    /// The box is empty: another message begins.
    func fresh() { done = [:]; left = nil; close() }

    /// The pointer is over a row.
    func point(_ i: Int) { if NSEvent.mouseLocation != rested { index = i } }

    /// The cursor went somewhere else, with the list open: in the box, or into a text of the page, of which SwiftUI says nothing.
    func moved() {
        guard open else { return }
        guard let view, view.window?.firstResponder === view else { return close() }
        guard let a = ChatTags.asked(view.string as NSString, caret: view.selectedRange().location), a.at == at else { return close() }
    }

    func step(_ n: Int) { index = index < 0 ? (n > 0 ? 0 : rows.count - 1) : (index + n + rows.count) % max(1, rows.count) }

    /// The chat's name in the place of what was typed, as your own typing: ⌘Z takes it back.
    func take(_ i: Int? = nil) {
        guard let v = view, rows.indices.contains(i ?? max(0, index)) else { return close() }
        let s = rows[i ?? max(0, index)], name = ChatTags.label(s), end = v.selectedRange().location
        ChatTags.remember(name, s.id)
        done[at] = name
        close()
        guard end >= at, end <= (v.string as NSString).length else { return }
        v.insertText("@" + name + " ", replacementRange: NSRange(location: at, length: end - at))
    }

    /// Esc: these stay the words you typed.
    func leave() { left = at; close() }

    func close() {
        search?.cancel(); search = nil
        turn.withLock { $0 += 1 }
        last = ""
        guard let p = panel else { return }
        panel = nil; rows = []; lines = [:]
        clicks.map(NSEvent.removeMonitor); clicks = nil
        p.parent?.removeChildWindow(p); p.orderOut(nil)
    }

    private func show(_ v: NSTextView) {
        guard let w = v.window else { return close() }
        let p: NSPanel
        if let had = panel { p = had } else {
            p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            (p.isOpaque, p.backgroundColor, p.hasShadow, p.becomesKeyOnlyIfNeeded) = (false, .clear, false, true)
            p.contentView = ChatPickHost(rootView: ChatPickList(pick: self))
            panel = p
            rested = NSEvent.mouseLocation
            w.addChildWindow(p, ordered: .above)
            // A click anywhere else puts it away, as any menu.
            clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
                MainActor.assumeIsolated { if let self, e.window !== self.panel { DispatchQueue.main.async { self.close() } } }
                return e
            }
        }
        // Over the "@", its icons under the box's own left edge as far as there is room.
        let size = ChatPickList.size(rows.count), r = v.firstRect(forCharacterRange: NSRange(location: at, length: 1), actualRange: nil)
        let room = (w.screen ?? NSScreen.main)?.visibleFrame ?? r
        var o = NSPoint(x: r.minX - ChatPickList.air - 12, y: r.maxY + 18 - ChatPickList.air)
        o.x = max(room.minX, min(o.x, room.maxX - size.width))
        if o.y + size.height > room.maxY { o.y = r.minY - 18 - size.height + ChatPickList.air }
        p.setFrame(NSRect(origin: o, size: size), display: true)
    }
}

/// Its window never has the keyboard, so every click in it is a first one, which SwiftUI's own buttons leave alone at times. The button in
/// a row is for VoiceOver.
final class ChatPickHost: NSHostingView<ChatPickList> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil), y = (isFlipped ? p.y : bounds.height - p.y) - ChatPickList.air - 5
        let i = Int((y / ChatPickList.row).rounded(.down)), pick = rootView.pick
        guard y >= 0, pick.rows.indices.contains(i), p.x > ChatPickList.air, p.x < bounds.width - ChatPickList.air else { return }
        pick.take(i)
    }
}

struct ChatPickList: View {
    @ObservedObject var pick: ChatPick
    static let row: CGFloat = 30, wide: CGFloat = 380, air: CGFloat = 24
    static func size(_ n: Int) -> NSSize { NSSize(width: wide + air * 2, height: CGFloat(n) * row + 10 + air * 2) }

    var body: some View {
        let staff = Set(ChatTags.staff.map(\.id))
        VStack(spacing: 0) {
            ForEach(Array(pick.rows.enumerated()), id: \.element.id) { i, s in
                Button { pick.take(i) } label: {
                    HStack(spacing: 9) {
                        let person = staff.contains(s.id)
                        // The sign employees have in the sidebar (SlimList).
                        Group { if person { Image(systemName: "person.crop.circle").font(.system(size: 14)).foregroundStyle(Theme.text1) } else { Image(nsImage: ChatTags.mark(s, size: 15)) } }.frame(width: 18, height: 18)
                        Text(ChatTags.name(s.asked)).font(.system(size: 13)).foregroundStyle(Theme.text1).lineLimit(1).truncationMode(.tail).layoutPriority(1)
                        if let l = pick.lines[s.id], !l.isEmpty { Text(l).font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.tail) }
                        Spacer(minLength: 10)
                        Text(ChatTags.place(s)).font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1).frame(maxWidth: 120, alignment: .trailing).fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 9).frame(height: Self.row)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(i == pick.index ? Theme.soft : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { if $0 { pick.point(i) } }
                .accessibilityLabel("\(s.asked), \(staff.contains(s.id) ? "employee, " : "")\(ChatTags.place(s))").accessibilityAddTraits(i == pick.index ? .isSelected : [])
            }
        }
        .padding(5).frame(width: Self.wide)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)).shadow(color: .black.opacity(0.18), radius: 8, y: 3))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.ink.opacity(0.12)))
        .padding(Self.air)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}
