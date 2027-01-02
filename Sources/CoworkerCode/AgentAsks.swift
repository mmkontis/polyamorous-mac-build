import SwiftUI
import AppKit
import CryptoKit

// What agents ask that takes more than a yes or a no, and the pictures their tools give back.
//
// Claude Code asks with its AskUserQuestion tool and passes on what MCP servers ask (elicitation); Codex asks with
// request_user_input and passes on the same. The app used to answer all of them for you: AskUserQuestion was allowed
// with no answer in it, and everything else was refused as "not supported", which an MCP server hears as a no (every
// computer-use and MCP call on Codex with "ask before acting" on came back as "user rejected MCP tool call").

/// A question with its fields, whoever asked it. Kept in the row's `meta["ask"]`.
struct AskForm: Codable, Equatable {
    struct Option: Codable, Equatable, Hashable {
        var label: String
        var detail = ""
        /// What is sent back when it isn't the label.
        var value: String? = nil
        var sent: String { value ?? label }
    }

    struct Field: Codable, Equatable, Identifiable {
        enum Kind: String, Codable { case one, many, text, secret, number, whole, yesNo }
        var id: String
        var title = ""
        var question = ""
        var kind = Kind.text
        var options: [Option] = []
        /// Words of your own instead of an option.
        var other = false
        var required = true
        var start: [String] = []
        /// A choice whose answer is a secret as well. Optional, so that questions saved before it still read.
        var secret: Bool? = nil
        /// Never shown in the chat or kept in a file.
        var hidden: Bool { kind == .secret || secret == true }
    }

    var message = ""
    var fields: [Field] = []
    /// A page to open (a sign-in an MCP server needs), instead of fields.
    var link: String? = nil

    var text: String { JSONText.encode((try? JSONSerialization.jsonObject(with: JSONEncoder().encode(self))) ?? [String: Any]()) }
    static func read(_ item: TItem) -> AskForm? {
        item.meta["ask"].flatMap { try? JSONDecoder().decode(AskForm.self, from: Data($0.utf8)) }
    }

    /// In one line, for the lists and notifications.
    var line: String {
        let q = fields.first.map { $0.question.isEmpty ? $0.title : $0.question } ?? ""
        return (q.isEmpty ? message : q).replacingOccurrences(of: "\n", with: " ").trimmed
    }

    /// One question with one pick and no room for more: a click on an option is the whole answer.
    var oneClick: Bool { link == nil && fields.count == 1 && fields[0].kind == .one && !fields[0].options.isEmpty }

    /// A tool that only wants a yes: "Allow Claude to use TextEdit?"
    static let yes = [Field(id: "ok", kind: .one, options: [Option(label: "Allow", value: "allow")])]
    /// A permission, a secret or a page to sign in on: only you can give these, so they wait for you however long it takes.
    var onlyYou: Bool { link != nil || fields == Self.yes || fields.contains(where: \.hidden) }

    // MARK: reading what was asked

    /// Claude Code's AskUserQuestion. Its answers are keyed by the question's own words.
    static func claude(_ input: JSON) -> AskForm? {
        let list = (input.a("questions") as? [JSON]) ?? []
        let fields = list.compactMap { q -> Field? in
            guard let text = q.s("question"), !text.isEmpty else { return nil }
            let options = ((q.a("options") as? [JSON]) ?? []).compactMap { o in o.s("label").map { Option(label: $0, detail: o.s("description") ?? "") } }
            return Field(id: text, title: q.s("header") ?? "", question: text, kind: options.isEmpty ? .text : q.b("multiSelect") == true ? .many : .one,
                         options: options, other: true)
        }
        return fields.isEmpty ? nil : AskForm(fields: fields)
    }

    /// Codex's request_user_input.
    static func codex(_ p: JSON) -> AskForm? {
        let list = (p.a("questions") as? [JSON]) ?? []
        let fields = list.compactMap { q -> Field? in
            guard let id = q.s("id") else { return nil }
            let options = ((q.a("options") as? [JSON]) ?? []).compactMap { o in o.s("label").map { Option(label: $0, detail: o.s("description") ?? "") } }
            return Field(id: id, title: q.s("header") ?? "", question: q.s("question") ?? "",
                         kind: options.isEmpty ? (q.b("isSecret") == true ? .secret : .text) : .one, options: options, other: q.b("isOther") != false,
                         secret: q.b("isSecret") == true ? true : nil)
        }
        return fields.isEmpty ? nil : AskForm(fields: fields)
    }

    /// What Codex asks while it goes on working (request_user_input_async): it comes as a message with questions in it,
    /// and the answer goes back as a message of yours.
    static func later(_ questions: [JSON]) -> AskForm? {
        let fields = questions.enumerated().compactMap { i, q -> Field? in
            guard let t = q.s("title"), !t.trimmed.isEmpty else { return nil }
            let options = ((q.a("options") as? [String]) ?? []).map { Option(label: $0) }
            return Field(id: "q\(i)", question: t, kind: options.isEmpty ? .text : .one, options: options, other: true)
        }
        return fields.isEmpty ? nil : AskForm(fields: fields)
    }

    /// The answers as you would write them, each after its question.
    func spoken(_ a: [String: [String]]) -> String {
        fields.compactMap { f in
            guard let v = a[f.id]?.joined(separator: ", "), !v.trimmed.isEmpty else { return nil }
            return (f.question.isEmpty ? f.title : f.question) + "\n" + v
        }.joined(separator: "\n\n")
    }

    /// What an MCP server asks (elicitation): a flat schema of texts, numbers, choices and switches.
    static func schema(_ schema: JSON, message: String, order: [String] = []) -> AskForm {
        let props = schema.d("properties") ?? [:]
        let must = Set((schema.a("required") as? [String]) ?? [])
        let names = order.filter { props[$0] != nil } + props.keys.filter { !order.contains($0) }.sorted { a, b in
            must.contains(a) != must.contains(b) ? must.contains(a) : a < b
        }
        func options(_ s: JSON) -> [Option] {
            if let list = (s.a("oneOf") ?? s.a("anyOf")) as? [JSON] {
                return list.compactMap { o in o.s("const").map { Option(label: o.s("title") ?? $0, detail: o.s("description") ?? "", value: $0) } }
            }
            let values = (s.a("enum") as? [String]) ?? [], shown = (s.a("enumNames") as? [String]) ?? []
            return values.enumerated().map { i, v in Option(label: i < shown.count ? shown[i] : v, value: v) }
        }
        let fields = names.compactMap { name -> Field? in
            guard let s = props[name] as? JSON else { return nil }
            var f = Field(id: name, title: s.s("title") ?? name, question: s.s("description") ?? "", required: must.contains(name))
            f.options = options(s)
            switch s.s("type") ?? "string" {
            case "boolean": f.kind = .yesNo
            case "integer": f.kind = .whole
            case "number": f.kind = .number
            case "array": f.kind = .many; f.options = options(s.d("items") ?? [:])
            default: f.kind = f.options.isEmpty ? (s.s("format") == "password" ? .secret : .text) : .one
            }
            if let d = s["default"], !(d is NSNull) {
                if let l = d as? [String] { f.start = l }
                else if f.kind == .yesNo { f.start = [(d as? Bool) == true ? "true" : "false"] }
                else { f.start = ["\(d)"] }
            }
            return f
        }
        return AskForm(message: message, fields: fields)
    }

    // MARK: writing the answer

    /// Nothing required is empty, and numbers are numbers.
    func complete(_ a: [String: [String]]) -> Bool {
        fields.allSatisfy { f in
            let v = (a[f.id] ?? []).map(\.trimmed).filter { !$0.isEmpty }
            if v.isEmpty { return !f.required || f.kind == .yesNo }
            switch f.kind {
            case .number: return Double(v[0]) != nil
            case .whole: return Int(v[0]) != nil
            default: return true
            }
        }
    }

    /// For Claude Code: the question's words to the answer, several picks joined as its own window does.
    func byQuestion(_ a: [String: [String]]) -> [String: String] {
        var out: [String: String] = [:]
        for f in fields { if let v = a[f.id], !v.isEmpty { out[f.id] = v.joined(separator: ", ") } }
        return out
    }

    /// For Codex: each question's answers.
    func byId(_ a: [String: [String]]) -> JSON {
        var out: JSON = [:]
        for f in fields { out[f.id] = ["answers": a[f.id] ?? []] }
        return out
    }

    /// For an MCP server: values of the types its schema named.
    func typed(_ a: [String: [String]]) -> JSON {
        var out: JSON = [:]
        for f in fields {
            let v = a[f.id] ?? f.start
            switch f.kind {
            case .yesNo: out[f.id] = v.first == "true"
            case .many: if !v.isEmpty || f.required { out[f.id] = v }
            case .number: if let n = v.first.flatMap({ Double($0.trimmed) }) { out[f.id] = n }
            case .whole: if let n = v.first.flatMap({ Int($0.trimmed) }) { out[f.id] = n }
            default: if let t = v.first, !t.isEmpty { out[f.id] = t }
            }
        }
        return out
    }

    /// In one line, for the row once it is answered.
    func summary(_ a: [String: [String]]) -> String {
        let parts = fields.compactMap { f -> String? in
            guard let v = a[f.id], !v.isEmpty, !f.hidden else { return nil }
            let names = v.map { x in f.options.first { $0.sent == x }?.label ?? (f.kind == .yesNo ? (x == "true" ? "yes" : "no") : x) }
            return fields.count == 1 ? names.joined(separator: ", ") : (f.title.isEmpty ? f.id : f.title) + ": " + names.joined(separator: ", ")
        }
        return parts.joined(separator: " · ").replacingOccurrences(of: "\n", with: " ").clipped(200)
    }

    /// What an agent hears when nobody is there to answer.
    static let nobody = "Nobody is watching this session, so the question can't be answered. Decide it yourself, take the most sensible option, and say in your report which one you took and why."
    static let skipped = "The user skipped this question. Go on with your best judgment, or leave out what depends on it."
    /// Nobody was there for five minutes (Goals.decide). It heard that you skipped it, took that for a no and dropped the work (26 Dec 2026).
    static let unanswered = "Nobody has answered this yet. The user may not have seen it: they neither skipped nor declined it, so take it for neither a yes nor a no. Do what is safe without the answer, leave what depends on it, and ask again at the end of your report."
    /// Nobody has answered for half a minute, and the question stays open (ClaudeEngine.goOnWithout).
    static let meanwhile = "Nobody has answered this yet. The question stays open in the chat, and the answer will reach you as a message from the user. Until then go on with everything that doesn't depend on it. Don't decide it yourself and don't ask it again. When nothing else is left to do, end your turn with one line that says what you still wait for."
    /// You wrote in the chat while its question held it up (AgentSession.wroteInstead).
    static let wrote = "The user wrote to you instead of picking an answer here. Their message comes right after this. Read it first: it may be the answer. If it isn't, go on with what doesn't depend on this question, and ask it again at the end of your report if you still need it."
    /// What its agent hears when a question ends without an answer: that you skipped it only when you did.
    static func declined(_ item: TItem?) -> String { item?.meta["wrote"] != nil ? wrote : item?.meta["unanswered"] == nil ? skipped : unanswered }
}

extension TItem {
    /// It waits for your answer, and the agent with it.
    var blocks: Bool { kind == .permission && status == "pending" && meta["later"] == nil }
    /// A question the agent didn't stop for: it stays until you answer it, whatever the agent does meanwhile.
    var asksLater: Bool { kind == .permission && status == "pending" && meta["later"] != nil && meta["inherited"] != "1" }
    /// A browser tool's password window stands open for you while the agent works on.
    var wantsPassword: Bool { kind == .tool && status == "running" && meta["server"] == "1" && ToolStyle.serverTool(toolName)?.tool == "fill_password" }
}

extension AgentSession {
    /// Your answer to a question in the chat; nil skips it.
    func reply(_ item: TItem, _ answers: [String: [String]]?) {
        if answers != nil { madeYours() }
        // (The card may have been drawn a moment before the agent went on.)
        let item = index(of: item.id).map { items[$0] } ?? item
        guard item.meta["later"] != nil else { engine?.answer(item.id, answers); return }
        guard let form = AskForm.read(item), index(of: item.id).map({ items[$0].asksLater }) == true else { return }
        mutate(item.id) { $0.status = answers == nil ? "denied" : "answered"; $0.text = answers.map(form.summary) ?? "" }
        asksLater.remove(item.id)
        let text = answers.map(form.spoken) ?? ""
        if !text.isEmpty { Task { await AppModel.shared.sessions.send(self, text, answers: true) } }
        AppModel.shared.sessions.save()
    }

    /// You wrote instead of picking: the agent's own question closes, and your words are what it reads next. They stood unread until the
    /// card was answered. What a tool asks, and what needs your yes, still waits for your click.
    func wroteInstead() {
        for it in recent(60) where it.blocks && it.toolName == nil && it.meta["ask"] != nil {
            mutate(it.id) { $0.meta["wrote"] = "1" }
            engine?.answer(it.id, nil)
            mutate(it.id) { if $0.status == "denied" { $0.text = "You wrote instead of picking an answer" } }
        }
    }

    /// Password windows that stand open for you. To its program they are background work, but they wait for you.
    var openWindows: Int { asksLater.filter { id in index(of: id).map { items[$0].wantsPassword } ?? false }.count }

    /// The conversation went on without the answer: the questions it had left open close.
    func closeLater() {
        for id in asksLater { mutate(id) { if $0.asksLater { $0.status = "stopped" } } }
        // A password window isn't closed by what you write.
        asksLater = asksLater.filter { id in index(of: id).map { items[$0].wantsPassword } ?? false }
    }

    /// Works on its own: a sub-session its parent's agent reads (until you write in it), a fan-out run, a job's thread. A question
    /// there would wait for ever.
    var unattended: Bool { startedByAgent && !yours || kind == .fan || AppModel.shared.jobs.job(thread: self) != nil || AppModel.shared.jobs.finding(self) != nil }
}

// MARK: - The card

/// What waits for your answer in a chat: a soft block on the page, no border and no color of its own.
struct AskBlock<Content: View>: View {
    var apart: CGFloat = 10
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: apart) { content }
            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.soft))
    }
}

/// An answer on a line of its own, a hairline over it: a click on it is the answer. `mark` is what shows whether it is
/// chosen, where more than a click is needed.
struct AskRow: View {
    let title: String
    var detail = ""
    var mark: String? = nil
    var strong = false
    /// Its shortcut, at the line's end.
    var key = ""
    var help = ""
    let pick: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: pick) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                if let mark { Image(systemName: mark).font(.system(size: 13)).foregroundStyle(strong ? Theme.text1 : Theme.text3) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: strong ? .semibold : .regular)).foregroundStyle(enabled ? Theme.text1 : Theme.text3)
                    if !detail.isEmpty { Text(detail).font(.system(size: 12)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 8)
                if !key.isEmpty { Text(key).font(.system(size: 12)).foregroundStyle(Theme.text3).fixedSize() }
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, 8)
            // The fill under the pointer is a little wider than the text, which stays on the block's left edge.
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering && enabled ? Theme.hover : .clear).padding(.horizontal, -8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { Hairline().opacity(hovering ? 0 : 1) }
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityAddTraits(mark != nil && strong ? .isSelected : [])
    }
}

/// An agent's question in the chat. One question with choices is answered with a click; anything longer has a button.
struct QuestionCard: View {
    let item: TItem
    let session: AgentSession
    @AppStorage(Prefs.textSize) private var textSize = 15.0
    @State private var answers: [String: [String]] = [:]
    @State private var own: [String: String] = [:]
    @State private var opened = false
    /// The cursor is in a field of this card.
    @FocusState private var writing: Bool
    @ObservedObject private var bus = ComposerBus.shared
    /// ⌘Return and Esc answer this card, but not while the message box has something in it (PermissionCard).
    private var keys: Bool { writing || !bus.typing(beside: session.id) }

    var body: some View {
        if let form = AskForm.read(item), item.status == "pending" { card(form) } else { done }
    }

    private func card(_ form: AskForm) -> some View {
        AskBlock(apart: form.fields.count > 1 ? 16 : 10) {
            HStack(spacing: 8) {
                Text(item.toolName.map { "\($0) asks" } ?? "\(session.provider.short) asks").foregroundStyle(Theme.text2)
                if item.meta["later"] != nil { Text("It goes on working meanwhile").foregroundStyle(Theme.text3).lineLimit(1) }
                Spacer(minLength: 0)
                WordButton(title: "Skip", help: "The agent goes on without an answer" + (keys ? " (esc)" : "")) { session.reply(item, nil) }
                    .keyboardShortcut(keys ? KeyboardShortcut(.escape, modifiers: []) : nil).padding(.trailing, -7)
            }
            .font(.system(size: 12)).frame(height: 20)
            if !form.message.isEmpty { Text(form.message).font(.system(size: textSize)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            ForEach(form.fields) { f in field(f, form) }
            if let link = form.link, let u = URL(string: link) {
                HStack(spacing: 6) {
                    InkWord(title: opened ? "Done" : "Open \(u.host ?? "the page")", help: opened ? "Tells the agent you finished there" : link) {
                        if opened { session.reply(item, [:]) } else { Browsers.open(u); opened = true }
                    }
                    if opened { WordButton(title: "Open again", help: link) { Browsers.open(u) } }
                }
                .padding(.bottom, 4)
            } else if !form.oneClick || !(own[form.fields[0].id] ?? "").trimmed.isEmpty {
                InkWord(title: "Answer", help: keys ? "⌘ Return" : "") { session.reply(item, gathered(form)) }
                    .keyboardShortcut(keys ? KeyboardShortcut(.return, modifiers: .command) : nil)
                    .disabled(!form.complete(gathered(form)))
                    .padding(.bottom, 4)
            }
        }
        .onAppear { for f in form.fields where !f.start.isEmpty && answers[f.id] == nil { answers[f.id] = f.start } }
    }

    @ViewBuilder private func field(_ f: AskForm.Field, _ form: AskForm) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            // The question says it; its short title only where there is none.
            if f.kind != .yesNo, !(f.question.isEmpty && f.title.isEmpty) {
                (Text(f.question.isEmpty ? f.title : f.question).font(.system(size: textSize, weight: .semibold)).foregroundStyle(Theme.text1)
                    + Text(f.required || form.fields.count == 1 ? "" : "  if you like").font(.system(size: 12)).foregroundStyle(Theme.text3))
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            switch f.kind {
            case .one, .many:
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(f.options, id: \.self) { o in
                        let on = (answers[f.id] ?? []).contains(o.sent)
                        AskRow(title: o.label, detail: o.detail, mark: form.oneClick ? nil : f.kind == .many ? (on ? "checkmark.square.fill" : "square") : (on ? "largecircle.fill.circle" : "circle"), strong: on) { pick(o, f, form) }
                    }
                    if f.other {
                        Group {
                            if f.hidden { SecureField("Something else", text: typed(f.id), prompt: Text("")) }
                            else { TextField("Something else", text: typed(f.id), prompt: Text(""), axis: .vertical).lineLimit(1...4) }
                        }
                            .focused($writing)
                            .textFieldStyle(.plain).font(.system(size: 13)).hint("Something else", own[f.id]?.isEmpty != false).padding(.vertical, 8)
                            .overlay(alignment: .top) { Hairline() }
                            .onSubmit { if form.complete(gathered(form)) { session.reply(item, gathered(form)) } }
                    }
                }
            case .yesNo:
                Toggle(isOn: Binding(get: { answers[f.id]?.first == "true" }, set: { answers[f.id] = [$0 ? "true" : "false"] })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(f.title).font(.system(size: 13)).foregroundStyle(Theme.text1)
                        if !f.question.isEmpty { Text(f.question).font(.system(size: 12)).foregroundStyle(Theme.text2) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch).controlSize(.mini).tint(Theme.ink)
            case .secret:
                // A secret goes from here to the program that asked, and nowhere else: never into the chat or a file.
                SecureField("Only sent to \(item.toolName ?? "the agent")", text: value(f.id)).textFieldStyle(.roundedBorder).focused($writing).frame(maxWidth: 360)
            case .text, .number, .whole:
                TextField(f.kind == .text ? "Your answer" : "A number", text: value(f.id), axis: f.kind == .text ? .vertical : .horizontal)
                    .textFieldStyle(.roundedBorder).lineLimit(1...6).focused($writing).frame(maxWidth: f.kind == .text ? .infinity : 160)
            }
        }
    }

    private func typed(_ id: String) -> Binding<String> {
        Binding(get: { own[id] ?? "" }, set: { own[id] = $0; session.answering = Date() })
    }

    private func value(_ id: String) -> Binding<String> {
        Binding(get: { answers[id]?.first ?? "" }, set: { answers[id] = [$0]; session.answering = Date() })
    }

    private func pick(_ o: AskForm.Option, _ f: AskForm.Field, _ form: AskForm) {
        session.answering = Date()
        if f.kind == .many {
            var now = answers[f.id] ?? []
            if let i = now.firstIndex(of: o.sent) { now.remove(at: i) } else { now.append(o.sent) }
            answers[f.id] = now
            return
        }
        answers[f.id] = [o.sent]
        own[f.id] = nil
        if form.oneClick { session.reply(item, [f.id: [o.sent]]) }
    }

    /// The picks, and what was typed instead of (one) or beside (many) them.
    private func gathered(_ form: AskForm) -> [String: [String]] {
        var out = answers
        for f in form.fields where f.other {
            let mine = (own[f.id] ?? "").trimmed
            guard !mine.isEmpty else { continue }
            out[f.id] = f.kind == .many ? (out[f.id] ?? []) + [mine] : [mine]
        }
        return out
    }

    private var done: some View {
        let q = AskForm.read(item)?.line ?? ""
        let text: String
        switch item.status {
        case "answered": text = "You answered" + (item.text.isEmpty ? "" : ": " + item.text)
        case "denied": text = item.text.isEmpty ? "You skipped the question" : item.text
        default: text = "The question was closed"
        }
        return NoteRow(text: text, symbol: "questionmark.bubble").help(q)
    }
}

// MARK: - Pictures from tools

/// The pictures a tool gives back (a computer-use screenshot, a page's picture): taken out of the message where it
/// arrives, off the main thread, and kept as files. They came as megabytes of encoded text: Codex's was shown as that
/// text, cut at 30,000 letters, and Claude Code's was left out.
enum ToolImages {
    static var folder: URL { Paths.support.appendingPathComponent("tool-images", isDirectory: true) }

    /// `m` with each encoded picture replaced by the file it was saved to (`path`).
    static func lift(_ m: JSON) -> JSON { (walk(m, depth: 0) as? JSON) ?? m }

    private static func walk(_ v: Any, depth: Int) -> Any {
        guard depth < 12 else { return v }
        if let list = v as? [Any] { return list.map { walk($0, depth: depth + 1) } }
        guard var o = v as? JSON else { return v }
        let type = o["type"] as? String
        if type == "image" {
            // Claude Code: {source: {type: base64, media_type, data}}. MCP, and so Codex: {data, mimeType}.
            let src = o["source"] as? JSON
            if let data = (src?["data"] ?? o["data"]) as? String, data.count > 60 {
                var out: JSON = ["type": "image"]
                if let p = save(data) { out["path"] = p }
                return out
            }
        }
        if type == "imageGeneration", let data = o["result"] as? String, data.count > 200 {
            o["result"] = nil
            if o["savedPath"] == nil, let p = save(data) { o["savedPath"] = p }
            return o
        }
        for (k, x) in o where x is [Any] || x is JSON { o[k] = walk(x, depth: depth + 1) }
        return o
    }

    /// What this run has kept, by what is in it: an agent that reads the same picture again gets the file it has. Its bytes stay in
    /// the conversation, so they came again with every read, and each time as one more file (26 Dec 2026).
    nonisolated(unsafe) private static var kept: [String: String] = [:]
    private static let lock = NSLock()

    /// Kept at 1,800 points at most, as a JPEG: a screen's picture is a few megabytes, and an agent using the Mac
    /// takes one at every step.
    static func save(_ base64: String) -> String? {
        guard let d = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else { return nil }
        let key = SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
        if let p = lock.withLock({ kept[key] }), FileManager.default.fileExists(atPath: p) {
            // In use again: not the next one to go.
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: p)
            return p
        }
        guard let src = CGImageSourceCreateWithData(d as CFData, nil),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                     kCGImageSourceThumbnailMaxPixelSize: 1800] as CFDictionary) else { return nil }
        let clear = ![CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(img.alphaInfo) && d.count < 400_000
        let rep = NSBitmapImageRep(cgImage: img)
        guard let out = clear ? rep.representation(using: .png, properties: [:]) : rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72]) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let u = folder.appendingPathComponent("\(Attachments.stamp())-\(UUID().uuidString.prefix(6)).\(clear ? "png" : "jpg")")
        guard (try? out.write(to: u)) != nil else { return nil }
        lock.withLock { kept[key] = u.path }
        return u.path
    }

    /// A tool result's words and pictures: a text, or a list of blocks.
    static func read(_ content: Any?) -> (text: String, images: [String]) {
        if let s = content as? String { return (s, []) }
        guard let blocks = content as? [Any] else { return ("", []) }
        var text: [String] = [], images: [String] = []
        for case let b as JSON in blocks {
            if let t = b.s("text") { text.append(t) }
            else if b.s("type") == "image" { if let p = b.s("path") { images.append(p) } else { text.append("[a picture that couldn't be read]") } }
            else if let r = b.d("resource") { text.append(r.s("text") ?? r.s("uri") ?? "") }
            else if let u = b.s("uri") { text.append(u) }
        }
        return (text.joined(separator: "\n"), images)
    }

    /// Pictures over a month old go: they are a tool's working material, not your files. Beyond `most` bytes together the oldest go too,
    /// and with less than 5 GB free on the disk beyond `tight`; never one of the last hour, which an agent may be looking at. By age
    /// alone they took 4.7 GB within days, on a disk that was nearly full (26 Dec 2026).
    static func tidy(days: Double = 30, most: Int = 500_000_000, tight: Int = 200_000_000, in dir: URL = ToolImages.folder, free: Int64? = nil, now: Date = Date()) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys))) ?? []
        let all = files.compactMap { (u: URL) -> (url: URL, day: Date, size: Int)? in
            guard let v = try? u.resourceValues(forKeys: keys), v.isRegularFile == true, let day = v.contentModificationDate else { return nil }
            return (u, day, v.fileSize ?? 0)
        }
        let room = (free ?? CLIUpdate.freeBytes(at: dir.path) ?? .max) < 5_000_000_000 ? min(most, tight) : most
        var sum = all.reduce(0) { $0 + $1.size }
        for f in all.sorted(by: { $0.day < $1.day }) {
            let age = now.timeIntervalSince(f.day)
            guard age > days * 86_400 || sum > room && age > 3600 else { break }
            try? FileManager.default.removeItem(at: f.url)
            sum -= f.size
        }
    }
}
