import SwiftUI
import AppKit

// What sits on and under an answer: the next steps the agent offers as buttons that send them, the word being read
// aloud, and the footer (Copy, Read aloud, Fork, Ask on the side, and the time it took on the right).

extension AgentPrompts {
    /// Next steps the agent offers become buttons (NextSteps).
    static let suggest = """
    When you end a reply by offering the user next steps you could take for them (a fix, a follow-up task, a check), \
    put each one on a line of its own as <suggest>a short request</suggest>: 2 to 5 words, verb first, nothing else, \
    for example <suggest>Add parser tests</suggest>. When a step uses a tool or site, give its domain so the button \
    shows its icon: <suggest site="gmail.com">Send the email</suggest>, <suggest site="linear.app">File the bug</suggest>. \
    Say in about="…" what will happen, in one plain sentence of at most 12 words: \
    <suggest about="Covers empty files and files without a last line">Add parser tests</suggest>. Put the one you recommend first. \
    At most three, only real steps you would do on a yes, never questions you need answered. Coworker Code shows them \
    as buttons that send the request.
    """
}

enum NextSteps {
    private static let tag = try! NSRegularExpression(pattern: #"<suggest(?:ion)?((?:\s+[a-z]+\s*=\s*"[^"]*")*)\s*>\s*(.+?)\s*</suggest(?:ion)?>"#, options: [.caseInsensitive])
    private static let open = try! NSRegularExpression(pattern: #"<suggest(?:ion)?[^<]*$"#, options: [.caseInsensitive])
    private static let siteAttr = try! NSRegularExpression(pattern: #"(?:site|icon)\s*=\s*"([^"]+)""#, options: [.caseInsensitive])
    private static let aboutAttr = try! NSRegularExpression(pattern: #"\babout\s*=\s*"([^"]+)""#, options: [.caseInsensitive])
    private static let bare = try! NSRegularExpression(pattern: #"^\s*(?:[-*•]\s+|\d+[.)]\s+)?$"#)

    /// The reply with its <suggest> tags taken out, and the steps they hold (each once, at most four). A tag on a line
    /// of its own (or a list item) goes with its line; one inside a sentence leaves its words in the sentence.
    /// `sites`: those the steps name (site="gmail.com"), for this answer's own buttons and no other's: another chat can offer
    /// the same words, and an answer to a stranger may not choose whom that one asks for an icon.
    /// `live`: it is still being written.
    static func split(_ given: String, live: Bool = false) -> (text: String, steps: [String], sites: [String: String]) {
        let text = Goals.hide(given, live: live)        // what it says about the goal (Goals.swift)
        guard text.range(of: "<suggest", options: .caseInsensitive) != nil else { return (text, [], [:]) }
        var steps: [String] = [], sites: [String: String] = [:], out: [String] = []
        var lines = text.components(separatedBy: "\n")
        // A tag still streaming in at the end of a live reply.
        if let last = lines.last {
            let ns = last as NSString
            lines[lines.count - 1] = open.stringByReplacingMatches(in: last, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        }
        for line in lines {
            let ns = line as NSString
            let matches = tag.matches(in: line, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { out.append(line); continue }
            for m in matches {
                let step = ns.substring(with: m.range(at: 2)).trimmed
                if !step.isEmpty, !steps.contains(step), steps.count < 4 { steps.append(step.clipped(200)) }
                let attrs = ns.substring(with: m.range(at: 1)) as NSString
                if let a = siteAttr.firstMatch(in: attrs as String, range: NSRange(location: 0, length: attrs.length)) {
                    sites[step.clipped(200)] = attrs.substring(with: a.range(at: 1))
                }
            }
            let rest = tag.stringByReplacingMatches(in: line, range: NSRange(location: 0, length: ns.length), withTemplate: "")
            if bare.firstMatch(in: rest, range: NSRange(location: 0, length: (rest as NSString).length)) != nil { continue }
            out.append(tag.stringByReplacingMatches(in: line, range: NSRange(location: 0, length: ns.length), withTemplate: "$2"))
        }
        // A heading left with nothing under it ("Next steps:") goes too.
        while let l = out.last, l.trimmed.isEmpty || (l.trimmed.hasSuffix(":") && l.trimmed.count < 40) { out.removeLast() }
        return (out.joined(separator: "\n"), steps, sites)
    }

    /// What each step says will happen (about="…"), by its words.
    static func abouts(_ text: String) -> [String: String] {
        guard text.range(of: "<suggest", options: .caseInsensitive) != nil else { return [:] }
        let ns = text as NSString
        var out: [String: String] = [:]
        for m in tag.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let attrs = ns.substring(with: m.range(at: 1)) as NSString, step = ns.substring(with: m.range(at: 2)).trimmed.clipped(200)
            guard out[step] == nil, let a = aboutAttr.firstMatch(in: attrs as String, range: NSRange(location: 0, length: attrs.length)) else { continue }
            let about = attrs.substring(with: a.range(at: 1)).trimmed
            if !about.isEmpty { out[step] = about.clipped(200) }
        }
        return out
    }

    /// A step or an answer you clicked, as your message.
    @MainActor static func send(_ session: AgentSession, _ text: String) {
        let store = AppModel.shared.sessions
        Task { session.side ? await store.ask(session, text) : await store.send(session, text) }
    }

    /// Its sentences. A dot inside a word ends none: "Shall I pay for example.com?" was read as "com?".
    static func sentences(_ t: String) -> [String] {
        t.replacingOccurrences(of: #"([.!?;\x{37E}]["”)*_]*)\s+"#, with: "$1\n", options: .regularExpression).components(separatedBy: "\n").map(\.trimmed).filter { !$0.isEmpty }
    }

    /// A reply that ends by asking leave to go on ("Want me to…?") gets a Yes button even without tags.
    static func asksToGoOn(_ text: String) -> Bool {
        let last = text.trimmed.components(separatedBy: "\n").last?.trimmed ?? ""
        guard last.hasSuffix("?") else { return false }
        let sentence = sentences(last).last?.lowercased() ?? ""
        let starts = ["want me", "should i", "shall i", "do you want me", "would you like me", "ok to", "okay to", "ready for me",
                      "θέλεις να", "να το", "να προχωρήσω"]
        return starts.contains { sentence.hasPrefix($0) || sentence.contains(" " + $0 + " ") }
    }
}

/// An answer's text with the word being read aloud marked. Only the reply being read listens for words.
struct ReadableMarkdown: View {
    var text: String
    var itemId: String
    /// The texts of this reply's earlier pieces: their words come first.
    var before: [String]
    @State private var word: Int?
    @State private var reading = false
    @State private var offset: Int?
    @State private var count: Int?

    var body: some View {
        // Every part of the answer being read knows where its words are in it, so a double click anywhere goes on from there.
        MarkdownText(text: text, highlight: word,
                     readBase: reading ? ReadAloud.shared.offsets[itemId].map { $0 + (offset ?? before.reduce(0) { $0 + ReadAloud.wordCount($1) }) } : nil)
            .onReceive(ReadAloud.shared.$word) { w in
                let r = ReadAloud.shared.offsets[itemId] != nil
                if r != reading { reading = r }
                var new: Int?
                if let w, let base = ReadAloud.shared.offsets[itemId] {
                    if offset == nil { offset = before.reduce(0) { $0 + ReadAloud.wordCount($1) } }
                    if count == nil { count = ReadAloud.wordCount(text) }
                    let local = w - base - (offset ?? 0)
                    if local >= 0, local < (count ?? 0) { new = local }
                }
                if new != word { word = new }
            }
    }
}

/// The next steps an answer offers, as buttons that send them. Only on the newest answer, once it is done.
struct SuggestionList: View {
    var steps: [String]
    var sites: [String: String]
    var abouts: [String: String] = [:]
    var yes: Bool
    /// The first one is filled; not under a choice, whose own first pill is.
    var filled = true
    @ObservedObject var session: AgentSession

    var body: some View {
        // Short pills in a row, wrapping: the words alone, what a step does under the pointer. The first one is filled, so that
        // they are seen (all gray they were easy to miss, as wide rows with two lines each they were too much: 26 and 27 Dec 2026).
        FlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(steps, id: \.self) { s in SuggestionButton(text: s, site: sites[s], about: abouts[s], main: filled && s == steps.first, aside: aside(s)) { send(s) } }
            if steps.isEmpty && yes { SuggestionButton(text: "Yes, go ahead", main: true, aside: aside("Yes, go ahead.")) { send("Yes, go ahead.") } }
        }
        .padding(.top, 4)
    }

    func send(_ text: String) { NextSteps.send(session, text) }

    /// The step in a sub-chat of its own, with this conversation: you stay here, and its card in this chat shows how it goes.
    /// None in a side chat, or while the chat is in the cloud.
    func aside(_ text: String) -> (() -> Void)? {
        guard session.canSpinOff else { return nil }
        return { Task { await AppModel.shared.sessions.spinOff(session, task: text, open: false) } }
    }
}

struct SuggestionButton: View {
    var text: String
    /// The site its answer names with it.
    var site: String?
    var about: String?
    var main = false
    /// Starts the step in a sub-chat: the arrow that shows at the end of the pill under the pointer.
    var aside: (() -> Void)?
    var action: () -> Void
    @ObservedObject private var meta = LinkMeta.shared
    @Environment(\.fromOutside) private var fromOutside
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false
    @State private var overAside = false
    /// Just started one: a check mark for a moment, and a second click starts no second one.
    @State private var started = false
    /// Pictures: the step that is drawn as if the pointer were on it.
    static var pointed: String?

    private static let mark: CGFloat = 15, gap: CGFloat = 6
    private var under: Bool { hovering || Self.pointed == text }
    private var ink: Color { main ? Theme.onInk : Theme.text1 }

    var body: some View {
        let _ = meta.version
        let turns = under && aside != nil
        Button(action: action) {
            // Under the pointer the icon in front goes and the words move into its place, which leaves as much room at the end for
            // the arrow: the pill stays as wide as it was, so no pill jumps to another line and no word is covered.
            HStack(spacing: Self.gap) {
                icon.frame(width: Self.mark).opacity(turns ? 0 : 1)
                Text(text).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.tail)
                    .offset(x: turns ? -(Self.mark + Self.gap) : 0)
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            .background(Capsule().fill(main ? Theme.ink : Theme.soft)).background(Capsule().fill(!main && under ? Theme.hover : .clear))
            .opacity(main && under ? 0.88 : 1)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(about ?? text)
        .accessibilityLabel(text).accessibilityHint(about ?? "")
        .overlay(alignment: .trailing) { if turns { asideButton } }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.13), value: turns)
        .contextMenu {
            Button("Send Here", action: action)
            if aside != nil { Button("Start in a Sub-chat", action: start) }
        }
    }

    /// The tool's own icon when the step uses one (Gmail, Linear, GitHub…), else a mark for the kind of step.
    @ViewBuilder private var icon: some View {
        let host = StepIcon.site(for: text, given: site)
        if let host, let icon = meta.icon(for: host, asks: !fromOutside) {
            // A black mark (GitHub's) takes the words' color where the pill is dark: in the dark, or on the filled one in the light.
            Image(nsImage: icon).renderingMode((scheme == .dark) != main && StepIcon.black(host, icon) ? .template : .original).resizable().interpolation(.high)
                .frame(width: 13, height: 13).clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        } else {
            Image(systemName: StepIcon.symbol(for: text)).font(.system(size: 10.5, weight: .semibold))
        }
    }

    private var asideButton: some View {
        Button(action: start) {
            Image(systemName: started ? "checkmark" : "arrow.turn.down.right").font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(ink.opacity(overAside || started ? 1 : 0.65))
                .frame(width: 21, height: 19)
                .background(Capsule().fill(ink.opacity(overAside ? 0.16 : 0)))
                .padding(.leading, 2).padding(.trailing, 5).frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { overAside = $0 }
        .onDisappear { overAside = false }
        .help("Start in a sub-chat: it works beside this one")
        .accessibilityLabel("Start “\(text)” in a sub-chat")
        .transition(.opacity)
    }

    private func start() {
        guard !started, let aside else { return }
        started = true
        aside()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { started = false }
    }
}

/// A next step's icon: the site it names or uses, or a symbol for what kind of step it is.
enum StepIcon {
    private static let sites: [(words: [String], host: String)] = [
        (["email", "e-mail", "gmail", "inbox", "draft", "mail "], "mail.google.com"),
        (["linear", "issue", "ticket"], "linear.app"),
        (["github", "pull request", " pr", "pr #", "commit", "push "], "github.com"),
        (["slack"], "slack.com"), (["notion"], "notion.so"), (["calendar", "invite"], "calendar.google.com"),
        (["google drive", "drive folder"], "drive.google.com"), (["figma"], "figma.com"), (["youtube"], "youtube.com"),
        (["tweet", "twitter", " x post"], "x.com"), (["linkedin"], "linkedin.com"), (["instagram"], "instagram.com"),
        (["tiktok"], "tiktok.com"), (["vercel"], "vercel.com"), (["cloudflare", "worker"], "cloudflare.com"),
        (["stripe"], "stripe.com"), (["supabase"], "supabase.com"), (["modal "], "modal.com"), (["heygen"], "heygen.com"),
    ]

    @MainActor private static var blacks: [String: Bool] = [:]
    /// Its site's icon is a dark mark on nothing, looked at once.
    @MainActor static func black(_ host: String, _ icon: NSImage) -> Bool {
        if let b = blacks[host] { return b }
        let look = icon.pngData.flatMap(AppMark.look), b = look.map { $0.dark && !$0.square } ?? false
        blacks[host] = b
        return b
    }

    static func site(for text: String, given: String? = nil) -> String? {
        if let given {
            let h = given.contains("://") ? (URL(string: given)?.host ?? given) : given
            return h.lowercased() == "gmail.com" ? "mail.google.com" : h
        }
        let t = " " + text.lowercased() + " "
        if t.range(of: #"\bthe-\d+"#, options: .regularExpression) != nil { return "linear.app" }
        return sites.first { s in s.words.contains { t.contains($0) } }?.host
    }

    static func symbol(for text: String) -> String {
        let t = text.lowercased()
        func has(_ w: [String]) -> Bool { w.contains { t.hasPrefix($0) || t.contains(" " + $0) } }
        if has(["test", "check", "verify"]) { return "checkmark.circle" }
        if has(["fix", "repair"]) { return "wrench.and.screwdriver" }
        if has(["design", "mock", "html", "redesign"]) { return "paintbrush" }
        if has(["research", "find", "search", "look", "compare"]) { return "magnifyingglass" }
        if has(["install", "deploy", "ship", "release", "publish"]) { return "arrow.up.circle" }
        if has(["show", "open", "wait", "view"]) { return "eye" }
        if has(["build", "add", "implement", "make", "create", "write"]) { return "hammer" }
        return "arrow.right"          // the bent arrow means a sub-chat
    }
}

/// Under each answer: Copy, Read aloud, Fork into a sub-session, Ask on the side; the time it took on the right
/// (turns, tool calls and cost in its tooltip). The newest answer shows its buttons; older ones on hover.
struct AnswerFooter: View {
    let item: TItem
    /// Not observed, and nothing here scans the chat while drawing: every footer did on every streamed word (with a
    /// new date formatter for its tooltip), which froze long chats. The transcript passes what it needs.
    let session: AgentSession
    var newest = false
    var hasReply = true
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        let inherited = item.meta["inherited"] == "1"
        HStack(spacing: 1) {
            if hasReply {
                FooterButtons(item: item, session: session, shown: newest || hovering, inherited: inherited, copied: copied) {
                    copy(Self.replies(before: item, in: session))
                } fork: { fork() }
            }
            Spacer(minLength: 8)
            if let time = Self.time(item) {
                // The details (turns, calls, cost, when) only under the pointer: working them out scans the turn.
                Text(time).font(.caption.monospacedDigit()).foregroundStyle(Theme.text3)
                    .help(hovering ? Self.detail(item, in: session) : "")
            }
        }
        .frame(height: 24)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .opacity(inherited ? 0.5 : 1)
    }

    func copy(_ replies: [TItem]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(replies.map { Self.plainReply($0.text) }.joined(separator: "\n\n"), forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
    }

    func fork() {
        let store = AppModel.shared.sessions
        let child = store.forkAt(session, at: item.id, kind: .sub, title: "Fork of " + session.title.clipped(40), side: false)
        store.save()
        AppModel.shared.selection = .session(child.id)
    }

    /// The reply as the user sees it: no run summary, artifact or suggestion tags.
    static func plainReply(_ raw: String) -> String {
        ChatTags.plain(MarkdownTable.unmarkedTables(Artifacts.split(NextSteps.split(RunSummary.split(raw).1).text).text.trimmed))
    }

    /// The agent's replies in the turn this result row ends.
    static func replies(before result: TItem, in s: AgentSession) -> [TItem] {
        guard let end = s.items.firstIndex(where: { $0.id == result.id }) else { return [] }
        var out: [TItem] = []
        for it in s.items[..<end].reversed() where it.parent == nil {
            if it.kind == .user || it.kind == .result { break }
            if it.kind == .assistant, !it.text.trimmed.isEmpty { out.insert(it, at: 0) }
        }
        return out
    }

    @MainActor static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    static func time(_ r: TItem) -> String? {
        guard let d = r.meta["duration"].flatMap(Double.init), d > 0 else { return nil }
        let s = Int(d.rounded())
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \((s % 3600) / 60)m"
    }

    static func detail(_ r: TItem, in s: AgentSession) -> String {
        var parts: [String] = []
        if let t = r.meta["turns"].flatMap(Int.init), t > 0 { parts.append(t == 1 ? "1 turn" : "\(t) turns") }
        if let end = s.items.firstIndex(where: { $0.id == r.id }) {
            var tools = 0
            for it in s.items[..<end].reversed() {
                if it.parent == nil && (it.kind == .user || it.kind == .result) { break }
                if it.kind == .tool && it.parent == nil && !Checklist.hides(it) { tools += 1 }
            }
            if tools > 0 { parts.append(tools == 1 ? "1 tool call" : "\(tools) tool calls") }
        }
        if let c = r.meta["cost"], let v = Double(c), v > 0 { parts.append(String(format: "$%.2f", v)) }
        parts.append("finished " + Self.clock.string(from: r.at))
        return parts.joined(separator: " · ")
    }
}

/// Copy, Read aloud, Fork and Ask on the side: the one part of a footer that follows Read aloud.
struct FooterButtons: View {
    let item: TItem
    let session: AgentSession
    var shown: Bool
    var inherited: Bool
    var copied: Bool
    var copy: () -> Void
    var fork: () -> Void
    @ObservedObject private var reader = ReadAloud.shared

    var body: some View {
        let reading = reader.isReading(item.id)
        HStack(spacing: 1) {
            FooterIcon(symbol: copied ? "checkmark" : "doc.on.doc", help: "Copy", action: copy)
            FooterIcon(symbol: reading ? (reader.playing ? "pause.fill" : "play.fill") : "speaker.wave.2",
                       help: reading ? (reader.playing ? "Pause reading" : "Go on reading") : "Read aloud", on: reading) {
                reader.toggle(key: item.id, items: AnswerFooter.replies(before: item, in: session), in: session)
            }
            if !inherited && !session.side {
                FooterIcon(symbol: "arrow.triangle.branch", help: "Fork into a sub-chat from here", action: fork)
                FooterIcon(symbol: "sidebar.right", help: "Ask on the side from here") { AppModel.shared.askOnSide(session, at: item.id) }
            }
        }
        .opacity(shown || reading ? 1 : 0)
    }
}

struct FooterIcon: View {
    var symbol: String
    var help: String
    var on = false
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(on || hovering ? Theme.text1 : Theme.text2)
                .frame(width: 26, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(hovering ? 0.07 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}
