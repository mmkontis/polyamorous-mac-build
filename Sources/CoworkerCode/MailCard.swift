import SwiftUI
import AppKit
import CryptoKit

// An email in a chat (`<artifact kind="email" …/>`), drawn as part of the reply. One that came in or went out reads like in a mail app:
// who it is from, when, the text with what was said before folded away, and Reply right under it. A draft is a letter you type in: its
// subject, its text and whom it goes to are fields, and what you wrote goes out word for word. The agent has the mailbox, so Send, a
// change you ask for and an answer are messages to it (MailState.swift). Several under one another are one conversation, or a list.

// MARK: - Who

/// Somebody an email is from or to: "Sam Reed <sam@example.com>", or only the address.
struct MailPerson: Hashable {
    var name = "", address = ""

    init(_ raw: String) {
        let t = raw.trimmed
        guard let i = t.lastIndex(of: "<"), let j = t.lastIndex(of: ">"), i < j else { address = t; return }
        address = String(t[t.index(after: i)..<j]).trimmed
        name = String(t[..<i]).trimmingCharacters(in: CharacterSet(charactersIn: " \"'\n\t"))
        if name.lowercased() == address.lowercased() { name = "" }
    }

    /// Each one of a list, as it was written. "Reed, Sam <sam@example.com>" is one person.
    static func list(_ raw: String?) -> [String] {
        var parts: [String] = [""], quoted = false, inside = false
        for c in raw ?? "" {
            switch c {
            case "\"": quoted.toggle(); parts[parts.count - 1].append(c)
            case "<": inside = true; parts[parts.count - 1].append(c)
            case ">": inside = false; parts[parts.count - 1].append(c)
            case ",", ";", "\n": if quoted || inside { parts[parts.count - 1].append(c) } else { parts.append("") }
            default: parts[parts.count - 1].append(c)
            }
        }
        var out: [String] = [], open: [String] = []
        for p in parts.map({ $0.trimmingCharacters(in: .whitespaces) }) where !p.isEmpty {
            if p.contains("@") {
                if p.contains("<") { out.append((open + [p]).joined(separator: ", ")) } else { out += open + [p] }
                open = []
            } else { open.append(p) }
        }
        return out + open
    }

    var shown: String { name.isEmpty ? address : name }
    /// "Sam" of "Sam Reed", for a button and a sentence.
    var short: String { name.split(separator: " ").first.map(String.init) ?? address }
    var letters: String {
        let n = You.initials(name)
        return n.isEmpty ? String(address.first { $0.isLetter || $0.isNumber } ?? "@").uppercased() : n
    }
    /// A program's address, where nobody reads an answer.
    var machine: Bool { address.range(of: #"^(no|do[-_.]?not)[-_.]?reply|^mailer-daemon@|^(notifications?|alerts?|bounces?)(\+[^@]*)?@"#, options: [.regularExpression, .caseInsensitive]) != nil }
    var works: Bool { address.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#, options: .regularExpression) != nil }
}

// MARK: - What you wrote

/// What you changed in a draft, or began to write as an answer: kept until it has gone, also over a restart.
struct MailEdit: Codable, Equatable {
    var to: String?, cc: String?, bcc: String?, subject: String?, body: String?
    var answer: String?
    /// The answer goes to everybody who had the email.
    var all: Bool?

    var changed: Bool { to != nil || cc != nil || bcc != nil || subject != nil || body != nil }
    mutating func forget() { (to, cc, bcc, subject, body) = (nil, nil, nil, nil, nil) }

    /// The parts you changed, as they are to be now.
    var said: String {
        func line(_ name: String, _ v: String?) -> String? { v.map { name + ": " + ($0.isEmpty ? "nobody" : $0) } }
        return [line("To", to), line("Cc", cc), line("Bcc", bcc), subject.map { "Subject: " + $0 }, body.map { "Text:\n" + $0 }].compactMap { $0 }.joined(separator: "\n")
    }
}

/// One email you are at: every place that shows it has the same words, and a Send that can still be called back.
@MainActor
final class MailDraft: ObservableObject {
    let key: String
    /// Its text as the agent gave it.
    let text: String
    @Published var edit: MailEdit { didSet { if edit != oldValue { MailDesk.shared.kept[key] = edit == MailEdit() ? nil : edit } } }
    /// When it goes; until then Undo keeps it here.
    @Published private(set) var leaves: Date?
    /// Asked of the agent a moment ago, and not in the chat yet.
    @Published var asked = false
    /// The change you asked for last.
    @Published var wish: String?
    /// Nothing was sent, and why.
    @Published var problem: String?
    private var wait: Task<Void, Never>?
    static var pause: TimeInterval = 5

    init(_ key: String, _ text: String, _ edit: MailEdit?) {
        self.key = key
        self.text = text
        _edit = Published(initialValue: edit ?? MailEdit())
    }

    /// It goes also when its row is scrolled away or another chat is opened: that you pressed Send is what counts.
    func leave(_ go: @escaping @MainActor () -> Void) {
        guard leaves == nil else { return }
        problem = nil
        leaves = Date().addingTimeInterval(Self.pause)
        wait = Task {
            try? await Task.sleep(for: .seconds(Self.pause))
            guard !Task.isCancelled else { return }
            (leaves, wait) = (nil, nil)
            go()
        }
    }
    func back() { wait?.cancel(); (wait, leaves) = (nil, nil) }
}

@MainActor
final class MailDesk {
    static let shared = MailDesk()
    let kept = KeptBits<MailEdit>("mail-edits.json", most: 200)
    private let open = NSMapTable<NSString, MailDraft>.strongToWeakObjects()

    /// The same email in the same chat is one, wherever it is shown.
    func draft(_ ref: ArtifactRef, _ chat: UUID?) -> MailDraft {
        let stamp = ref.path.isEmpty ? nil : FileStamp.of(ref.url)
        let said = "\(chat?.uuidString ?? "")|\(ref.source)|\(ref.path)|\(stamp.map { "\($0.size) \($0.time)" } ?? "")"
        let key = SHA256.hash(data: Data(said.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        if let d = open.object(forKey: key as NSString) { return d }
        let d = MailDraft(key, EmailWidget.body(ref), kept[key])
        open.setObject(d, forKey: key as NSString)
        return d
    }
}

// MARK: - Its words

enum MailWords {
    /// The email itself, and what was said before it: the quoted end that mail apps put under an answer.
    static func split(_ text: String, subject: String = "") -> (said: String, before: String?) {
        // What somebody passes on to you is the email.
        if subject.range(of: #"^\s*(fwd?|wg|tr|πρθ)\s*:"#, options: [.regularExpression, .caseInsensitive]) != nil { return (text, nil) }
        let lines = text.components(separatedBy: "\n")
        func has(_ s: String, _ p: String) -> Bool { s.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil }
        for (i, l) in lines.enumerated() where i > 0 {
            let t = l.trimmingCharacters(in: .whitespaces)
            var starts = false
            if has(t, #"^-{2,}\s*(forwarded message|begin forwarded|προωθημένο μήνυμα|weitergeleitete nachricht)"#) { return (text, nil) }
            if t.hasPrefix(">") {
                // Answers written between the quoted lines are part of the email.
                starts = lines[i...].allSatisfy { let x = $0.trimmingCharacters(in: .whitespaces); return x.isEmpty || x.hasPrefix(">") }
            } else if has(t, #"^(on|am|le|el|il|op|στις|την|τη)\b.{6,}"#) {
                let next = i + 1 < lines.count ? lines[i + 1].trimmingCharacters(in: .whitespaces) : "", two = has(next, #"^(on|am|le|el|il|op|στις|την|τη)\b"#) ? "" : t + " " + next
                starts = has(t, #"(wrote|schrieb.*|a écrit|escribió|ha scritto|schreef.*|έγραψε)\s*:$"#) || has(two, #"^[^:]*(:\d\d[^:]*)*(wrote|a écrit|escribió|ha scritto|έγραψε)\s*:$"#)
            } else if has(t, #"^-{2,}\s*(original message|αρχικό μήνυμα|ursprüngliche nachricht)"#) { starts = true }
            else if has(t, #"^(from|από|von):\s*\S"#) {
                starts = lines[(i + 1)..<min(lines.count, i + 5)].filter { has($0.trimmingCharacters(in: .whitespaces), #"^(sent|date|to|subject|ημερομηνία|προς|θέμα|στάλθηκε|gesendet|an|betreff):"#) }.count >= 2
            }
            guard starts else { continue }
            let said = lines[..<i].joined(separator: "\n").trimmed
            if said.isEmpty { return (text, nil) }
            return (said, lines[i...].joined(separator: "\n").trimmed)
        }
        return (text, nil)
    }

    /// Drawn as a reply's text is, lists and links too. A line that begins with # is no heading in an email.
    static func laid(_ text: String) -> String { text.replacingOccurrences(of: ##"(?m)^([ \t]*)#"##, with: ##"$1\\#"##, options: .regularExpression) }

    /// Its first words on one line, for a list.
    static func first(_ text: String, subject: String = "") -> String { String(split(text, subject: subject).said.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(240)) }

    /// "Re: Re: Hours" and "Hours" are one conversation.
    static func topic(_ subject: String) -> String {
        var s = subject.trimmed
        while let r = s.range(of: #"^(re|fwd?|aw|wg|sv|απ|πρθ)\s*(\[\d+\])?\s*:\s*"#, options: [.regularExpression, .caseInsensitive]) { s.removeSubrange(r) }
        return s.lowercased()
    }

    static func date(_ raw: String?) -> Date? {
        guard let s = raw?.trimmed, !s.isEmpty else { return nil }
        if s.count > 16, let d = Dates.parse(s) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for p in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm"] { f.dateFormat = p; if let d = f.date(from: s) { return d } }
        return nil
    }

    /// "09:12" today, "Yesterday, 09:12", "28 Dec, 09:12", "28 Dec 2025"; what is no date stays as it was written.
    static func when(_ raw: String?, now: Date = Date()) -> String {
        guard let d = date(raw) else { return (raw ?? "").trimmed.clipped(24) }
        let c = Calendar.current, f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        func said(_ p: String) -> String { f.dateFormat = p; return f.string(from: d) }
        if c.isDate(d, inSameDayAs: now) { return said("HH:mm") }
        if let y = c.date(byAdding: .day, value: -1, to: now), c.isDate(d, inSameDayAs: y) { return "Yesterday, " + said("HH:mm") }
        return c.component(.year, from: d) == c.component(.year, from: now) ? said("d MMM, HH:mm") : said("d MMM yyyy")
    }
}

/// Their letters on a color of their own, the same wherever they show.
struct MailFace: View {
    let who: MailPerson
    var size: CGFloat = 30
    /// It is from you.
    var you = false

    var body: some View {
        if you { YouIcon(size: size) } else {
            Text(who.letters).font(.system(size: size * (who.letters.count > 1 ? 0.37 : 0.43), weight: .semibold)).foregroundStyle(.white)
                .frame(width: size, height: size).background(Circle().fill(ProjectColor.own(who.address)))
                .accessibilityHidden(true)
        }
    }
}

// MARK: - A text to type in

/// Text you type in where it stands: no frame, as tall as what is in it, and Return starts a new line. ⌘↩ sends, Esc leaves it.
struct MailText: NSViewRepresentable {
    @Binding var text: String
    let size: Double
    var hint = ""
    /// It has the keyboard as soon as it is there.
    var takes = false
    var label = "Text"
    /// So high at least, and a click anywhere in it is a click in the text.
    var least: CGFloat = 0
    var send: () -> Void = {}

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MailText
        private let undo = UndoManager()
        init(_ p: MailText) { parent = p }
        /// Its own: what you typed here is taken back here only.
        func undoManager(for view: NSTextView) -> UndoManager? { undo }
        func textDidChange(_ n: Notification) { if let v = n.object as? NSTextView { parent.text = v.string } }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> MailTextView {
        let v = MailTextView.made()
        v.delegate = context.coordinator
        v.setAccessibilityLabel(label)
        if takes { v.takes = true }
        return v
    }

    func updateNSView(_ v: MailTextView, context: Context) {
        context.coordinator.parent = self
        (v.send, v.hint, v.isEditable) = (send, hint, context.environment.isEnabled)
        v.write(text, size)
    }

    func sizeThatFits(_ p: ProposedViewSize, nsView v: MailTextView, context: Context) -> CGSize? {
        let width = max(40, p.width.map { $0.isFinite ? $0 : 600 } ?? (v.bounds.width > 40 ? v.bounds.width : 600))
        return CGSize(width: width, height: max(least, MailTextView.height(text, size, width: width)))
    }
}

final class MailTextView: NSTextView {
    var send: () -> Void = {}
    var hint = "" { didSet { if hint != oldValue { needsDisplay = true } } }
    var takes = false

    static func made() -> MailTextView {
        let store = NSTextStorage(), layout = NSLayoutManager(), box = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        store.addLayoutManager(layout); layout.addTextContainer(box)
        (box.widthTracksTextView, box.lineFragmentPadding) = (true, 0)
        let v = MailTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 20), textContainer: box)
        (v.isRichText, v.importsGraphics, v.allowsUndo, v.drawsBackground) = (false, false, true, false)
        (v.isVerticallyResizable, v.isHorizontallyResizable, v.textContainerInset) = (false, false, .zero)
        v.insertionPointColor = .labelColor
        v.isAutomaticQuoteSubstitutionEnabled = false
        v.isAutomaticDashSubstitutionEnabled = false
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return v
    }

    static func look(_ size: Double) -> [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 3
        return [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.labelColor, .paragraphStyle: p]
    }

    func write(_ text: String, _ size: Double) {
        let look = Self.look(size), sized = (typingAttributes[.font] as? NSFont)?.pointSize == CGFloat(size)
        guard string != text || !sized else { return }
        // Never under the cursor while a letter is still being put together (é, Greek accents).
        if hasMarkedText() { return }
        let at = selectedRange()
        if string != text { undoManager?.removeAllActions() }
        textStorage?.setAttributedString(NSAttributedString(string: text, attributes: look))
        (typingAttributes, defaultParagraphStyle) = (look, look[.paragraphStyle] as? NSParagraphStyle)
        setSelectedRange(NSRange(location: min(at.location, (text as NSString).length), length: 0))
        needsDisplay = true
    }

    /// As tall as these words are at this width, an empty last line too.
    @MainActor private static var ruler: (NSTextStorage, NSLayoutManager, NSTextContainer) = {
        let s = NSTextStorage(), l = NSLayoutManager(), c = NSTextContainer(size: .zero)
        c.lineFragmentPadding = 0
        s.addLayoutManager(l); l.addTextContainer(c)
        return (s, l, c)
    }()
    @MainActor static func height(_ text: String, _ size: Double, width: CGFloat) -> CGFloat {
        let (s, l, c) = ruler
        c.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        s.setAttributedString(NSAttributedString(string: text.isEmpty ? " " : text, attributes: look(size)))
        l.ensureLayout(for: c)
        return ceil(max(l.usedRect(for: c).maxY, l.extraLineFragmentRect.maxY)) + 1
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard takes, window != nil else { return }
        takes = false
        DispatchQueue.main.async { [weak self] in
            guard let self, let w = self.window else { return }
            w.makeFirstResponder(self)
            self.setSelectedRange(NSRange(location: (self.string as NSString).length, length: 0))
        }
    }

    private func sends(_ e: NSEvent) -> Bool { (e.keyCode == 36 || e.keyCode == 76) && e.modifierFlags.intersection([.command, .shift, .option, .control]) == .command }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if window?.firstResponder === self, sends(e) { send(); return true }
        return super.performKeyEquivalent(with: e)
    }
    override func keyDown(with e: NSEvent) { if sends(e) { send() } else { super.keyDown(with: e) } }
    override func cancelOperation(_ sender: Any?) { window?.makeFirstResponder(nil) }

    override func draw(_ dirty: NSRect) {
        super.draw(dirty)
        guard string.isEmpty, !hint.isEmpty else { return }
        var look = Self.look(((typingAttributes[.font] as? NSFont) ?? .systemFont(ofSize: 15)).pointSize)
        look[.foregroundColor] = NSColor.placeholderTextColor
        (hint as NSString).draw(in: bounds, withAttributes: look)
    }
}

// MARK: - In the chat

struct EmailWidget: View {
    let ref: ArtifactRef
    var full = false
    var quiet = false
    /// The pointer is over it: the file's buttons show at its foot.
    var pointer = false
    @Environment(\.widgetChat) private var chat

    var body: some View {
        let mails = Self.mails(ref), chat = chat ?? ArtifactWidgets.owner(of: ref, fallback: false)?.id
        Group {
            if mails.count > 1 { MailStack(mails: mails, chat: chat, pointer: pointer, lined: quiet && !full, full: full) }
            else { MailLetter(ref: ref, chat: chat, draft: MailDesk.shared.draft(ref, chat), pointer: pointer, full: full, lined: quiet && !full) }
        }
        .padding(.horizontal, quiet ? 0 : 14).padding(.vertical, quiet ? 0 : 10)
    }

    /// Under one another in a reply they are one widget: those that came in or went out. A draft stands by itself.
    /// Nor does the one line that says a draft has gone out.
    nonisolated static func joins(_ ref: ArtifactRef) -> Bool {
        [.other, .sent].contains(MailState(status: ref.options["status"])) && (ref.options["body"]?.isEmpty == false || !ref.path.isEmpty)
    }
    nonisolated static func mails(_ ref: ArtifactRef) -> [ArtifactRef] {
        let parts = ref.source.components(separatedBy: DeployRow.between)
        return parts.count < 2 ? [ref] : parts.flatMap(Artifacts.refs)
    }

    /// What that button says. An agent can name any address as the draft's: one that is no mail app's is said as it is.
    nonisolated static func opens(_ ref: ArtifactRef, _ u: URL) -> String {
        guard ref.options["url"] != nil else { return "Open inbox" }
        return MailProvider.at(u).map { "Open in " + $0.name } ?? "Open " + (u.host ?? u.absoluteString) + (u.port.map { ":\($0)" } ?? "")
    }

    /// The body: the tag's (with \\n for new lines), else the file it names.
    nonisolated static func body(_ ref: ArtifactRef) -> String {
        if let b = ref.options["body"], !b.isEmpty {
            return b.replacingOccurrences(of: "\\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !ref.path.isEmpty, let t = try? String(contentsOfFile: ref.path, encoding: .utf8) else { return "" }
        return String(t.prefix(20000)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Several emails: a conversation has its subject once and its last one open, a list of three or more is lines to open.
struct MailStack: View {
    let mails: [ArtifactRef]
    let chat: UUID?
    let pointer: Bool
    /// A hairline over it, as over every widget on the chat's page.
    var lined = true
    var full = false
    @AppStorage(Prefs.textSize) private var textSize = 15.0
    @Environment(\.fileActions) private var acts
    @State private var turned: [Int: Bool] = [:]

    /// One conversation: all have the same subject, whatever Re: is before it.
    static func talk(_ mails: [ArtifactRef]) -> Bool { Set(mails.map { MailWords.topic($0.options["subject"] ?? "") }).count == 1 }
    static func opens(_ i: Int, of n: Int, talk: Bool) -> Bool { talk ? i == n - 1 : n < 3 }

    var body: some View {
        let talk = Self.talk(mails), lists = !talk && mails.count > 2
        VStack(alignment: .leading, spacing: 0) {
            if lined { Hairline().padding(.top, 4) }
            if talk, let s = mails.first?.options["subject"]?.trimmed, !s.isEmpty {
                Text(s).font(.system(size: textSize, weight: .semibold)).foregroundStyle(Theme.text1).textSelection(.enabled).padding(.top, 11).padding(.bottom, 2)
            }
            ForEach(Array(mails.enumerated()), id: \.offset) { i, m in
                if i > 0 { Hairline() }
                if turned[i] ?? Self.opens(i, of: mails.count, talk: talk) {
                    MailLetter(ref: m, chat: chat, draft: MailDesk.shared.draft(m, chat), full: full, titled: !talk) { turned[i] = false }.padding(.vertical, 11)
                } else {
                    MailLine(ref: m, titled: !talk) { turned[i] = true }
                }
            }
            if lists {
                HStack(spacing: 0) {
                    Text("\(mails.count) emails").font(.system(size: 12)).foregroundStyle(Theme.text3)
                    Spacer(minLength: 8)
                    if let acts { FileLineEnd(acts: acts, shown: pointer) }
                }
                .frame(height: 26)
            }
        }
        // The last email's own line has room for them.
        .overlay(alignment: .bottomTrailing) { if !lists, let acts { FileLineEnd(acts: acts, shown: pointer).padding(.bottom, 11) } }
    }
}

/// One of several, closed: who, when, and its first words.
struct MailLine: View {
    let ref: ArtifactRef
    var titled = true
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        let mine = MailState(status: ref.options["status"]) == .sent, from = MailPerson(ref.options["from"] ?? "")
        let to = MailPerson.list(ref.options["to"]).map { MailPerson($0).shown }.joined(separator: ", ")
        let who = mine && !to.isEmpty ? "To " + to : from.shown.isEmpty ? "Email" : from.shown
        let subject = titled ? (ref.options["subject"] ?? "").trimmed : ""
        Button(action: open) {
            HStack(spacing: 10) {
                MailFace(who: from, size: 28, you: mine)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(who).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text1).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(MailWords.when(ref.options["date"])).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.text3).fixedSize()
                    }
                    (Text(subject).foregroundStyle(Theme.text2) + Text((subject.isEmpty ? "" : "  ") + MailWords.first(EmailWidget.body(ref), subject: ref.options["subject"] ?? "")).foregroundStyle(Theme.text3))
                        .font(.system(size: 13)).lineLimit(1)
                }
            }
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Theme.soft : .clear).padding(.horizontal, -8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("\(who), \(subject). Open the email")
    }
}

// MARK: - One email

struct MailLetter: View {
    let ref: ArtifactRef
    let chat: UUID?
    @ObservedObject var draft: MailDraft
    var pointer = false
    var full = false
    /// Its subject stands over it (a conversation has it once).
    var titled = true
    var lined = true
    /// One of several: a click on its head closes it again.
    var close: (() -> Void)?
    @AppStorage(Prefs.textSize) private var textSize = 15.0
    @ObservedObject private var meta = LinkMeta.shared
    @Environment(\.widgetPlace) private var place
    @Environment(\.fileActions) private var acts
    @Environment(\.fromOutside) private var fromOutside
    /// Where it stands by what was said since, or as you left it a moment ago.
    @State private var since: MailState?
    @State private var answered = MailState.Answer.none
    @State private var whole = false
    @State private var earlier = false
    @State private var changing = false
    @State private var wish = ""
    @State private var answering = false
    @State private var copied = false
    @State private var hoversText = false
    @State private var spot = ScreenSpot()

    enum Line: String, CaseIterable { case to = "To", cc = "Cc", bcc = "Bcc" }
    /// The address you are typing: in which line, and in whose place (nil: one more).
    @State private var line: Line?
    @State private var at: Int?
    @State private var typed = ""
    @FocusState private var typing: Bool

    init(ref: ArtifactRef, chat: UUID?, draft: MailDraft, pointer: Bool = false, full: Bool = false, titled: Bool = true, lined: Bool = true, close: (() -> Void)? = nil) {
        (self.ref, self.chat, self.pointer, self.full, self.titled, self.lined, self.close) = (ref, chat, pointer, full, titled, lined, close)
        self.draft = draft
        // An answer you had begun is there again.
        _answering = State(initialValue: draft.edit.answer?.trimmed.isEmpty == false)
    }

    private var state: MailState { let s = since ?? MailState(status: ref.options["status"]); return s == .draft && draft.asked ? .asked : s }
    private var isDraft: Bool { state == .draft }
    private var from: MailPerson { MailPerson(ref.options["from"] ?? "") }
    private var subject: String { draft.edit.subject ?? (ref.options["subject"] ?? "").trimmed }
    private var text: String { draft.edit.body ?? draft.text }
    private func people(_ l: Line) -> [String] {
        switch l {
        case .to: return MailPerson.list(draft.edit.to ?? ref.options["to"])
        case .cc: return MailPerson.list(draft.edit.cc ?? ref.options["cc"])
        case .bcc: return MailPerson.list(draft.edit.bcc ?? ref.options["bcc"])
        }
    }
    /// Only the word that it has gone out, for a draft further up: no text of its own.
    private var bare: Bool { !isDraft && text.isEmpty }
    private var top: Bool { close == nil }

    var body: some View {
        Group {
            if state == .changed, !whole { older } else if bare { gone } else {
                VStack(alignment: .leading, spacing: 0) {
                    if top, lined { Hairline().padding(.top, 4).padding(.bottom, 11) }
                    if isDraft { writing } else { reading }
                    files
                    if top { Hairline().padding(.vertical, 11) } else { Color.clear.frame(height: 12) }
                    if changing { wishes } else if answering, !isDraft { answer } else { foot }
                    if let p = draft.problem { Text(p).font(.system(size: 12)).foregroundStyle(Theme.text3).padding(.top, 4) }
                }
            }
        }
        .background(ScreenSpotMark(spot: spot))
        .task(id: ref.source) { await follow() }
    }

    /// It has gone out, and its text stands further up: one line.
    private var gone: some View {
        let to = people(.to).map { MailPerson($0).shown }.joined(separator: ", ")
        return HStack(spacing: 6) {
            Image(systemName: state == .sent ? "checkmark" : "envelope").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.text3)
            Text((state == .sent ? "Sent" : "Email") + (to.isEmpty ? "" : " to " + to)).foregroundStyle(Theme.text1) + Text("  " + subject).foregroundStyle(Theme.text3)
            Spacer(minLength: 8)
            if let u = openURL { WordButton(title: EmailWidget.opens(ref, u), help: u.absoluteString) { Browsers.open(u) }.padding(.trailing, -7) }
        }
        .font(.system(size: 13)).lineLimit(1).frame(height: 26)
    }

    /// The same email stands further down, written anew: this one is a line to look back at.
    private var older: some View {
        Button { HoldTop.run(spot) { whole = true } } label: {
            HStack(spacing: 5) {
                Text("Earlier draft").foregroundStyle(Theme.text2)
                if !subject.isEmpty { Text(subject).foregroundStyle(Theme.text3).lineLimit(1) }
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.text3)
            }
            .font(.system(size: 13)).frame(height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: to read

    @ViewBuilder private var reading: some View {
        let parts = MailWords.split(text, subject: subject), cut = full || whole ? nil : FileFold.words(parts.said, most: 30)
        if titled, !subject.isEmpty { Text(subject).font(.system(size: textSize, weight: .semibold)).foregroundStyle(Theme.text1).textSelection(.enabled).padding(.bottom, 9) }
        head
        // Somebody else wrote it: no address in it is asked for its icon.
        MarkdownText(text: MailWords.laid(cut ?? parts.said)).environment(\.fromOutside, true).fadesOut(cut != nil, over: 48).padding(.top, 12)
        if cut != nil { ShowAll { HoldTop.run(spot) { whole = true } }.padding(.top, 2) }
        else if let before = parts.before {
            ShowAll(title: earlier ? "Hide earlier messages" : "Earlier messages") { HoldTop.run(spot) { earlier.toggle() } }.padding(.top, 6)
            if earlier {
                MarkdownText(text: MailWords.laid(before.replacingOccurrences(of: #"(?m)^\s*(>\s?)+"#, with: "", options: .regularExpression))).environment(\.fromOutside, true).opacity(0.62)
                    .padding(.leading, 12).overlay(alignment: .leading) { Hairline(vertical: true) }.padding(.top, 4)
            }
        }
    }

    private var head: some View {
        let mine = state != .other || MailState.waits(ref.options["status"]), who = from
        return HStack(alignment: .top, spacing: 10) {
            if !who.address.isEmpty || mine { MailFace(who: who, you: mine) }
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if !who.address.isEmpty { chip(ref.options["from"] ?? "", nil, 0, strong: true) } else { Text(mine ? "You" : "Email").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text1) }
                    Spacer(minLength: 8)
                    if let d = ref.options["date"], !d.trimmed.isEmpty {
                        Text(MailWords.when(d)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.text3).fixedSize()
                            .help(MailWords.date(d)?.formatted(date: .complete, time: .shortened) ?? d)
                    }
                }
                FlowLayout(spacing: 8, lineSpacing: 1) { ForEach(Line.allCases, id: \.self) { l in group(l) } }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { close?() }
    }

    // MARK: to write

    @ViewBuilder private var writing: some View {
        TextField("Subject", text: Binding(get: { subject }, set: { v in
            let t = v.replacingOccurrences(of: "\n", with: " ")
            draft.edit.subject = t == (ref.options["subject"] ?? "").trimmed ? nil : t
        }), axis: .vertical)
            .textFieldStyle(.plain).font(.system(size: textSize, weight: .semibold)).foregroundStyle(Theme.text1).lineLimit(1...4)
        HStack(alignment: .top, spacing: 8) {
            FlowLayout(spacing: 12, lineSpacing: 3) {
                ForEach(Line.allCases, id: \.self) { l in group(l) }
                if !from.address.isEmpty { HStack(spacing: 5) { label("From"); chip(ref.options["from"] ?? "", nil, 0) } }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                ForEach(Line.allCases, id: \.self) { l in Button(l.rawValue) { enter(l, nil) } }
            } label: { Image(systemName: "plus").font(.system(size: 11)).foregroundStyle(Theme.text2).frame(width: 22, height: 18).contentShape(Rectangle()) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("Add somebody")
                .opacity(pointer ? 1 : 0)
        }
        .padding(.top, 4)
        Hairline().padding(.vertical, 11)
        MailText(text: Binding(get: { text }, set: { draft.edit.body = $0 == draft.text ? nil : $0 }), size: textSize, hint: "Write the email", label: "The email's text", send: press)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hoversText ? Theme.soft : .clear).padding(.horizontal, -8).padding(.vertical, -5))
            .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hoversText = h } }
            .disabled(draft.leaves != nil)
    }

    private func label(_ s: String) -> some View { Text(s).font(.system(size: 12)).foregroundStyle(Theme.text3) }

    /// A line's name and its people: the name travels with the first one, so a wrap never leaves it alone at a line's end.
    @ViewBuilder private func group(_ l: Line) -> some View {
        let all = people(l), more = line == l && at == nil
        if !all.isEmpty || more {
            HStack(spacing: 5) {
                label(l == .to && state == .sent ? "Sent to" : l.rawValue)
                if let first = all.first { one(first, l, 0) } else { field }
            }
            ForEach(Array(all.enumerated().dropFirst()), id: \.offset) { i, p in one(p, l, i) }
            if more, !all.isEmpty { field }
        }
    }

    @ViewBuilder private func one(_ p: String, _ l: Line, _ i: Int) -> some View { if line == l, at == i { field } else { chip(p, l, i) } }

    private var field: some View {
        TextField("name@example.com", text: $typed).textFieldStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.text1).frame(width: 200)
            .padding(.horizontal, 7).frame(height: 22).background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.soft))
            .focused($typing)
            .onSubmit(typedIt)
            .onExitCommand { line = nil }
            .onChange(of: typing) { _, f in if !f { typedIt() } }
            .onAppear { typing = true }
    }

    private func enter(_ l: Line, _ i: Int?) {
        typed = i.map { people(l)[$0] } ?? ""
        (line, at) = (l, i)
    }

    /// What was typed takes its place in the line; emptied, whoever stood there is gone.
    private func typedIt() {
        guard let l = line else { return }
        var all = people(l)
        let new = MailPerson.list(typed)
        if let i = at, all.indices.contains(i) { all.replaceSubrange(i...i, with: new) } else { all += new }
        line = nil
        put(l, all)
    }

    private func put(_ l: Line, _ all: [String]) {
        let was = MailPerson.list(ref.options[l.rawValue.lowercased()]), now = all == was ? nil : all.joined(separator: ", ")
        switch l { case .to: draft.edit.to = now; case .cc: draft.edit.cc = now; case .bcc: draft.edit.bcc = now }
        draft.problem = nil
    }

    /// One of them: the name, the address behind it, and on a click what can be done with it.
    private func chip(_ raw: String, _ l: Line?, _ i: Int, strong: Bool = false) -> some View {
        let p = MailPerson(raw), by = meta.provider(for: p.address, asks: !fromOutside)
        return Menu {
            Button("Copy Address") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(p.address, forType: .string) }
            if let u = URL(string: "mailto:" + p.address) { Button("Write to \(p.shown)") { NSWorkspace.shared.open(u) } }
            if isDraft, let l {
                Button("Change…") { enter(l, i) }
                Button("Remove") { var all = people(l); all.remove(at: i); put(l, all) }
            }
            if let by { Divider(); Text(by.name) }
        } label: {
            HStack(spacing: 5) {
                Text(p.shown).font(.system(size: strong ? 13 : 12, weight: strong ? .medium : .regular)).foregroundStyle(strong ? Theme.text1 : Theme.text2)
                if !p.name.isEmpty, strong || isDraft { Text(p.address).font(.system(size: 12)).foregroundStyle(Theme.text3) }
            }
            .lineLimit(1).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help(p.address)
    }

    // MARK: what is with it

    @ViewBuilder private var files: some View {
        let all = (ref.options["attachments"] ?? "").components(separatedBy: "|").map(\.trimmed).filter { !$0.isEmpty }
        if !all.isEmpty {
            FlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(all, id: \.self) { f in
                    let here = f.hasPrefix("/") && FileManager.default.fileExists(atPath: f)
                    Button { ArtifactWidgets.showInPanel(ArtifactRef(path: f)) } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "paperclip").font(.system(size: 10.5)).foregroundStyle(Theme.text3)
                            Text((f as NSString).lastPathComponent).font(.system(size: 12)).foregroundStyle(here ? Theme.text1 : Theme.text2).lineLimit(1).truncationMode(.middle)
                        }
                        .padding(.horizontal, 9).frame(height: 24).background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.soft))
                    }
                    .buttonStyle(.plain).allowsHitTesting(here).help(here ? "Open it beside the chat" : "It is in the mailbox")
                }
            }
            .padding(.top, 12)
        }
    }

    // MARK: its foot

    private var foot: some View {
        HStack(alignment: .top, spacing: 8) {
            FlowLayout(spacing: 4, lineSpacing: 2, wrapped: startsGray ? 0 : -7) {
                if let t = draft.leaves { leaving(t) } else {
                    if isDraft {
                        InkWord(title: "Send", help: "⌘↩ while you write", action: press).padding(.trailing, 4)
                        WordButton(title: "Ask for changes") { (changing, wish) = (true, "") }
                        if draft.edit.changed { WordButton(title: "Undo my changes", help: "Back to the agent's words") { draft.edit.forget() } }
                    } else if canAnswer, answered == .none {
                        InkWord(title: "Reply") { answering = true }.padding(.trailing, 4)
                    }
                    if let note { Text(note).font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1).frame(height: 26).padding(.trailing, 4) }
                    if canAnswer, answered != .none { WordButton(title: "Reply again") { answering = true } }
                    WordButton(title: copied ? "Copied" : "Copy", help: "The subject and the text") { copyAll() }
                    if let u = openURL { WordButton(title: EmailWidget.opens(ref, u), help: u.absoluteString) { Browsers.open(u) } }
                }
            }
            // A gray word that stands first begins where the text does.
            .padding(.leading, startsGray ? -7 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            if top, let acts { FileLineEnd(acts: acts, shown: pointer) }
        }
    }

    private var canAnswer: Bool { state == .other && !MailState.waits(ref.options["status"]) && from.works && !from.machine }
    private var startsGray: Bool { draft.leaves == nil && !isDraft && note == nil && !canAnswer }
    /// In place of a button, or beside it.
    private var note: String? {
        switch state {
        case .asked: return "Asked to send"
        case .changed: return "Changed further down"
        case .sent: return MailState(status: ref.options["status"]) != .sent ? "Sent" : nil
        case .draft: return draft.wish.map { "Asked: " + $0.clipped(60) }
        case .other: return answered == .sent ? "Answered" : answered == .asked ? "Asked to answer" : nil
        }
    }

    private func leaving(_ t: Date) -> some View {
        HStack(spacing: 8) {
            InkWord(title: "Undo", help: "It stays here") { draft.back() }
            TimelineView(.periodic(from: Date(), by: 0.5)) { c in
                Text("Goes to \(whom) in \(max(1, Int(ceil(t.timeIntervalSince(c.date))))) s").font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.text2)
            }
        }
        .frame(height: 26)
    }

    private var whom: String {
        if !isDraft { return draft.edit.all == true && others > 0 ? "everybody" : from.short }
        let n = people(.to).count + people(.cc).count + people(.bcc).count
        return (people(.to).first.map { MailPerson($0).short } ?? "") + (n > 1 ? " and \(n - 1) more" : "")
    }

    // MARK: a change by the agent

    /// What is often asked for, on a click.
    static let often = [("Shorter", "make it shorter"), ("Warmer", "make it warmer"), ("More formal", "make it more formal"), ("Fix mistakes", "fix its spelling and grammar, and change nothing else")]

    private var wishes: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                TextField("What should change?", text: $wish).textFieldStyle(.plain).font(.system(size: 13)).focused($typing).onAppear { typing = true }
                    .onSubmit { ask(wish.trimmed, "change: " + wish.trimmed) }
                    .onExitCommand { changing = false }
                QuietIcon(symbol: "arrow.up", size: 12, help: "Ask for it") { ask(wish.trimmed, "change: " + wish.trimmed) }.disabled(wish.trimmed.isEmpty)
            }
            .padding(.leading, 10).padding(.trailing, 3).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.soft))
            FlowLayout(spacing: 4, lineSpacing: 2) {
                ForEach(Self.often, id: \.0) { o in WordButton(title: o.0) { ask(o.0.lowercased(), o.1) } }
                WordButton(title: "Cancel") { changing = false }
            }
            .padding(.leading, -7)
        }
    }

    private func ask(_ short: String, _ what: String) {
        guard !short.isEmpty else { return }
        let mine = draft.edit.changed ? "\n\nI changed it here, so go on from this:\n" + draft.edit.said : ""
        if tell("In the email draft “\((ref.options["subject"] ?? "").trimmed)”, \(what)" + mine) { draft.wish = short }
        changing = false
    }

    // MARK: your answer

    /// Whoever else had it, besides you and the sender.
    private var others: Int { max(0, people(.to).count - 1) + people(.cc).count }

    private var answer: some View {
        let said = draft.edit.answer ?? "", all = draft.edit.all == true && others > 0
        return VStack(alignment: .leading, spacing: 8) {
            MailText(text: Binding(get: { draft.edit.answer ?? "" }, set: { draft.edit.answer = $0.isEmpty ? nil : $0 }), size: textSize, hint: "Your answer, or only what it should say",
                     takes: true, label: "Your answer", least: 44, send: pressAnswer)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.soft))
                .disabled(draft.leaves != nil)
            FlowLayout(spacing: 4, lineSpacing: 2, wrapped: -7) {
                if let t = draft.leaves { leaving(t) } else {
                    InkWord(title: "Send", help: "Just these words (⌘↩)", action: pressAnswer).disabled(said.trimmed.isEmpty).padding(.trailing, 4)
                    WordButton(title: "Write it for me", help: "You see it before it goes out") {
                        if tell(MailState.draftAnswer(ref, said.trimmed, all: all)) { (draft.edit.answer, answering, answered) = (nil, false, .asked) }
                    }
                    if others > 0 { WordButton(title: all ? "To everybody" : "Only to \(from.short)", help: all ? "Click: only to \(from.short)" : "Click: to everybody who had it") { draft.edit.all = !all } }
                    WordButton(title: "Cancel") { (draft.edit.answer, answering) = (nil, false) }
                }
            }
        }
    }

    private func pressAnswer() {
        let said = (draft.edit.answer ?? "").trimmed, all = draft.edit.all == true && others > 0
        guard !said.isEmpty else { return }
        let ref = ref, chat = chat, draft = draft
        draft.leave {
            if Self.tell(MailState.answer(ref, said, all: all), ref, chat, draft) { draft.edit.answer = nil; answering = false; answered = .asked }
        }
    }

    // MARK: send, ask, follow

    /// Send: it goes in a moment, unless you call it back.
    private func press() {
        guard isDraft, draft.leaves == nil else { return }
        typedIt()
        guard !people(.to).isEmpty else { enter(.to, nil); return }
        if let bad = (people(.to) + people(.cc) + people(.bcc)).first(where: { !MailPerson($0).works }) { draft.problem = "“\(bad)” is no address."; return }
        let ref = ref, chat = chat, item = place?.item, draft = draft
        draft.leave {
            // Looks once more before it asks: a reply can have sent it since.
            guard MailState.of(ref, in: chat, item: item) == .draft, !draft.asked else { return }
            if Self.tell(MailState.request(ref, draft.edit), ref, chat, draft) { draft.asked = true }
        }
    }

    /// Into the chat it came from. Says so when there is none to take it.
    @discardableResult private static func tell(_ text: String, _ ref: ArtifactRef, _ chat: UUID?, _ draft: MailDraft) -> Bool {
        let ok = ArtifactWidgets.send(text, for: ref, in: chat)
        draft.problem = ok ? nil : "Nothing was sent. Open the chat this came from, then try again."
        return ok
    }
    private func tell(_ text: String) -> Bool { Self.tell(text, ref, chat, draft) }

    /// While it is on screen: what comes after it in the chat can send it, replace it or answer it.
    private func follow() async {
        while !Task.isCancelled {
            let now = MailState.of(ref, in: chat, item: place?.item)
            if now != .draft { draft.asked = false }
            if now != since { since = now; if now != .draft { changing = false } }
            guard now == .draft || now == .asked || now == .changed || canAnswer else { return }
            if canAnswer {
                let a = MailState.answered(ref, in: chat, item: place?.item)
                // Asked a moment ago, and the message isn't in the chat yet.
                if a != answered, !(a == .none && answered == .asked) { answered = a }
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func copyAll() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString((subject.isEmpty ? "" : subject + "\n\n") + text, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
    }

    /// The email's own link, else the inbox it is in (Gmail by account, Outlook by login hint).
    private var openURL: URL? {
        if let u = ref.options["url"].flatMap(URL.init(string:)), u.scheme?.hasPrefix("http") == true { return u }
        let mine = state == .other ? people(.to).first.map { MailPerson($0).address } ?? "" : from.address
        guard !mine.isEmpty, let p = meta.provider(for: mine, asks: !fromOutside) else { return nil }
        return p.inboxURL(for: mine)
    }
}
