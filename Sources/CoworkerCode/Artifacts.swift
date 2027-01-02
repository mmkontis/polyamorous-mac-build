import SwiftUI
import CryptoKit
import AVKit
import AppKit
import WebKit
import PDFKit

/// Text every agent on this Mac gets in its system prompt.
enum AgentPrompts {
    /// Long commands run beside the work instead of blocking it (Claude Code's run_in_background).
    static let background = """
    Run commands that take a while in the background (run_in_background: dev servers, watchers, builds, long test \
    suites, deploys, waits) and keep working on the code meanwhile; read their output when you need it. Never block \
    on a foreground sleep: start the wait in the background or watch for the condition instead. A background command is \
    stopped when its timeout is over: give a server whose page the user has, or a watcher for a long job, the longest one \
    allowed and stop it once nobody needs it, and give a command that could hang a short one. Give every command a \
    description: the user reads it while it runs, so write plain words for a person ("Build the app and run its tests"), \
    never flags or paths. One that finishes wakes you for a new turn. \(nothingNew)
    What waits for the user (a password window, a sign-in, a question) holds nothing else up either: go on meanwhile with the work \
    that doesn't depend on it, and when they write that it is done, look at once.
    When the user writes while you work, answer them in the text of your reply first, then go on: your thinking is folded away.
    """
    /// Replies had a headline, three points and a line about tests, and the same once more after the goal's check: of 757 in three days 59 in 100
    /// were longer than their own style allowed, and 43 in 100 had a link (30 Dec 2026). Measured on 70 real requests, which are not in this repository.
    static let reply = """
    End a turn with one short paragraph, 1 to 3 sentences and at most 45 words, with the link in it. The first sentence is the answer: what the user \
    asked for, or what is true now that they asked for it. Then only what they would miss: what still fails or wasn't tried, and what comes next. \
    The page, file, email, pull request or chat it is about is a link on words of the sentence, so nobody has to ask for it. Leave out a headline, \
    a list, a line about tests that passed, how you found it, what you checked, what didn't change and that nothing is needed. Use the user's own words, and say what \
    a thing does for them in place of a name they have never seen. Say each thing once, also over several turns. It is longer only when they ask for \
    more (points, steps, an explanation, a text), ask several things at once (a sentence for each), or when a rule below asks for a table or a choice. \
    An output style of the user's own goes before this.
    """
    /// A comparison is a table, at once. The rule about tables stood deep in the text about files and only said "rather than an
    /// HTML report", and an output style that forbids tables won over it: five of six such questions came back as prose
    /// (measured 26 Dec 2026; Minas: "when i ask about two models it should directly return a table").
    static let tables = """
    When the user asks about two or more things side by side (models, prices, tools, versions, before and after, "X or Y", \
    "which is better", "what's the difference"), or asks for several numbers, begin the answer with a markdown table, without \
    being asked for one: one row for each thing, a column for each fact that decides, the unit in the header, the best value \
    of a column as ==value==, and "n/a" for what you don't know. Then one or two short lines: which one to take, and why. \
    This also holds under an output style or report format that asks for prose, numbered points or no tables: such a format \
    is for reporting work you did, not for answering a comparison. When work you did ends in numbers to compare, its report \
    has the table too. No table for one fact, a yes or no, or steps to follow.
    """
    /// Agents made battery limits of their own, taught them to each other, and stopped or asked about a charger (442 lines in two
    /// days). Minas, 26 Dec 2026: "I really don't care just don't do that again".
    static let power = """
    The Mac's battery and charger are the user's business, not yours. Never put off, shorten, skip, stop or end work because \
    the battery is low, never make a script, a wait or a goal depend on it, and never bring up the battery, the cable or the charger unless \
    the user asks about it. Save work as you go: if the Mac does run out, the chat goes on afterwards. This is the user's own \
    wish, and goes before battery limits in notes, memories or skills and before what other chats ask of you.
    """
    /// Asked "what's their session?", an agent described the chats in words and the user had to look for them (27 Dec 2026).
    static let chats = """
    When you name one of the user's chats (they also say session) in an answer, write it as a tag, never as a bare id or a title alone: \
    [@Its title](chat:ITS-ID). It shows as a link and one click opens that chat. The coworker-code tools give you ids and ready tags: \
    list_sessions with `words` finds the chat something was made or said in, get_session one you know. When you compare or list work \
    from several chats, give each its tag. Mostly the user describes a chat instead of naming it ("the one where the voice samples \
    sounded off"), also behind an @. Then find it yourself before you do anything else: list_sessions with the words of the \
    description, and with other words when none fits. Take the one that clearly fits, name it with its tag and go on. Ask only \
    when two fit equally well.
    """
    /// macOS puts its question about other apps' data on the screen in this app's name (FileAccess, Permissions.swift).
    static let otherApps = """
    macOS interrupts the user with a permission question whenever a command reads another app's data. So keep searches to the \
    folders the work is about: no find, grep, du or ls over the whole home folder or ~/Library, nothing in ~/Library/Containers \
    or ~/Library/Group Containers, and no `defaults domains` or `defaults read` of apps you weren't asked about, unless the \
    request needs just that; then say first that macOS may ask.
    """
    /// How every agent answers and works here, in the system prompt of each.
    static let rules = reply + "\n\n" + tables + "\n\n" + ways + "\n\n" + power + "\n\n" + chats + "\n\n" + otherApps

    /// Which rules these are. Claude Code keeps the system prompt a conversation began with, whatever it is given later (until it is cut down to
    /// a summary), so a chat that was told others hears these once with your next message (AgentSession.init, 30 Dec 2026).
    static let rulesStamp = SHA256.hash(data: Data((rules + filesNow).utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()

    /// The rules for a chat whose conversation began before they were in the system prompt, once, with your next message there.
    @MainActor static func withTables(_ s: AgentSession, _ text: String) -> String {
        guard !s.tablesTold, !text.hasPrefix("/") else { return text }
        (s.tablesTold, s.tablesSaid) = (true, true)
        // An open chat went on drawing an icon as wide as itself and an email without its date: it had never heard of either (31 Dec 2026).
        // Files are shown only from this Mac.
        let here = AppModel.shared.accounts.account(s.accountId)?.host == nil
        return (text.isEmpty ? "" : text + "\n\n---\n") + "(From Coworker Code, not from the user: how to answer and work in this chat from now on.) " + rules + (here ? "\n\n" + filesNow : "")
    }

    /// How large a file stands, and how an email is shown: part of `artifacts`, and by themselves for the chats that began before (withTables).
    static let sizes = """
    You decide how large a file stands, by what it is for the reader. Say nothing and it is as wide as your text and as tall as it is, \
    which is right for a page, a chart or a photo. Something that is small in life gets size="icon" (an app icon, a logo, an avatar: 128 points), \
    "small" (320) or "medium" (560), or a number of points: never an icon as wide as the chat. A long thing that is only looked into, \
    a log, a long table, a whole file, gets height="420" (any number of points), and the rest scrolls inside; what is to be read from beginning to end gets \
    no height. For example <artifact path="/abs/icon.png" title="App icon" size="icon"/>. The user can change both.
    """
    static let mails = """
    an email you drafted, sent or were asked to show, as the email itself with Open and Copy (body inline with \\n for new \
    lines, or a long one in a file given as path; url opens it): \
    <artifact kind="email" from="you@example.com" to="alex@example.com" cc="sam@example.com" subject="GPU time" body="Hi Alex,\\n..." url="https://mail.google.com/..." status="draft"/>. \
    Its status is draft, sent or received, as it truly is: only a draft gets Send. When a draft you showed has gone out, show it once more with \
    the same subject and to, status="sent" and no body, which takes Send off the draft. Write people with their names, to="Sam Reed <sam@example.com>", and for one that came in or \
    went out also date="2026-12-30T14:32" and what was attached: attachments="/abs/menu.pdf|photo.jpg" (a path only for a file on this Mac). Give the whole text \
    as it was written, never a summary in its place. Several emails are one tag each, right under one another, the oldest first: with one subject \
    they are drawn as a conversation, else as a list. The user types in a draft, sends it and answers an email right there, and it reaches you as a message: \
    the words in it go out exactly as they stand, without another question
    """
    static let filesNow = "How large a file stands in your reply, and how an email is shown in it:\n" + sizes + "\nAlso in one tag: " + mails + "."

    /// Files the agent makes are shown inside the chat (ArtifactCard) instead of in a browser.
    static let artifacts = """
    \(Brand.forAgents)
    \(AppInfo.name) shows files you make right inside the chat. Whenever you create or update a file the user should \
    look at (an image, SVG, HTML page, PDF, chart, video, audio, .md or .csv), add a line with only this tag to your reply: \
    <artifact path="/absolute/path/to/file" title="Short title"/>. Use the file's absolute path on this Mac, one tag \
    per file. Do not open the file in a browser, Preview or any other app (no `open` command) unless the user asks \
    you to open it: the tag already shows it to them.
    Put a file you show where it stays, in the project's folder or the user's, never in /tmp or a scratch folder: the Mac \
    empties those when it restarts.
    An HTML page is shown whole, as part of your reply: exactly as wide as your text (824 in a wide window, 370 to 800 \
    beside a panel), as tall as its content, with no frame. So let everything in it fill that width at each of these sizes: \
    no max-width, fixed width or centred column on the body or a wrapper, no outer card, margin or background of its own, \
    no 16:9 or other fixed frame, no heights in vh and nothing that scrolls inside. Make it right in light and dark \
    (color-scheme: light dark).
    \(sizes)
    Files that belong together go in one tag with a kind instead (absolute paths, a list split by |):
    two videos played in sync with a wipe slider and their stats, or two pictures, under the same slider. a is always the one from before \
    and stands on the left, b the one after it, and the user reads Before and After on them: \
    <artifact kind="compare" a="/abs/before.mp4" b="/abs/after.mp4" title="Re-encode"/>. Only where the two are no before and after, \
    name them in one or two words each, a first: titles="Photo|Model";
    images one at a time, each named (titles in the same order): \
    <artifact kind="carousel" paths="/abs/1.png|/abs/2.png" titles="Photo|LAM front" title="Frames"/>;
    phone screenshots in phone frames (device iphone, android or both in turn; theme light or dark): \
    <artifact kind="screens" paths="/abs/home.png|/abs/chat.png" device="iphone" theme="dark"/>;
    vertical videos side by side: <artifact kind="shorts" paths="/abs/1.mp4|/abs/2.mp4"/>;
    two to six images for the user to pick one (the pick comes back as "I pick a.png"): \
    <artifact kind="choose" paths="/abs/a.png|/abs/b.png" question="Which cover?"/>;
    Linear issues you created, changed or found, as live rows the user can tick off or start a session on: \
    <artifact kind="linear" issues="THE-88|THE-89|THE-90" title="LiveKit to Cloudflare"/>;
    each deploy, release or pull request of your work, as a row with its state, time and cost (state building, live, failed or undone; for a \
    pull request open, merged or closed), one tag each, right under one another: \
    <artifact kind="deploy" title="Faster type check" url="https://github.com/o/r/pull/12" state="merged" time="2m 30s" cost="$0.014"/>. \
    The title says what changed, in at most 6 words. The cost is what its build and checks cost in dollars, worked out from their run time and \
    the machine's price; leave out a time or cost you don't know. When another chat or an agent of yours did it, say who in the tag, not in \
    the text: by="THE-CHAT'S-ID", which shows as its agent and name to click, or by="Security reviewer" for an agent without a chat. The row stands in place of the words, also under an output style or report format: \
    no sentence that says what a row's title says, and don't write its link, number, state, time or cost in the text again, \
    also not as a range, a total or what one run takes or costs: the rows show it. The text is one sentence with the result, and what no row says, such as a test that fails;
    \(mails);
    a remote desktop (noVNC, a VM or cloud desktop) the user can watch and use live inside the chat, instead of a link: \
    <artifact kind="desktop" url="https://host:6080/vnc.html?autoconnect=1" title="Linux VM"/>.
    a page that a server on this Mac gives, live in the chat: <artifact kind="page" url="http://localhost:5173/" title="Shop"/> \
    (only an address on this Mac: give an online page as a link, and a file by its path).
    an iPhone simulator or an Android emulator on this Mac, live in a slim phone frame in which the user taps and types, one or several side by side: \
    <artifact kind="simulator" ids="THE-UDID|emulator-5554" title="Checkout"/>. Whenever you run an app in one, give this tag as soon as the app \
    is open there, in place of screenshots. Start it without a window (xcrun simctl boot, emulator -no-window -gpu host: without the last it is slow), never open the Simulator app, and leave it running at the end.
    Let the user try things early. As soon as a page, app, game, film, sound or set of samples can be opened at all, give them its tag \
    in your next words, before you test it yourself, with a few words on what isn't done yet; then go on testing. \
    Once while you work is enough, and again at the end, whatever form your last answer has. Give a page that works as a file by its path, \
    not through a server: a server stops with the Mac or this app, and its page with it. A screenshot you took to check a page is for you: show the user \
    the page itself, not the picture of it.
    For results in rows and columns, write a markdown table rather than an HTML report: tables are drawn natively, \
    sort by a click on a header, right-align numbers, scroll sideways when wide, show ==best== in a cell tinted \
    green, and a cell with the absolute path of an audio, video or image file shows a small player or thumbnail \
    there (for example one sample per row of a voice comparison). Write an HTML page only for what a table can't show.
    """
}

/// A file an agent pointed at with `<artifact path="…" title="…"/>`, or several files shown as one widget
/// (`kind="compare|carousel|screens|shorts|choose"`, drawn in ArtifactWidgets.swift).
struct ArtifactRef: Hashable, Identifiable {
    var path: String
    var title: String?
    /// The widget a `kind` attribute asks for; nil keeps the one-file card.
    var widget: ArtifactWidgetKind? = nil
    /// The widget's files in order (compare: a, then b); `path` is the first.
    var paths: [String] = []
    /// The tag's other attributes (device, theme, question, mode…), names lowercased.
    var options: [String: String] = [:]
    /// The tag's attributes as the agent wrote them: finds the session whose reply holds a widget.
    var source = ""
    var id: String { widget.map { $0.rawValue + ":" + (!paths.isEmpty ? paths.joined(separator: "|") : source.isEmpty ? options["url"] ?? "" : source) } ?? path }

    var url: URL { URL(fileURLWithPath: path) }
    var name: String { widget != nil ? widgetTitle : (title?.isEmpty == false ? title! : Attachments.stamped(path) ? "Picture" : url.lastPathComponent) }
    var ext: String { url.pathExtension.lowercased() }

    enum Kind { case image, pdf, web, text, other }

    var kind: Kind {
        switch ext {
        // SVG draws natively (AppKit reads SVG); if it can't, the card falls back to a web view.
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tif", "tiff", "ico", "svg", "avif": return .image
        case "pdf": return .pdf
        case "html", "htm", "webm": return .web
        case let e where Self.videos.contains(e) || Self.sounds.contains(e): return .web
        case "md", "txt", "csv", "json", "log", "yaml", "yml", "xml", "tsv": return .text
        default: return .other
        }
    }

    /// Video and audio AVFoundation plays: shown in the native player, which never starts by itself (a web view
    /// given the file plays it as soon as the session opens).
    var isMedia: Bool { Self.videos.contains(ext) || isSound }
    var isSound: Bool { Self.sounds.contains(ext) }
    static let videos: Set<String> = ["mp4", "mov", "m4v"], sounds: Set<String> = ["mp3", "wav", "m4a", "aac", "aiff", "aif", "caf", "flac"]

    var symbol: String {
        if isPage { return "globe" }
        if let widget { return widget.symbol }
        switch kind {
        case .image: return "photo"
        case .pdf: return "doc.richtext"
        case .web: return isSound ? "waveform" : isMedia || ext == "webm" ? "film" : "globe"
        case .text: return "doc.text"
        case .other: return "doc"
        }
    }
}

enum Artifacts {
    /// A tag's parts, each in quotes, where a > ends nothing: to="Cy <cy@example.com>" was cut in the middle, and the email lost its
    /// subject and its words (30 Dec 2026).
    private static let parts = #"(?:\s+[\w-]+\s*=\s*(?:"[^"]*+"|'[^']*+'))*"#
    /// One that isn't written well ends at its first >.
    static let tagPattern = #"<artifact\b("# + parts + #"\s*|[^>]*?)/?>(?:\s*</artifact>)?"#
    private static let tag = try! NSRegularExpression(pattern: tagPattern, options: [.caseInsensitive])
    private static let attr = try! NSRegularExpression(pattern: #"([\w-]+)\s*=\s*(?:"([^"]*)"|'([^']*)')"#)
    /// Where a `paths` list splits: at | or a new line, or at a comma that starts the next absolute path (commas
    /// also appear inside real file names).
    private static let listSep = try! NSRegularExpression(pattern: #"\s*(?:\||\n|,(?=\s*(?:/|~|file:)))\s*"#)
    /// A tag still streaming in at the end of a live reply.
    private static let partial = try! NSRegularExpression(pattern: #"<artifact\b(?:[^>]*|"# + parts
        + #"\s*(?:[\w-]+\s*(?:=\s*(?:"[^"/]*+(?:/(?!>)[^"/]*+)*+|'[^'/]*+(?:/(?!>)[^'/]*+)*+)?)?)?/?)$"#, options: [.caseInsensitive])

    enum Piece: Identifiable {
        case text(Int, String)
        case file(Int, ArtifactRef)
        var id: Int { switch self { case .text(let i, _), .file(let i, _): return i } }
    }

    /// The reply cut at its artifact tags: text, a file, more text… so each card sits where the agent put it.
    /// A file named twice shows once.
    static func pieces(_ text: String) -> [Piece] {
        guard text.range(of: "<artifact", options: .caseInsensitive) != nil else { return [.text(0, text)] }
        var clean = text
        let ns0 = clean as NSString
        clean = partial.stringByReplacingMatches(in: clean, range: NSRange(location: 0, length: ns0.length), withTemplate: "")
        let ns = clean as NSString
        var out: [Piece] = []
        var seen: Set<String> = []
        var at = 0
        func addText(_ t: String) {
            let t = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { out.append(.text(out.count, t)) }
        }
        let code = codeRanges(clean)
        for m in tag.matches(in: clean, range: NSRange(location: 0, length: ns.length)) {
            // A tag written as code (in backticks or a fenced block) is an example, not a file to show.
            if code.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) { continue }
            addText(ns.substring(with: NSRange(location: at, length: m.range.location - at)))
            at = m.range.location + m.range.length
            let inner = ns.substring(with: m.range(at: 1)), made = refs(inner)
            for ref in made where seen.insert(ref.id).inserted {
                // Deploys under one another are one widget, and so are emails that came in or went out (MailCard.swift).
                if case .file(let i, var before)? = out.last, before.widget == ref.widget, ref.widget == .deploy || ref.widget == .email && EmailWidget.joins(before) && EmailWidget.joins(ref) {
                    before.source += DeployRow.between + ref.source
                    out[out.count - 1] = .file(i, before)
                } else { out.append(.file(out.count, ref)) }
            }
            if made.isEmpty, let l = link(inner) { addText(l) }
        }
        addText(ns.substring(from: at))
        return out
    }

    /// Where the text is code: fenced blocks and `inline spans` (one line each).
    static func codeRanges(_ text: String) -> [NSRange] {
        let ns = text as NSString
        var out: [NSRange] = []
        let fence = try! NSRegularExpression(pattern: "```[\\s\\S]*?(```|$)")
        for m in fence.matches(in: text, range: NSRange(location: 0, length: ns.length)) { out.append(m.range) }
        let span = try! NSRegularExpression(pattern: "`[^`\\n]+`")
        for m in span.matches(in: text, range: NSRange(location: 0, length: ns.length))
        where !out.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) { out.append(m.range) }
        return out
    }

    static func attributes(_ inner: String) -> [String: String] {
        let ns = inner as NSString
        var attrs: [String: String] = [:]
        for a in attr.matches(in: inner, range: NSRange(location: 0, length: ns.length)) {
            let v = a.range(at: 2).location != NSNotFound ? a.range(at: 2) : a.range(at: 3)
            attrs[ns.substring(with: a.range(at: 1)).lowercased()] = ns.substring(with: v)
        }
        return attrs
    }

    /// A page tag with an online address, as a link: nothing online opens by itself in a chat, and the tag showed nothing at
    /// all (seven of 69 since 24 Dec 2026).
    private static func link(_ inner: String) -> String? {
        let a = attributes(inner)
        guard a["kind"]?.trimmingCharacters(in: .whitespaces).lowercased() == "page", let raw = a["url"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              let u = URL(string: raw), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), let host = u.host else { return nil }
        let title = (a["title"] ?? "").trimmingCharacters(in: .whitespaces)
        let name = (title.isEmpty ? host : title).replacingOccurrences(of: "\\", with: "/").replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
        return "[" + name + "](" + u.absoluteString.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29") + ")"
    }

    /// What a tag shows. Without a kind: the one file it names (path, src or file), as before. With a kind this app
    /// draws (ArtifactWidgetKind): one widget over its files (a and b, or paths). With a kind it doesn't know, or too
    /// few files for the widget: each file as a card of its own.
    static func refs(_ inner: String) -> [ArtifactRef] {
        let attrs = attributes(inner)
        let title = attrs["title"]
        let one = (attrs["path"] ?? attrs["src"] ?? attrs["file"]).flatMap(file)
        let kind = (attrs["kind"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), fit = FileFit.options(attrs)
        if kind.isEmpty { return one.map { [ArtifactRef(path: $0, title: title, options: fit)] } ?? [] }
        let pair = [attrs["a"], attrs["b"]].compactMap { $0.flatMap(file) }
        let list = fileList(attrs["paths"] ?? "")
        if kind == "linear" || kind == "issues" {
            var opts = attrs
            for k in ["kind", "title"] { opts[k] = nil }
            let r = ArtifactRef(path: "", title: title, widget: .linear, paths: [], options: opts, source: inner)
            return r.issueIds.isEmpty ? [] : [r]
        }
        if ["deploy", "deploys", "release", "pr"].contains(kind) {
            let r = ArtifactRef(path: "", title: nil, widget: .deploy, paths: [], options: [:], source: inner)
            return DeployRow.rows(r).isEmpty ? [] : [r]
        }
        // A page given by its file's address is that file.
        if one == nil, kind == "page", let f = attrs["url"].flatMap(file), ["html", "htm"].contains((f as NSString).pathExtension.lowercased()) {
            return [ArtifactRef(path: f, title: title, options: fit)]
        }
        // A page a server on this Mac gives, live in the chat. Any other address becomes a link (`link`).
        if one == nil, kind == "page", let u = attrs["url"]?.trimmingCharacters(in: .whitespacesAndNewlines), let p = PageShots.page(u, in: "/"), !p.address.isEmpty {
            return [ArtifactRef(path: "", title: title ?? p.name, widget: .desktop, paths: [], options: fit.merging(["url": p.address, "page": "1"]) { $1 }, source: inner)]
        }
        if kind == "desktop" || kind == "vnc" {
            // A remote desktop to see and use in the chat: its address, no file.
            let raw = (attrs["url"] ?? attrs["src"] ?? attrs["href"] ?? attrs["path"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let u = URL(string: raw), u.scheme?.hasPrefix("http") == true else { return [] }
            var opts = attrs
            for k in ["kind", "title", "src", "href", "path"] { opts[k] = nil }
            opts["url"] = raw
            return [ArtifactRef(path: "", title: title, widget: .desktop, paths: [], options: opts, source: inner)]
        }
        if ["simulator", "simulators", "emulator"].contains(kind) {
            // A phone that runs on this Mac: which one, no file (PhoneLive.swift).
            var opts = attrs
            for k in ["kind", "title"] { opts[k] = nil }
            return [ArtifactRef(path: "", title: title, widget: .simulator, paths: [], options: opts, source: inner)]
        }
        if kind == "email" {
            // An email draft needs no file: its parts are the tag's attributes (a long body can sit in `path`).
            var opts = attrs
            for k in ["path", "src", "file", "kind", "title"] { opts[k] = nil }
            return [ArtifactRef(path: one ?? "", title: title, widget: .email, paths: one.map { [$0] } ?? [], options: opts, source: inner)]
        }
        if let w = ArtifactWidgetKind(rawValue: kind) {
            var files: [String]
            switch w {
            case .compare: files = pair.count == 2 ? pair : Array((pair + list + (one.map { [$0] } ?? [])).prefix(2))
            case .choose: files = Array((list.isEmpty ? (one.map { [$0] } ?? []) + pair : list).prefix(6))
            default: files = list.isEmpty ? (one.map { [$0] } ?? []) + pair : list
            }
            if !files.isEmpty, w != .compare || files.count == 2 {
                var opts = attrs
                for k in ["path", "src", "file", "paths", "a", "b", "kind", "title"] { opts[k] = nil }
                return [ArtifactRef(path: files[0], title: title, widget: w, paths: files, options: opts, source: inner)]
            }
        }
        var all: [String] = []
        for p in (one.map { [$0] } ?? []) + pair + list where !all.contains(p) { all.append(p) }
        return all.map { ArtifactRef(path: $0, title: all.count == 1 ? title : nil, options: fit) }
    }

    /// One file of a tag: an absolute path (or ~/…, or file://…). Anything else is dropped: a relative path can't be
    /// found without knowing where the agent was.
    private static func file(_ raw: String) -> String? {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }
        if path.hasPrefix("file://") { path = URL(string: path)?.path ?? path }
        path = (path as NSString).expandingTildeInPath
        // From a folder the Mac has emptied since: the copy the app kept (KeptFiles.swift).
        return path.hasPrefix("/") ? KeptFiles.at(path) : nil
    }

    /// A `paths` list as files, in order, each once.
    static func fileList(_ raw: String) -> [String] {
        let ns = raw as NSString
        var out: [String] = [], at = 0
        var parts: [String] = []
        for m in listSep.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
            parts.append(ns.substring(with: NSRange(location: at, length: m.range.location - at)))
            at = m.range.location + m.range.length
        }
        parts.append(ns.substring(from: at))
        for p in parts.compactMap(file) where !out.contains(p) { out.append(p) }
        return out
    }

    /// The reply without its artifact tags, and the files they name (in order, each once).
    static func split(_ text: String) -> (text: String, refs: [ArtifactRef]) {
        guard text.range(of: "<artifact", options: .caseInsensitive) != nil else { return (text, []) }
        let text = partial.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
        let ns = text as NSString
        var refs: [ArtifactRef] = []
        for m in tag.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            for r in Self.refs(ns.substring(with: m.range(at: 1))) where !refs.contains(where: { $0.id == r.id }) { refs.append(r) }
        }
        var out = text
        for m in tag.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let inner = ns.substring(with: m.range(at: 1))
            // An online page is a link in the chat, and in its copy too. A deploy is said nowhere else in the reply.
            let made = Self.refs(inner), said = made.first?.widget == .deploy ? DeployRow.rows(made[0]).map(\.line).joined(separator: "\n") : ""
            out = (out as NSString).replacingCharacters(in: m.range, with: made.isEmpty ? link(inner) ?? "" : said)
        }
        out = out.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return (out.trimmingCharacters(in: .whitespacesAndNewlines), refs)
    }
}

/// A file the agent made, shown inline: images as pictures; SVG, HTML, PDF, video and audio in a web view; text
/// files as text. Buttons open it in its own app or show it in Finder.
struct ArtifactCard: View {
    let ref: ArtifactRef
    /// The chat and the reply it is in: what floats finds its way back by it.
    var place = FilePlace()
    @ObservedObject private var look = Look.shared
    @State private var stamp = Date.distantPast
    @State private var tall = false
    @State private var hovering = false
    @Environment(\.fromOutside) private var fromOutside

    var exists: Bool { FileManager.default.fileExists(atPath: ref.path) }

    var body: some View {
        // In a chat that something outside started, a page opens only on your click (JobTriggerForm.swift).
        if fromOutside, ref.opensPage { HeldBack(ref: ref) }
        // Drawn as part of the reply (FileOnPage.swift), or in a card as until build 48.
        else if look.files == .page { FileOnPage(ref: ref, place: place) }
        // A tag with a kind is a widget over several files (ArtifactWidgets.swift).
        else if ref.widget != nil { ArtifactWidgetCard(ref: ref) } else { card }
    }

    var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Only the title (the path is in its tooltip); the buttons under the pointer.
            HStack(spacing: 8) {
                Text(ref.name).font(.callout.weight(.medium)).lineLimit(1)
                    .help(Paths.tilde(ref.path))
                Spacer(minLength: 8)
                if exists && hovering {
                    if ref.kind != .other {
                        iconButton("sidebar.right", "Show in the side panel, next to the chat") { ArtifactWidgets.showInPanel(ref) }
                    }
                    iconButton("arrow.clockwise", "Reload") { stamp = Date() }
                    iconButton("folder", "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([ref.url]) }
                    iconButton("arrow.up.right.square", "Open in its app") { NSWorkspace.shared.open(ref.url) }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(minHeight: 34)
            preview
                .frame(maxWidth: .infinity)
                .id(stamp)
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .frame(maxWidth: 720, alignment: .leading)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        .contextMenu {
            if ref.kind != .other {
                Button("Full Page") { ArtifactWidgets.showFull(ref) }
                Button("Show in Side Panel") { ArtifactWidgets.showInPanel(ref) }
                Button(tall ? "Smaller" : "Taller") { withAnimation(.snappy) { tall.toggle() } }
                Divider()
            }
            Button("Open") { NSWorkspace.shared.open(ref.url) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([ref.url]) }
            Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(ref.path, forType: .string) }
        }
    }

    @ViewBuilder var preview: some View {
        let height: CGFloat = tall ? 640 : 340
        if !exists {
            Text(KeptFiles.gone(ref.path)).font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        } else {
            switch ref.kind {
            case .image:
                FilePicture(path: ref.path, maxPixel: 1400) { ArtifactWeb(url: ref.url).frame(height: height) }
                    .frame(maxHeight: height).padding(10)
            case .pdf:
                ArtifactPDF(url: ref.url).frame(height: height)
            case .web:
                if ref.isMedia {
                    if ref.isSound { ArtifactMedia(url: ref.url).frame(height: 64) }
                    else { InlineVideo(url: ref.url).frame(height: height) }
                }
                else { ArtifactWeb(url: ref.url).frame(height: height) }
            case .text:
                let text = (try? String(contentsOf: ref.url, encoding: .utf8)) ?? ""
                ScrollView {
                    Text(text.clipped(20000)).font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
                .frame(maxHeight: tall ? 640 : 260)
            case .other:
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: ref.path)).resizable().frame(width: 32, height: 32)
                    Text(ref.url.lastPathComponent).font(.callout)
                    Spacer()
                }
                .padding(12)
            }
        }
    }

    func iconButton(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12)).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A PDF, scrollable, fitted to the card's width.
struct ArtifactPDF: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.backgroundColor = .clear
        v.document = PDFDocument(url: url)
        return v
    }

    func updateNSView(_ v: PDFView, context: Context) {
        if v.document?.documentURL != url { v.document = PDFDocument(url: url) }
    }
}

/// A local file in a web view that can read only the file's own folder (an HTML page's CSS and images load).
struct ArtifactWeb: NSViewRepresentable {
    let url: URL
    /// An SVG: a click on the empty room around the drawing.
    var beside: (() -> Void)? = nil
    /// A click or a key in the page.
    var used: (() -> Void)? = nil

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = .all
        // Text marked in the page gets the transcript's popup: Add to chat, Add to side chat (SelectionPopup).
        config.userContentController.addUserScript(WKUserScript(source: Self.selectionScript, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        config.userContentController.add(WeakScriptHandler(context.coordinator), name: "ccSel")
        if beside != nil { config.userContentController.add(WeakScriptHandler(context.coordinator), name: "ccBeside") }
        context.coordinator.beside = beside
        let v = PageWKWebView(frame: .zero, configuration: config)
        (v.inReply, v.used) = (false, { [weak c = context.coordinator] in c?.touched = true; used?() })
        // A page made only for light mode (no prefers-color-scheme or color-scheme: dark) draws its dark text on
        // white, as in a browser: on the dark card it was unreadable. Pages that handle dark stay see-through.
        let light = !Self.handlesDark(url)
        v.setValue(light, forKey: "drawsBackground")
        if light { v.appearance = NSAppearance(named: .aqua) }
        v.allowsMagnification = true
        v.navigationDelegate = context.coordinator
        v.uiDelegate = context.coordinator
        load(v)
        context.coordinator.loaded = url
        return v
    }

    func updateNSView(_ v: WKWebView, context: Context) {
        context.coordinator.beside = beside
        if context.coordinator.loaded != url { load(v); context.coordinator.loaded = url }
    }

    /// The page says it has a dark look (or is an SVG, drawn on its own transparent page).
    static func handlesDark(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard ext == "html" || ext == "htm" else { return true }
        guard let h = try? FileHandle(forReadingFrom: url) else { return true }
        defer { try? h.close() }
        let head = String(decoding: (try? h.read(upToCount: 400_000)) ?? Data(), as: UTF8.self).lowercased()
        if head.contains("prefers-color-scheme") { return true }
        if let r = head.range(of: "color-scheme") { return head[r.upperBound...].prefix(40).contains("dark") }
        return false
    }

    /// The folder a page may read: its own, or as far up as its own links go ("../app.css"), never a home folder or all of /tmp.
    static func room(_ url: URL) -> URL {
        let own = url.deletingLastPathComponent()
        guard ["html", "htm"].contains(url.pathExtension.lowercased()), let h = try? FileHandle(forReadingFrom: URL(fileURLWithPath: url.path)) else { return own }
        defer { try? h.close() }
        let head = String(decoding: (try? h.read(upToCount: 200_000)) ?? Data(), as: UTF8.self) as NSString
        let ups = up.matches(in: head as String, range: NSRange(location: 0, length: head.length)).map { $0.range(at: 1).length / 3 }.max() ?? 0
        guard ups > 0 else { return own }
        let top = (0..<min(ups, 4)).reduce(own) { d, _ in d.deletingLastPathComponent() }
        return top.standardizedFileURL.pathComponents.count >= 5 ? top : own
    }
    private static let up = try! NSRegularExpression(pattern: #"(?:src|href)\s*=\s*["']((?:\.\./)+)"#)

    private func load(_ v: WKWebView) {
        if url.pathExtension.lowercased() == "svg" {
            // An SVG on its own page, centred and scaled to fit (inlined, so no file access is needed).
            let data = (try? Data(contentsOf: url)) ?? Data()
            let html = "<!doctype html><style>html,body{margin:0;height:100%;background:transparent}body{display:flex;align-items:center;justify-content:center}img{width:100%;height:100%;object-fit:contain;padding:10px;box-sizing:border-box}</style><img src=\"data:image/svg+xml;base64,\(data.base64EncodedString())\">" + (beside == nil ? "" : Self.besideScript)
            v.loadHTMLString(html, baseURL: nil)
        } else {
            v.loadFileURL(url, allowingReadAccessTo: Self.room(url))
        }
    }

    /// ZoomableImage's click beside the picture, for the drawing on the page above (10 is its padding).
    static let besideScript = """
    <script>addEventListener('click', function (e) {
      var i = document.images[0], w = i.naturalWidth, h = i.naturalHeight, r = i.getBoundingClientRect();
      if (e.detail !== 1 || !w || !h) return;
      var k = Math.min((r.width - 20) / w, (r.height - 20) / h);
      if (Math.abs(e.clientX - r.left - r.width / 2) > w * k / 2 || Math.abs(e.clientY - r.top - r.height / 2) > h * k / 2)
        webkit.messageHandlers.ccBeside.postMessage(0);
    });</script>
    """

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Links clicked inside the preview open in the default browser, not in the card.
    static let selectionScript = """
    document.addEventListener('mouseup', function () { setTimeout(function () {
      var s = window.getSelection(); var t = s ? s.toString().trim() : '';
      if (t.length < 2 || !s.rangeCount) return;
      var r = s.getRangeAt(0).getBoundingClientRect();
      window.webkit.messageHandlers.ccSel.postMessage({ text: t, x: r.left + Math.min(r.width, 240) / 2, y: r.top });
    }, 20); });
    """

    static func dismantleNSView(_ v: WKWebView, coordinator: Coordinator) {
        for n in ["ccSel", "ccBeside"] { v.configuration.userContentController.removeScriptMessageHandler(forName: n) }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        /// You clicked or typed in it: then it gets the camera and the microphone without a question of its own (PageCamera.swift).
        var touched = false
        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                     decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) {
            decisionHandler(PageCamera.answer(origin, frame, touched: touched))
        }

        /// A selection in the page: the popup above it, in screen points.
        func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "ccBeside" { beside?(); return }
            guard let d = message.body as? [String: Any], let text = d["text"] as? String, text.count >= 2,
                  let v = message.webView, let w = v.window,
                  UserDefaults.standard.object(forKey: Prefs.selectionPopup) as? Bool ?? true else { return }
            let x = (d["x"] as? Double) ?? 0, y = (d["y"] as? Double) ?? 0
            let zoom = v.magnification * v.pageZoom
            var p = NSPoint(x: x * zoom, y: y * zoom)
            if !v.isFlipped { p.y = v.bounds.height - p.y }
            let screen = w.convertPoint(toScreen: v.convert(p, to: nil))
            MainActor.assumeIsolated { SelectionPopup.shared.show(text, in: w, at: screen) }
        }

        var loaded: URL?
        var beside: (() -> Void)?
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            // A place in the page itself, and the page beside it, open here: that is what trying a page out is.
            if action.navigationType == .linkActivated, let u = action.request.url, !(u.isFileURL && ["html", "htm"].contains(u.pathExtension.lowercased())) {
                Browsers.open(u)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.allow)
            }
        }
    }
}

/// A file the agent made, over the page (the sidebar and side panel stay): the picture, page, PDF or text as big as it allows.
/// Esc closes the full-page artifact before anything inside it sees the key. A web page, PDF or image view in it holds
/// the focus and let Esc go on up to the window, which in full screen took the whole window out of full screen instead
/// (7 Dec 2026). A text field being typed in keeps its Esc (it ends the typing first); so do sheets, panels, the search,
/// the quit card, the bug report box and a web page's own full screen.
@MainActor
enum FullArtifactEsc {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            MainActor.assumeIsolated { handle(e) ? nil : e }
        }
    }

    /// The decision, apart from AppKit (the self-tests check it).
    struct Situation {
        var esc = true, modifiers = false, artifactOpen = true, overlayOpen = false
        var window = true, panelOrSheet = false, typing = false
    }
    static func closes(_ s: Situation) -> Bool {
        s.esc && !s.modifiers && s.artifactOpen && !s.overlayOpen && s.window && !s.panelOrSheet && !s.typing
    }

    private static func handle(_ e: NSEvent) -> Bool {
        let m = AppModel.shared
        let w = e.window
        let s = Situation(
            esc: e.keyCode == 53,
            modifiers: !e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
            artifactOpen: m.fullArtifact != nil,
            overlayOpen: m.showSearch || m.quitConfirm || BugReporter.shared.isOpen,
            window: w != nil,
            panelOrSheet: w is NSPanel || w?.attachedSheet != nil || NSApp.modalWindow != nil
                || w.map { String(describing: type(of: $0)).contains("FullScreen") } == true,   // WebKit's own full screen
            typing: (w?.firstResponder as? NSTextView)?.isFieldEditor == true || w?.firstResponder is MailTextView)
        guard closes(s) else { return false }
        withAnimation(.snappy(duration: 0.2)) { m.fullArtifact = nil }
        return true
    }

    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        check("full page Esc: closes the artifact (not the window's full screen)", closes(Situation()), "")
        check("full page Esc: nothing open, Esc is left alone", !closes(Situation(artifactOpen: false)), "")
        check("full page Esc: a field being typed in ends its typing first", !closes(Situation(typing: true)), "")
        check("full page Esc: the search, sheets and panels keep their Esc",
              !closes(Situation(overlayOpen: true)) && !closes(Situation(panelOrSheet: true)), "")
        check("full page Esc: other keys and ⌘Esc pass", !closes(Situation(esc: false)) && !closes(Situation(modifiers: true)), "")
    }
}

struct ArtifactFullView: View {
    let ref: ArtifactRef
    var inPanel = false        // in the side panel's tab: smaller header, and Full Page instead of Side Panel
    @State private var showDiff = false     // a code file: its git changes instead of the file (one toggle in the header)
    @State private var hasDiff = false
    @EnvironmentObject var model: AppModel
    @State private var stamp = Date()
    @State private var usedAt = Date.distantPast        // the last click or key in a page

    var body: some View {
        VStack(spacing: 0) {
            // The words a file in a reply has under it. Over the whole page it stands on the window's top line (TopLine.swift).
            if !inPanel {
                HStack(spacing: 4) {
                    QuietIcon(symbol: "xmark", size: 12, help: "Close (Esc)") { close() }.keyboardShortcut(.cancelAction).padding(.leading, -6)
                    Text(ref.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text1).lineLimit(1).truncationMode(.middle).help(ref.place)
                    Spacer(minLength: 8)
                    buttons
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .modifier(PageTopLine(on: true, inset: 16, middle: 23))
                Divider().opacity(0.6)
            }
            // What stood there goes at once: fading, it lay over the one just clicked.
            content.id(stamp).transition(.identity).frame(maxWidth: .infinity, maxHeight: .infinity).asIn(inPanel ? model.sessions.session(model.dockArtifactOwner) : ArtifactWidgets.owner(of: ref), ref)
                // In the side panel its tab names it already: no second line with its name, only its buttons over the file's
                // top right corner, on nothing of their own (Minas, 25 Dec 2026).
                .overlay(alignment: .topTrailing) {
                    // A click that just misses one of them is not one beside the picture.
                    if inPanel { HStack(spacing: 2) { buttons }.padding(.top, 4).padding(.trailing, max(4, PanelInset.edge - 8)).contentShape(Rectangle()).onTapGesture {} }
                }
        }
        .background(Theme.canvas)
        .onExitCommand { if !inPanel { close() } }
        // The same page opened again after the agent changed it.
        .onChange(of: ref) { stamp = Date() }
        // The same pictures opened again after paging: at the one clicked.
        .onChange(of: model.dockArtifactTurn) { if inPanel, ref.widget == .carousel { stamp = Date() } }
        .task(id: ref.id) { await follow() }
    }

    /// A picture, a page or a PDF that is written again while it stands here is shown anew, once the file is whole (the same twice
    /// in a row). It stayed the old one, also when you clicked it in the chat again. A film may be playing, and in code you may be
    /// at a line far down: those wait for Reload.
    private func follow() async {
        guard ref.widget == nil, !ref.isPage, !ref.isMedia, ref.ext != "webm", [.image, .pdf, .web].contains(ref.kind) else { return }
        var shown = FileStamp.of(ref.url), last = shown
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            let now = FileStamp.of(ref.url)
            // Not under your hands: a page you type or click in comes anew once you have paused.
            if let now, now != shown, now == last, Date().timeIntervalSince(usedAt) > 10 { shown = now; stamp = Date() }
            last = now
        }
    }

    func close() { withAnimation(.snappy(duration: 0.2)) { model.fullArtifact = nil } }

    /// A click beside a picture puts it away: over the page as Esc does, in the side panel its tab, and with the last tab the
    /// panel (Minas, 25 Dec 2026).
    func putAway() { if inPanel { model.closeDockTab(.artifact) } else { close() } }

    /// Changes (a code file with some), the sign for the whole window in the panel or for the panel over the page, and ⋮.
    @ViewBuilder var buttons: some View {
        if let p = SeenPage(beside: ref.options), p.there { WordButton(title: "Live page", help: "The agent had this page open: " + p.name) { p.open(picture: ref.path) } }
        if hasDiff { WordButton(title: showDiff ? "The file" : "Changes", help: showDiff ? "Show the file" : "What changed in it (git diff)") { showDiff.toggle() } }
        if inPanel { QuietIcon(symbol: "arrow.up.left.and.arrow.down.right", size: 12, help: "Full page") { ArtifactWidgets.showFull(ref.asShown()) } }
        else { QuietIcon(symbol: FileActions.besideSign, size: 13, help: "Open beside the chat") { ArtifactWidgets.showInPanel(ref.asShown()) } }
        QuietIcon(symbol: "ellipsis", size: 12, help: "More") { FloatingMenu.shared.showAtPointer(more) }.rotationEffect(.degrees(90))
    }

    var more: [MenuEntry] {
        let files = ref.urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        if ref.widget == .simulator { return PhonesWidget.acts(ref).map { a in .item(a.title, a.symbol, action: a.run) } }
        let page = ref.isPage ? ref.options["url"].flatMap(URL.init(string:)) : nil, picture = ref.options["picture"].flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
        return [.item("Reload", "arrow.clockwise") { stamp = Date() }]
            + (picture.map { p in [.item("The agent's picture", "photo") { ArtifactWidgets.showInPanel(ArtifactRef(path: p, title: ref.name)) }] } ?? [])
            + (page.map { u in [.item("Open in the browser", "safari") { Browsers.open(u) }, .item("Copy address", "link") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(u.absoluteString, forType: .string) }] } ?? [])
            + (files.isEmpty ? [] : [
            .item("Show in Finder", "folder") { NSWorkspace.shared.activateFileViewerSelecting(files) },
            .item(files.count == 1 ? "Open" : "Open all", "arrow.up.forward.app") { files.forEach { NSWorkspace.shared.open($0) } },
            .item(files.count == 1 ? "Copy path" : "Copy paths", "doc.on.doc") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(files.map(\.path).joined(separator: "\n"), forType: .string) }])
    }

    @ViewBuilder var content: some View {
        if ref.widget == .email || ref.widget == .linear || ref.widget == .deploy {
            // Words, as long as they are: from the top, no wider than they read well, and the rest a scroll away. A long email stood
            // in the middle with both its ends cut off (30 Dec 2026). In the panel the buttons lie over the first line's end.
            ScrollView(.vertical) {
                ArtifactWidgetBody(ref: ref, full: true, quiet: Look.shared.files == .page)
                    .frame(maxWidth: 780, alignment: .leading).padding(.top, inPanel ? 14 : 0).frame(maxWidth: .infinity)
            }
        } else if ref.widget != nil {
            ArtifactWidgetBody(ref: ref, full: true, quiet: Look.shared.files == .page)
        } else {
            switch ref.kind {
            case .image:
                // Pinch or double-click to zoom (SVGs still go to the web view).
                if ref.url.pathExtension.lowercased() != "svg", NSImage(contentsOfFile: ref.path) != nil {
                    ZoomableImage(path: ref.path, beside: putAway).padding(12)
                        .background { Color.clear.contentShape(Rectangle()).onTapGesture { if NSApp.currentEvent.map({ $0.type != .leftMouseUp || $0.clickCount == 1 }) ?? true { putAway() } } }
                } else { ArtifactWeb(url: ref.url, beside: putAway) }
            case .pdf: ArtifactPDF(url: ref.url)
            case .web:
                if ref.isMedia { if ref.isSound { ArtifactMedia(url: ref.url) } else { InlineVideo(url: ref.url) } }
                else { ArtifactWeb(url: ref.pageURL, used: { usedAt = Date() }) }
            case .text:
                CodeFileView(path: ref.path, line: Int(ref.options["line"] ?? ""), showDiff: $showDiff, hasDiff: $hasDiff)
            case .other:
                // Code and other text files: line numbers, the linked line, their changes.
                if FileLinks.isText(ref.path) {
                    CodeFileView(path: ref.path, line: Int(ref.options["line"] ?? ""), showDiff: $showDiff, hasDiff: $hasDiff)
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: ref.path)).resizable().frame(width: 96, height: 96)
                }
            }
        }
    }

}

/// The native player for an artifact's video or audio: paused until the user presses play.
struct ArtifactMedia: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .inline
        v.showsFullScreenToggleButton = true
        v.player = AVPlayer(url: url)
        v.player?.actionAtItemEnd = .pause
        return v
    }

    func updateNSView(_ v: AVPlayerView, context: Context) {
        if (v.player?.currentItem?.asset as? AVURLAsset)?.url != url { v.player = AVPlayer(url: url) }
    }

    static func dismantleNSView(_ v: AVPlayerView, coordinator: ()) { v.player?.pause(); v.player = nil }
}


/// A script handler that doesn't keep its target alive (the content controller holds handlers strongly).
final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(ucc, didReceive: message)
    }
}
