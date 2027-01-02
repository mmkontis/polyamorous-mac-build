import SwiftUI
import AppKit
import AVFoundation

/// What the pictures of "Files and widgets in replies" show (--look-shots DIR files): made-up files of the made-up project,
/// one chat for each state. Written when they are first asked for, to the demo's folder.
@MainActor
enum LookFiles {
    private static var store: SessionStore { AppModel.shared.sessions }
    private static let out = LookDemo.root.appendingPathComponent("files", isDirectory: true)
    private static func at(_ name: String) -> URL { out.appendingPathComponent(name) }
    private static func tag(_ name: String, _ title: String) -> String { "<artifact path=\"\(at(name).path)\" title=\"\(title)\"/>" }
    private static func paths(_ names: [String]) -> String { names.map { at($0).path }.joined(separator: "|") }

    private(set) static var chats: [String: AgentSession] = [:]

    static func chat(_ name: String) -> AgentSession {
        if chats.isEmpty { make() }
        return chats[name]!
    }

    /// The transcript, scrolled so far from its top (nil: its end).
    static func scroll(_ to: CGFloat?, after: Double = 1.0) {
        for d in [after, after + 0.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + d) {
                guard let to else { ScrollFollow.current?.follow = true; return }
                guard let sv = ScrollFollow.current?.transcriptScrollView(), let doc = sv.documentView else { return }
                ScrollFollow.current?.userScrolledUp()
                sv.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, doc.frame.height - sv.contentView.bounds.height), to)))
                sv.reflectScrolledClipView(sv.contentView)
            }
        }
    }

    /// The emails of a chat, with what you typed in them.
    static func typed(_ name: String, _ change: (Int, MailDraft) -> Void) {
        let s = chat(name)
        for (i, r) in s.items.flatMap({ Artifacts.split($0.text).refs }).filter({ $0.widget == .email }).enumerated() {
            let d = MailDesk.shared.draft(r, s.id)
            typing.append(d)
            change(i, d)
        }
    }
    private static var typing: [MailDraft] = []

    /// Files of a chat lifted out of it, as with their Float button.
    static func lift(_ name: String, _ which: [Int], after: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + after) {
            let s = chat(name)
            guard let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) && $0.frame.width > 600 }), let item = s.items.first(where: { $0.text.contains("<artifact") }) else { return }
            var spots: [FilePlace: NSView] = [:]
            func walk(_ v: NSView) { if let m = v as? ScreenSpotMark.V, let p = m.place { spots[p] = m }; v.subviews.forEach(walk) }
            w.contentView.map(walk)
            let refs = Artifacts.pieces(item.text).compactMap { p -> ArtifactRef? in if case .file(_, let r) = p { return r }; return nil }
            for i in which where refs.indices.contains(i) {
                let place = FilePlace(chat: s.id, item: item.id, file: refs[i].id)
                FloatingFiles.shared.lift(refs[i], place, spot: spots[place].map { ScreenSpot($0) })
            }
        }
    }

    /// The small windows, each into a picture of its own.
    static func floats(_ name: String, after: Double) {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--look-shots"), i + 1 < args.count else { return }
        let dir = args[i + 1], dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        DispatchQueue.main.asyncAfter(deadline: .now() + after) {
            for (k, p) in FloatingFiles.shared.open.values.sorted(by: { $0.ref.name < $1.ref.name }).enumerated() {
                Shots.capture(p, "\(dir)/files-\(name)-window\(k + 1)-\(dark ? "dark" : "light").png")
            }
        }
    }

    private static func make() {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        files()
        func chat(_ name: String, _ title: String, _ ask: String, _ rest: [TItem]) {
            let s = store.create(provider: .claude, cwd: LookDemo.harbor.path, accountId: "", title: title)
            var u = TItem(kind: .user, text: ask), r = TItem(kind: .result)
            u.at = Date().addingTimeInterval(-300); r.at = Date().addingTimeInterval(-20); r.meta["duration"] = "38"
            s.items = [u] + rest + (rest.contains { $0.status == "pending" || $0.kind == .result } ? [] : [r])
            s.engineId = "demo-" + s.id.uuidString
            if rest.contains(where: { $0.status == "pending" }) { s.state = .waiting }
            chats[name] = s
        }
        func reply(_ t: String) -> TItem { TItem(kind: .assistant, text: t) }
        /// A day from today at that time, as a mailbox says it.
        func day(_ n: Int, _ h: Int, _ m: Int) -> String {
            let f = DateFormatter(), c = Calendar.current
            (f.locale, f.dateFormat) = (Locale(identifier: "en_US_POSIX"), "yyyy-MM-dd'T'HH:mm")
            return f.string(from: c.date(bySettingHour: h, minute: m, second: 0, of: c.date(byAdding: .day, value: n, to: Date())!)!)
        }
        chat("pages", "Opening hours", "Show me the hours we open, and the plan for January.", [reply("""
        We open later on Monday and close an hour later on Friday.

        \(tag("hours.html", "Opening hours"))

        The plan for January is a page of the old site, made for light only:

        \(tag("january.html", "January"))

        Say which week you want to change.
        """)])
        chat("stopped", "Floating face", "Where is the page?", [reply("""
        The call has a pause button now, and the face floats over the page.

        <artifact kind="page" url="http://localhost:4999/face" title="Floating face"/>
        """)])
        // The agent looked at the page and never gave it.
        let made = LookDemo.harbor.path + "/samples.html"
        try? FileManager.default.removeItem(atPath: made)
        try? String(contentsOf: at("hours.html"), encoding: .utf8).write(toFile: made, atomically: true, encoding: .utf8)
        chat("given", "Voice samples", "Can I preview that? Give me some samples.", [
            { var t = TItem(kind: .tool); t.toolName = "Bash"; t.status = "done"; t.at = Date().addingTimeInterval(-60)
              t.toolInput = JSONText.encode(["command": "pageshot \(made) /tmp/samples.png", "description": "Look at the page"]); return t }(),
            reply("The three voices are done, and I checked the page in light and dark. Next I measure how fast they are.")])
        // It looked at a picture of the page, and one of something else, before it gave the page.
        func call(_ name: String, _ input: [String: String], _ picture: String? = nil) -> TItem {
            var t = TItem(kind: .tool); (t.toolName, t.status, t.toolInput, t.meta["images"]) = (name, "done", JSONText.encode(input), picture); return t
        }
        chat("twice", "Opening hours", "Show me the hours we open.", [
            call("Bash", ["command": "python3 plot.py --out /tmp/plot.png", "description": "Draw the week"]), call("Read", ["file_path": "/tmp/plot.png"], at("mark.png").path),
            reply("That is the mark. Now the page itself."),
            call("Bash", ["command": "pageshot \(at("hours.html").path) /tmp/hours.png", "description": "Look at the page"]), call("Read", ["file_path": "/tmp/hours.png"], at("calendar.png").path),
            reply("We open later on Monday.\n\n\(tag("hours.html", "Opening hours"))")])
        chat("long", "Every booking", "List every booking of the week.", [reply("""
        All 64 of them, by day.

        \(tag("week.html", "Bookings this week"))

        Friday evening is full.
        """)])
        chat("media", "Launch video", "Cut the launch video and read the text for it.", [reply("""
        The cut is 4 seconds long, and the voice fits it.

        \(tag("launch.mp4", "Launch video"))

        \(tag("voice.wav", "Voice over"))

        The mark on white, for the end:

        \(tag("mark.png", "Harbor mark"))
        """)])
        chat("pdf", "Menu", "Make the menu ready to print.", [reply("""
        Five pages, A5.

        \(tag("menu.pdf", "Menu, spring"))
        """)])
        chat("text", "Notes", "Write down how the import works.", [reply("""
        The notes, the rows it read and the code:

        \(tag("import.md", "How the import works"))

        \(tag("guests.csv", "Guests"))

        \(tag("Import.swift", "Import.swift"))

        \(tag("bookings.numbers", "bookings.numbers"))
        """)])
        chat("words", "Email and tasks", "Tell the team, and pick what is next.", [reply("""
        The note is ready to go, and these three are next.

        <artifact kind="email" from="alex@harbor.example" to="team@harbor.example" cc="sam@harbor.example" subject="New opening hours" body="Hi all,\\n\\nfrom Monday we open at ten and close at eleven on Fridays.\\nThe calendar already knows.\\n\\nAlex" url="https://mail.google.com/mail/u/0/#drafts" status="draft"/>

        <artifact kind="linear" issues="HAR-41|HAR-52|HAR-44|HAR-39" title="Next up"/>
        """)])
        // One that came in, one that went out and the draft it was: only a draft has Send.
        chat("mails", "Emails", "Send it, and show me what the printer wrote.", [reply("""
        The draft to the team:

        <artifact kind="email" from="alex@harbor.example" to="team@harbor.example" subject="New opening hours" body="Hi all,\\nfrom Monday we open at ten.\\nAlex" url="https://mail.google.com/mail/u/0/#drafts" status="draft"/>
        """), reply("""
        It is sent, and the printer needs until Friday.

        <artifact kind="email" to="team@harbor.example" subject="New opening hours" url="https://mail.google.com/mail/u/0/#sent" status="sent"/>

        <artifact kind="email" from="Sam Reed <sam@press.example>" to="alex@harbor.example, team@harbor.example" date="\(day(0, 9, 12))" subject="Your menus" body="Hi Alex,\\n\\nthe menus will be ready on Friday. Two things before we print:\\n\\n- the harbor map on page 4 is only 72 dpi, can you send a larger one?\\n- shall we take the thicker paper? It is 0.08 more for each.\\n\\nThe proof is attached, and the prices are at https://press.example/paper.\\n\\nBest,\\nSam\\n\\nOn Mon, 28 Dec 2026 at 17:40, Alex <alex@harbor.example> wrote:\\n> Hi Sam,\\n> when can we have the new menus?\\n> Alex" attachments="\(at("menu.pdf").path)|paper-samples.jpg" url="https://mail.google.com/mail/u/0/#inbox" status="received"/>
        """)])
        // A conversation, and a list of what came in.
        chat("inbox", "Inbox", "What did the printer and the others write?", [reply("""
        The printer needs your answer about the paper, and three others wrote today.

        <artifact kind="email" from="alex@harbor.example" to="Sam Reed <sam@press.example>" date="\(day(-2, 17, 40))" subject="Menus" body="Hi Sam,\\nwhen can we have the new menus?\\nAlex" status="sent"/>
        <artifact kind="email" from="Sam Reed <sam@press.example>" to="alex@harbor.example" date="\(day(-1, 8, 5))" subject="Re: Menus" body="Hi Alex,\\non Friday, if the map comes by Wednesday.\\nSam" status="received"/>
        <artifact kind="email" from="Sam Reed <sam@press.example>" to="alex@harbor.example" date="\(day(0, 9, 12))" subject="Re: Menus" body="Hi Alex,\\n\\nthe map is fine now. Which paper do you want, the thin one or the thicker one?\\n\\nSam" status="received"/>

        The others:

        <artifact kind="email" from="Lena Fischer <lena@guest.example>" to="alex@harbor.example" date="\(day(0, 11, 3))" subject="Table for twelve" body="Hello, we would like to book a table for twelve on Saturday at eight. Is the terrace open in the evening?" status="received"/>
        <artifact kind="email" from="no-reply@bank.example" to="alex@harbor.example" date="\(day(0, 8, 0))" subject="Your statement for December" body="Your statement is ready." status="received"/>
        <artifact kind="email" from="Omar Haddad <omar@fish.example>" to="alex@harbor.example" date="\(day(-1, 19, 22))" subject="No sea bream tomorrow" body="Alex, the boats stay in tomorrow, so there is no sea bream. I can bring sea bass for the same price." status="received"/>
        """)])
        // How large things stand: an icon and a logo by themselves, a picture and a text as the tag says.
        chat("sizes", "Project icon", "Make an icon for the project, and show me the log.", [reply("""
        The icon is ready:

        \(tag("icon.png", "Project icon"))

        The cover, small:

        <artifact path="\(at("cover-photo.png").path)" title="Cover" size="small"/>

        The hours, to scroll in:

        <artifact path="\(at("hours.html").path)" title="Opening hours" size="medium" height="140"/>

        How the import works, to look into:

        <artifact path="\(at("import.md").path)" title="How the import works" height="220"/>
        """)])
        // A goal's check that wrote the answer anew, and one that found nothing.
        func note(_ t: String, _ goal: String) -> TItem { var n = TItem.note(t); n.meta["goal"] = goal; return n }
        func end(_ secs: String, quiet: Bool = false) -> TItem { var r = TItem(kind: .result); r.meta["duration"] = secs; if quiet { r.meta["quiet"] = "1" }; return r }
        func ran(_ what: String) -> TItem { var t = TItem(kind: .tool); (t.toolName, t.status, t.toolInput) = ("Bash", "done", JSONText.encode(["command": "true", "description": what])); return t }
        var first = reply("The booking page is live at [harbor.example/book](https://harbor.example/book) and takes payments by card.")
        first.meta["replaced"] = "1"
        chat("checked", "Booking page", "Put the booking page live.", [ran("Publish the page"), first, end("84"), note("Checks that the goal is reached", "check"), ran("Open the page"),
            reply("The booking page is live at [harbor.example/book](https://harbor.example/book) and takes payments by card, but not yet American Express.\n\n<suggest>Add American Express</suggest>"), end("23"), note("Goal reached: Guests can book and pay online", "reached")])
        chat("silent", "Booking page", "Put the booking page live.", [ran("Publish the page"), reply("The booking page is live at [harbor.example/book](https://harbor.example/book) and takes payments by card. I haven't tried it on an iPhone yet.\n\n<suggest>Add American Express</suggest>"), end("84"),
            note("Checks that the goal is reached", "check"), ran("Open the page"), end("23", quiet: true), note("Goal reached: Guests can book and pay online", "reached")])
        // Who did it: a chat its tag names, one the app finds by its branch's pull request, and an agent without a chat.
        let readme = LookDemo.root.appendingPathComponent("site-readme").path
        try? FileManager.default.createDirectory(atPath: readme, withIntermediateDirectories: true)
        store.create(provider: .codex, cwd: readme, accountId: "", title: "Run times").items = [TItem(kind: .user, text: "Write the run times into the README."), reply("Done.")]
        PRStore.shared.show(PRInfo(number: 1126, state: "MERGED", isDraft: false, url: "https://github.com/harbor/site/pull/1126", title: "Run times"), for: readme)
        chat("deploys", "Website checks", "Check website changes before every merge, and put it live.", [reply("""
        **Website changes are checked before every merge**

        <artifact kind="deploy" title="Type check stays fast" url="https://github.com/harbor/site/pull/1125" state="merged" time="2m 30s" cost="$0.019" by="\(chats["text"]!.id.uuidString)"/>
        <artifact kind="deploy" title="Run times in the README" url="https://github.com/harbor/site/pull/1126" state="merged" time="100" cost="0.014"/>
        <artifact kind="deploy" title="harbor.example" url="https://harbor.example" state="live" time="1m 42s" cost="$0.021"/>

        **Tests:** All pass.
        """), reply("""
        The next round is on its way:

        <artifact kind="deploy" title="Booking page in Greek, with the new opening hours and the map of the harbor" url="https://github.com/harbor/site/pull/1131" state="open" by="\(chats["words"]!.id.uuidString)"/>
        <artifact kind="deploy" title="Booking API" url="https://api.harbor.example" state="building" by="Security reviewer"/>
        <artifact kind="deploy" title="Preview for the team" url="https://preview.harbor.example" state="failed" time="48s" cost="$0.006"/>
        <artifact kind="deploy" title="Old calendar" state="rolled back" time="12s" cost="0"/>
        """)])
        chat("choose", "Cover", "Make three covers for the menu.", [reply("""
        Three ways to go:

        <artifact kind="choose" paths="\(paths(["cover-quiet.png", "cover-bold.png", "cover-photo.png"]))" question="Which cover?"/>
        """)])
        chat("compare", "Smaller video", "Make the launch video smaller, and show me the frames.", [reply("""
        Smaller, and hard to tell apart:

        <artifact kind="compare" a="\(at("launch.mp4").path)" b="\(at("launch-small.mp4").path)" title="The launch video"/>

        <artifact kind="carousel" paths="\(paths(["cover-quiet.png", "cover-bold.png", "cover-photo.png", "mark.png"]))" titles="Quiet|Bold|Photo|The mark" title="Frames"/>
        """)])
        chat("sides", "New cover", "Make the cover bolder, and show me what changed.", [reply("""
        Bolder, with the same words:

        <artifact kind="compare" a="\(at("cover-quiet.png").path)" b="\(at("cover-bold.png").path)" title="The cover"/>

        And drawn beside the photo:

        <artifact kind="compare" a="\(at("cover-bold.png").path)" b="\(at("cover-photo.png").path)" titles="Drawn|Photo" mode="side" title="Two ways"/>
        """)])
        chat("phones", "On the phone", "Show me the app on phones.", [reply("""
        The four screens that changed:

        <artifact kind="screens" paths="\(paths(["phone-home.png", "phone-day.png", "phone-book.png", "phone-done.png"]))" device="iphone" theme="dark" title="New screens"/>

        And three clips for the launch:

        <artifact kind="shorts" paths="\(paths(["short-1.mp4", "short-2.mp4", "short-3.mp4"]))" title="Clips"/>
        """)])
        // LOOK_SIMULATORS: those that run, for a picture with something in it.
        chat("simulators", "Booking on phones", "Run the app on both phones.", [reply("""
        The app runs on both. Book a table in it:

        <artifact kind="simulator" ids="\(ProcessInfo.processInfo.environment["LOOK_SIMULATORS"] ?? "iphone|android")" title="Book a table"/>

        The dates are the same on both now.
        """)])
        var error = TItem.error("Claude Code stopped: the connection to the server was lost.")
        error.at = Date()
        chat("lines", "Import", "Import the guests from the old system, and keep going until all of them are in.", [
            reply("Reading the old system now."), .note("Context compacted"), .note("Your message waits: the chat is busy in the cloud and gets it once this turn is done there. Bring it to this Mac, and it gets it sooner."),
            { var n = TItem.note("Keeps going: 38 of 40 read"); n.meta["goal"] = "on"; return n }(), error,
            reply("38 of 40 are in.\n\n<run-summary>\ntitle: Import\ndescription: 38 of 40 guests imported\n- Two have no phone number\n- The old notes came along\n</run-summary>"),
            { var p = TItem(id: "allowed", kind: .permission); p.status = "allowed"; p.toolName = "Bash"; return p }(),
            { var p = TItem(id: "asked", kind: .permission); p.status = "answered"; p.text = "Monday"; p.meta["ask"] = AskForm(fields: [AskForm.Field(id: "a", question: "When does it go out?")]).text; return p }(),
        ])
        chat("question", "Release", "Write the release notes.", [reply("The notes are ready but for the date."), {
            var q = TItem(id: "q", kind: .permission); q.status = "pending"
            q.meta["ask"] = AskForm(fields: [AskForm.Field(id: "a", title: "Date", question: "When does it go out?", kind: .one,
                                                           options: [.init(label: "Monday", detail: "With the new opening hours"), .init(label: "After the weekend's test")], other: true)]).text
            return q
        }()])
        chat("ways", "Host for the tour", "Can the host look like the new photo?", [reply("""
        **The new photo works, and the host is ready to be trained**

        1. The [new photo](https://harbor.example/photo) is sharper and lit from the front.
        2. Before the host goes public, the rights to the name and the picture need a check.

        **Tests:** All pass.

        **Needs you:** Train the host with the new photo?

        - **Short way:** 45 minutes, no new films, but softer and calmer
        - **Full way:** 4.5 hours, the closest to the photo, and it needs the two films from the harbor again
        - **Not now:** the host stays as it is
        """)])
        chat("form", "Deploy", "Deploy the new calendar.", [{
            var q = TItem(id: "f", kind: .permission); q.status = "pending"; q.toolName = "Deploy"
            q.meta["ask"] = AskForm(message: "Two things before it goes out.", fields: [
                AskForm.Field(id: "a", title: "Region", question: "Where should it run?", kind: .one, options: [.init(label: "Frankfurt"), .init(label: "Virginia")], start: ["Frankfurt"]),
                AskForm.Field(id: "b", title: "Checks", question: "What runs first?", kind: .many, options: [.init(label: "Unit tests"), .init(label: "Smoke test")], other: true, start: ["Unit tests"]),
                AskForm.Field(id: "c", title: "Tell the team", question: "Posts in the release channel", kind: .yesNo, start: ["true"]),
            ]).text
            return q
        }()])
        chat("approval", "Clean up", "Remove the old build folders.", [reply("They take 12 GB. I need your word before I delete them."), {
            var p = TItem(id: "p", kind: .permission); p.status = "pending"; p.toolName = "Bash"; p.text = "Delete the build folders older than a week"
            p.toolInput = "rm -rf ~/Projects/Harbor/build/2026-11-*"; p.meta["canAlways"] = "1"
            return p
        }()])
        chat("plan", "Plan", "Plan the move to the new grid.", [{
            var p = TItem(id: "l", kind: .permission); p.status = "pending"; p.toolName = "ExitPlanMode"
            p.meta["plan"] = "**Move the calendar to the new grid**\n\n1. Draw the week with the new grid behind a switch.\n2. Move the bookings over, day by day.\n3. Take the old grid out once a week has passed."
            return p
        }()])
    }

    // MARK: the files

    private static func files() {
        func put(_ name: String, _ s: String) { try? s.write(to: at(name), atomically: true, encoding: .utf8) }
        put("hours.html", """
        <!doctype html><meta charset="utf-8"><title>Opening hours</title>
        <style>:root{color-scheme:light dark;--ink:#1d1d1f;--faint:#6e6e73;--bar:#dcdce0;--line:rgba(0,0,0,.08)}@media(prefers-color-scheme:dark){:root{--ink:#f2f2f2;--faint:#a3a3a3;--bar:#3a3a3e;--line:rgba(255,255,255,.09)}}
        body{margin:0;font:13px/1.4 -apple-system,sans-serif;color:var(--ink)}.r{display:grid;grid-template-columns:110px 1fr 110px;align-items:center;padding:7px 0;border-top:1px solid var(--line)}
        .r:first-child{border:0}.t{height:8px;border-radius:4px;position:relative;background:var(--line)}.t i{position:absolute;top:0;bottom:0;border-radius:4px;background:var(--ink)}.h{text-align:right;color:var(--faint)}</style>
        \([("Monday", 10, 22), ("Tuesday", 9, 22), ("Wednesday", 9, 22), ("Thursday", 9, 22), ("Friday", 9, 23), ("Saturday", 11, 23)].map { "<div class=r><span>\($0.0)</span><div class=t><i style=\"left:\(($0.1 - 8) * 100 / 16)%;right:\((24 - $0.2) * 100 / 16)%\"></i></div><span class=h>\($0.1):00 to \($0.2):00</span></div>" }.joined())
        """)
        put("january.html", """
        <!doctype html><meta charset="utf-8"><title>January</title><style>body{font:14px/1.5 Georgia,serif;color:#222;background:#fff;padding:22px 26px;margin:0;min-height:100vh}
        h1{font-size:20px;margin:0 0 6px}table{border-collapse:collapse;width:100%}td{border-bottom:1px solid #ddd;padding:7px 4px}</style>
        <h1>January</h1><p>Four weeks, one thing each.</p><table><tr><td>Week 1</td><td>New menu</td></tr><tr><td>Week 2</td><td>Longer evenings on Friday</td></tr><tr><td>Week 3</td><td>Gift cards</td></tr><tr><td>Week 4</td><td>A quiet week</td></tr></table>
        """)
        let names = ["Lindqvist", "Okafor", "Marsh", "Ferreira", "Tan", "Novak", "Hughes", "Sato"]
        let rows = (0..<64).map { i in "<div class=r><span class=f>\(["Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][i * 6 / 64]) \(17 + i % 5):\(i % 2 == 0 ? "00" : "30")</span><span>\(names[i * 5 % 8])</span><span class=f>table for \(2 + i * 3 % 5)</span></div>" }.joined()
        put("week.html", """
        <!doctype html><meta charset="utf-8"><title>Bookings this week</title>
        <style>:root{color-scheme:light dark;--ink:#1d1d1f;--faint:#6e6e73;--line:rgba(0,0,0,.08)}@media(prefers-color-scheme:dark){:root{--ink:#f2f2f2;--faint:#a3a3a3;--line:rgba(255,255,255,.09)}}
        body{margin:0;font:13px/1.4 -apple-system,sans-serif;color:var(--ink)}.r{display:grid;grid-template-columns:110px 1fr 110px;padding:9px 0;border-top:1px solid var(--line)}.f{color:var(--faint)}</style>\(rows)
        """)
        put("import.md", """
        ## How the import works

        The import reads the old system's guests **once a night** and adds what is new.

        1. It reads the file from `~/Harbor/inbox`.
        2. A guest with the same phone number is the same guest.
        3. What it can't read goes into a list for you.

        | Step | Takes |
        |---|--:|
        | Read | 2 s |
        | Compare | 11 s |

        Notes from the old system come along as they are.
        """)
        put("guests.csv", "Guest,Visits,Last visit,Favorite table\n" + (0..<120).map { "\(names[$0 % 8]) \(["Ana", "Ben", "Chloe", "Dan", "Eva"][$0 % 5]),\(1 + $0 * 7 % 23),2026-\(String(format: "%02d", 1 + $0 % 12))-\(String(format: "%02d", 1 + $0 * 3 % 28)),\($0 % 3 == 0 ? "Window" : "Table \(1 + $0 % 14)")" }.joined(separator: "\n") + "\n")
        put("Import.swift", "import Foundation\n\n/// Reads the old system's guests.\nstruct Import {\n    let inbox: URL\n    var known: Set<String> = []\n\n    func rows(_ text: String) -> [[String]] {\n        text.split(separator: \"\\n\").map { $0.split(separator: \",\").map(String.init) }\n    }\n"
            + (0..<40).map { "\n    func step\($0)(_ rows: [[String]]) -> [[String]] {\n        rows.filter { !$0.isEmpty && !known.contains($0[0]) }\n    }\n" }.joined() + "}\n")
        try? Data([0x50, 0x4b, 0x03, 0x04, 0, 0, 0, 0] + [UInt8](repeating: 0, count: 48_000)).write(to: at("bookings.numbers"))

        let ink = NSColor(white: 0.12, alpha: 1)
        draw("icon.png", 1024, 1024) { r in NSColor(srgbRed: 0.86, green: 0.2, blue: 0.2, alpha: 1).setFill(); NSBezierPath(roundedRect: r.insetBy(dx: 60, dy: 60), xRadius: 200, yRadius: 200).fill(); mark(NSRect(x: 322, y: 322, width: 380, height: 380), .white) }
        draw("mark.png", 1200, 640) { r in NSColor.white.setFill(); r.fill(); mark(NSRect(x: 510, y: 180, width: 180, height: 180), ink); word("Harbor", 600, 400, 64, .semibold, ink) }
        draw("cover-quiet.png", 900, 1200) { r in NSColor(white: 0.95, alpha: 1).setFill(); r.fill(); word("Menu", 450, 520, 96, .light, ink); word("Spring", 450, 650, 34, .regular, NSColor(white: 0.45, alpha: 1)) }
        draw("cover-bold.png", 900, 1200) { r in NSColor(srgbRed: 0.13, green: 0.24, blue: 0.36, alpha: 1).setFill(); r.fill(); word("Menu", 450, 480, 170, .heavy, .white); word("Spring", 450, 700, 44, .semibold, NSColor(white: 1, alpha: 0.7)) }
        draw("cover-photo.png", 900, 1200) { r in
            NSGradient(colors: [NSColor(srgbRed: 0.93, green: 0.76, blue: 0.6, alpha: 1), NSColor(srgbRed: 0.34, green: 0.45, blue: 0.56, alpha: 1)])?.draw(in: r, angle: 90)
            for k in 0..<5 { NSColor(srgbRed: 0.16, green: 0.25, blue: 0.34, alpha: 0.18).setFill(); NSBezierPath(ovalIn: NSRect(x: -200 + CGFloat(k) * 90, y: 820 + CGFloat(k) * 56, width: 1300, height: 420)).fill() }
            word("Menu", 450, 300, 110, .medium, .white)
        }
        for (k, n) in ["phone-home", "phone-day", "phone-book", "phone-done"].enumerated() {
            draw(n + ".png", 590, 1278) { r in
                NSColor(white: 0.985, alpha: 1).setFill(); r.fill()
                word(["Today", "Friday", "Book", "Done"][k], 295, 130, 46, .semibold, ink)
                for i in 0..<(k == 3 ? 1 : 5) {
                    NSColor(srgbRed: 0.33, green: 0.45, blue: 0.62, alpha: i == k ? 0.24 : 0.1).setFill()
                    NSBezierPath(roundedRect: NSRect(x: 40, y: 240 + CGFloat(i) * 168, width: 510, height: 140), xRadius: 22, yRadius: 22).fill()
                    word("Table for \(2 + i)", 190, 280 + CGFloat(i) * 168, 30, .medium, ink)
                }
            }
        }
        film("launch.mp4", 1280, 720, seconds: 4, rate: 6_000_000) { c, t in scene(c, t, NSSize(width: 1280, height: 720)) }
        film("launch-small.mp4", 1280, 720, seconds: 4, rate: 500_000) { c, t in scene(c, t, NSSize(width: 1280, height: 720)) }
        for k in 1...3 { film("short-\(k).mp4", 540, 960, seconds: 2, rate: 1_500_000) { c, t in scene(c, t + Double(k), NSSize(width: 540, height: 960)) } }
        sound("voice.wav", seconds: 6)
        book("menu.pdf")
    }

    private static func word(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ w: NSFont.Weight, _ c: NSColor) {
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: w), .foregroundColor: c]
        let n = s as NSString
        n.draw(at: NSPoint(x: x - n.size(withAttributes: a).width / 2, y: y), withAttributes: a)
    }

    private static func mark(_ r: NSRect, _ c: NSColor) {
        c.setFill()
        let p = NSBezierPath()
        p.move(to: NSPoint(x: r.midX, y: r.minY)); p.line(to: NSPoint(x: r.maxX, y: r.maxY - r.height * 0.3)); p.line(to: NSPoint(x: r.midX, y: r.maxY - r.height * 0.3)); p.close(); p.fill()
        NSBezierPath(roundedRect: NSRect(x: r.minX, y: r.maxY - r.height * 0.2, width: r.width, height: r.height * 0.14), xRadius: 12, yRadius: 12).fill()
    }

    private static func draw(_ name: String, _ w: Int, _ h: Int, _ f: @escaping (NSRect) -> Void) {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let base = NSGraphicsContext(bitmapImageRep: rep) else { return }
        base.cgContext.translateBy(x: 0, y: CGFloat(h)); base.cgContext.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: base.cgContext, flipped: true)
        f(NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: at(name))
    }

    private static func scene(_ c: CGContext, _ t: Double, _ s: NSSize) {
        c.setFillColor(CGColor(srgbRed: 0.90, green: 0.92, blue: 0.94, alpha: 1)); c.fill(CGRect(origin: .zero, size: s))
        for k in 0..<4 {
            c.setFillColor(CGColor(srgbRed: 0.24, green: 0.38, blue: 0.52, alpha: 0.16 + 0.12 * CGFloat(k)))
            let y = s.height * (0.08 + 0.09 * CGFloat(3 - k)), shift = CGFloat(sin(t * 1.4 + Double(k))) * 40
            c.fillEllipse(in: CGRect(x: -s.width * 0.2 + shift, y: y - s.height * 0.42, width: s.width * 1.4, height: s.height * 0.6))
        }
        let x = s.width * (0.28 + 0.09 * CGFloat(t)), y = s.height * 0.44 + CGFloat(sin(t * 2)) * 8
        c.setFillColor(CGColor(gray: 0.12, alpha: 1))
        c.beginPath(); c.move(to: CGPoint(x: x, y: y + 190)); c.addLine(to: CGPoint(x: x + 100, y: y + 30)); c.addLine(to: CGPoint(x: x, y: y + 30)); c.closePath(); c.fillPath()
        c.fill(CGRect(x: x - 70, y: y, width: 170, height: 18))
    }

    /// A short clip, drawn frame by frame.
    private static func film(_ name: String, _ w: Int, _ h: Int, seconds: Double, rate: Int, _ frame: (CGContext, Double) -> Void) {
        let u = at(name)
        try? FileManager.default.removeItem(at: u)
        guard let writer = try? AVAssetWriter(outputURL: u, fileType: .mp4) else { return }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
                                                                          AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: rate]])
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                                                                                               kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        input.expectsMediaDataInRealTime = false
        writer.add(input)
        guard writer.startWriting() else { return }
        writer.startSession(atSourceTime: .zero)
        for i in 0..<Int(seconds * 24) {
            var waited = 0
            while !input.isReadyForMoreMediaData, waited < 10_000 { usleep(1000); waited += 1 }
            // On a very busy Mac: a shorter clip, not a crash (it may not be handed a frame before it is ready).
            guard input.isReadyForMoreMediaData, let pool = pixels.pixelBufferPool else { break }
            var b: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &b)
            guard let b else { break }
            CVPixelBufferLockBaseAddress(b, [])
            if let c = CGContext(data: CVPixelBufferGetBaseAddress(b), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b),
                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) { frame(c, Double(i) / 24) }
            CVPixelBufferUnlockBaseAddress(b, [])
            pixels.append(b, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 24))
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        _ = done.wait(timeout: .now() + 10)
    }

    private static func sound(_ name: String, seconds: Double) {
        guard let f = AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1),
              let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(seconds * 22_050)),
              let file = try? AVAudioFile(forWriting: at(name), settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 22_050, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16]) else { return }
        b.frameLength = b.frameCapacity
        for i in 0..<Int(b.frameLength) { b.floatChannelData?[0][i] = Float(sin(Double(i) / 22_050 * 2 * .pi * 220) * 0.05) }
        try? file.write(from: b)
    }

    private static func book(_ name: String) {
        var box = CGRect(x: 0, y: 0, width: 420, height: 595)
        guard let c = CGContext(at(name) as CFURL, mediaBox: &box, nil) else { return }
        for (k, t) in ["Menu", "Small plates", "From the sea", "From the land", "Sweet"].enumerated() {
            c.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            word(t, 210, k == 0 ? 330 : 510, k == 0 ? 44 : 22, k == 0 ? .light : .semibold, NSColor(white: 0.12, alpha: 1))
            if k == 0 { word("Spring", 210, 300, 14, .regular, NSColor(white: 0.45, alpha: 1)) }
            else { for i in 0..<6 { word(["Bread and olive oil", "Tomatoes", "Octopus, lemon", "Beans from the oven", "Grilled fish", "Orange cake"][(i + k) % 6], 210, 440 - CGFloat(i) * 52, 13, .regular, NSColor(white: 0.25, alpha: 1)) } }
            NSGraphicsContext.restoreGraphicsState()
            c.endPDFPage()
        }
        c.closePDF()
    }
}
