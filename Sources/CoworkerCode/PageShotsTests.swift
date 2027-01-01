import Foundation

/// Which page a picture is of, read from the commands of real chats (their folders and names made up), and what it must not claim.
enum PageShotsTests {
    @MainActor static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let fm = FileManager.default, dir = PageShots.place(NSTemporaryDirectory(), "/") + "/page-shots-\(ProcessInfo.processInfo.processIdentifier)"
        try? fm.createDirectory(atPath: dir + "/page/en", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: dir + "/other", withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: dir) }
        for (p, t) in [("page/voice.html", "<html><title>His voice, before &amp; after</title>"), ("page/two.html", "<p>no title"), ("page/en/index.html", "<link href=\"../../app.css\">"), ("other/voice.html", "<title>Another copy</title>")] {
            try? t.write(toFile: dir + "/" + p, atomically: true, encoding: .utf8)
        }
        let voice = SeenPage(file: dir + "/page/voice.html")
        func bash(_ command: String, _ output: String = "", failed: Bool = false) -> TItem {
            var i = TItem(kind: .tool); i.toolName = "Bash"; i.toolInput = JSONText.encode(["command": command]); i.toolOutput = output; i.status = failed ? "failed" : "done"; i.isError = failed; return i
        }
        func read(_ path: String) -> TItem {
            var i = TItem(kind: .tool); i.toolName = "Read"; i.toolInput = JSONText.encode(["file_path": path]); i.status = "done"; i.meta["images"] = "/kept/20261225-131116-ED67EA.jpg"; return i
        }
        func page(_ calls: [TItem]) -> SeenPage? { PageBook().page(ofPicture: calls.last!, in: calls, dir) }
        func open(_ calls: [TItem]) -> [SeenPage] { PageBook().opened(calls.last!, in: calls, dir) }

        // MARK: the shell's own words
        let c = PageShots.commands("V=~/v; O=/tmp/x; cd $V && P=\"$O/a b.png\"; (cd /elsewhere; ls) ; shot \"page/${N}.html\" $P 'it''s' >out.txt 2>&1 & echo done", in: "/start", home: "/me")
        check("pages: a command line is cut as the shell does it", c.map(\.words) == [["ls"], ["shot", "page/\(PageShots.hole).html", "/tmp/x/a b.png", "its"], ["echo", "done"]] && c.map(\.folder) == ["/elsewhere", "/me/v", "/me/v"], "\(c)")
        let here = PageShots.commands("python3 - <<'E'\nopen('a;b.html')\nE\nls $(mktemp -d)/x", in: "/s", home: "/me")
        check("pages: a here-document is the script of its command, not commands", here.count == 2 && here[0].script == "open('a;b.html')\n" && here[1].words == ["ls", "\(PageShots.hole)/x"], "\(here)")

        // MARK: certain
        check("pages: the command that made the picture names the page", page([bash("V=\(dir); cd $V && bin/pageshot page/voice.html $V/shots/light.png 680 light 2>&1 | tail -2"), read(dir + "/shots/light.png")]) == voice, "")
        check("pages: a browser started for it, into a folder only the shell knows, and in a state of its own",
              page([bash("C=\"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome\"; F=\(dir)/page/voice.html; D=$(mktemp -d /tmp/shot.XXXX); \"$C\" --headless=new --screenshot=$D/a.png \"file://$F?mode=swipe\" >/dev/null 2>&1; echo $D/a.png"), read("/private/tmp/shot.Ocod/a.png")])
              == SeenPage(file: dir + "/page/voice.html", state: "?mode=swipe"), "")
        let script = "const p=await b.newPage();\nawait p.goto('file://\(dir)/page/voice.html');\nawait p.screenshot({path:'\(dir)/s/one.png'});\n"
        check("pages: a script that goes to it and takes the picture", page([bash("node - <<'E'\n\(script)E"), read(dir + "/s/one.png")]) == voice, "")
        check("pages: two pictures in a line, each its own page",
              page([bash("shot \(dir)/page/voice.html /tmp/a.png & shot \(dir)/page/two.html /tmp/b.png & wait"), read("/tmp/b.png")]) == SeenPage(file: dir + "/page/two.html"), "")
        check("pages: looking at the picture's file in between changes nothing", page([bash("shot \(dir)/page/voice.html /tmp/a.png"), bash("ls -la /tmp/a.png", "/tmp/a.png"), read("/tmp/a.png")]) == voice, "")

        // MARK: never a wrong page as the right one
        check("pages: a command with two pages is not certain", page([bash("shot \(dir)/page/voice.html \(dir)/page/two.html /tmp/a.png"), read("/tmp/a.png")]) == nil, "")
        check("pages: a picture made again from something else is of that", page([bash("shot \(dir)/page/voice.html /tmp/a.png"), bash("magick /tmp/x.png -resize 50% /tmp/a.png"), read("/tmp/a.png")]) == nil, "")
        check("pages: a sheet of pictures is of no page", page([bash("python3 - <<'E'\np.goto('file://\(dir)/page/voice.html'); p.screenshot(path='/tmp/1.png')\ncv2.imwrite('/tmp/a.png', np.hstack(q))\nE"), read("/tmp/a.png")]) == nil, "")
        check("pages: copying a page beside a picture is not looking at it", page([bash("cp \(dir)/page/voice.html /tmp/a.png /tmp/out/"), read("/tmp/a.png")]) == nil && open([bash("cp \(dir)/page/voice.html /tmp/out/")]).isEmpty, "")
        check("pages: a command that failed showed nothing", page([bash("shot \(dir)/page/voice.html /tmp/a.png", failed: true), read("/tmp/a.png")]) == nil, "")
        check("pages: a page that is gone is no page", page([bash("shot \(dir)/page/gone.html /tmp/a.png"), read("/tmp/a.png")]) == nil && !SeenPage(file: dir + "/page/gone.html").there && voice.there, "")
        check("pages: a name without its folder is read where the shell stood",
              page([bash("cd \(dir)/other"), bash("shot voice.html /tmp/a.png"), read("/tmp/a.png")]) == SeenPage(file: dir + "/other/voice.html") && page([bash("cd $(cat where)"), bash("shot page/voice.html /tmp/a.png"), read("/tmp/a.png")]) == nil, "")
        check("pages: a picture of something else has none", page([bash("shot \(dir)/page/voice.html /tmp/a.png"), bash("python3 render.py --out /tmp/b.png"), read("/tmp/b.png")]) == nil && page([read("/Users/me/photo.png")]) == nil, "")

        // MARK: what is only offered
        check("pages: one the agent had open is offered, its file only read or changed is not",
              open([bash("O=/tmp/w; /tmp/w/webkit \(dir)/page/two.html $O dark; python3 join.py k.jpg k1 k2")]) == [SeenPage(file: dir + "/page/two.html")] && open([bash("grep -n title \(dir)/page/two.html; python3 -c \"s=open('\(dir)/page/voice.html').read()\"")]).map(\.file) == [], "\(open([bash("python3 -c \"s=open('\(dir)/page/voice.html').read()\"")]))")
        check("pages: a server's page, not what a program asks it for, nor the rest of the web",
              open([bash("node see.mjs b 1512x860 http://localhost:4180/avatar")]) == [SeenPage(address: "http://localhost:4180/avatar")] && open([bash("node see.mjs http://localhost:4180/api/health http://localhost:4180/a.json https://example.com/a.html")]).isEmpty, "")
        var go = TItem(kind: .tool), snap = TItem(kind: .tool), press = TItem(kind: .tool)
        go.toolName = "mcp__safari-browser__open"; go.toolInput = "{\"url\":\"http://localhost:4180/\"}"; go.toolOutput = "w302:10"; go.status = "done"
        snap.toolName = "mcp__safari-browser__screenshot"; snap.toolInput = "{\"tab\":\"w302:10\"}"; snap.status = "done"; snap.meta["images"] = "/kept/a.jpg"
        press.toolName = "mcp__safari-browser__click"; press.toolInput = "{\"tab\":\"w302:10\",\"ref\":\"e4\"}"; press.status = "done"
        check("pages: a browser's picture is of the page its tab went to, until something is done there", page([go, snap]) == SeenPage(address: "http://localhost:4180/") && page([go, press, snap]) == nil, "")

        // MARK: the rows
        var ask = TItem(kind: .user, text: "Build it")
        ask.id = "ask"
        let first = [bash("shot \(dir)/page/voice.html /tmp/a.png"), read("/tmp/a.png")], second = [bash("shot \(dir)/page/voice.html?x=1 /tmp/b.png")], third = [bash("ls")]
        let rows: [TranscriptRow] = [.item(ask), .tools(first), .item(TItem(kind: .assistant, text: "Looks right.")), .tools(second), .tools(third)]
        let runs = PageBook().runs(rows, in: [ask] + first + second + third, dir)
        check("pages: the page has one line in a turn, under the newest calls that had it open, before any picture is looked at",
              runs[rows[1].id]?.ofPicture == voice && runs[rows[1].id]?.line == false && runs[rows[3].id]?.line == true && runs[rows[3].id]?.ofPicture == nil && runs[rows[4].id] == nil, "\(runs)")
        var old = bash("node see.mjs http://localhost:4180/"); old.at = Date().addingTimeInterval(-2 * 86_400)
        check("pages: a server's page of two days ago isn't offered: something else may answer there now", PageBook().runs([.tools([old])], in: [old], dir).isEmpty, "")
        check("pages: named by its title, an index with its folder, an address without http", voice.name == "His voice, before & after" && SeenPage(file: dir + "/page/two.html").name == "two.html" && SeenPage(file: dir + "/page/en/index.html").name == "en/index.html"
              && SeenPage(address: "http://localhost:4180/").name == "localhost:4180" && SeenPage(address: "http://127.0.0.1:80/a/").key == SeenPage(address: "http://localhost:80/a?x").key, "")

        // MARK: given by the app
        do {
            // The chat's own folder is this one, so its pages count though it is a temporary one.
            var ask = TItem(kind: .user, text: "Give me some samples"); ask.at = Date().addingTimeInterval(-60)
            func says(_ t: String) -> TItem { TItem(kind: .assistant, text: t) }
            func row(_ i: TItem) -> TranscriptRow { i.kind == .tool ? .tools([i]) : .item(i) }
            func gift(_ items: [TItem], _ cwd: String? = nil) -> [Int: SeenPage] {
                let rows = items.map(row), out = PageBook().runs(rows, in: items, cwd ?? dir)
                return Dictionary(uniqueKeysWithValues: rows.indices.compactMap { i in out[rows[i].id]?.given.map { (i, $0) } })
            }
            let look = { bash("bin/heavy \"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome\" --headless=new --screenshot=/tmp/l.png \"file://\(dir)/page/voice.html\"") }
            let tag = "<artifact path=\"\(dir)/page/voice.html\" title=\"Samples\"/>", end = TItem(kind: .result)
            check("given: a page made here and only looked at stands in the chat, once, where the turn first had it open", gift([ask, look(), says("Now the notes."), look()]) == [1: voice], "\(gift([ask, look(), says("Now the notes."), look()]))")
            check("given: not one the agent gives itself, before or after", gift([ask, look(), says(tag)]).isEmpty && gift([ask, says("Try it: " + tag), look()]).isEmpty, "")
            check("given: not when it gave another page after it", gift([ask, look(), says("<artifact path=\"\(dir)/page/two.html\"/>")]).isEmpty, "")
            check("given: a turn that ends without it keeps it, and the next turn that opens it takes it along", gift([ask, look(), end, says("On it."), look()]) == [4: voice] && gift([ask, look(), says("Done."), end]) == [1: voice], "")
            let other = { bash("ls") }
            check("given: once turns have ended it stands by the newest answer, but never past what you wrote next",
                  gift([ask, look(), says("a"), other(), says("b"), end]) == [3: voice] && gift([ask, look(), end, says("c"), other(), end]) == [4: voice]
                  && gift([ask, look(), end, says("c"), other()]) == [1: voice] && gift([ask, look(), end, TItem(kind: .user, text: "And now?"), other(), end]) == [1: voice], "")
            let long = [ask, look()] + (0..<23).flatMap { _ in [says("On."), other()] }, more = long + [says("On."), other()]
            check("given: a long turn takes it along, every tenth run", gift(long) == [41: voice] && gift(Array(long.prefix(14))) == [1: voice], "\(gift(long).keys)")
            do {
                let b = PageBook(), short = Array(long.prefix(14))
                func at(_ i: [TItem], _ used: Bool) -> String? { b.runs(i.map(row), in: i, dir, used: { _ in used }).first { $0.value.given != nil }?.key }
                let first = at(short, false), held = at(long, true), let_go = at(more, false)
                check("given: not while you are using it", first != nil && held == first && let_go != first, "\(String(describing: first)) \(String(describing: held)) \(String(describing: let_go))")
            }
            var growing = says("Here: <artifact path=\"\(dir)/page/voi"); growing.live = true
            let book = PageBook(), before = [ask, look(), growing]; growing.text = "Here: " + tag
            let after = Array(before.dropLast()) + [growing]
            check("given: it goes the moment the agent's own tag is written out", book.runs(before.map(row), in: before, dir).values.contains { $0.given != nil } && !book.runs(after.map(row), in: after, dir).values.contains { $0.given != nil }, "")
            let got = bash("curl -sG -m 30 \"https://example.com/search?a=1&b=2\" -o \(dir)/page/voice.html -w '%{http_code}'"), read = bash("python3 -I txt.py Grundriss \(dir)/page/voice.html")
            check("given: never one that was brought from the web; asking the own server for it is something else",
                  gift([ask, got, says("a"), read]).isEmpty && gift([ask, bash("curl -s http://localhost:4000/voice.html | head -3"), says("a"), look()]) == [3: voice], "")
            check("given: not an address in code that is being changed, but one a browser's script goes to",
                  gift([ask, bash("python3 - <<'E'\ns = s.replace('a', 'url=\"http://localhost:4180/voice\"')\nE")]).isEmpty
                  && gift([ask, bash("node - <<'E'\nconst p = await b.newPage(); await p.goto('http://localhost:4180/voice?test=60&call')\nE")]) == [1: SeenPage(address: "http://localhost:4180/voice")], "")
            check("given: asked for again, it is there again", gift([ask, look(), says(tag), end, ask, look()]) == [5: voice], "")
            var late = ask; late.at = Date().addingTimeInterval(3600)
            check("given: not a page from before the chat, nor one in a folder for passing things", gift([late, look()]).isEmpty && gift([ask, look()], "/Users/me/elsewhere").isEmpty, "")
            let serve = bash("node see.mjs http://localhost:4180/voice")
            check("given: a server's page too, and its file's tag counts for it", gift([ask, serve]) == [1: SeenPage(address: "http://localhost:4180/voice")] && gift([ask, serve, says(tag)]).isEmpty && gift([ask, says("<artifact kind=\"page\" url=\"http://localhost:4180/\"/>"), serve]).isEmpty, "")
            check("given: no second line to the same page in that turn", { let i = [ask, look(), says("a"), look()], rows = i.map(row), o = PageBook().runs(rows, in: i, dir); return o[rows[3].id]?.line == false && o[rows[3].id]?.given == nil }(), "")
        }
        // MARK: not shown twice
        do {
            let ask = TItem(kind: .user, text: "Draw it"), end = TItem(kind: .result)
            func says(_ t: String) -> TItem { TItem(kind: .assistant, text: t) }
            func write(_ path: String, _ text: String) -> TItem { var i = TItem(kind: .tool); i.toolName = "Write"; i.toolInput = JSONText.encode(["file_path": path, "content": text]); i.status = "done"; return i }
            /// Which of these calls' pictures are left out, by their place; calls that follow each other are one run, as in a chat.
            func out(_ items: [TItem]) -> [Int] {
                let rows = TranscriptWindow.rows(items), again = PageBook().runs(rows, in: items, "/Users/me/p").values.reduce(into: Set<String>()) { $0.formUnion($1.again) }
                return items.indices.filter { again.contains(items[$0].id) }
            }
            let chrome = "\"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome\" --headless=new", file = "/private/tmp/d/servers.html", tag = "Here it is.\n\n<artifact path=\"\(file)\" title=\"Servers\"/>"
            // The chat of 26 Dec: the page, and one that only frames it in light and dark, whose picture was looked at and thrown away.
            let drawn = bash("cd /private/tmp/d && cat > servers.html <<'E'\n<title>Servers</title><p>The words of the page itself, long enough to be a page of its own, with everything a reader wants to know about it, and some more words after that to be sure.\nE\ncat > wrap.html <<'E'\n<div class=d><iframe src=\"servers.html\" style=\"color-scheme:light\"></iframe></div><div class=d><iframe src=\"servers.html\"></iframe></div>\nE\nP=$(mktemp -d p.XX); \(chrome) --user-data-dir=$P --screenshot=/private/tmp/d/check.png file:///private/tmp/d/wrap.html > /dev/null 2>&1 &\nls -la /private/tmp/d/check.png", "/private/tmp/d/check.png")
            let tidy = bash("cd /private/tmp/d && rm -rf p.* wrap.html check.png && ls", "servers.html")
            let chat = [ask, drawn, read("/private/tmp/d/check.png"), tidy, says(tag), end]
            check("twice: the picture an agent took to check its page is left out once the page is in the answer", out(chat) == [2], "\(out(chat)) \(PageBook().trail(chat[2], chat, "/"))")
            check("twice: while the turn has no answer yet, the picture shows how it goes", out(Array(chat.prefix(4))).isEmpty, "")
            check("twice: a turn's answer says nothing about another turn's picture", out(Array(chat.prefix(4)) + [ask, says(tag)]).isEmpty && out([ask, says(tag), ask] + chat[1...3]).isEmpty, "")
            check("twice: a picture of something else stays", out([ask, drawn, bash("python3 plot.py --out /tmp/plot.png"), read("/tmp/plot.png"), says(tag)]).isEmpty && out([ask, read("/Users/me/photo.png"), says(tag)]).isEmpty, "")
            let sheet = bash("sed 's/a/b/' servers.html > $T/l.html; for m in l d; do \(chrome) --screenshot=$T/$m.png file://$T/$m.html; done; ffmpeg -i $T/l.png -i $T/d.png -filter_complex hstack $T/both.png")
            check("twice: light and dark put together from copies of the page", out([ask, sheet, read("/private/tmp/x/both.png"), says(tag)]) == [2], "\(PageBook().trail(read("/private/tmp/x/both.png"), [], "/"))")
            let script = write("/private/tmp/d/shot.mjs", "await p.goto('file:///private/tmp/d/' + name); await p.screenshot({ path: '/private/tmp/d/' + theme + '.png' })")
            check("twice: a script that was handed the page", out([ask, script, bash("node /private/tmp/d/shot.mjs /private/tmp/d/servers.html"), read("/private/tmp/d/light.png"), says(tag)]) == [3], "")
            check("twice: a script that numbers its pictures, in their folder, and not one that worked elsewhere",
                  out([ask, bash("bash page/try/shots.sh /private/tmp/d/servers.html /private/tmp/d/out"), read("/private/tmp/d/out/3.png"), says(tag)]) == [2] && out([ask, bash("bash page/try/shots.sh /private/tmp/d/servers.html /private/tmp/d/out"), read("/private/tmp/e/3.png"), says(tag)]).isEmpty, "")
            let pic = "<artifact path=\"/tmp/plot.png\" title=\"Plot\"/>"
            check("twice: a picture that is in the answer itself", out([ask, bash("python3 plot.py --out /tmp/plot.png"), read("/tmp/plot.png"), says(pic)]) == [2] && out([ask, read("/tmp/plot.png"), says("<artifact kind=\"carousel\" paths=\"/tmp/a.png|/tmp/plot.png\"/>")]) == [1], "")
            check("twice: a table or a sound in the answer doesn't show what a picture does", out([ask, bash("shot data.csv voice.mp3 /tmp/a.png"), read("/tmp/a.png"), says("<artifact path=\"/x/data.csv\"/><artifact path=\"/x/voice.mp3\"/>")]).isEmpty, "")
            check("twice: under the newest one stands the next that shows something else",
                  out([ask, drawn, read("/Users/me/photo.png"), read("/private/tmp/d/check.png"), says(tag)]) == [3] && out([ask, drawn, read("/private/tmp/d/check.png"), read("/Users/me/photo.png"), says(tag)]).isEmpty, "")
            let served = bash("node see.mjs http://localhost:4180/ /tmp/s.png"), live = "<artifact kind=\"page\" url=\"http://localhost:4180/\" title=\"Shop\"/>"
            check("twice: a server's page, by its port", out([ask, served, read("/tmp/s.png"), says(live)]) == [2] && out([ask, served, read("/tmp/s.png"), says(live.replacingOccurrences(of: "4180", with: "4181"))]).isEmpty, "")
            // Put there by the app, under the same calls.
            let look = bash("\(chrome) --screenshot=/tmp/l.png \"file://\(dir)/page/voice.html\""), items = [ask, look, read("/tmp/l.png")], rows = TranscriptWindow.rows(items)
            var began = ask; began.at = Date().addingTimeInterval(-60)
            let one = PageBook().runs(rows, in: [began] + items[1...], dir)[rows[1].id]
            check("twice: nor the picture of a page the app put there", one?.given == voice && one?.again == [items[2].id], "\(String(describing: one))")
        }
        do {
            // Only the rows drawn count: over what you wrote above them no page is looked for, and the page is the same as with all.
            var ask = TItem(kind: .user, text: "Samples?"); ask.at = Date().addingTimeInterval(-60)
            let look = bash("\(PageShots.hole)", ""), see = bash("shot \(dir)/page/voice.html"), next = TItem(kind: .user, text: "And now?"), items = [ask, look, see, TItem(kind: .assistant, text: "Done."), next, TItem(kind: .assistant, text: "Yes."), bash("ls")]
            let all = TranscriptWindow.rows(items)
            func given(_ rows: [TranscriptRow]) -> SeenPage? { PageBook().runs(rows, in: items, dir).values.compactMap(\.given).first }
            check("given: found from the rows drawn as from all of them", given(all) == voice && given(Array(all.suffix(3))) == nil && given(Array(all.dropFirst(1))) == voice && given([all[0], all[1]]) == voice, "")
        }
        let at = URL(string: "http://localhost:4230/face")!
        func why(_ code: Int, _ u: URL, _ domain: String = NSURLErrorDomain) -> PageTrouble? { PageTrouble.of(NSError(domain: domain, code: code), u) }
        check("pages: a server that is gone is told from a load that was only replaced and from an address elsewhere",
              why(NSURLErrorCannotConnectToHost, at) == .stopped && why(NSURLErrorCancelled, at) == nil && why(102, at, "WebKitErrorDomain") == nil && why(NSURLErrorCannotConnectToHost, URL(string: "https://example.com/")!) != .stopped, "")
        check("pages: agents are told that a page from a server goes with it", AgentPrompts.artifacts.contains("a server stops with the Mac or this app") && AgentPrompts.artifacts.contains("set of samples"), "")

        // MARK: opened
        let r = SeenPage(file: dir + "/page/voice.html", state: "?mode=swipe").ref(picture: "/tmp/a.png"), a = SeenPage(address: "http://localhost:4180/x").ref()
        check("pages: opened as the page itself, its picture one click away", FileKind.of(r) == .web && r.pageURL.query == "mode=swipe" && r.pageURL.path == voice.file && r.options["picture"] == "/tmp/a.png" && a.isPage && a.symbol == "globe" && a.id != SeenPage(address: "http://localhost:4181/").ref().id, "\(r) \(a)")
        check("pages: beside a picture it may not be of, it comes along", SeenPage(beside: ArtifactRef(path: "/a.png", options: voice.beside).options) == voice && SeenPage(beside: [:]) == nil, "")
        check("pages: a page may read as far up as its own links go, and no further than that", ArtifactWeb.room(URL(fileURLWithPath: dir + "/page/en/index.html")).path == dir && ArtifactWeb.room(URL(fileURLWithPath: voice.file)).path == dir + "/page", ArtifactWeb.room(URL(fileURLWithPath: dir + "/page/en/index.html")).path)
        let tag = Artifacts.split("Try it:\n<artifact kind=\"page\" url=\"http://localhost:5173/\" title=\"Shop\"/>").refs.first, away = Artifacts.split("<artifact kind=\"page\" url=\"https://example.com/\" title=\"Shop\"/>").refs
        check("pages: an agent can put a server's page in the chat; one from elsewhere stays out", tag?.isPage == true && tag?.name == "Shop" && away.isEmpty && tag?.opensPage == true, "\(String(describing: tag)) \(away)")
        check("agents are told to give the page before they test it, and never a picture of it", AgentPrompts.artifacts.contains("Let the user try things early") && AgentPrompts.artifacts.contains("the page itself, not the picture of it"), "")

        // MARK: names and signs
        let kept = ToolImages.folder.path + "/20261225-131116-ED67EA.jpg"
        check("pictures: a kept copy isn't called after the time", ArtifactRef(path: kept).name == "Picture" && ArtifactRef(path: kept, title: "page-light.png").name == "page-light.png" && ArtifactRef(path: "/a/20261225-131116-ED67EA.jpg").name == "20261225-131116-ED67EA.jpg", ArtifactRef(path: kept).name)
        check("tabs: a sign for what a file is", ArtifactRef(path: "/a.png").tabSign == "photo" && ArtifactRef(path: "/a.html").tabSign == "globe" && ArtifactRef(path: "/a.swift").tabSign == "curlybraces" && ArtifactRef(path: "/a.md").tabSign == "doc.text" && ArtifactRef(path: "/a.mp4").tabSign == "film", "")
        check("pages: a port nothing listens at is told at once", !PageShots.answers(1) && !PageShots.answers(70_000), "")
        sides(check)
    }

    /// A side chat opened as a chat stays one that can be found.
    @MainActor private static func sides(_ check: (String, Bool, String) -> Void) {
        let m = AppModel.shared, store = m.sessions, was = m.selection
        let a = store.create(provider: .claude, cwd: "/tmp", accountId: "", title: "unit: asked on"), b = store.create(provider: .claude, cwd: "/tmp", accountId: "", parent: a, kind: .fork, title: "btw: Which weeks?")
        b.side = true
        b.items = [TItem(kind: .user, text: "Which weeks?")]
        func listed() -> Bool { SidebarLines(store, SidebarOrder.shared).lines([a]).contains { $0.session?.id == b.id } }
        let before = listed(), name = b.asked
        m.openSide(b)
        let beside = m.selection == .session(a.id) && m.dockTab == .chat(b.id)
        var named: [UUID] = []
        SessionNamer.hook = { named.append($0.id) }
        m.makeChat(b)
        SessionNamer.hook = nil
        check("side chats: opened as a chat, one gets a short name like any other", named == [b.id], "\(named.count)")
        check("side chats: found in Search, one opens beside its chat", beside, "\(String(describing: m.selection))")
        check("side chats: opened as a chat, one is in the sidebar under its chat, by what you asked", !before && listed() && name == "Which weeks?" && b.title == name && !b.side && m.selection == .session(b.id) && !m.dockTabs.contains(.chat(b.id)), "\(before) \(listed()) \(b.title)")
        store.delete(b); store.delete(a)
        m.selection = was
    }
}
