import AppKit
import SwiftUI
import WebKit

/// Self-test checks (--units) for the window as one sheet, the panel's home and the tasks (docs/quiet/SPEC.md).
@MainActor
enum WindowTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        window(check)
        board(check)
        undo(check)
    }

    // MARK: the window

    private static func window(_ check: (String, Bool, String) -> Void) {
        check("panel: as wide as you made it while the page keeps its room", MainPanels.panel(400, in: 900) == 400 && MainPanels.panel(400, in: 760) == 400, "\(MainPanels.panel(400, in: 760))")
        check("panel: gives way in a narrow window, down to its least", MainPanels.panel(400, in: 672) == 312 && MainPanels.panel(400, in: 500) == MainPanels.panelLeast, "\(MainPanels.panel(400, in: 672))")
        check("panel: one made narrower than that stays as narrow", MainPanels.panel(260, in: 500) == 260, "\(MainPanels.panel(260, in: 500))")
        check("top line: the window buttons' line fits in it", WindowTopBar.line >= 22 && WindowTopBar.line <= Theme.topLine, "\(WindowTopBar.line)")
        check("title: a long name keeps its beginning and end", CrumbWord.short("claude/coworker-code-next-window-part") == "claude/coworker-c…-window-part" && CrumbWord.short("main") == "main",
              CrumbWord.short("claude/coworker-code-next-window-part"))
        check("panel home: its lines stand in the middle of the upper half, never over the top",
              DockHome.top(800) == (400 - 6 * DockHome.row) / 2 && DockHome.top(200) == 8, "\(DockHome.top(800))")
        let look = Look.shared, kept = (look.divide, look.files, look.bar, look.behind, look.gray, look.blur, look.color, look.projectColor), icons = look.projectIcons
        look.gray = 0.4; look.blur = 30; look.color = 0.9; look.projectIcons = .gray
        look.before()
        let before = look.projectIcons == .color && look.divide == .apart && look.files == .card && look.bar == .full && look.behind == .system && look.projectColor && !look.divide.joined
        look.projectIcons = .gray
        look.reset()
        let quiet = look.projectIcons == .color && look.divide == .tint && look.files == .page && look.bar == .column && look.behind == .solid && !look.projectColor && look.gray == Look.grayStart && look.blur == Look.blurStart && look.color == Look.colorStart
        check("look: As before and Quiet set every choice", before && quiet, "")
        (look.divide, look.files, look.bar, look.behind, look.gray, look.blur, look.color, look.projectColor) = kept
        look.projectIcons = icons
        let blur = { (b: Look.Behind, solid: Bool) in SidebarBackdrop.blur(b, solid: solid, gray: 12.4) }
        check("look: fluid has a blur of its own under the glass, gray the one you chose, the rest and full screen none",
              blur(.fluid, false) == 30 && blur(.gray, false) == 12 && blur(.fluid, true) == 0 && blur(.gray, true) == 0
              && Look.Behind.allCases.allSatisfy { $0.clear == (blur($0, false) > 0) }, "")
        let mine = NSTemporaryDirectory() + "access-" + UUID().uuidString
        let gone = FileAccess.full(mine)
        try? "x".write(toFile: mine, atomically: true, encoding: .utf8)
        check("files: Full Disk Access is what can be read", !gone && FileAccess.full(mine) && FileAccess.settings.scheme == "x-apple.systempreferences", "")
        try? FileManager.default.removeItem(atPath: mine)
        check("replies: every agent is told to write one short paragraph with its link", AgentPrompts.rules.contains("one short paragraph") && AgentPrompts.rules.contains("at most 45 words"), "")
        check("files: every agent is told to stay out of other apps' data", AgentPrompts.rules.contains("~/Library/Group Containers"), "")
        narrow(check)
        colors(check)
        keys(check)
    }

    /// ⌘Return and Esc answer a waiting question only while the message box of its window is empty: ⌘Return on a typed message
    /// allowed the command it was about (26 Dec 2026).
    private static func keys(_ check: (String, Bool, String) -> Void) {
        let bus = ComposerBus(), chat = UUID(), box = ImageTray(), place = NSView()
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 60, height: 60), styleMask: [.titled], backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        defer { w.close() }
        w.contentView?.addSubview(place); box.anchor = place
        let empty = bus.typing(beside: chat)
        bus.wrote(true, in: box)
        let typed = bus.typing(beside: chat)
        bus.wrote(false, in: box)
        let sent = bus.typing(beside: chat)
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        let after = bus.typing(beside: chat)
        check("keys: with something in the message box ⌘Return and Esc are its own, and a moment after it is sent", !empty && typed && sent && !after, "\(empty) \(typed) \(sent) \(after)")
        bus.wrote(true, in: box)
        let open = bus.typing(beside: chat)
        place.removeFromSuperview()
        check("keys: a box whose window is gone keeps them from nobody", open && !bus.typing(beside: chat), "\(open)")
    }

    /// With the projects hidden, as narrow as the list gets: the line over it and the one at its foot fit, whatever is in them.
    private static func narrow(_ check: (String, Bool, String) -> Void) {
        let m = AppModel.shared, d = UserDefaults.standard, kept = (m.bugMode, m.railPage, m.showRail, d.string(forKey: SlimPlaces.key))
        func least(_ v: some View) -> CGFloat { NSHostingController(rootView: v.environmentObject(m)).sizeThatFits(in: NSSize(width: 1, height: 60)).width }
        for bug in [false, true] {
            m.bugMode = bug
            let w = least(WindowTopBar())
            check("top line: its buttons fit the least width\(bug ? ", Bug Mode's too" : "")", w <= WindowTopBar.least && w > WindowTopBar.least - 30, "\(w) in \(WindowTopBar.least)")
        }
        m.bugMode = false
        // The list goes down to 200, 8 of it at each side.
        PhoneDevices.shared.demo(PhoneDevices.demoList)
        for s in SleepStage.allCases {
            SleepSwitch.shared.demo(s)
            let w = least(SleepPill())
            check("sidebar's foot: \(s.title) and the phone beside it fit the least width", w <= 184 && w > 50, "\(w)")
        }
        SleepSwitch.shared.demo(.allow); PhoneDevices.shared.demo(nil)
        d.removeObject(forKey: SleepSwitch.key)
        // Every page there is, and the way back to the chats.
        d.set(SlimPlaces(rail: NavItem.allCases).raw, forKey: SlimPlaces.key)
        m.railPage = .jobs
        let w = least(SlimFoot())
        check("list's foot: your icon, every page and a new version fit the least width", w + 26 <= 210, "\(w)")
        m.showRail = false
        // The row with the most in it: three CLIs, the week and a long time.
        let snaps = m.usage.snapshots, was = LookDemo.accounts(), limit = d.string(forKey: AccountStrip.limitKey)
        for l in ["five", "week"] {
            d.set(l, forKey: AccountStrip.limitKey)
            AccountRoom.shared.look()
            let column = least(ColumnFoot(rail: false))
            check("column's foot: every page, the CLI's limits (\(l)), a new version and the gear fit the least width", column + 26 <= 210 && AccountRoom.shared.shown.rooms.count == 3, "\(column)")
        }
        d.set(limit, forKey: AccountStrip.limitKey)
        m.accounts.restoreForTests(was)
        m.usage.setForTests(snaps)
        AccountRoom.shared.look()
        m.showRail = false; let without = WindowTopBar.listLeast
        m.showRail = true; let with = WindowTopBar.listLeast
        check("list: its least width leaves the top line's buttons their room, with the projects and without", without == max(210, WindowTopBar.least) && with >= 200 && with + RailView.width >= WindowTopBar.least, "\(without) \(with)")
        (m.bugMode, m.railPage, m.showRail) = (kept.0, kept.1, kept.2)
        d.set(kept.3, forKey: SlimPlaces.key)
    }

    // MARK: the projects' colors behind the sidebar

    private static func colors(_ check: (String, Bool, String) -> Void) {
        func lab(_ v: UInt32) -> OKLab { OKLab(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255) }
        let there: [UInt32] = [0xFFFFFF, 0x000000, 0x3B82F6, 0xF2A33A, 0xEBEBED, 0x123456]
        let back = there.map { v -> UInt32 in let c = lab(v).rgb; return UInt32((c.red * 255).rounded()) << 16 | UInt32((c.green * 255).rounded()) << 8 | UInt32((c.blue * 255).rounded()) }
        check("color: there and back it is the same one", back == there, "\(back.map { String($0, radix: 16) })")

        /// A made-up logo: a ground, a disc on it, and what is drawn over that.
        func logo(_ ground: UInt32?, _ disc: UInt32, dots: UInt32? = nil) -> CGImage {
            let c = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            if let ground { c.setFillColor(Theme.hex(ground).cgColor); c.fill(CGRect(x: 0, y: 0, width: 64, height: 64)) }
            c.setFillColor(Theme.hex(disc).cgColor); c.fillEllipse(in: CGRect(x: 14, y: 14, width: 36, height: 36))
            if let dots { c.setFillColor(Theme.hex(dots).cgColor); c.fill(CGRect(x: 30, y: 30, width: 4, height: 4)) }
            return c.makeImage()!
        }
        func off(_ c: OKLab?, _ v: UInt32) -> Double { c.map { let d = abs($0.hue - lab(v).hue); return min(d, 360 - d) } ?? 999 }
        let blue = OKLab.main(of: logo(0xFFFFFF, 0x3B82F6)), alone = OKLab.main(of: logo(nil, 0xF2A33A)), most = OKLab.main(of: logo(0x2A864A, 0xD2453C))
        check("logo: its color is the one most of it has, on white, alone or beside another", off(blue, 0x3B82F6) < 6 && off(alone, 0xF2A33A) < 6 && off(most, 0x2A864A) < 12,
              [blue, alone, most].map { "\(Int($0?.hue ?? -1))" }.joined(separator: " "))
        check("logo: black, white and gray have none, and a red dot on them neither",
              OKLab.main(of: logo(0xFFFFFF, 0x111111)) == nil && OKLab.main(of: logo(nil, 0x8E8E93)) == nil && OKLab.main(of: logo(0xFFFFFF, 0x111111, dots: 0xD2453C)) == nil, "")

        check("blend: hues lie around the circle from their widest gap on, near ones are one", ColorMesh.order([350, 10, 262, 255, 145]) == [145, 255, 350, 370] && ColorMesh.order([5, 355]).count == 1,
              "\(ColorMesh.order([350, 10, 262, 255, 145])) \(ColorMesh.order([5, 355]))")
        check("blend: only hues there are, each at least once; one alone gets its neighbors", Set(ColorMesh.spread([72, 145, 260], over: 7)) == [72, 145, 260] && ColorMesh.spread([200], over: 3) == [176, 200, 224] && ColorMesh.spread([], over: 3).isEmpty,
              "\(ColorMesh.spread([72, 145, 260], over: 7)) \(ColorMesh.spread([200], over: 3))")

        // Words on it: at every hue and strength about as clear as on the plain gray, in light and dark.
        func light(_ r: Double, _ g: Double, _ b: Double) -> Double { let c = [r, g, b].map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }; return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2] }
        func contrast(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }
        func of(_ v: UInt32) -> Double { light(Double(v >> 16 & 255) / 255, Double(v >> 8 & 255) / 255, Double(v & 255) / 255) }
        for (dark, word, gray) in [(false, 0x6E6E73 as UInt32, 0xEBEBED as UInt32), (true, 0xA3A3A3, 0x1E1E20)] {
            var least = 99.0, at = "", strong = 99.0
            for s in [0, 0.5, 1.0] {
                // Past the middle the light one gets darker, so there it may cost a little.
                defer { if s == 0.5 { strong = least; least = 99 } }
                for h in stride(from: 0.0, to: 360, by: 6) {
                    let c = ProjectLight.solid(OKLab(l: 0.6, chroma: 0.2, hue: h), dark: dark, strength: s).rgb, k = contrast(light(c.red, c.green, c.blue), of(word))
                    if k < least { (least, at) = (k, "\(Int(h)) at \(s)") }
                }
                // The blend, point by point.
                guard let p = ProjectLight.Wish([10, 72, 145, 200, 262, 310].map { OKLab(l: 0.6, chroma: 0.2, hue: $0) }, dark: dark, strength: s).picture(), let d = p.dataProvider?.data as Data? else { least = 0; break }
                for i in stride(from: 0, to: d.count, by: 4 * 97) {
                    let k = contrast(light(Double(d[i]) / 255, Double(d[i + 1]) / 255, Double(d[i + 2]) / 255), of(word))
                    if k < least { (least, at) = (k, "blend at \(s)") }
                }
            }
            let need = contrast(of(gray), of(word))
            check("sidebar: gray words on every color, \(dark ? "dark" : "light"): as clear as on the gray", strong >= need - (dark ? 1.4 : 0.12) && least >= need - (dark ? 1.4 : 0.3),
                  String(format: "least %.2f, at full strength %.2f (%@), on the gray %.2f", strong, least, at, need))
        }
        // The two grays of the small words, as light mode draws them: the faint one was 3.3 to 1 on white (26 Dec 2026).
        var grays: [Double] = []
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            grays = [Theme.text2, Theme.text3].compactMap { NSColor($0).usingColorSpace(.sRGB) }.map { light(Double($0.redComponent), Double($0.greenComponent), Double($0.blueComponent)) }
        }
        let clear = grays.map { min(contrast($0, of(0xFFFFFF)), contrast($0, of(0xF3F3F3))) }
        check("light: the faint gray can be read on white and on the list, and still differs from the other", clear.count == 2 && clear[1] >= 4.5 && clear[0] > clear[1] + 1, "\(clear)")
        // The slider does something all the way: half of it is a step you can see, for every hue.
        for dark in [false, true] {
            func step(_ h: Double, _ a: Double, _ b: Double) -> Double {
                let x = ProjectLight.solid(OKLab(l: 0.6, chroma: 0.2, hue: h), dark: dark, strength: a), y = ProjectLight.solid(OKLab(l: 0.6, chroma: 0.2, hue: h), dark: dark, strength: b)
                return 100 * sqrt(pow(x.l - y.l, 2) + pow(x.a - y.a, 2) + pow(x.b - y.b, 2))
            }
            let least = stride(from: 0.0, to: 360, by: 6).map { min(step($0, 0, 0.5), step($0, 0.5, 1)) }.min() ?? 0
            check("sidebar: each half of the Color slider can be seen, \(dark ? "dark" : "light")", least > 1.9, String(format: "least step %.2f", least))
        }
        let some = [255.0, 145, 30].map { OKLab(l: 0.6, chroma: 0.2, hue: $0) }
        check("blend: the same picture for the same projects in another order", ProjectLight.Wish(some, dark: false, strength: 0.5) == ProjectLight.Wish(some.reversed(), dark: false, strength: 0.5), "")
        /// How colorful the blend is at a place in it.
        func color(_ x: Double, _ y: Double, dark: Bool) -> Double {
            guard let p = ProjectLight.Wish(some, dark: dark, strength: 1).picture(), let d = p.dataProvider?.data as Data? else { return -1 }
            let i = (Int(y * Double(p.height)) * p.width + Int(x * Double(p.width))) * 4
            return OKLab(red: Double(d[i]) / 255, green: Double(d[i + 1]) / 255, blue: Double(d[i + 2]) / 255).chroma
        }
        for dark in [false, true] {
            let edge = min(color(0.05, 0.05, dark: dark), color(0.05, 0.6, dark: dark), color(0.3, 0.97, dark: dark)), words = max(color(0.85, 0.45, dark: dark), color(0.85, 0.6, dark: dark))
            check("blend: its colors stand at the edges, the words on paper, \(dark ? "dark" : "light")", edge > 0.02 && words >= 0 && words < edge / 2, String(format: "%.3f at the edges, %.3f under the words", edge, words))
        }
        let at = { (s: Double, dark: Bool) in ProjectLight.Wish(some, dark: dark, strength: s) }
        let made = [at(0.5, false), at(1, false), ProjectLight.Wish([lab(0x2A864A)], dark: false, strength: 0.55), at(0.55, true)]
        check("blend: until one is ready the nearest of the same projects stands in, not the last one made", ProjectLight.nearest(at(0.55, false), in: made) == made[0] && ProjectLight.nearest(at(0.9, true), in: made) == made[3], "")
        // The app itself once gave black to every project with Humanlike in its name: its logo's color counts.
        var seeded = Workspace(name: "Zebra", path: "/tmp/zebra-logo")
        seeded.color = "black"
        let pic = FileManager.default.temporaryDirectory.appendingPathComponent("zebra-\(UUID().uuidString).png")
        try? NSImage(cgImage: logo(0x3B82F6, 0xFFFFFF), size: NSSize(width: 64, height: 64)).pngData?.write(to: pic)
        ProjectIcons.shared.setCustom(seeded, from: pic)
        let blue2 = ProjectLight.shared.color(of: seeded)
        seeded.color = "gray"; let gray = ProjectLight.shared.color(of: seeded)
        ProjectIcons.shared.clearCustom(seeded)
        try? FileManager.default.removeItem(at: pic)
        check("project: a black one with a colored logo has the logo's color", off(blue2, 0x3B82F6) < 8, "\(Int(blue2?.hue ?? -1))")
        // A color you gave wins, black is none, a project without a logo has its own.
        var w = Workspace(name: "Zebra", path: "/tmp/zebra-none")
        let own = ProjectLight.shared.color(of: w)
        w.color = "green"; let given = ProjectLight.shared.color(of: w)
        w.color = "black"; let none = ProjectLight.shared.color(of: w)
        check("project: gray stays gray, whatever its logo", gray == nil, "")
        check("project: the color you gave it, black for none, else its own", off(own, ProjectColor.tones[ProjectColor.place("Zebra")]) < 2 && off(given, 0x30C759) < 6 && none == nil, "\(Int(own?.hue ?? -1)) \(Int(given?.hue ?? -1))")
    }

    // MARK: what a list of tasks shows

    private static func issue(_ n: Int, _ type: String, _ priority: Int = 0, parent: Int? = nil, title: String? = nil) -> LinearIssue {
        LinearIssue(id: "HAR-\(n)", title: title ?? "Task \(n)", status: type, statusType: type, priority: priority, parentId: parent.map { "HAR-\($0)" }, order: n)
    }

    private static func board(_ check: (String, Bool, String) -> Void) {
        let list = [issue(1, "backlog", 1), issue(2, "unstarted"), issue(3, "started"), issue(4, "unstarted", 2), issue(5, "unstarted", parent: 2),
                    issue(6, "triage"), issue(7, "started", parent: 2), issue(8, "backlog", parent: 1)]
        func names(_ g: [TaskGroup]) -> String { g.map { $0.title + ":" + $0.tasks.map { n in n.id + (n.kids.isEmpty ? "" : "(" + n.kids.map(\.id).joined(separator: " ") + ")") }.joined(separator: ",") }.joined(separator: " | ") }
        let g = TaskView().groups(list)
        check("tasks: Now is in progress, Next is to do by priority, Later the rest, folded; a sub-task in progress stands on its own",
              names(g) == "Now:HAR-3,HAR-7 | Next:HAR-4,HAR-2(HAR-5) | Later:HAR-1(HAR-8),HAR-6" && g.map(\.folded) == [false, false, true], names(g))
        check("tasks: an empty group has no heading", TaskView().groups([issue(2, "unstarted")]).map(\.title) == ["Next"] && TaskView().groups([]).isEmpty, "")
        check("tasks: typing finds in every group", names(TaskView().groups(list, query: "task 1")) == "Later:HAR-1", names(TaskView().groups(list, query: "task 1")))
        let many = (10..<20).map { issue($0, "unstarted") } + [issue(3, "started")]
        let soon = TaskGroup.soon(TaskView().groups(many + [issue(1, "backlog")]))
        check("panel home: four tasks at most between Now and Next, none of Later", names(soon) == "Now:HAR-3 | Next:HAR-10,HAR-11,HAR-12" && TaskGroup.soon(TaskView().groups([issue(1, "backlog")])).isEmpty, names(soon))
        check("tasks: all of them are counted, sub-tasks inside theirs", TaskGroup.count(g) == 6, "\(TaskGroup.count(g))")
        // Two projects can show the same tasks: Start works in the one that is open.
        let one = Workspace(name: "One", path: "/tmp/one"), two = Workspace(name: "Two", path: "/tmp/two")
        func row(_ w: Workspace?) -> TaskRow { TaskRow(issue: list[1], actions: TaskActions(issue: list[1], scope: "P", workspace: w)) }
        var told = one; told.instructions = "Test first."
        check("tasks: a row is drawn again when its project or its instructions are others", row(one) == row(one) && row(one) != row(two) && row(one) != row(told) && row(one) != row(nil), "")
        let waits = LinearIssue(id: LinearIssue.unwritten + "1", title: "New", status: "Todo", statusType: "unstarted", priority: 0)
        check("tasks: one Linear is still writing down is not kept for the next launch", LinearHub.settled(["P": [waits, list[1]]])["P"]?.map(\.id) == ["HAR-2"], "")
        // The view kept from before: groups by status were what you got without choosing.
        var old = TaskView(); old.group = .status; old.sort = .title
        var named = old; named.name = "By status"
        var label = old; label.group = .label
        check("tasks: a view from before stands in Now, Next and Later, a named or chosen one stays", old.brought().group == .focus && old.brought().sort == .title
              && named.brought().group == .status && label.brought().group == .label, "")
        let kept = try? JSONDecoder().decode(TaskView.self, from: Data(#"{"name":"Mine","group":"Status","sort":"Title","show":"Mine","subtasks":true}"#.utf8))
        check("tasks: a saved view still reads", kept?.group == .status && kept?.show == .mine, "\(String(describing: kept))")
        // Which chat works on which task.
        let ids = ["Work on Linear issue HAR-41: Move the calendar\nhttps://x", "HAR-52: Login on iPad", "Fix HAR-41: it", "Note: 3 things", "HAR-41 without a colon", "a-1: lower", "Θ-3: greek"].map(TaskChats.issue(in:))
        check("tasks: a chat's first message or title names its task", ids == ["HAR-41", "HAR-52", nil, nil, nil, nil, "Θ-3"], "\(ids)")
        let a = AgentSession(provider: .claude, title: "HAR-9: Gift cards", accountId: "", cwd: "/tmp"), b = AgentSession(provider: .claude, title: "Gift cards", accountId: "", cwd: "/tmp")
        b.items = [TItem(kind: .user, text: TaskChats.ask + "HAR-9: Gift cards")]
        let c = AgentSession(provider: .claude, title: "HAR-9: Gift cards", accountId: "", cwd: "/tmp")
        c.archivedAt = Date()
        check("tasks: a renamed chat still has its task, an archived one lets it go", TaskChats.byIssue([a, c])["HAR-9"] === a && TaskChats.byIssue([c]).isEmpty && TaskChats.byIssue([b])["HAR-9"] === b, "")
        b.background = 1
        check("tasks: of two chats on a task the one at work counts", TaskChats.byIssue([a, b])["HAR-9"] === b && TaskChats.byIssue([b, a])["HAR-9"] === b, "")
        b.background = 0
        // A task's first lines.
        let md = "## Why\n\nGuests see **net** prices. Read [the law](https://x.example/law).\n\n![shot](https://x/y.png)\n- [ ] Show tax\n- [x] Old links\n\n---\n1. Then\nfive\nsix"
        let first = TaskText.opening(md)
        check("tasks: the first lines are plain words", first == "Why\nGuests see net prices. Read the law.\nShow tax\nOld links\n1. Then…", first)
        check("tasks: a long text is cut, an empty one is nothing", TaskText.opening(String(repeating: "word ", count: 300)).count <= 421 && TaskText.opening("\n \n").isEmpty, "")
    }

    // MARK: Undo

    private static func undo(_ check: (String, Bool, String) -> Void) {
        let hub = LinearHub()
        var sent: [String] = [], fail = false
        hub.stand = { tool, args in
            if fail { throw HumanlikeMCP.Failure(message: "no network") }
            sent.append(tool + " " + (args.s("id") ?? args.s("title") ?? "") + " " + (args.s("state") ?? ""))
            return ["issue": ["id": "HAR-90", "title": args.s("title") ?? "", "description": "Its text", "statusType": "unstarted", "status": "Todo"]]
        }
        let list = [issue(1, "unstarted"), issue(2, "unstarted"), issue(3, "started")]
        hub.demo(projects: [LinearProject(id: "P", name: "P", team: "HAR")], issues: ["P": list])
        /// Lets what was started on the main actor run.
        func settle(_ s: Double = 0.05) { ChatFilesTests.settle(s) }
        hub.finish(list[0], scope: "P")
        hub.finish(list[0], scope: "P")
        check("undo: a checked off task is struck but still there, and Linear isn't told", hub.closing.map(\.id) == ["HAR-1"] && hub.tasks("P").count == 3 && sent.isEmpty, "\(hub.closing.count) \(sent)")
        hub.undoFinish(); settle()
        check("undo: brings it back", hub.closing.isEmpty && hub.tasks("P").count == 3 && sent.isEmpty, "\(sent)")
        hub.finish(list[0], scope: "P"); hub.finish(list[1], scope: "P")
        hub.listShown(true); hub.listShown(false); settle()
        check("undo: the list closed, Linear is told of all of them at once", sent == ["save_issue HAR-1 completed", "save_issue HAR-2 completed"] && hub.tasks("P").map(\.id) == ["HAR-3"] && hub.untold.isEmpty, "\(sent)")
        // From the panel's home to the tab: one list goes as the other comes.
        sent = []
        hub.listShown(true); hub.finish(list[2], scope: "P"); hub.listShown(false); hub.listShown(true); settle()
        check("undo: stays while another list takes over", sent.isEmpty && hub.closing.count == 1, "\(sent)")
        fail = true
        hub.tell(); settle()
        check("undo: what Linear couldn't be told stays done here and is kept for later", hub.untold.map(\.id) == ["HAR-3"] && hub.tasks("P").isEmpty && hub.error != nil, "\(hub.untold)")
        fail = false
        Task { await hub.tellUntold() }; settle()
        check("undo: and is told the next time", sent == ["save_issue HAR-3 completed"] && hub.untold.isEmpty, "\(sent)")
        // A new task shows at once and takes its number when Linear has given it one.
        sent = []; hub.error = nil
        Task { try? await hub.addTask("Gift cards", scope: "P", parent: nil) }
        settle()
        check("tasks: a new one goes under Next, once", sent == ["save_issue Gift cards unstarted"] && hub.tasks("P").map(\.id) == ["HAR-90"] && TaskView().groups(hub.tasks("P")).map(\.title) == ["Next"], "\(sent) \(hub.tasks("P").map(\.id))")
        fail = true
        Task { do { try await hub.addTask("Never", scope: "P") } catch { hub.error = "said" } }
        settle()
        check("tasks: one Linear refused leaves nothing behind", hub.tasks("P").map(\.id) == ["HAR-90"] && hub.error == "said", "\(hub.tasks("P").map(\.id))")
        fail = false; sent = []
        Task { await hub.readText("HAR-90"); await hub.readText("HAR-90") }; settle()
        check("tasks: a text is read once", sent.count == 1 && hub.texts["HAR-90"] == "Its text", "\(sent)")
    }
}

/// `--window-test`, with COWORKER_CODE_SUPPORT set to an empty folder: the made-up project (LookShots) clicked through.
/// Mouse events go to the view the window itself finds under a point, title bar included; the pointer doesn't move, the
/// app doesn't come to the front, and Linear is never asked. Places are worked out from the sizes the views use.
@MainActor
enum WindowClicks {
    private static var bad = 0
    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        if !ok { bad += 1 }
        print((ok ? "PASS  " : "FAIL  ") + name + (ok || detail.isEmpty ? "" : ": " + detail))
    }

    static func run() {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task { @MainActor in
            LookShots.offline = true
            await rest(1.5)
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width > 600 }) else { print("no window"); exit(1) }
            LookDemo.make()
            let look = Look.shared, m = AppModel.shared, hub = LinearHub.shared
            let kept = (look.divide, look.files, look.bar, look.behind, look.projectColor)
            look.reset()
            (m.showSidebar, m.showRail, m.showDock, m.railPage, m.projectFocus) = (true, true, false, .chats, nil)
            UserDefaults.standard.set(400.0, forKey: "dockWidth")     // as another test may have left it
            w.setContentSize(NSSize(width: 1240, height: 800))
            // WINDOW_ONLY=close: ⌘W alone.
            if ProcessInfo.processInfo.environment["WINDOW_ONLY"] == "close" {
                await closeKey(w)
                (look.divide, look.files, look.bar, look.behind, look.projectColor) = kept
                print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
                exit(bad == 0 ? 0 : 1)
            }
            m.selection = .session(LookDemo.files.id)
            await rest(0.6)
            m.selection = .session(LookDemo.calendar.id)
            await rest(1)
            if let part = ProcessInfo.processInfo.environment["WINDOW_ONLY"], part == "return" || part == "return-cell" {
                await returnToChat(w, clickCell: part == "return-cell")
                (look.divide, look.files, look.bar, look.behind, look.projectColor) = kept
                print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
                exit(bad == 0 ? 0 : 1)
            }
            // WINDOW_ONLY=home: the New tab's box alone.
            if ProcessInfo.processInfo.environment["WINDOW_ONLY"] == "home" {
                await newTab(w)
                (look.divide, look.files, look.bar, look.behind, look.projectColor) = kept
                print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
                exit(bad == 0 ? 0 : 1)
            }
            // WINDOW_ONLY=place: Cloud under the text box and its menu alone.
            if ProcessInfo.processInfo.environment["WINDOW_ONLY"] == "place" {
                await cloudPlace(w)
                (look.divide, look.files, look.bar, look.behind, look.projectColor) = kept
                print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
                exit(bad == 0 ? 0 : 1)
            }
            await cloudPlace(w)
            // WINDOW_ONLY=limit: the notice of a usage limit alone.
            if ProcessInfo.processInfo.environment["WINDOW_ONLY"] == "limit" {
                await limit(w)
                (look.divide, look.files, look.bar, look.behind, look.projectColor) = kept
                print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
                exit(bad == 0 ? 0 : 1)
            }
            let width: CGFloat = 1240, line = WindowTopBar.line / 2, panel = width - 400
            let corner = NSPoint(x: width - SidePanelButton.edge - 13, y: line)

            // WINDOW_ONLY=glass: what is behind the window, in the sidebar.
            if ProcessInfo.processInfo.environment["WINDOW_ONLY"] == "glass" {
                await GlassTests.window(w) { check($0, $1, $2) }
                (look.divide, look.files, look.bar, look.behind, look.projectColor) = kept
                print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
                exit(bad == 0 ? 0 : 1)
            }
            // WINDOW_ONLY=screen: the live screen of an agent's browser alone.
            if ProcessInfo.processInfo.environment["WINDOW_ONLY"] == "screen" {
                await ScreenTests.clicks(click, rest) { check($0, $1, $2) }
                await LaneTests.clicks(click, rest) { check($0, $1, $2) }
                await ScreenTests.asked(rest) { check($0, $1, $2) }
                (look.divide, look.files, look.bar, look.behind, look.projectColor) = kept
                print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
                exit(bad == 0 ? 0 : 1)
            }
            if ProcessInfo.processInfo.environment["WINDOW_ONLY"] == "reading" {
                await reading(w)
                (look.divide, look.files, look.bar, look.behind, look.projectColor) = kept
                print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
                exit(bad == 0 ? 0 : 1)
            }
            // WINDOW_ONLY=shift: ⇧ twice alone.
            if ProcessInfo.processInfo.environment["WINDOW_ONLY"] == "shift" {
                await ShiftKeyTests.window(w) { check($0, $1, $2) }
                (look.divide, look.files, look.bar, look.behind, look.projectColor) = kept
                print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
                exit(bad == 0 ? 0 : 1)
            }
            // WINDOW_ONLY=cursor, beside, keys, toasts or narrow: this part alone.
            if let part = ProcessInfo.processInfo.environment["WINDOW_ONLY"], ["cursor", "beside", "keys", "toasts", "narrow"].contains(part) {
                if part == "narrow" { await narrower(w) } else if part == "toasts" { await toasts(w) } else if part == "cursor" { await cursor(w) } else if part == "keys" { await sideKeys(w) } else { await beside(w) }
                (look.divide, look.files, look.bar, look.behind, look.projectColor) = kept
                print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
                exit(bad == 0 ? 0 : 1)
            }

            // WINDOW_ONLY=links: web links, their click and their right-click.
            if ProcessInfo.processInfo.environment["WINDOW_ONLY"] == "links" {
                await links(w)
                (look.divide, look.files, look.bar, look.behind, look.projectColor) = kept
                print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
                exit(bad == 0 ? 0 : 1)
            }
            if ProcessInfo.processInfo.environment["WINDOW_ONLY"] == "browser-edit" {
                await BrowserEditingTests.window(w, check)
                (look.divide, look.files, look.bar, look.behind, look.projectColor) = kept
                print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
                exit(bad == 0 ? 0 : 1)
            }
            // WINDOW_ONLY=hands: a chat in the side panel's browser.
            if ProcessInfo.processInfo.environment["WINDOW_ONLY"] == "hands" {
                await BrowserHandsTests.window { check($0, $1, $2) }
                (look.divide, look.files, look.bar, look.behind, look.projectColor) = kept
                print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
                exit(bad == 0 ? 0 : 1)
            }
            // WINDOW_ONLY=ways: the pills of a choice.
            if ProcessInfo.processInfo.environment["WINDOW_ONLY"] == "ways" {
                await ways(w)
                (look.divide, look.files, look.bar, look.behind, look.projectColor) = kept
                print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
                exit(bad == 0 ? 0 : 1)
            }
            // WINDOW_ONLY=mails: emails in a chat, and the size of a file.
            if ProcessInfo.processInfo.environment["WINDOW_ONLY"] == "mails" {
                await mails(w)
                await sizes(w)
                (look.divide, look.files, look.bar, look.behind, look.projectColor) = kept
                print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
                exit(bad == 0 ? 0 : 1)
            }
            // WINDOW_ONLY=several: which of several pictures opens.
            if ProcessInfo.processInfo.environment["WINDOW_ONLY"] == "several" {
                await cards(w)
                await several(w)
                (look.divide, look.files, look.bar, look.behind, look.projectColor) = kept
                print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
                exit(bad == 0 ? 0 : 1)
            }
            // WINDOW_ONLY=again: "Start again" on a stopped page.
            if ProcessInfo.processInfo.environment["WINDOW_ONLY"] == "again" {
                await startAgain()
                (look.divide, look.files, look.bar, look.behind, look.projectColor) = kept
                print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
                exit(bad == 0 ? 0 : 1)
            }

            await sideKeys(w)
            await ShiftKeyTests.window(w) { check($0, $1, $2) }
            GlassTests.buttons { check($0, $1, $2) }
            await closeKey(w)

            // The panel's button: one spot, open or closed.
            await click(w, corner); check("the corner button opens the side panel", m.showDock)
            await click(w, corner); check("and closes it from the same spot", !m.showDock)
            await click(w, corner); check("and opens it again, on its home", m.showDock && m.dockTab == nil)

            // The panel's home and tabs. The box at its foot is 62 high.
            func home(_ row: Int) -> NSPoint { NSPoint(x: panel + 90, y: Theme.topLine + DockHome.top(800 - Theme.topLine - 62) + DockHome.row * (CGFloat(row) + 0.5)) }
            /// A tab's left edge, after the ones named before it, and its word's middle.
            func tab(after names: [String]) -> CGFloat { panel + PanelInset.edge - TabRow.lead + names.map { TabRow.name($0) + TabRow.around }.reduce(0, +) }
            func word(_ name: String, after names: [String] = []) -> NSPoint { NSPoint(x: tab(after: names) + TabRow.lead + TabRow.name(name) / 2, y: line) }
            await click(w, home(4)); check("home: Tasks opens the tasks", m.dockTab == .tasks, "\(m.dockTabs.map(\.key))")
            await click(w, NSPoint(x: tab(after: ["Tasks"]) + TabRow.plus / 2, y: line)); check("+ after the last tab opens an empty one", m.dockTab == .empty, "\(m.dockTabs.map(\.key))")
            await click(w, home(2)); check("home: a pick takes the empty tab's place", m.dockTabs == [.tasks, .files] && m.dockTab == .files, "\(m.dockTabs.map(\.key))")
            await press(w, word("Tasks")); check("a tab's name opens it", m.dockTab == .tasks)
            await tabs(w, word, tab, line)
            // WINDOW_ONLY=tabs: up to here.
            if ProcessInfo.processInfo.environment["WINDOW_ONLY"] == "tabs" {
                (look.divide, look.files, look.bar, look.behind, look.projectColor) = kept
                print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
                exit(bad == 0 ? 0 : 1)
            }

            // The divider: anywhere within four points of the hairline.
            await drag(w, NSPoint(x: panel - 3.5, y: 420), by: -60); check("divider: taken four points before the line", abs(shown - 460) < 1.5, "\(shown)")
            await drag(w, NSPoint(x: panel - 60 + 4, y: 300), by: 60); check("divider: and four points after it", abs(shown - 400) < 1.5, "\(shown)")
            let list = RailView.shownWidth + bar
            await drag(w, NSPoint(x: list + 3, y: 420), by: 24); check("the list's edge: taken from the page's side", abs(bar - (list - RailView.shownWidth) - 24) < 1.5, "\(bar)")
            await drag(w, NSPoint(x: list + 24 - 3, y: 420), by: -24); check("the list's edge: and from its own", abs(bar - (list - RailView.shownWidth)) < 1.5, "\(bar)")

            // The chat's line, in the window's own title bar.
            let title = NSPoint(x: list + 50, y: line)
            check("title: a click reaches it under the window's title bar", view(w, title) is NSTextField, "\(String(describing: view(w, title)))")
            await click(w, title); check("title: a click starts to rename it", w.firstResponder is NSTextView, "\(String(describing: w.firstResponder))")
            w.makeFirstResponder(nil)
            // The panel is open, so the page ends where it begins. The line's middle is 6 and half its height over the foot.
            await click(w, NSPoint(x: list + 20 + UnderLine.edge + 30, y: 800 - 6 - UnderLine.height / 2)); check("under the message box: the project's folder shows its chats", m.projectFocus == LookDemo.harbor.id)
            m.projectFocus = nil
            func popover() -> NSWindow? { NSApp.windows.first { String(describing: Swift.type(of: $0)).contains("Popover") && $0.isVisible } }
            await click(w, NSPoint(x: panel - 20 - UnderLine.edge - 30, y: 800 - 6 - UnderLine.height / 2)); await rest(0.4)
            check("under the message box: how far it goes opens its panel, with the goal in it", popover() != nil)
            popover()?.close(); await rest(0.4)

            // List hidden: Back stays where it is after the list button, and the title starts after the arrows.
            m.showSidebar = false
            await rest(0.6)
            check("list hidden: the title starts after the arrows, on their line", view(w, NSPoint(x: 166 + 12 + 30, y: line)) is NSTextField && !(view(w, NSPoint(x: 160, y: line)) is NSTextField))
            await click(w, NSPoint(x: 122, y: line)); check("list hidden: Back works over the page's line", m.selection == .session(LookDemo.files.id))
            m.goForward(); m.showSidebar = true
            await rest(0.6)
            await projectsHidden(w, line)

            // Tasks: the field, Now with one, Next with three, Later.
            UserDefaults.standard.set(false, forKey: "tasksLaterOpen")
            m.openDock(.tasks)
            await rest(0.5)
            func row(_ k: Int) -> CGFloat { 80 + 34 * (k == 0 ? 1 : 2) + 30 * CGFloat(k) + 15 }
            let circle = panel + 33, name = panel + 90, number = panel + 369
            await click(w, NSPoint(x: circle, y: row(2)))
            check("tasks: the circle marks it done", hub.closing.map(\.id) == ["HAR-44"], "\(hub.closing.map(\.id))")
            await rest(1.2)
            check("tasks: it leaves the list, and Linear isn't told yet", !hub.tasks("P-HAR-1").contains { $0.id == "HAR-44" } && hub.untold.isEmpty)
            await click(w, NSPoint(x: width - 40, y: 800 - 16 - 16)); check("tasks: Undo at the foot brings it back", hub.closing.isEmpty && hub.tasks("P-HAR-1").contains { $0.id == "HAR-44" })
            await click(w, NSPoint(x: name, y: row(2))); check("tasks: a click opens it in place and reads its text", hub.texts["HAR-44"] != nil)
            await click(w, NSPoint(x: name, y: row(2) + 3))
            await click(w, NSPoint(x: number, y: row(3))); await click(w, NSPoint(x: circle + 24, y: row(3) + 30))
            check("tasks: the number unfolds the sub-tasks", hub.closing.map(\.id) == ["HAR-40"], "\(hub.closing.map(\.id))")
            hub.undoFinish()
            await click(w, NSPoint(x: number, y: row(3)))
            await click(w, NSPoint(x: panel + 44, y: row(3) + 15 + 22)); check("tasks: a click unfolds Later", UserDefaults.standard.bool(forKey: "tasksLaterOpen"))
            await click(w, NSPoint(x: panel + 44, y: row(3) + 15 + 22)); check("tasks: and folds it", !UserDefaults.standard.bool(forKey: "tasksLaterOpen"))
            await click(w, NSPoint(x: panel + 100, y: 60))
            if let t = w.firstResponder as? NSTextView {
                t.insertText("Gift wrapping", replacementRange: t.selectedRange())
                await rest(0.3)
                t.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                await rest(0.4)
                check("tasks: Return adds what was typed", hub.tasks("P-HAR-1").first?.title == "Gift wrapping", "\(hub.tasks("P-HAR-1").first?.title ?? "")")
            } else { check("tasks: a click in the field starts to type", false, "\(String(describing: w.firstResponder))") }

            // The panel closed: what was checked off is told to Linear at once.
            await rest(0.3)
            hub.finish(LookDemo.tasks()[2], scope: "P-HAR-1")
            m.showDock = false
            await rest(0.8)
            check("tasks: the panel closed, Linear is told", hub.closing.isEmpty && hub.untold.isEmpty && !hub.tasks("P-HAR-1").contains { $0.id == "HAR-44" }, "\(hub.closing.count) \(hub.untold.count)")

            await questions(w)
            await pictures()
            await cards(w)
            await several(w)
            await ScreenTests.clicks(click, rest) { check($0, $1, $2) }
            await LaneTests.clicks(click, rest) { check($0, $1, $2) }
            await ScreenTests.asked(rest) { check($0, $1, $2) }
            await links(w)
            await BrowserEditingTests.window(w, check)
            await BrowserHandsTests.window { check($0, $1, $2) }
            await ways(w)
            await mails(w)
            await sizes(w)
            await reading(w)
            await beside(w)
            await pages(w)
            await deploys()
            await startAgain()
            await cursor(w)
            await returnToChat(w)
            await newTab(w)
            await PersistentDrag.run { check($0, $1, $2) }

            // ⌘, has one menu item, which opens a page here and no window.
            do {
                let m = AppModel.shared, was = m.selection, before = NSApp.windows.filter(\.isVisible).count
                m.selection = .jobs; await rest(0.3)
                let items = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).filter { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command } ?? []
                if let i = items.first, let action = i.action { NSApp.sendAction(action, to: i.target, from: i) }
                await rest(0.5)
                check("settings: ⌘, opens a page of the main window, not a window", items.map(\.title) == ["Settings…"] && SettingsTab(m.selection) != nil && NSApp.windows.filter(\.isVisible).count <= before,
                      "\(items.map(\.title)) \(String(describing: m.selection))")
                for t in SettingsTab.allCases { m.selection = t.item; await rest(0.3) }
                check("settings: they open next time at the tab you had last", SettingsTab.last() == .general, "\(SettingsTab.last())")
                UserDefaults.standard.removeObject(forKey: SettingsTab.key)
                m.selection = was; await rest(0.3)
            }

            // The Look panel: a word acts at once, Esc closes it.
            LookPanel.show()
            await rest(0.4)
            if let p = LookPanel.open {
                await click(p, NSPoint(x: 400 - 18 - 24, y: 34 + 13)); check("look: a word acts at once", look.divide == .apart, "\(look.divide)")
                await click(p, NSPoint(x: 36, y: (p.contentView?.bounds.height ?? 0) - 12 - 11)); check("look: Quiet sets everything back", look.divide == .tint, "\(look.divide)")
                p.cancelOperation(nil)
                check("look: Esc closes it", LookPanel.open == nil && !p.isVisible)
            } else { check("look: the panel opens", false) }
            await limit(w)

            // Last: it opens chats, and Back above goes by the ones opened before it.
            await toasts(w)
            // Last: it leaves its chats in the Back list.
            await narrower(w)
            (look.divide, look.files, look.bar, look.behind, look.projectColor) = kept
            print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
            exit(bad == 0 ? 0 : 1)
        }
    }

    /// From a selected table cell to a quoted draft, and back to the same line after a change of chat or project.
    private static func returnToChat(_ w: NSWindow, clickCell: Bool = false) async {
        let m = AppModel.shared, popup = SelectionPopup.shared, drafts = DraftStore.shared
        let was = (m.projectFocus, m.lastChat, popup.force, m.accounts.setForTests([]))
        let chat = LookDemo.fresh
        chat.engineId = "demo-return"
        let question = TItem(kind: .user, text: "Which nights are available?")
        let reply = TItem(kind: .assistant, text: "Booking history. " + String(repeating: "Each room has a calendar with its own rates and arrival dates. ", count: 260))
        // A cell containing a link has a text view even before a mouse press. Mark just
        // the code in it first, then a link in another cell while the side chat is open.
        let info = clickCell ? "" : " [Info](https://example.org/help)"
        let table = TItem(kind: .assistant, text: "| Field | Notes |\n| --- | --- |\n| `room_count`\(info) | Available nights |\n| [Map](https://example.org/rooms) | Room numbers |")
        chat.items = [question, reply, table]
        drafts.set(chat.id, text: "Main draft", quotes: [], images: [])
        popup.start()
        popup.force = true
        defer {
            popup.hide()
            popup.force = was.2
            m.selection = .session(LookDemo.calendar.id)
            for c in m.sessions.sideChats(of: chat) + [chat] {
                drafts.set(c.id, text: "", quotes: [], images: [])
                m.sessions.delete(c)
            }
            (m.projectFocus, m.lastChat) = (was.0, was.1)
            m.accounts.restoreForTests(was.3)
        }
        m.selection = .session(chat.id)
        m.showDock = false
        await rest(1)
        func select(_ word: String) -> Bool {
            guard let t = seen(w, NSTextView.self).first(where: { !$0.isEditable && $0.string.contains(word) && !$0.visibleRect.isEmpty }),
                  w.makeFirstResponder(t) else { return false }
            t.setSelectedRange((t.string as NSString).range(of: word))
            return w.firstResponder === t && SelectionPopup.selection(of: t) == word
        }
        func optionReturn(pad: Bool = false) {
            let key = pad ? "\u{3}" : "\r"
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: pad ? [.option, .numericPad] : .option,
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: pad ? 76 : 36) {
                    NSApp.sendEvent(e)
                }
            }
        }
        // WINDOW_ONLY=return-cell also exercises the SwiftUI cell with no link. Its
        // selection appears on a press, one row (including its padding) above Map.
        if clickCell, let below = seen(w, CellLinks.V.self).first(where: { $0.string == "Map" }) {
            let rect = place(w, below)
            let p = NSPoint(x: rect.minX + 18, y: rect.midY - rect.height - 15)
            if let cell = view(w, p), let down = event(w, .leftMouseDown, p, 2), let up = event(w, .leftMouseUp, p, 2) {
                NSApp.postEvent(up, atStart: true)
                cell.mouseDown(with: down)
            }
        } else if !clickCell {
            _ = select("room_count")
        }
        for _ in 0..<20 where !popup.visible { await rest(0.05) }
        let shown = popup.visible && popup.shownText == "room_count"
        let marked = popup.selectedText(in: w) == "room_count" || shown
        let selection = popup.shownText
        if marked { optionReturn() }
        await rest(0.8)
        let side = m.unusedSide(of: chat)
        let sideTab = side.map { DockTab.chat($0.id) }
        let quoted = side.flatMap { drafts.get($0.id)?.quotes }
        let focused = FocusOnClick.side.flatMap { BoxCursor.box($0) }
        check("selection: Option-Return quotes a table cell and focuses the side box without sending either draft",
              marked && shown && !popup.visible && m.showDock && side != nil && m.dockTab == sideTab
              && focused != nil && w.firstResponder === focused && quoted == ["room_count"]
              && side?.items.contains(where: { $0.kind == .user && $0.meta["inherited"] != "1" }) == false
              && drafts.get(chat.id)?.text == "Main draft" && chat.items.count == 3,
              "selected \(marked), shown \(selection), focused \(focused != nil), \(String(describing: quoted)), \(String(describing: w.firstResponder))")
        focused?.insertText("Which rooms?", replacementRange: focused?.selectedRange() ?? NSRange(location: 0, length: 0))
        await rest(0.4)
        let linked = select("Map")
        if linked { optionReturn(pad: true) } // before the popup
        await rest(0.6)
        let kept = side.flatMap { drafts.get($0.id) }
        check("selection: Option with keypad Enter keeps the link and the earlier side draft",
              linked && kept?.quotes == ["room_count", "[Map](https://example.org/rooms)"] && kept?.text == "Which rooms?"
              && m.sessions.sideChats(of: chat).count == 1, "selected \(linked), \(String(describing: kept))")
        if let side { m.closeDockTab(.chat(side.id)) }
        m.showDock = false
        await rest(0.65)

        // A position well inside one long paragraph. By the time we come back the reply is
        // outside the normal window of recent messages.
        func history() -> FittingTextView? { seen(w, FittingTextView.self).first { $0.string.hasPrefix("Booking history.") } }
        func top(of text: FittingTextView?) -> CGFloat {
            guard let text, let sv = text.enclosingScrollView else { return .infinity }
            return text.convert(text.bounds, to: sv.documentView).minY - sv.contentView.bounds.minY
        }
        func position() -> CGFloat { top(of: history()) }
        guard let text = history(), let sv = text.enclosingScrollView, let follow = ScrollFollow.current else {
            check("reading: the long paragraph is in the transcript", false); return
        }
        follow.userScrolledUp()
        sv.contentView.scroll(to: NSPoint(x: 0, y: text.convert(text.bounds, to: sv.documentView).minY + 461))
        sv.reflectScrolledClipView(sv.contentView)
        await rest(0.7)
        let pos = position()
        m.pickChat(LookDemo.files.id)
        await rest(0.6)
        chat.items += (1...80).map { TItem(kind: .assistant, text: "Later availability \($0).") }
        m.pickChat(chat.id)
        await rest(1)
        check("reading: switching chats restores the same line despite new replies",
              pos < -400 && abs(position() - pos) <= 2 && ScrollFollow.current?.follow == false,
              "from \(pos) to \(position()), \(String(describing: chat.readingPlace))")
        guard let atlas = m.workspaces.workspaces.first(where: { $0.name == "Atlas" }) else {
            check("reading: the other project is present", false); return
        }
        RailProjects.pick(atlas, model: m)
        await rest(0.6)
        let away = m.selectedSession?.cwd == atlas.path
        RailProjects.pick(LookDemo.harbor, model: m)
        await rest(1)
        check("reading: the project icon returns to its chat and its exact position",
              away && m.selectedSession === chat && abs(position() - pos) <= 2, "away \(away), \(pos) to \(position())")
        m.selection = .session(LookDemo.files.id)
        await rest(0.5)
        let destination = chat.items[32]
        ScrollMemory.open(chat.id, at: destination.id) { m.selection = .session(chat.id) }
        await rest(0.9)
        // The page can already have drawn the old paragraph above the visible area.
        // What matters is where the linked reply itself appears under the header.
        let linkedY = top(of: seen(w, FittingTextView.self).first { $0.string.hasPrefix(destination.text) })
        check("reading: an explicit message link wins over the saved position",
              linkedY > 20 && linkedY < 90, "\(linkedY) pt from the top, earlier paragraph at \(position())")
        ScrollFollow.current?.toEnd?()
        await rest(0.7)
        m.pickChat(LookDemo.files.id)
        await rest(0.6)
        chat.append(TItem(kind: .assistant, text: "Newest date"))
        m.goBack()
        await rest(0.9)
        check("reading: after Latest, Back follows the new end",
              m.selectedSession === chat && chat.readingPlace == nil && ScrollFollow.current?.bottomVisible == true
              && seen(w, FittingTextView.self).contains { $0.string == "Newest date" && !$0.visibleRect.isEmpty })
    }

    /// The box at the foot of the panel's New tab: a pasted picture and the model go with the question (26 Dec 2026, Minas: "can't
    /// paste an image here or choose a model"). With no account, so no turn starts, and on a pasteboard of its own.
    private static func newTab(_ w: NSWindow) async {
        let m = AppModel.shared, s = LookDemo.calendar!, was = (m.accounts.setForTests([]), ImageTray.pasteboard, s.config)
        let pb = NSPasteboard(name: NSPasteboard.Name("coworker-home-test"))
        ImageTray.pasteboard = pb
        defer { ImageTray.pasteboard = was.1; pb.releaseGlobally(); s.config = was.2; m.accounts.restoreForTests(was.0); DockHomeAsk.kept = [:] }
        s.config.model = ModelCatalog.haiku; s.config.effort = "low"
        DockHomeAsk.kept = [:]
        m.selection = .session(s.id); m.dockTabs = []; m.showDock = true; m.openDock(.empty)
        await rest(1)
        let size = w.contentView!.bounds.size, left = size.width - 400
        func views(_ v: NSView) -> [NSTextView] { (v as? NSTextView).map { [$0] } ?? v.subviews.flatMap(views) }
        func box() -> NSTextView? { views(w.contentView!).first { $0.isEditable && $0.convert($0.bounds, to: nil).minX > left } }
        /// The cursor in the box, as the window gives it on a click.
        func into() async -> Bool { guard let t = box(), w.makeFirstResponder(t) else { return false }; await rest(0.3); return w.firstResponder === t }
        func key(_ c: String, _ mods: NSEvent.ModifierFlags = [], _ code: UInt16 = 0) {
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                        context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code) {
                // ⌘ keys go by the app, where the box listens for ⌘V. The app hands plain ones to the window that has the keyboard,
                // and the parts before this one can leave that to another window: they go to this one itself, as in `cursor`.
                if mods.contains(.command) { NSApp.sendEvent(e) } else { w.sendEvent(e) }
            }
        }
        func copy(_ color: NSColor) {
            let i = NSImage(size: NSSize(width: 60, height: 40), flipped: false) { color.setFill(); $0.fill(); return true }
            pb.clearContents(); pb.setData(i.tiffRepresentation, forType: .tiff)
        }
        func kept() -> DockHomeAsk.Kept { DockHomeAsk.kept[s.id] ?? .init() }
        func popover() -> NSWindow? { NSApp.windows.first { String(describing: Swift.type(of: $0)).contains("Popover") && $0.isVisible } }
        func side() -> AgentSession? { if case .chat(let id)? = m.dockTab { return m.sessions.session(id) }; return nil }
        func asked(_ c: AgentSession?) -> TItem? { c?.items.last { $0.kind == .user && $0.meta["inherited"] != "1" } }
        func pictures(_ i: TItem?) -> [String] { i?.meta["images"]?.split(separator: "\n").map(String.init) ?? [] }

        // Without the cursor there a paste would be the text view's own, of what you copied last.
        guard await into() else { check("new tab: its box takes the cursor", false, "\(String(describing: box()))"); return }
        copy(.systemRed); key("v", .command, 9); await rest(0.6)
        check("new tab: ⌘V puts a picture in its box", kept().images.count == 1 && FileManager.default.fileExists(atPath: kept().images.first ?? ""), "\(kept()), \(String(describing: w.firstResponder))")
        copy(.systemBlue); if let t = box() { t.paste(nil) }; await rest(0.4)
        check("new tab: so does Paste in the menu", kept().images.count == 2, "\(kept())")
        if NSApp.keyWindow !== w { print("NOTE  new tab: the keyboard is with \(NSApp.keyWindow.map { String(describing: Swift.type(of: $0)) + " " + $0.title } ?? "no window")") }
        for c in "why" { key(String(c)) }
        await rest(0.4)
        check("new tab: words go beside them", kept().text == "why", "\(kept())")

        await click(w, NSPoint(x: size.width - PanelInset.edge - UnderLine.edge - 24, y: size.height - 6 - UnderLine.height / 2))
        check("new tab: the model under the box opens its panel", popover() != nil)
        // Down over the rows: the first one that can be pressed is the newest Opus, and choosing closes the panel.
        for y in stride(from: CGFloat(84), to: 220, by: 7) { guard let p = popover() else { break }; await click(p, NSPoint(x: 70, y: y)) }
        await rest(0.4)
        let opus = StartPick(provider: .claude, model: ModelCatalog.opus, effort: "low")
        check("new tab: a click there picks one, for the question alone", popover() == nil && kept().pick == opus && s.config.model == ModelCatalog.haiku, "\(kept()), \(s.config.model)")
        popover()?.close()

        let two = kept().images
        m.openDock(.files); await rest(0.5); m.openDock(.empty); await rest(0.8)
        check("new tab: another tab and back, and all of it is still there", kept().images == two && kept().text == "why" && kept().pick == opus && box()?.string == "why", "\(kept()), \(box()?.string ?? "no box")")

        _ = await into(); key("\r", [], 36); await rest(1)
        let first = side()
        check("new tab: Return asks it in a side chat, with the pictures", first?.parentId == s.id && first?.side == true && asked(first)?.text == "why" && pictures(asked(first)) == two, "\(first?.title ?? "none"), \(pictures(asked(first)))")
        check("new tab: on the model that was picked, and the chat keeps its own", first.map { StartPick(of: $0) } == opus && s.config.model == ModelCatalog.haiku && s.config.effort == "low", first.map { "\(StartPick(of: $0))" } ?? "none")
        m.openDock(.empty); await rest(0.8)
        check("new tab: what was asked is gone from the box, the model stays", kept() == .init(pick: opus) && box()?.string == "", "\(kept())")

        // A picture alone, to another CLI.
        DockHomeAsk.kept[s.id] = .init(pick: StartPick(provider: .codex, model: "gpt-6.1-terra", effort: "high"))
        m.openDock(.files); await rest(0.5); m.openDock(.empty); await rest(0.8)
        _ = await into(); copy(.systemGreen); key("v", .command, 9); await rest(0.6); key("\r", [], 36); await rest(1)
        let second = side()
        check("new tab: a picture alone can be asked, of another CLI too", second != nil && second?.id != first?.id && second.map { StartPick(of: $0) } == StartPick(provider: .codex, model: "gpt-6.1-terra", effort: "high")
              && pictures(asked(second)).count == 1 && s.provider == .claude, second.map { "\(StartPick(of: $0)), \(pictures(asked($0)))" } ?? "none")

        // Text on the pasteboard is still text.
        DockHomeAsk.kept = [:]
        m.openDock(.empty); await rest(0.8)
        pb.clearContents(); pb.setString("only words", forType: .string)
        if await into(), let t = box() { check("new tab: words on the pasteboard are not taken for a picture", !ImageTray.menuPaste(into: t) && kept().images.isEmpty) }

        // From the main box, with the panel hidden and an unanswered side chat already in it.
        let other = m.sessions.sideChat(s)
        DraftStore.shared.set(other.id, text: "Save for later", quotes: [], images: [])
        m.openDock(.chat(other.id)); await rest(0.6)
        m.showDock = false
        let previous = (s.state, s.upNext), rows = s.items.map(\.id), later = QueuedMessage(text: "Next step")
        s.state = .running; s.upNext = [later]
        let bus = ComposerBus.shared
        bus.addQuote("Old links", into: s.id)
        bus.insertImages(two, into: s.id)
        bus.putCursor(in: s.id); await rest(0.8)
        for c in "Which ones?" { key(String(c)) }
        await rest(0.3)
        key("\r", .option, 36); await rest(1)
        let opened = side(), question = asked(opened)
        check("box: Option-Return opens a fresh side chat and puts the cursor there",
              m.showDock && m.selectedSession === s && opened?.side == true && opened?.parentId == s.id && opened !== other && box() != nil && w.firstResponder === box(),
              "\(opened?.title ?? "none"), \(String(describing: w.firstResponder))")
        check("box: the side chat gets the words, quote and pictures once and the main draft is cleared",
              question?.text == "> Old links\n\nWhich ones?" && pictures(question) == two && opened?.items.filter { $0.kind == .user && $0.meta["inherited"] != "1" }.count == 1 && DraftStore.shared.get(s.id) == nil,
              "\(question?.text ?? "nothing"), \(pictures(question))")
        check("box: the main turn and queue keep going and the earlier tab keeps its draft",
              s.state == .running && s.upNext == [later] && s.items.map(\.id) == rows && DraftStore.shared.get(other.id)?.text == "Save for later",
              "\(s.state) \(s.upNext.map(\.text))")
        (s.state, s.upNext) = previous
        DraftStore.shared.set(other.id, text: "", quotes: [], images: [])
        for c in [first, second, other, opened].compactMap({ $0 }) { m.closeDockTab(.chat(c.id)); m.sessions.delete(c) }
        m.dockTabs = []; m.dockTab = nil; m.showDock = false
        await rest(0.4)
    }

    /// Add to chat, Add to side chat and a side chat that opens: what is typed next lands in that box, with no click in it
    /// (25 Dec 2026, Minas). Text marked in the page takes the cursor without telling SwiftUI, which then believed the box still had it.
    private static func cursor(_ w: NSWindow) async {
        let m = AppModel.shared, popup = SelectionPopup.shared
        m.dockTabs = []; m.dockTab = nil; m.showDock = false
        m.selection = .session(LookDemo.calendar.id)
        await rest(1)
        func views(_ v: NSView) -> [NSTextView] { (v as? NSTextView).map { [$0] } ?? v.subviews.flatMap(views) }
        /// Marks words in the page, as a drag over them does: the cursor leaves the box.
        func mark() async -> Bool {
            guard let tv = views(w.contentView!).first(where: { !$0.isEditable && $0.string.count > 8 && $0.visibleRect.height > 8 }) else { return false }
            w.makeFirstResponder(tv); tv.setSelectedRange(NSRange(location: 0, length: 6))
            await rest(0.3)
            return w.firstResponder === tv
        }
        var n = 0
        /// Types a word of its own and says in which chat's box it landed.
        func typed(_ id: UUID?, in own: NSWindow? = nil) async -> Bool {
            let w = own ?? w
            n += 1
            let word = "word\(n)"
            for c in word {
                for t in [NSEvent.EventType.keyDown, .keyUp] {
                    if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                                context: nil, characters: String(c), charactersIgnoringModifiers: String(c), isARepeat: false, keyCode: 0) { w.sendEvent(e) }
                }
            }
            await rest(0.3)
            return id.flatMap { DraftStore.shared.get($0) }?.text.contains(word) == true
        }
        func side() -> UUID? { if case .chat(let id)? = m.dockTab { return id }; return nil }
        func quotes(_ id: UUID?) -> Int { id.flatMap { DraftStore.shared.get($0) }?.quotes.count ?? 0 }
        let page = LookDemo.calendar.id
        func holder() -> String { String(describing: w.firstResponder.map { type(of: $0) }) }

        var marked = await mark()
        popup.add("The first quote", side: false); await rest(0.6)
        var there = await typed(page)
        check("cursor: Add to chat puts it in the message box", marked && there && quotes(page) == 1, "marked \(marked), \(holder())")
        marked = await mark()
        popup.add("The second quote", side: false); await rest(0.6)
        there = await typed(page)
        check("cursor: and once more, with a quote there already", marked && there && quotes(page) == 2, "marked \(marked), \(holder())")

        // Words marked in a page, while an answer goes on in the chat: each time its text grows, a changed selection is told with nothing in
        // it, and that took the popup away before you could press it.
        if let tv = views(w.contentView!).first(where: { !$0.isEditable && $0.string.count > 8 && $0.visibleRect.height > 8 }), let text = tv.textStorage.map({ NSAttributedString(attributedString: $0) }) {
            popup.force = true
            popup.show("Words in a page", in: w, at: NSPoint(x: w.frame.midX, y: w.frame.midY))
            tv.textStorage?.setAttributedString(text); await rest(0.6)
            check("cursor: the popup over a page stays while the chat writes on", popup.visible && popup.shownText == "Words in a page", popup.goneBy)
            popup.hide()
            tv.setSelectedRange(NSRange(location: 0, length: 6)); await rest(0.6); let over = popup.visible
            tv.setSelectedRange(NSRange(location: 0, length: 0)); await rest(0.6)
            check("cursor: over words of the chat it goes with their selection", over && !popup.visible, "\(over)")
            popup.hide(); popup.force = false
        }

        marked = await mark()
        popup.add("To the side", side: true); await rest(1)
        let first = side()
        there = await typed(first)
        check("cursor: Add to side chat opens one with the cursor in its box", marked && there && quotes(first) == 1, "marked \(marked), \(holder())")
        marked = await mark()
        popup.add("To the side again", side: true); await rest(0.6)
        there = await typed(first)
        check("cursor: and once more, in the side chat already open", marked && there && side() == first && quotes(first) == 2, "marked \(marked), \(holder())")

        // Something that closes late gives the cursor back to where it was; a click of yours in the meantime counts.
        _ = await mark()
        if let page = w.firstResponder {
            popup.add("A late one", side: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { w.makeFirstResponder(page) }
            await rest(0.8)
            there = await typed(LookDemo.calendar.id)
            check("cursor: it stays when a closing menu gives it back", there, holder())
            popup.add("Then a click", side: false); await rest(0.02)
            BoxCursor.stop(); w.makeFirstResponder(page); await rest(0.6)
            check("cursor: your own click ends it", w.firstResponder === page, holder())
        }

        _ = await mark()
        m.askOnSide(LookDemo.calendar); await rest(0.6)
        there = await typed(first)
        check("cursor: Ask on the Side goes to the open side chat's box", there && side() == first, holder())
        ComposerBus.shared.focus(page); await rest(0.4)
        there = await typed(page)
        check("cursor: a click on the page brings it back to the page's box", there, holder())
        // Where a click lands says whose box it is: in the side chat it was the page's too.
        let anchor = FocusOnClick.side?.anchor, box = anchor.map { $0.convert($0.bounds, to: nil) } ?? .zero
        let beside = FocusOnClick.target(w, NSPoint(x: box.midX, y: box.maxY + 120)), onPage = FocusOnClick.target(w, NSPoint(x: box.minX - 80, y: box.midY))
        check("cursor: a click in the side chat is for that one's box, one on the page for the page's", box.width > 0 && beside == first && onPage == page, "\(box) \(String(describing: beside)) \(String(describing: onPage))")
        if let first { ComposerBus.shared.focus(first); await rest(0.4) }
        there = await typed(first)
        check("cursor: and the side chat's box takes it", there, holder())
        m.askOnSide(LookDemo.calendar); await rest(0.6)
        there = await typed(first)
        check("cursor: and Ask on the Side takes it over from there", there, holder())

        if let reply = LookDemo.calendar.items.last(where: { $0.kind == .assistant }) {
            m.askOnSide(LookDemo.calendar, at: reply.id); await rest(1)
            let second = side()
            there = await typed(second)
            check("cursor: a side chat from a reply opens with the cursor in its box", there && second != first, holder())
        } else { check("cursor: there is a reply to ask from", false) }

        // The popup's own buttons, pressed. The first is Add to chat, the second Add to side chat.
        // Shown by hand: it comes by itself only over windows at the usual level, and in a hidden run they lie under the desktop.
        var how = ""
        func pressOnce(_ words: String, in from: NSWindow, _ x: CGFloat) async -> Bool {
            popup.show(words, in: from, at: NSPoint(x: from.frame.midX, y: from.frame.midY)); await rest(0.4)
            guard let p = popup.panelWindow, let c = p.contentView else { how = "the popup was put away before the press by \(popup.goneBy)"; return false }
            let was = ComposerBus.shared.serial, at = NSPoint(x: x, y: c.bounds.height / 2)
            // To the popup itself. Given to the main window, it was a press on the row at the sidebar's foot: that opened the settings unseen,
            // and since a press there opens Accounts, the chat was gone for the checks after it (26 Dec 2026).
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { if let e = event(p, t, at) { give(p, e) }; await rest(0.08) }
            await rest(0.6)
            // The button did its work: something went to a box, and the popup is gone.
            if ComposerBus.shared.serial > was, !popup.visible { return true }
            // Its panel never takes the keyboard, and in an app that isn't in front SwiftUI leaves such a press alone: what the button does, then.
            let left = popup.visible
            popup.add(words, side: x > 120); await rest(0.6)
            how = "the popup was \(left ? "there" : "gone") after the press, \(ComposerBus.shared.serial - was) went to a box, popup \(popup.visible ? "there" : "gone")"
            return ComposerBus.shared.serial > was && !popup.visible
        }
        /// A hidden run's windows lie just over the desktop: a click or the wheel of whoever uses the Mac can land in one, and that puts the
        /// popup away, as it should. Then it is shown again.
        func pressPopup(_ words: String, in from: NSWindow, _ x: CGFloat) async -> Bool {
            for _ in 0..<4 {
                how = ""
                if await pressOnce(words, in: from, x) { return true }
                guard how.hasPrefix("the popup was put away before the press") else { return false }
            }
            return false
        }
        marked = await mark()
        var pressed = await pressPopup("Words in the chat", in: w, 60)
        there = await typed(page)
        check("cursor: the popup's Add to chat", marked && pressed && there, "marked \(marked), pressed \(pressed), \(holder())")
        marked = await mark()
        pressed = await pressPopup("Words in the chat", in: w, 170); let pressedSide = side()
        there = await typed(pressedSide)
        check("cursor: the popup's Add to side chat", marked && pressed && there && pressedSide != nil, "marked \(marked), pressed \(pressed), \(holder())")

        // A path's right-click menu: Add to Message.
        marked = await mark()
        ComposerBus.shared.insert("/tmp/a-file", into: page); await rest(0.6)
        there = await typed(page)
        check("cursor: Add to Message puts it in the message box", marked && there, "marked \(marked), \(holder())")

        // Words marked in a web page beside the chat: the page has the keyboard.
        func web(_ v: NSView) -> NSView? { String(describing: type(of: v)).contains("WKWebView") ? v : v.subviews.lazy.compactMap(web).first }
        let file = LookDemo.root.appendingPathComponent("cursor.html")
        try? "<html><body><p>Words in a page to mark</p></body></html>".write(to: file, atomically: true, encoding: .utf8)
        for toSide in [false, true] {
            ArtifactWidgets.showInPanel(ArtifactRef(path: file.path)); await rest(1.2)
            guard let v = w.contentView.flatMap(web) else { check("cursor: the page to mark words in is there", false); break }
            w.makeFirstResponder(v); let had = w.firstResponder !== w
            pressed = await pressPopup("Words in a page", in: w, toSide ? 170 : 60)
            there = await typed(toSide ? side() : page)
            check("cursor: words marked in a web page, to the \(toSide ? "side chat" : "chat")", had && pressed && there, "had \(had), pressed \(pressed), \(holder())")
        }

        // A file over the whole page covers the box.
        m.showDock = false
        m.fullArtifact = ArtifactRef(path: file.path); await rest(1)
        pressed = await pressPopup("Words in a page", in: w, 60)
        there = await typed(page)
        check("cursor: from a file over the whole page: it goes beside the chat, and the box can be seen", pressed && there && m.fullArtifact == nil && m.showDock && m.dockArtifact?.path == file.path,
              "pressed \(pressed), full \(m.fullArtifact != nil), panel \(m.showDock), \(holder())")

        // A file in a window of its own that has the keyboard: it goes to the window with the box.
        let place = FilePlace(chat: page, item: "cursor", file: file.path)
        FloatingFiles.shared.lift(ArtifactRef(path: file.path), place); await rest(1.2)
        if let f = FloatingFiles.shared.open[place] {
            // Whoever uses the Mac can take the keyboard back in that moment: asked for again.
            for _ in 0..<5 { f.makeKey(); await rest(0.2); if f.isKeyWindow { break } }
            let had = f.isKeyWindow
            pressed = await pressPopup("Words in a page", in: f, 60)
            // A hidden run is never in front, so no window but such a panel can have the keyboard: that the file let go of it is what can be seen.
            check("cursor: words marked in a floating file: it gives the keyboard to the box's window", had && pressed && !f.isKeyWindow && (w.isKeyWindow || !NSApp.isActive), "had \(had), pressed \(pressed) (\(how)), window \(w.isKeyWindow), file \(f.isKeyWindow)")
            there = await typed(page)
            check("cursor: and the box has the cursor", there, holder())
            FloatingFiles.shared.back(place)
        } else { check("cursor: a file floats", false) }

        // A chat in a window of its own: what is marked there is for that chat, whichever the main window shows.
        let other = LookDemo.files.id, windows = ChatWindows.shared
        windows.show(other); await rest(1.2)
        if let own = windows.window(other) {
            func press(_ from: NSWindow, side: Bool) async {
                popup.show("Words to add", in: from, at: NSPoint(x: from.frame.midX, y: from.frame.midY)); await rest(0.3)
                popup.add("Words to add", side: side); await rest(0.8)
            }
            check("cursor: a click in a chat's own window is for that chat", FocusOnClick.target(own, NSPoint(x: 60, y: 60)) == other, "")
            var before = (quotes(other), quotes(page))
            await press(own, side: false)
            there = await typed(other, in: own)
            check("cursor: words marked in a chat's own window go to that chat's box", there && quotes(other) == before.0 + 1 && quotes(page) == before.1, "\(quotes(other)) \(quotes(page)) \(before)")
            await press(own, side: true)
            let beside = side(), kid = beside.flatMap { m.sessions.session($0) }
            there = await typed(beside)
            check("cursor: Add to side chat there opens one on that chat, with the cursor in its box", there && kid?.parentId == other && quotes(beside) == 1, "\(String(describing: kid?.title)) \(holder())")
            // The main window shows that this chat is elsewhere: its box is in its own window.
            m.selection = .session(other); await rest(0.8)
            before = (quotes(other), 0)
            await press(w, side: false)
            there = await typed(other, in: own)
            check("cursor: and what is marked in the main window goes to the chat's own window", there && quotes(other) == before.0 + 1, "\(quotes(other)) \(before)")
            m.selection = .session(page)
            windows.close(other); await rest(0.6)
        } else { check("cursor: a chat opens in its own window", false) }

        // Another chat, and back to one whose side chat is open: the page's own box has the cursor, as before.
        m.selection = .session(LookDemo.files.id); await rest(1)
        there = await typed(LookDemo.files.id)
        check("cursor: a chat you go to has it in its own box", there, holder())
        for id in [page, LookDemo.files.id] { DraftStore.shared.set(id, text: "", quotes: [], images: []) }
        m.dockTabs = []; m.dockTab = nil; m.showDock = false
        await rest(0.4)
    }

    /// Every small picture in a chat: a click shows it in the side panel, and the chat stays where it is. They used to
    /// cover the chat.
    private static func pictures() async {
        let m = AppModel.shared, path = LookDemo.root.appendingPathComponent("out/calendar.png").path
        check("pictures: the picture to click is there", FileManager.default.fileExists(atPath: path), path)
        let kinds: [(String, AnyView)] = [("in a message", AnyView(MessageImages(paths: [path]))), ("a tool gave back", AnyView(ToolPicture(path: path, of: 1))),
                                          ("in a table", AnyView(TableImage(path: path, size: CGSize(width: 120, height: 64)))), ("in a reply", AnyView(PictureInReply(ref: ArtifactRef(path: path), width: 240)))]
        for (name, v) in kinds {
            (m.showDock, m.dockArtifact, m.fullArtifact) = (false, nil, nil)
            let host = NSHostingView(rootView: v.environmentObject(m).padding(10).fixedSize())
            let p = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
            p.isReleasedWhenClosed = false
            p.contentView = host
            p.orderBack(nil)
            await rest(0.5)
            p.setContentSize(host.fittingSize)
            await rest(0.2)
            await click(p, NSPoint(x: 40, y: 30))
            check("pictures: a click on one \(name) opens it in the side panel", m.showDock && m.dockTab == .artifact && m.dockArtifact?.path == path && m.fullArtifact == nil,
                  "\(host.fittingSize) \(m.showDock) \(String(describing: m.dockTab?.key)) full \(m.fullArtifact != nil)")
            p.close()
        }
        // Each chat has its own: another one doesn't get this picture, nor an empty panel for it.
        let here = m.selection
        ArtifactWidgets.showInPanel(ArtifactRef(path: path))
        await rest(0.3)
        m.selection = .session(LookDemo.files.id)
        await rest(0.3)
        check("pictures: another chat doesn't get it", m.dockArtifact == nil && m.dockTab != .artifact, "\(String(describing: m.dockTab?.key))")
        m.selection = here
        await rest(0.3)
        check("pictures: back in its chat it is there again", m.showDock && m.dockTab == .artifact && m.dockArtifact?.path == path, "\(m.showDock) \(String(describing: m.dockTab?.key))")
        m.closeDockTab(.artifact)
        (m.showDock, m.dockArtifact) = (false, nil)
        m.dockTabs.removeAll { $0 == .artifact }
    }

    /// A web link in a chat: a click opens it in a browser you see, a right-click has the browsers. Links went to a Chrome without a
    /// window whenever an agent had one running and yours was closed (Minas, 27 Dec 2026).
    private static func links(_ w: NSWindow) async {
        let m = AppModel.shared
        // Which copies are yours, and what is done about the others.
        let page = URL(string: "https://horizon.vercel.app/tools?a=1")!, chrome = URL(fileURLWithPath: "/Applications/Google Chrome.app"), edge = URL(fileURLWithPath: "/Applications/Microsoft Edge.app")
        let yours = ["/x/Google Chrome"], agents = ["/x/Google Chrome", "--headless=new", "--remote-debugging-port=0", "--user-data-dir=/tmp/p"], driven = ["/x/Google Chrome", "--user-data-dir=/tmp/p"]
        check("links: a copy without a window or on a program's profile isn't yours", !Browsers.hidden(yours) && Browsers.hidden(agents) && Browsers.hidden(driven) && !Browsers.hidden(yours + ["--restore-last-session"]))
        check("links: none running, or only yours: as macOS does it", Browsers.way(page, first: chrome, picked: nil, copies: []) == .init(url: page, browser: nil) && Browsers.way(page, first: chrome, picked: nil, copies: [yours]) == .init(url: page, browser: nil))
        check("links: a hidden one running: the browser is started for it, yours open or not", Browsers.way(page, first: chrome, picked: nil, copies: [agents]) == .init(url: page, browser: chrome, anew: true)
              && Browsers.way(page, first: chrome, picked: nil, copies: [agents, yours]).anew && Browsers.way(page, first: chrome, picked: edge, copies: []) == .init(url: page, browser: edge))
        func app(_ path: String, _ id: String) -> Browsers.App { .init(url: URL(fileURLWithPath: path), id: id) }
        let some = Browsers.pick([app("/Applications/A.app", "a"), app(NSHomeDirectory() + "/Applications/Old/B.app", "b"), app("/Applications/CoworkerCode.app", "com.theunivation.coworker"), app("/Applications/Copy/A.app", "a"), app(NSHomeDirectory() + "/Applications/C.app", "c")], own: "me")
        check("links: each browser once, no backups, not this app", some.map(\.id) == ["a", "c"], "\(some.map(\.url.path))")

        // A real click and a real right-click on a link in a text of the chat.
        var went: [Browsers.Way] = [], inside: [URL] = []
        Browsers.instead = { went.append($0) }; Browsers.insteadBuiltIn = { inside.append($0) }
        let previous = LinkPicker.saved
        LinkPicker.saved = nil
        var asked: [URL] = []
        LinkPicker.instead = { asked.append($0) }
        defer {
            LinkPicker.saved = previous
            LinkPicker.instead = nil
            Browsers.instead = nil
            Browsers.insteadBuiltIn = nil
        }
        let blocks = MarkdownText.blocks("I'll look for the [horizon](\(page.absoluteString)) page's tools.")
        let host = NSHostingView(rootView: AnyView(SelectableBlocks(blocks: blocks, size: 14).environmentObject(m).frame(width: 460).padding(10)))
        let p = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        p.isReleasedWhenClosed = false; p.contentView = host; p.orderBack(nil)
        await rest(0.6)
        func text(_ v: NSView) -> FittingTextView? { (v as? FittingTextView) ?? v.subviews.lazy.compactMap(text).first }
        guard let v = text(host), let lm = v.layoutManager, let tc = v.textContainer else { check("links: the text is there", false); p.close(); return }
        /// The middle of a word, in the text's own view.
        func middle(_ word: String) -> NSPoint {
            let r = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: (v.string as NSString).range(of: word), actualCharacterRange: nil), in: tc)
            return NSPoint(x: r.midX + v.textContainerOrigin.x, y: r.midY + v.textContainerOrigin.y)
        }
        func inWindow(_ q: NSPoint) -> NSPoint { let r = v.convert(q, to: nil); return NSPoint(x: r.x, y: host.bounds.height - r.y) }
        await click(p, inWindow(middle("horizon")))
        check("links: one click asks where to open, without navigating", asked == [page] && went.isEmpty && inside.isEmpty)
        await click(p, inWindow(middle("tools")))
        check("links: a click on the words beside it opens nothing", asked == [page] && went.isEmpty && inside.isEmpty)
        check("links: the three browser choices", LinkPicker.Choice.allCases.map(\.rawValue) == ["Integrated", "Safari", "Chrome"])
        for choice in [LinkPicker.Choice.safari, .chrome] {
            let opened = LinkPicker.choose(choice, for: page, remember: false)
            check("links: " + choice.rawValue + " only if installed, once", choice.app.map { app in
                opened && went.count == 1 && went.first?.browser == app.url && went.first?.url == page
            } ?? (!opened && went.isEmpty))
            check("links: unchecked leaves no default", LinkPicker.saved == nil)
            went = []
        }
        let next = URL(string: "https://example.org/next")!
        _ = LinkPicker.choose(.integrated, for: page, remember: true)
        FileLinks.open(next)
        check("links: remember skips the picker for the next URL", inside == [page, next] && asked == [page] && LinkPicker.saved == .integrated)
        let reset = Browsers.items(for: page).first { $0.title == "Ask Every Time" }
        if let reset, let action = reset.action { NSApp.sendAction(action, to: reset.target, from: reset) }
        FileLinks.open(next)
        check("links: right-click reset brings the picker back", LinkPicker.saved == nil && asked == [page, next] && inside == [page, next])
        inside = []
        LinkPicker.instead = nil
        await click(p, inWindow(middle("horizon")))
        await rest(0.25)
        check("links: the browser picker appears at the link", LinkPicker.current?.isShown == true && went.isEmpty && inside.isEmpty)
        LinkPicker.current?.close()
        guard let e = event(p, .rightMouseDown, inWindow(middle("horizon"))), let menu = v.menu(for: e) else { check("links: a right-click has a menu", false); p.close(); return }
        let names = menu.items.map(\.title), all = Browsers.all
        check("links: a right-click has the first browser, the built-in one and the others", all.first.map { names.first == "Open in " + $0.name } == true && names.dropFirst().first == "Open in Built-in Browser"
              && (all.count < 2 || menu.item(withTitle: "Open In")?.submenu?.items.map(\.title) == all.dropFirst().map(\.name)) && names.contains("Copy Link"), "\(names)")
        print("      links: \(names.filter { !$0.isEmpty }.joined(separator: ", ")). Open In: \(menu.item(withTitle: "Open In")?.submenu?.items.map(\.title).joined(separator: ", ") ?? "-")")
        func pick(_ i: NSMenuItem?) { if let i, let a = i.action { NSApp.sendAction(a, to: i.target, from: i) } }
        pick(menu.items.first); pick(menu.item(withTitle: "Open In")?.submenu?.items.last); pick(menu.items.dropFirst().first)
        check("links: each opens it where it says", went.compactMap(\.browser) == [all.first, all.count > 1 ? all.last : nil].compactMap { $0?.url } && went.allSatisfy { $0.url == page } && inside == [page], "\(went) \(inside)")
        if let e = event(p, .rightMouseDown, inWindow(middle("tools"))) { check("links: a right-click beside it has the usual menu", v.menu(for: e)?.item(withTitle: "Open in Built-in Browser") == nil) }
        p.close()

        await linksInChat(w, page)

        // LINK_REAL=http://127.0.0.1:…: for real, in the built-in browser and, behind everything, in the first one.
        guard let real = ProcessInfo.processInfo.environment["LINK_REAL"].flatMap(URL.init(string:)) else { return }
        Browsers.instead = nil; Browsers.insteadBuiltIn = nil; Browsers.behind = true
        let b = m.browser
        Browsers.openBuiltIn(real.appendingPathComponent("built-in"))
        for _ in 0..<150 where !(b.ready && b.address.contains("built-in")) { await rest(0.1) }
        await rest(1)
        check("links: for real in the built-in browser", b.address.contains("built-in") && b.tabs.count == 1 && m.dockTab == .browser && m.showDock, "\(b.address) \(b.tabs.map(\.url)) \(b.status)")
        // That one has no window either: the first browser must not take it for yours.
        if ProcessInfo.processInfo.environment["LINK_FIRST"] != nil { Browsers.open(real.appendingPathComponent("first")); await rest(12) }
        if let id = ProcessInfo.processInfo.environment["LINK_OTHER"], let a = Browsers.all.first(where: { $0.id == id }) { Browsers.open(real.appendingPathComponent("other"), in: a); await rest(14) }
        b.stop(); Browsers.behind = false
        (m.dockTabs, m.dockTab, m.showDock) = ([], nil, false)
        await rest(1)
    }

    /// The same in the chat on the window's page, through the app's own queue of events, with everything that listens to clicks there: in an
    /// answer, in your own message and in a table.
    private static func linksInChat(_ w: NSWindow, _ page: URL) async {
        let m = AppModel.shared, s = LookDemo.calendar!, was = s.items, other = URL(string: "https://example.org/prices")!
        var went: [URL] = [], menus: [NSMenu] = []
        LinkPicker.instead = { went.append($0) }; Browsers.insteadMenu = { menus.append($0) }
        defer { LinkPicker.instead = nil; Browsers.insteadMenu = nil; s.items = was }
        s.items = [TItem(kind: .user, text: "Look at https://example.org/prices please"), TItem(kind: .assistant, text: """
        I'll look for the [horizon](\(page.absoluteString)) page's tools.

        | Tool | Price |
        |---|---|
        | [Horizon](\(page.absoluteString)) | 5 |
        | [Prices](\(other.absoluteString)) and [Horizon](\(page.absoluteString)) | 7 |
        | None | 9 |
        """)]
        m.showDock = false; m.selection = .session(s.id)
        await rest(1.5)
        func all<V: NSView>(_ v: NSView, _ t: V.Type) -> [V] { ((v as? V).map { [$0] } ?? []) + v.subviews.flatMap { all($0, t) } }
        let high = w.contentView!.bounds.height
        /// Pressed and let go as the mouse does it: into the queue, which gives it to the window.
        func real(_ q: NSPoint, right: Bool = false) async {
            guard let d = event(w, right ? .rightMouseDown : .leftMouseDown, q), let u = event(w, right ? .rightMouseUp : .leftMouseUp, q) else { return }
            let had = went.count + menus.count
            NSApp.postEvent(d, atStart: false); NSApp.postEvent(u, atStart: false)
            await rest(0.7)
            // A busy Mac takes longer; what is to open nothing has had its time by then too.
            for _ in 0..<16 where went.count + menus.count == had { await rest(0.1) }
        }
        func text(_ part: String) -> FittingTextView? { all(w.contentView!, FittingTextView.self).first { $0.string.contains(part) && !$0.isHiddenOrHasHiddenAncestor } }
        func middle(_ v: FittingTextView, _ word: String) -> NSPoint {
            let r = v.layoutManager!.boundingRect(forGlyphRange: v.layoutManager!.glyphRange(forCharacterRange: (v.string as NSString).range(of: word), actualCharacterRange: nil), in: v.textContainer!)
            let q = v.convert(NSPoint(x: r.midX + v.textContainerOrigin.x, y: r.midY + v.textContainerOrigin.y), to: nil)
            return NSPoint(x: q.x, y: high - q.y)
        }
        guard let answer = text("page's tools"), let mine = text("example.org") else { check("links in the chat: the texts are there", false, "\(all(w.contentView!, FittingTextView.self).map(\.string))"); return }
        // A hidden run is never the app in front, and there macOS keeps a first click on text for the window alone. The texts take it here as
        // they do in the window you work in; everything else is as it is.
        let first = #selector(NSView.acceptsFirstMouse(for:)), usual = class_getMethodImplementation(NSTextView.self, first)!
        await real(middle(answer, "horizon"))
        check("links in the chat: a click that only brings the app to the front opens nothing", went.isEmpty && !w.isKeyWindow, "\(went) \(w.isKeyWindow)")
        class_replaceMethod(LinkTextView.self, first, imp_implementationWithBlock({ _, _ in true } as @convention(block) (NSView, NSEvent?) -> Bool), "B@:@")
        defer { class_replaceMethod(LinkTextView.self, first, usual, "B@:@") }
        await real(middle(answer, "horizon")); check("links in the chat: one click in an answer opens it", went == [page], "\(went)")
        // As in Minas's picture: the word marked, the bar with Add to chat over it.
        went = []; answer.setSelectedRange((answer.string as NSString).range(of: "horizon")); await rest(0.4)
        await real(middle(answer, "horizon")); check("links in the chat: also while its word is marked", went == [page], "\(went)")
        went = []; answer.setSelectedRange((answer.string as NSString).range(of: "look for the")); await rest(0.3)
        await real(middle(answer, "look")); check("links in the chat: a click on other marked words opens nothing", went.isEmpty, "\(went)")
        await real(middle(answer, "horizon"), right: true)
        check("links in the chat: a right-click has the browsers", menus.count == 1 && menus.first?.item(withTitle: "Open in Built-in Browser") != nil && menus.first?.item(withTitle: "Copy Link") != nil, "\(menus.map { $0.items.map(\.title) })")
        went = []; menus = []
        await real(middle(mine, "example.org")); check("links in the chat: one click in your own message opens it", went == [other], "\(went), marked \(mine.selectedRange()), in the window \(mine.window === w), \(middle(mine, "example.org")) hits \(view(w, middle(mine, "example.org")).map { "\(Swift.type(of: $0))" } ?? "-")")
        await real(middle(mine, "example.org"), right: true); check("links in the chat: and its right-click has the browsers", menus.first?.item(withTitle: "Open in Built-in Browser") != nil, "\(menus.count)")

        // A linked cell has the same cursor and picker as a paragraph.
        went = []; menus = []
        let cells = all(w.contentView!, CellLinks.V.self).filter { !$0.isHiddenOrHasHiddenAncestor }.sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
        guard cells.count == 2 else { check("links in a table: each cell with links has its menu", false, "\(cells.count)"); return }
        func at(_ v: NSView) -> NSPoint { let r = v.convert(v.bounds, to: nil); return NSPoint(x: r.minX + 14, y: high - r.midY) }
        check("links in a table: the hand is set for links", cells.allSatisfy { ($0.linkTextAttributes?[.cursor] as? NSCursor) == .pointingHand })
        func over(_ word: String) -> NSPoint {
            let cell = cells[1]
            let glyphs = cell.layoutManager!.glyphRange(forCharacterRange: (cell.string as NSString).range(of: word), actualCharacterRange: nil)
            let r = cell.layoutManager!.boundingRect(forGlyphRange: glyphs, in: cell.textContainer!)
            return NSPoint(x: r.midX + cell.textContainerOrigin.x, y: r.midY + cell.textContainerOrigin.y)
        }
        check("links in a table: between two links is ordinary text", cells[1].link(at: over("and")) == nil && cells[1].link(at: over("Horizon")) == page)
        await real(at(cells[0])); check("links in a table: one click asks where to open", went == [page], "\(went)")
        await real(at(cells[1])); check("links in a table: and the one in the next row", went == [page, other], "\(went)")
        let second = cells[1].convert(over("Horizon"), to: nil)
        await real(NSPoint(x: second.x, y: high - second.y))
        check("links in a table: the second link has its own address", went == [page, other, page])
        await real(at(cells[0]), right: true); let one = menus.last?.items.map(\.title) ?? []
        check("links in a table: a right-click has the browsers and the table's own", one.contains("Open in Built-in Browser") && one.contains("Copy Link") && one.contains("Copy Table") && one.first?.hasPrefix("Open in ") == true, "\(one)")
        await real(at(cells[1]), right: true); let two = menus.last?.items ?? []
        check("links in a table: with two in a cell, each by its words", two.first?.title == "Prices" && two.dropFirst().first?.title == "Horizon" && two.first?.submenu?.item(withTitle: "Open in Built-in Browser") != nil, "\(two.map(\.title))")
    }

    /// A choice in the newest answer (Ways.swift): a click on a pill sends its name, once, and then the answer shows its list again.
    private static func ways(_ w: NSWindow) async {
        // A chat of its own on a made-up account, with an agent that only writes down what it hears: nothing goes to a real one.
        let m = AppModel.shared, home = NSTemporaryDirectory() + "cc-ways", paper = GoalTests.Paper()
        let a = Account(id: "antigravity:" + home, provider: .antigravity, home: home, host: nil, name: "g", email: "g@test.example"), saved = m.accounts.setForTests([a])
        let s = m.sessions.create(provider: .antigravity, cwd: "/tmp", accountId: a.id, title: "Ways")
        (s.engine, s.engineId, s.persistent) = (paper, "x", false)
        defer { m.selection = .session(LookDemo.calendar.id); m.sessions.delete(s); m.accounts.restoreForTests(saved) }
        s.items = [TItem(kind: .user, text: "Train him"), TItem(kind: .assistant, text: "He is ready.\n\n**Needs you:** With the new picture?\n\n- **Short way:** 45 minutes\n- **Full way:** 4.5 hours"), TItem(kind: .result)]
        m.showDock = false; m.selection = .session(s.id)
        await rest(1.5)
        func texts(_ v: NSView) -> [FittingTextView] { ((v as? FittingTextView).map { [$0] } ?? []) + v.subviews.flatMap(texts) }
        func shown() -> FittingTextView? { texts(w.contentView!).last { $0.string.contains("With the new picture") && !$0.isHiddenOrHasHiddenAncestor } }
        let high = w.contentView!.bounds.height
        guard let q = shown() else { check("ways: the question is there", false, "\(texts(w.contentView!).map(\.string))"); return }
        let r = q.convert(q.bounds, to: nil), under = NSPoint(x: r.minX + 30, y: high - r.minY)
        check("ways: the list has become pills", !texts(w.contentView!).contains { $0.string.contains("45 minutes") && !$0.isHiddenOrHasHiddenAncestor }, q.string)
        // The second line: the first pill is about 25 high, 8 under the text, and 6 between them.
        let second = NSPoint(x: under.x, y: under.y + 8 + 25 + 6 + 12)
        await click(w, second); await click(w, second)
        for _ in 0..<30 where paper.sent.isEmpty { await rest(0.1) }
        await rest(0.5)
        let mine = s.items.filter { $0.kind == .user }.map(\.text)
        check("ways: a click sends the name of the one clicked, and a second click nothing more", mine == ["Train him", "Full way"] && paper.sent.count == 1 && paper.sent.first?.hasPrefix("Full way") == true, "\(mine) \(paper.sent.map { $0.clipped(60) })")
        s.state = .idle; await rest(0.6)
        check("ways: answered, the answer shows its list again", texts(w.contentView!).contains { $0.string.contains("45 minutes") && !$0.isHiddenOrHasHiddenAncestor }, "")
    }

    /// All views of a kind that are to be seen, and where one is, from the window's top left.
    private static func seen<V: NSView>(_ w: NSWindow, _ kind: V.Type) -> [V] {
        func all(_ v: NSView) -> [V] { ((v as? V).map { [$0] } ?? []) + v.subviews.flatMap(all) }
        return w.contentView.map(all)?.filter { !$0.isHiddenOrHasHiddenAncestor } ?? []
    }
    private static func place(_ w: NSWindow, _ v: NSView) -> NSRect {
        let r = v.convert(v.bounds, to: nil)
        return NSRect(x: r.minX, y: w.contentView!.bounds.height - r.maxY, width: r.width, height: r.height)
    }
    /// MAIL_SHOTS=DIR: a picture of the window as it is now.
    private static func shot(_ w: NSWindow, _ name: String) async {
        guard let dir = ProcessInfo.processInfo.environment["MAIL_SHOTS"] else { return }
        await rest(0.5); Shots.capture(w, dir + "/" + name + ".png")
    }

    /// An email in a chat with real clicks and keys: typed in, changed by the agent, sent, called back, answered, opened from a list,
    /// and read beside the chat (30 Dec 2026).
    private static func mails(_ w: NSWindow) async {
        // On a made-up account, with an agent that only writes down what it hears: nothing goes to a real one.
        let m = AppModel.shared, home = NSTemporaryDirectory() + "cc-mails", paper = GoalTests.Paper(), was = (MailDraft.pause, FileOnPage.allShown, m.showDock)
        let a = Account(id: "antigravity:" + home, provider: .antigravity, home: home, host: nil, name: "g", email: "g@test.example"), saved = m.accounts.setForTests([a])
        let s = m.sessions.create(provider: .antigravity, cwd: "/tmp", accountId: a.id, title: "Emails")
        (s.engine, s.engineId, s.persistent) = (paper, "x", false)
        (MailDraft.pause, FileOnPage.allShown) = (1.5, true)
        defer {
            (MailDraft.pause, FileOnPage.allShown) = (was.0, was.1)
            (m.fullArtifact, m.dockArtifact, m.dockTabs, m.dockTab, m.showDock) = (nil, nil, [], nil, was.2)
            m.selection = .session(LookDemo.calendar.id); m.sessions.delete(s); m.accounts.restoreForTests(saved)
        }
        func show(_ text: String) async {
            m.selection = nil
            (paper.sent, s.state) = ([], .idle)
            s.items = [TItem(kind: .user, text: "The emails, please."), TItem(kind: .assistant, text: text), TItem(kind: .result)]
            (m.showDock, m.selection) = (false, .session(s.id))
            await rest(1.5)
        }
        func texts() -> [MailTextView] { seen(w, MailTextView.self) }
        /// The letters on the page, from the top: each has a mark of its own behind it.
        func letters() -> [NSRect] {
            let page = seen(w, ScreenSpotMark.V.self), item = s.items.last { $0.kind == .assistant }?.id
            guard let whole = page.first(where: { $0.place?.item == item }).map({ place(w, $0) }) else { return [] }
            return page.filter { $0.place == nil }.map { place(w, $0) }.filter { whole.insetBy(dx: -2, dy: -2).contains($0) }.sorted { $0.minY < $1.minY }
        }
        /// The first word of a letter's last line, and one further along.
        func foot(_ dx: CGFloat = 20, _ up: CGFloat = 13) -> NSPoint { letters().last.map { NSPoint(x: $0.minX + dx, y: $0.maxY - up) } ?? .zero }
        func into(_ t: NSTextView) async { w.makeFirstResponder(t); t.setSelectedRange(NSRange(location: (t.string as NSString).length, length: 0)); await rest(0.2) }
        func key(_ c: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = []) {
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code) { w.sendEvent(e) }
        }
        func heard(_ n: Int, _ most: Double = 4) async { for _ in 0..<Int(most * 10) where paper.sent.count < n { await rest(0.1) } }
        func draft() -> MailDraft? { Artifacts.split(s.items[1].text).refs.first.map { MailDesk.shared.draft($0, s.id) } }

        // A draft: typed in where it stands.
        await show("Here it is.\n\n<artifact kind=\"email\" from=\"you@harbor.example\" to=\"Sam Reed <sam@harbor.example>\" subject=\"New hours\" body=\"Hi Sam,\\nwe open at ten.\" status=\"draft\"/>")
        guard let t = texts().first, letters().count == 1 else { check("mails: a draft is a letter to type in", false, "\(texts().count) texts, \(letters())"); return }
        check("mails: a draft is a letter to type in", t.isEditable && t.string == "Hi Sam,\nwe open at ten.", t.string)
        let at = place(w, t)
        await click(w, NSPoint(x: at.minX + 60, y: at.midY)); if w.firstResponder !== t { await into(t) }
        t.setSelectedRange(NSRange(location: (t.string as NSString).length, length: 0))
        for (c, k) in [("O", 31), ("k", 40), ("?", 44)] as [(String, UInt16)] { key(c, k) }
        await rest(0.4)
        check("mails: keys go into its text", draft()?.edit.body == "Hi Sam,\nwe open at ten.Ok?", "\(draft()?.edit.body ?? "nothing") in \(t.string)")
        await shot(w, "1-typed")

        // A change by the agent, on a click and in your own words. What you typed goes with it.
        await click(w, foot(114)); await rest(0.4)
        let asks = seen(w, NSTextField.self).first { $0.placeholderString == "What should change?" }
        check("mails: Ask for changes opens a line for it", asks != nil || letters().last.map { $0.height > at.height + 100 } == true, "\(letters())")
        await shot(w, "2-changes")
        await click(w, foot(20)); await heard(1)
        check("mails: a click on Shorter asks for it, with what you typed", paper.sent.count == 1 && paper.sent[0].contains("In the email draft “New hours”, make it shorter") && paper.sent[0].contains("we open at ten.Ok?"), "\(paper.sent)")
        s.state = .idle; s.items.append(TItem(kind: .assistant, text: "One moment.")); s.items.append(TItem(kind: .result)); await rest(0.6)

        // Send: called back once, then it goes, once and with your words.
        paper.sent = []
        let send = NSPoint(x: place(w, t).minX + 20, y: place(w, t).maxY + 23 + 13)
        await click(w, send)
        check("mails: Send waits a moment", draft()?.leaves != nil && paper.sent.isEmpty, "\(String(describing: draft()?.leaves)) \(paper.sent)")
        await shot(w, "3-goes")
        await click(w, send); await rest(2)
        check("mails: Undo calls it back", draft()?.leaves == nil && paper.sent.isEmpty, "\(paper.sent)")
        await into(t); key("\r", 36, .command); await rest(0.3); key("\r", 36, .command)
        await heard(1); await rest(1.8)
        let went = paper.sent.first ?? ""
        check("mails: ⌘↩ sends it, once and word for word", paper.sent.count == 1 && went.hasPrefix("Send the email draft “New hours” to sam@harbor.example now.") && went.contains("we open at ten.Ok?"), "\(paper.sent)")
        await rest(2.2)
        let stands = Artifacts.split(s.items[1].text).refs.first.map { MailState.of($0, in: s.id, item: s.items[1].id) }
        check("mails: then there is nothing left to send", texts().isEmpty && stands == .asked, "\(texts().count) \(String(describing: stands))")
        await shot(w, "4-asked")
        await click(w, foot()); await rest(1.8)
        check("mails: and a click where Send was sends nothing", paper.sent.count == 1, "\(paper.sent)")

        // One that came in: Reply, your words, Send.
        await show("Sam wrote.\n\n<artifact kind=\"email\" from=\"Sam Reed <sam@harbor.example>\" to=\"you@harbor.example\" subject=\"Paper\" body=\"Hi,\\nthe thicker one?\" date=\"2026-12-30T09:12\" status=\"received\"/>")
        check("mails: one that came in is only to read", texts().isEmpty && letters().count == 1, "\(texts().count) \(letters())")
        await click(w, foot()); await rest(0.5)
        if let b = texts().first {
            await into(b); b.insertText("The thicker one, please.", replacementRange: b.selectedRange()); await rest(0.4)
            await shot(w, "5-answer")
            await click(w, foot()); await heard(1)
            check("mails: Reply sends just your words", paper.sent.count == 1 && paper.sent[0].hasPrefix("Reply to the email “Paper” from Sam Reed <sam@harbor.example> now") && paper.sent[0].contains("\n\nThe thicker one, please."), "\(paper.sent)")
        } else { check("mails: Reply opens a place to write", false, "\(letters())") }

        // A list: a click opens one, a click on its head closes it.
        await show("Three came in.\n\n" + [("Mia Hart", "Keys"), ("Tom Lane", "Invoice"), ("Ana Ross", "Lunch")].map { "<artifact kind=\"email\" from=\"\($0.0) <\($0.1.lowercased())@harbor.example>\" to=\"you@harbor.example\" subject=\"\($0.1)\" body=\"Hello,\\nabout this.\" date=\"2026-12-30T08:00\" status=\"received\"/>" }.joined(separator: "\n"))
        let item = s.items[1].id
        func list() -> NSRect { seen(w, ScreenSpotMark.V.self).first { $0.place?.item == item }.map { place(w, $0) } ?? .zero }
        let closed = list()
        await click(w, NSPoint(x: closed.minX + 200, y: closed.minY + 5 + 50 + 24)); await rest(0.5)
        let open = letters()
        check("mails: a click on a line opens that email", closed.height > 120 && open.count == 1 && list().height > closed.height + 60, "\(closed) \(list()) \(open)")
        await shot(w, "6-list")
        if let o = open.first {
            // On the head, beside the names: under the subject.
            await click(w, NSPoint(x: o.midX, y: o.minY + 27 + 12)); await rest(0.5)
            check("mails: and one on its head closes it", letters().isEmpty && abs(list().height - closed.height) < 2, "\(letters()) \(list())")
        }

        // A long one beside the chat and over the page: from its top, and the rest a scroll away.
        let long = (1...70).map { "Line \($0) of a long email." }.joined(separator: "\\n\\n")
        await show("It is long.\n\n<artifact kind=\"email\" from=\"Sam Reed <sam@harbor.example>\" to=\"you@harbor.example\" subject=\"All of it\" body=\"\(long)\" date=\"2026-12-30T09:12\" status=\"received\"/>")
        let folded = letters().first?.height ?? 0
        check("mails: a long one is folded in the chat", folded > 200 && folded < 1400, "\(folded)")
        guard let ref = Artifacts.split(s.items[1].text).refs.first else { return }
        /// The scroll view the letter is in, beside the chat or over it.
        func around(_ least: CGFloat) -> (NSScrollView, NSRect)? {
            seen(w, ScreenSpotMark.V.self).filter { $0.place == nil }.compactMap { v in v.enclosingScrollView.map { ($0, place(w, v)) } }.first { $0.1.height > 1500 && $0.1.minX > least }
        }
        ArtifactWidgets.showInPanel(ref); await rest(1.2)
        let panel = around(w.contentView!.bounds.width - shown - 2)
        check("mails: beside the chat it stands from its top and scrolls", panel.map { $0.1.minY > 40 && $0.1.minY < 130 && ($0.0.documentView?.frame.height ?? 0) > $0.0.contentView.bounds.height + 400 } == true, "\(String(describing: panel?.1))")
        await shot(w, "7-panel")
        ArtifactWidgets.showFull(ref); await rest(1.2)
        let whole = seen(w, ScreenSpotMark.V.self).filter { $0.place == nil }.compactMap { v in v.enclosingScrollView.map { ($0, place(w, v)) } }.filter { $0.1.height > 1500 }.max { $0.1.width < $1.1.width }
        check("mails: and over the page too, no wider than it reads well", whole.map { $0.1.minY > 40 && $0.1.minY < 130 && $0.1.width <= 780 && ($0.0.documentView?.frame.height ?? 0) > $0.0.contentView.bounds.height + 400 } == true, "\(String(describing: whole?.1))")
        await shot(w, "8-full")
    }

    /// One message, one file, several tables. Check the actual link views, including those outside the clip.
    private static func reading(_ w: NSWindow) async {
        let m = AppModel.shared, chat = LookDemo.longReport()
        defer { m.selection = .session(LookDemo.calendar.id); m.sessions.delete(chat) }
        m.showDock = false
        m.selection = .session(chat.id)
        await rest(1.5)
        func links() -> [CellLinks.V] { seen(w, CellLinks.V.self).filter { $0.string.hasPrefix("Room ") } }
        func visible(_ text: String) -> Bool { links().contains { $0.string == text && !$0.visibleRect.isEmpty } }
        let count = links().count
        check("report: only nearby rows of the first table are built", visible("Room 1") && count < 60, "\(count) of 240")
        check("report: Copy includes rows outside the visible area", seen(w, CopyMarkerView.self).contains { $0.text.contains("[Room 60]") })
        if let sv = links().first?.enclosingScrollView, let doc = sv.documentView {
            let clip = sv.contentView
            func go(_ fraction: CGFloat) async {
                let left = max(0, doc.frame.height - clip.bounds.height)
                clip.scroll(to: NSPoint(x: 0, y: left * (doc.isFlipped ? fraction : 1 - fraction)))
                sv.reflectScrolledClipView(clip)
                await rest(0.35)
            }
            await go(0.5)
            let middle = links().count
            check("report: the middle has visible links", links().contains { !$0.visibleRect.isEmpty } && !visible("Room 1"))
            // As in a scroll bar drag, follow the end as the last section's true height becomes known.
            for _ in 0..<5 where !visible("Room 240") { await go(1) }
            let end = links().count
            check("report: the last row is reachable without building every link", visible("Room 240") && end < 120, "\(end)")
            await go(0)
            check("report: back at the first row with a fixed frame", visible("Room 1") && abs(clip.bounds.height - 420) < 8, "\(clip.bounds)")
            print("Report links mounted of 240: first \(count), middle \(middle), last \(end), back \(links().count)")
        } else { check("report: a scroll view for the attachment", false) }
        m.selection = .session(LookDemo.calendar.id)
        await rest(0.4)
        await ShiftKeyTests.draftModel(w) { check($0, $1, $2) }
    }

    /// How large a file stands: by itself, by its tag, and as you choose in its menu.
    private static func sizes(_ w: NSWindow) async {
        let m = AppModel.shared, out = LookDemo.root.appendingPathComponent("out"), over = FileOnPage.allShown
        let icon = out.appendingPathComponent("project-icon.png"), page = out.appendingPathComponent("tall page.html"), log = out.appendingPathComponent("long log.txt")
        paint(icon, wide: 1024, 1024, .systemRed)
        try? "<body style='margin:0'><div style='height:1600px;background:linear-gradient(teal,navy)'></div></body>".write(to: page, atomically: true, encoding: .utf8)
        try? (1...300).map { "row \($0)" }.joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8)
        let s = m.sessions.create(provider: .claude, cwd: LookDemo.harbor.path, accountId: "", title: "Sizes")
        s.engineId = "demo-sizes"
        defer { FileOnPage.allShown = over; m.selection = .session(LookDemo.calendar.id); m.sessions.delete(s) }
        FileOnPage.allShown = true
        /// One file in a chat of its own: how large it stands, and what its menu does.
        func file(_ tag: String) async -> (size: () -> NSSize, press: (String) async -> Bool, titles: () -> [String]) {
            m.selection = nil
            s.items = [TItem(kind: .user, text: "Show me."), TItem(kind: .assistant, text: "Here.\n\n" + tag), TItem(kind: .result)]
            (m.showDock, m.selection) = (false, .session(s.id))
            await rest(2)
            let ref = Artifacts.split(tag).refs[0], at = FilePlace(chat: s.id, item: s.items[1].id, file: ref.id)
            func mark() -> ScreenSpotMark.V? { seen(w, ScreenSpotMark.V.self).first { $0.place?.item == at.item } }
            func acts() -> [FileActions.Act] { FileFits.shared.acts(ref, mark()?.place ?? at, width: 640, spot: ScreenSpot(mark())) }
            return ({ mark().map { place(w, $0).size } ?? .zero }, { t in guard let a = acts().first(where: { $0.title == t }) else { return false }; a.run(); await rest(1); return true }, { acts().map(\.title) })
        }
        let i = await file("<artifact path=\"\(icon.path)\" title=\"Project icon\"/>"), small = i.size()
        check("sizes: an app's icon stands small by itself", abs(small.height - 128) < 8, "\(small)")
        await shot(w, "9-icon")
        let larger = await i.press("Larger"), then = i.size()
        check("sizes: Larger makes it larger", larger && then.height > 300, "\(then) \(i.titles())")
        let smaller = await i.press("Smaller"), back = i.size()
        check("sizes: and Smaller small again", smaller && abs(back.height - 128) < 8, "\(back) \(i.titles())")

        let p = await file("<artifact path=\"\(page.path)\" title=\"Tall page\" height=\"300\"/>")
        await rest(1.5)
        let fixed = p.size()
        check("sizes: a page with a height is that high", abs(fixed.height - 300) < 8, "\(fixed)")
        /// The scroll view that is only so high, and how far it goes.
        func inner() -> NSScrollView? { seen(w, NSScrollView.self).first { abs($0.bounds.height - fixed.height) < 8 && ($0.documentView?.frame.height ?? 0) > $0.bounds.height + 100 } }
        check("sizes: and the rest of it scrolls inside", inner().map { ($0.documentView?.frame.height ?? 0) > 1500 } == true, "\(seen(w, NSScrollView.self).map { [$0.bounds.height, $0.documentView?.frame.height ?? 0] })")
        await shot(w, "10-page-fixed")
        let whole = await p.press("Show it whole"); await rest(1)
        check("sizes: Show it whole shows it as tall as it is", whole && p.size().height > 1500, "\(p.size()) \(p.titles())")
        let again = await p.press("Scroll inside")
        check("sizes: Scroll inside gives it a height again", again && abs(p.size().height - 420) < 8, "\(p.size()) \(p.titles())")

        let l = await file("<artifact path=\"\(log.path)\" title=\"Log\" height=\"200\"/>")
        check("sizes: a long text too", abs(l.size().height - 200) < 8, "\(l.size())")
        await shot(w, "11-text-fixed")
        let all = await file("<artifact path=\"\(log.path)\" title=\"Log\" height=\"all\"/>")
        check("sizes: or all of it, when the agent says so", all.size().height > 3000, "\(all.size())")
    }

    /// Of several pictures the one clicked is the one the side panel shows, not only the one it was asked for: it stood at the first
    /// one whatever was clicked (Minas, 27 Dec 2026). Each picture has a width of its own, so the one in the panel's middle is known.
    private static func several(_ w: NSWindow) async {
        let m = AppModel.shared, out = LookDemo.root.appendingPathComponent("out")
        let files = (0..<4).map { out.appendingPathComponent("several \($0 + 1).png") }
        for (i, f) in files.enumerated() {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2400 + i * 80, pixelsHigh: 1600, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            [NSColor.systemRed, .systemGreen, .systemBlue, .systemOrange][i].setFill(); NSRect(x: 0, y: 0, width: 2700, height: 1600).fill()
            NSGraphicsContext.restoreGraphicsState()
            try? rep.representation(using: .png, properties: [:])?.write(to: f)
        }
        let all = files.map { (path: $0.path, name: $0.lastPathComponent) }
        /// The number of the picture in the middle of the panel, or of the page: 0 for none.
        func number(page: Bool = false) -> Int {
            guard let c = w.contentView else { return 0 }
            func scrolls(_ v: NSView) -> [ZoomableImage.Scroll] { ((v as? ZoomableImage.Scroll).map { [$0] } ?? []) + v.subviews.flatMap(scrolls) }
            let x = page ? c.bounds.width - shown - 200 : c.bounds.width - shown / 2
            for s in scrolls(c) where !s.isHiddenOrHasHiddenAncestor {
                let r = s.convert(s.bounds, to: nil)
                if r.minX <= x, r.maxX > x, let i = (s.documentView as? NSImageView)?.image?.representations.first { return (i.pixelsWide - 2400) / 80 + 1 }
            }
            return 0
        }
        func clear() { (m.fullArtifact, m.dockArtifact, m.dockTabs, m.dockTab, m.showDock) = (nil, nil, [], nil, false) }
        func root(_ v: some View, _ width: CGFloat?) -> AnyView {
            AnyView(v.environmentObject(m).environment(\.readingWidth, width ?? 400).padding(10).frame(width: width.map { $0 + 20 }, alignment: .leading).fixedSize())
        }
        func hold(_ v: some View, _ width: CGFloat? = nil) async -> NSWindow {
            let host = NSHostingView(rootView: root(v, width))
            let p = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
            p.isReleasedWhenClosed = false; p.contentView = host; p.orderBack(nil)
            await rest(0.5); p.setContentSize(host.fittingSize); await rest(0.2)
            return p
        }

        // What a tool saw: the small picture is the newest one, and that one opens.
        for (n, closed) in [(2, true), (2, false), (4, true), (4, false)] {
            clear()
            if !closed { m.openDock(.files) }
            await rest(0.5)
            let p = await hold(ToolPicture(path: files[n - 1].path, of: n, name: files[n - 1].lastPathComponent, all: Array(all.prefix(n))))
            await click(p, NSPoint(x: 40, y: 40)); await rest(1)
            check("several: the small picture of \(n) opens itself, the panel \(closed ? "closed" : "open") before", number() == n, "shows \(number()), asked for \(m.dockArtifact?.options["at"] ?? "-")")
            p.close()
        }
        // Several on a message of yours, and several phones in a reply: each opens itself, also over a set that stands in the panel.
        do {
            clear(); await rest(0.4)
            let sent = await hold(MessageImages(paths: files.map(\.path))), width: CGFloat = 620
            var opened: [Int] = []
            for i in 0..<4 { await click(sent, NSPoint(x: 10 + CGFloat(i) * 102 + 48, y: 10 + 48)); await rest(0.7); opened.append(number()) }
            check("several: each picture of a message opens itself", opened == [1, 2, 3, 4], "\(opened)")
            let ref = ArtifactRef(path: files[0].path, title: "Phones", widget: .screens, paths: files.map(\.path)), phones = await hold(FileOnPage(ref: ref, place: FilePlace(chat: LookDemo.calendar.id, item: "phones", file: ref.id)), width)
            for _ in 0..<8 { phones.setContentSize(phones.contentView!.fittingSize); await rest(0.1) }
            let each = QuietRow.each(4, in: width, gap: 22, least: 118, most: 260)
            opened = []
            for i in [2, 0, 3, 1] { await click(phones, NSPoint(x: 10 + CGFloat(i) * (each + 22) + each / 2, y: 60)); await rest(0.7); opened.append(number()) }
            check("several: each phone of a reply opens itself", opened == [3, 1, 4, 2], "\(opened)")
            sent.close(); phones.close()
        }

        // The same one clicked again, after paging away in the panel: it is there again.
        do {
            let p = await hold(ToolPicture(path: files[3].path, of: 4, name: files[3].lastPathComponent, all: all))
            await click(p, NSPoint(x: 40, y: 40)); await rest(1)
            // The arrow at the right edge: after the last comes the first.
            await click(w, NSPoint(x: w.contentView!.bounds.width - 24, y: (Theme.topLine + w.contentView!.bounds.height - 54) / 2)); await rest(0.8)
            let paged = number()
            await click(p, NSPoint(x: 40, y: 40)); await rest(1)
            check("several: clicked again after paging in the panel, it is the one clicked", paged == 1 && number() == 4, "paged to \(paged), then shows \(number())")
            // Another width of the panel keeps the picture.
            let was = UserDefaults.standard.double(forKey: "dockWidth")
            UserDefaults.standard.set(560.0, forKey: "dockWidth"); await rest(0.8); let wide = number()
            UserDefaults.standard.set(320.0, forKey: "dockWidth"); await rest(0.8); let slim = number()
            UserDefaults.standard.set(was, forKey: "dockWidth"); await rest(0.8)
            check("several: the panel made wider and narrower keeps the picture", wide == 4 && slim == 4 && number() == 4, "\(wide) \(slim) \(number())")
            p.close()
        }

        // Another set takes the place of the one that stands there; another tab, another chat, and back.
        do {
            clear(); await rest(0.4)
            func set(_ which: [Int]) -> ToolPicture { ToolPicture(path: files[which.last!].path, of: which.count, name: files[which.last!].lastPathComponent, all: which.map { all[$0] }) }
            let one = await hold(set([0, 1, 2, 3])), two = await hold(set([2, 1])), three = await hold(set([0, 1]))
            await click(one, NSPoint(x: 40, y: 40)); await rest(0.8); let a = number()
            await click(two, NSPoint(x: 40, y: 40)); await rest(0.8); let b = number()
            await click(three, NSPoint(x: 40, y: 40)); await rest(0.8); let c = number()
            check("several: another set in the same panel opens at its own", (a, b, c) == (4, 2, 2), "\(a) \(b) \(c)")
            await click(one, NSPoint(x: 40, y: 40)); await rest(0.8)
            m.openDock(.files); await rest(0.6); m.dockTab = .artifact; await rest(0.8); let tab = number()
            let here = m.selection
            m.selection = .session(LookDemo.files.id); await rest(0.6); m.selection = here; await rest(1); let chat = number()
            check("several: after another tab and another chat it is still that one", tab == 4 && chat == 4, "\(tab) \(chat)")
            for p in [one, two, three] { p.close() }
        }

        // Several in a reply: paged to the third, both signs under them open the third.
        do {
            clear(); await rest(0.4)
            let ref = ArtifactRef(path: files[0].path, title: "Several", widget: .carousel, paths: files.map(\.path)), width: CGFloat = 480
            FileOnPage.allShown = true
            let place = FilePlace(chat: LookDemo.calendar.id, item: "several", file: ref.id), p = await hold(FileOnPage(ref: ref, place: place), width)
            /// The middle of the line under the pictures. Each has a height of its own, so the line moves with the one shown.
            func line() async -> CGFloat {
                for _ in 0..<8 { p.setContentSize(p.contentView!.fittingSize); await rest(0.1) }
                return p.contentView!.bounds.height - 10 - 2 - 13
            }
            await click(p, NSPoint(x: 10 + 2 * 58 + 26, y: await line() - 13 - 3 - 17)); await rest(0.6)
            // The two signs and the dots end six points after the text does.
            let end = 10 + width + 6
            await click(p, NSPoint(x: end - 13 - 28, y: await line())); await rest(1)
            check("several: the third of a reply's opens as the third beside the chat", m.dockArtifact?.widget == .carousel && number() == 3, "shows \(number()), \(String(describing: m.dockArtifact?.options))")
            clear(); await rest(0.4)
            await click(p, NSPoint(x: end - 13 - 56, y: await line())); await rest(1)
            check("several: and over the page", m.fullArtifact?.widget == .carousel && number(page: true) == 3, "shows \(number(page: true)), \(String(describing: m.fullArtifact?.options))")
            // The chat gets narrower when the panel opens, and wide again: the row stays at its picture.
            var stood: [Int] = []
            for now in [380, 300, 480] as [CGFloat] {
                (p.contentView as? NSHostingView<AnyView>)?.rootView = root(FileOnPage(ref: ref, place: place), now); await rest(0.6)
                stood.append((CarouselSpots.shown[place] ?? -1) + 1)
            }
            check("several: a chat made narrower and wide again keeps the picture", stood == [3, 3, 3], "\(stood)")
            FileOnPage.allShown = false
            p.close()
        }

        // ← and → turn them wherever the cursor is, but not away from words you write.
        do {
            clear(); m.selection = .session(LookDemo.calendar.id); await rest(0.8)
            /// By the app, as a real key comes: that is where it is listened for. One the pictures leave alone goes to the window itself,
            /// since the app gives it to the window in front, which here can be another.
            func arrow(_ by: Int, toBox: Bool = false, in own: NSWindow? = nil, held: Bool = false) async {
                let w = own ?? w
                let c = by < 0 ? "\u{F702}" : "\u{F703}"
                if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                            context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: held, keyCode: by < 0 ? 123 : 124) {
                    if !toBox { NSApp.sendEvent(e) } else if !PictureKeys.handle(e) { w.sendEvent(e) }
                }
                await rest(held ? 0.01 : 0.5)
            }
            func boxes(_ v: NSView) -> [NSTextView] { (v as? NSTextView).map { [$0] } ?? v.subviews.flatMap(boxes) }
            func press(_ p: NSPoint) async { if let e = event(w, .leftMouseDown, p) { _ = PictureKeys.handle(e) }; await rest(0.1) }
            let high = w.contentView!.bounds.height, over = NSPoint(x: w.contentView!.bounds.width - shown / 2, y: high / 2)
            let ref = ArtifactRef(path: files[3].path, title: "4 pictures", widget: .carousel, paths: files.map(\.path), options: ["at": "3"])
            ArtifactWidgets.showInPanel(ref); await rest(1)
            if let box = boxes(w.contentView!).first(where: { $0.isEditable && !$0.isFieldEditor && !$0.isHiddenOrHasHiddenAncestor }) {
                // Parts before this one leave words in it.
                box.insertText("", replacementRange: NSRange(location: 0, length: (box.string as NSString).length)); await rest(0.3)
                let was = box.string
                w.makeFirstResponder(box)
                await press(NSPoint(x: w.contentView!.bounds.width - shown - 200, y: 200))
                var seen: [Int] = []
                for by in [1, 1, -1, -1, -1] { await arrow(by); seen.append(number()) }
                check("picture keys: with the cursor in the empty box they turn the panel's pictures, around both ends", was.isEmpty && seen == [1, 2, 1, 4, 3], "\(seen), in the box: \(was)")
                // The panel of ⇧ twice has its own ← and →, with the pictures beside it.
                let chat = LookDemo.calendar!, set = (chat.config, chat.persistent)
                (chat.config.model, chat.config.effort, chat.persistent) = (ModelCatalog.opus, "high", true); await rest(0.3)
                let word = ShiftKey.spot(in: w)
                word?.show(true); await rest(0.6); let there = ShiftKey.isOpen
                await arrow(-1); let level = chat.config.effort, still = number()
                word?.show(false); await rest(0.6)
                (chat.config, chat.persistent) = set
                check("picture keys: the open panel with the thinking level keeps them", there && level != "high" && still == 3, "open \(there), level \(level), shows \(still)")
                w.makeFirstResponder(box)
                box.insertText("Two words", replacementRange: NSRange(location: 0, length: 0)); await rest(0.3)
                await arrow(-1, toBox: true)
                let kept = number(), caret = box.selectedRange().location
                check("picture keys: in a message begun they move the cursor", kept == 3 && caret == 8, "shows \(kept), cursor at \(caret)")
                await press(over); await arrow(1)
                check("picture keys: after a click on the pictures they turn these again", number() == 4 && box.selectedRange().location == 8, "shows \(number()), cursor at \(box.selectedRange().location)")
                ArtifactWidgets.showFull(ref.asShown()); await rest(0.8); await arrow(-1)
                check("picture keys: over the page they turn the ones there", number(page: true) == 3 && number() == 4, "page \(number(page: true)), panel \(number())")
                m.fullArtifact = nil; await rest(0.5)
                // Opened over a message begun: they are what you look at, so the keys are theirs at once.
                w.makeFirstResponder(box); ArtifactWidgets.showInPanel(ref); await rest(1); await arrow(-1)
                check("picture keys: just opened, they have the keys over a message begun", number() == 3 && box.string == "Two words", "shows \(number()), in the box: \(box.string)")
                // Held down: a key that repeats fast turns one, not five.
                await rest(0.3); let from = number(), began = ProcessInfo.processInfo.systemUptime
                for _ in 0..<5 { await arrow(1, held: true) }
                let took = ProcessInfo.processInfo.systemUptime - began
                await rest(0.6); let went = (number() - from + 4) % 4
                check("picture keys: a key held down doesn't race through them", went >= 1 && Double(went) <= 1 + took / 0.12, "\(went) in \(took) s")
                box.string = ""; box.didChangeText(); await rest(0.2)
            } else { check("picture keys: the chat has a text box", false, "") }
            // A set in a reply has them from the click on it until the next key or click.
            clear(); await rest(0.4)
            FileOnPage.allShown = true
            let mine = ArtifactRef(path: files[0].path, title: "In a reply", widget: .carousel, paths: files.map(\.path)), place = FilePlace(chat: LookDemo.calendar.id, item: "keys", file: mine.id)
            let p = await hold(FileOnPage(ref: mine, place: place), 480)
            func at() -> Int { (CarouselSpots.shown[place] ?? -1) + 1 }
            await arrow(1, in: p); let before = at()
            if let e = event(p, .leftMouseDown, NSPoint(x: 200, y: 100)) { _ = PictureKeys.handle(e) }
            var turned: [Int] = []
            for by in [1, 1, -1, -1, -1] { await arrow(by, in: p); turned.append(at()) }
            check("picture keys: a reply's pictures turn after a click on them, not before", before == 1 && turned == [2, 3, 2, 1, 4], "\(before), then \(turned)")
            FileOnPage.allShown = false; p.close()
            DraftStore.shared.set(LookDemo.calendar.id, text: "", quotes: [], images: [])
        }

        clear(); for f in files { try? FileManager.default.removeItem(at: f) }
        await rest(0.4)
    }

    /// The small pictures of two runs of calls in the chat itself, beside the open panel: a click on either shows its own set, whatever
    /// stood there. The checks above click pictures in a window of their own, where nothing of the panel can be in the way.
    private static func cards(_ w: NSWindow) async {
        let m = AppModel.shared, store = m.sessions, out = LookDemo.root.appendingPathComponent("out"), before = (m.selection, shown)
        let colors: [NSColor] = [.systemRed, .systemGreen, .systemBlue, .systemOrange, .systemPurple]
        let files = colors.indices.map { out.appendingPathComponent("card \($0 + 1).png") }
        let tall = [3300, 1360, 1600, 1600, 1600]
        for (i, f) in files.enumerated() { paint(f, wide: 2400 + i * 80, tall[i], colors[i]) }
        func read(_ i: Int) -> TItem {
            var t = TItem(kind: .tool)
            (t.toolName, t.toolInput, t.status, t.meta["images"]) = ("Read", JSONText.encode(["file_path": files[i].path]), "done", files[i].path)
            return t
        }
        let upper = [read(0), read(1)], lower = [read(2), read(3), read(4)]
        let talk: [TItem] = [TItem(kind: .user, text: "Draw the two towers and the plan."), TItem(kind: .assistant, text: "I drew both, here from two sides.")] + upper
            + [TItem(kind: .assistant, text: "Now the plan, from the true outlines.")] + lower
        let s = store.create(provider: .claude, cwd: LookDemo.harbor.path, accountId: "", title: "Two towers")
        s.items = talk + [TItem(kind: .assistant, text: "Both are there."), TItem(kind: .result)]
        s.engineId = "demo-cards"
        UserDefaults.standard.set(551.0, forKey: "dockWidth")
        m.selection = .session(s.id)
        await rest(1)
        let wide = w.contentView!.bounds.width, high = w.contentView!.bounds.height
        func clear() { (m.fullArtifact, m.dockArtifact, m.dockTabs, m.dockTab, m.showDock) = (nil, nil, [], nil, false) }
        /// Where a run's picture is, from the top left: under its line, which has a marker behind it.
        func card(_ run: [TItem]) -> NSRect {
            let line = ToolStyle.groupSummary(run), i = files.firstIndex { $0.path == run.last?.meta["images"] } ?? 0
            func all(_ v: NSView) -> [CopyMarkerView] { (v as? CopyMarkerView).map { [$0] } ?? v.subviews.flatMap(all) }
            guard let v = all(w.contentView!).first(where: { $0.text == line && !$0.isHiddenOrHasHiddenAncestor }) else { return .zero }
            let r = v.convert(v.bounds, to: nil)
            let k = min(260 / CGFloat(2400 + i * 80), 150 / CGFloat(tall[i]))
            return NSRect(x: r.minX + 12, y: high - r.minY + 7, width: k * CGFloat(2400 + i * 80), height: k * CGFloat(tall[i]))
        }
        func number(_ s: NSView?) -> Int { ((s as? NSScrollView)?.documentView as? NSImageView)?.image?.representations.first.map { ($0.pixelsWide - 2400) / 80 + 1 } ?? 0 }
        func scrolls(_ v: NSView) -> [ZoomableImage.Scroll] { ((v as? ZoomableImage.Scroll).map { [$0] } ?? []) + v.subviews.flatMap(scrolls) }
        var middle: NSPoint { NSPoint(x: wide - shown / 2, y: (Theme.topLine + high - 54) / 2) }
        func top() -> ZoomableImage.Scroll? {
            var v = view(w, middle)
            while let x = v, !(x is ZoomableImage.Scroll) { v = x.superview }
            return v as? ZoomableImage.Scroll
        }
        func color(_ p: NSPoint) -> Int {
            guard let img = Shots.windowImage(w) else { return -1 }
            let k = CGFloat(img.width) / w.frame.width, rep = NSBitmapImageRep(cgImage: img)
            guard let c = rep.colorAt(x: Int(p.x * k), y: Int(p.y * k))?.usingColorSpace(.sRGB) else { return -1 }
            let far = colors.map { n -> CGFloat in let o = n.usingColorSpace(.sRGB)!; return abs(o.redComponent - c.redComponent) + abs(o.greenComponent - c.greenComponent) + abs(o.blueComponent - c.blueComponent) }
            // Each screen draws them a little otherwise, one 0.27 away and another over 0.35. No gray comes nearer to one than 0.64.
            let near = far.sorted()
            return near[0] < 0.55 && near[0] * 1.6 < near[1] ? far.firstIndex(of: near[0])! + 1 : 0
        }
        /// The number of the picture you see in the panel: the view on top there and what is drawn have to agree.
        func sees() -> String {
            let a = number(top()), b = color(middle), rest = scrolls(w.contentView!).filter { !$0.isHiddenOrHasHiddenAncestor }.map { number($0) }
            // Nothing there: whether the panel opened at all, and what the app holds for the last click.
            if a == 0 {
                let e = NSApp.currentEvent, age = e.map { Int(ProcessInfo.processInfo.systemUptime - $0.timestamp) } ?? -1
                return "0 (panel \(m.showDock), \(m.dockArtifact?.paths.count ?? -1) pictures, drawn \(b), last event \(e?.type.rawValue ?? 0), \(age) s ago, hidden \(NSApp.isHidden))"
            }
            return a == b ? "\(a)" : "\(a) but drawn \(b) of \(rest) in \(m.dockArtifact?.paths.count ?? 0)"
        }
        func press(_ p: NSPoint, held: Double = 0.02, count: Int = 1) async {
            guard let d = event(w, .leftMouseDown, p, count) else { return }
            let v = view(w, p)
            v?.mouseDown(with: d)
            await rest(held)
            guard let u = event(w, .leftMouseUp, p, count) else { return }
            v?.mouseUp(with: u)
        }
        func spots(_ r: NSRect) -> [NSPoint] { [NSPoint(x: r.minX + 12, y: r.midY), NSPoint(x: r.midX, y: r.midY), NSPoint(x: r.maxX - 30, y: r.maxY - 14), NSPoint(x: r.maxX - 4, y: r.minY + 20)] }

        clear(); await rest(0.6)
        await press(spots(card(upper))[1]); await rest(1); let one = sees()
        clear(); await rest(0.6)
        await press(spots(card(lower))[1]); await rest(1); let two = sees()
        check("cards: the panel closed, each opens its own", (one, two) == ("2", "5"), "\(one), \(two)")
        // The panel open on the one, a click anywhere on the other.
        var got: [String] = []
        for k in 0..<4 {
            await press(spots(card(upper))[k]); await rest(0.9); got.append(sees())
            await press(spots(card(lower))[k]); await rest(0.9); got.append(sees())
        }
        check("cards: the panel open on the one, a click on the other shows that", got == ["2", "5", "2", "5", "2", "5", "2", "5"], "\(got)")
        // Zoomed in on it before.
        got = []
        for run in [upper, lower, upper, lower] {
            if let t = top() { t.setMagnification(1.3, centeredAt: NSPoint(x: 280, y: 200)) }
            await rest(0.3)
            await press(spots(card(run))[1]); await rest(0.9); got.append(sees() + " x\(top()?.magnification ?? 0)")
        }
        check("cards: also when the picture there is zoomed in", got == ["2 x1.0", "5 x1.0", "2 x1.0", "5 x1.0"], "\(got)")
        // Pulled around while zoomed in, it stays that picture.
        if let t = top() { t.setMagnification(1.3, centeredAt: NSPoint(x: 280, y: 200)) }
        await rest(0.3)
        await drag(w, NSPoint(x: middle.x + 40, y: middle.y), by: -90); await rest(0.6)
        check("cards: a zoomed picture pulled around stays", sees() == "5", sees())
        // Two fast clicks, and one held as long as a hand holds it.
        got = []
        for run in [upper, lower] {
            let p = spots(card(run))[1]
            await press(p); await rest(0.12); await press(p, count: 2); await rest(1); got.append(sees())
            await press(p, held: 0.15); await rest(0.9); got.append(sees())
        }
        check("cards: a double click and a slow one too", got == ["2", "2", "5", "5"], "\(got)")
        // While the agent works on, its thoughts growing in the lower run.
        var thought = TItem(kind: .thinking, text: "The outline"); thought.live = true
        s.items = talk + [thought]
        s.state = .running; s.turnStart = Date().addingTimeInterval(-30)
        await rest(0.8)
        let grow = Task { @MainActor in while !Task.isCancelled { if let i = s.items.indices.last { s.items[i].text += " and on" }; try? await Task.sleep(for: .milliseconds(25)) } }
        got = []
        for k in 0..<4 {
            await press(spots(card(upper))[k], held: 0.1); await rest(0.9); got.append(sees())
            await press(spots(card(lower))[k], held: 0.1); await rest(0.9); got.append(sees())
        }
        check("cards: and while the agent works", got == ["2", "5", "2", "5", "2", "5", "2", "5"], "\(got) \(card(lower))")
        grow.cancel()
        s.state = .idle
        s.items = talk + [TItem(kind: .assistant, text: "Both are there."), TItem(kind: .result)]
        await rest(0.6)
        // The Mac has no time: the app stands still again and again while the picture opens, the panel closed before and open.
        for open in [false, true] {
            got = []
            for k in 0..<6 {
                if !open { clear() }
                await rest(0.5)
                let p = spots(card(k % 2 == 0 ? upper : lower))[1]
                let stall = Task { @MainActor in for _ in 0..<8 { usleep(UInt32(40_000 * (k + 1))); try? await Task.sleep(for: .milliseconds(5 + k * 4)) } }
                await press(p); await stall.value; await rest(0.9); got.append(sees())
            }
            check("cards: the app standing still now and then, the panel \(open ? "open" : "closed") before", got == ["2", "5", "2", "5", "2", "5"], "\(got)")
        }
        // In the panel, on the last of three: a click on the picture leaves it, two zoom in on it, a swipe goes on by one.
        await press(spots(card(lower))[1]); await rest(0.9)
        await press(NSPoint(x: middle.x + 60, y: middle.y)); await rest(0.6); let clicked = sees()
        await press(NSPoint(x: middle.x + 60, y: middle.y)); await rest(0.1); await press(NSPoint(x: middle.x + 60, y: middle.y), count: 2); await rest(0.6)
        check("cards: a click on the picture leaves it there, two zoom in", clicked == "5" && sees() == "5" && (top()?.magnification ?? 0) > 2, "\(clicked) \(sees()) x\(top()?.magnification ?? 0)")
        await press(spots(card(lower))[1]); await rest(0.9)
        func swipe(_ dx: Int32) async {
            let first = top()
            for (phase, glide, x) in [(1, 0, 0), (2, 0, dx), (2, 0, dx), (2, 0, dx), (4, 0, 0), (0, 1, dx), (0, 2, dx), (0, 2, dx), (0, 3, 0)] as [(Int64, Int64, Int32)] {
                guard let c = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: x, wheel3: 0) else { return }
                c.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
                c.setIntegerValueField(.scrollWheelEventMomentumPhase, value: glide)
                if let e = NSEvent(cgEvent: c) { (glide == 0 ? first : top())?.scrollWheel(with: e) }
                await rest(0.03)
            }
            await rest(0.6)
        }
        await swipe(-30); let next = sees()
        await swipe(30); let back = sees()
        check("cards: a swipe goes one on, and one back", (next, back) == ("3", "5"), "\(next), \(back)")
        // Gone on to another in the panel: a click on the same small picture shows that one again.
        await swipe(-30); let on = sees()
        await press(spots(card(lower))[1]); await rest(0.9); let same = sees()
        check("cards: gone on to another, a click on the same one shows it again", (on, same) == ("3", "5"), "\(on), \(same)")
        // The panel made narrower, at once and pulled: the picture fits it again, as drawn.
        func fits(_ width: Double) async -> [Int] {
            UserDefaults.standard.set(width, forKey: "dockWidth"); await rest(0.9)
            let tall = width * 1600 / CGFloat(2400 + 4 * 80), mid = middle
            return [-1.0, 1.0].flatMap { d in [tall / 2 - 14, tall / 2 + 14].map { color(NSPoint(x: mid.x, y: mid.y + d * $0)) } }
        }
        let jump = await fits(320)
        _ = await fits(718)
        for k in 1...24 { UserDefaults.standard.set(718.0 - 7 * Double(k), forKey: "dockWidth"); await rest(0.016) }
        let pulled = await fits(550)
        check("cards: the panel narrower, the picture fits it", jump == [5, 0, 5, 0] && pulled == [5, 0, 5, 0], "\(jump) \(pulled)")
        UserDefaults.standard.set(551.0, forKey: "dockWidth")
        clear(); m.selection = before.0; UserDefaults.standard.set(before.1, forKey: "dockWidth")
        store.delete(s)
        for f in files { try? FileManager.default.removeItem(at: f) }
        await rest(0.5)
    }

    /// A picture of one color.
    private static func paint(_ f: URL, wide: Int, _ high: Int = 1600, _ c: NSColor) {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: wide, pixelsHigh: high, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        c.setFill(); NSRect(x: 0, y: 0, width: wide, height: high).fill()
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: f)
    }

    /// A click on the empty room beside a picture puts it away: its tab goes, and the panel with the last tab. One on the picture doesn't.
    /// The card of a chat that is done: at the top right, and a click anywhere on it opens the chat.
    private static func toasts(_ w: NSWindow) async {
        let m = AppModel.shared, cards = DoneToasts.shared, was = m.selection, stay = DoneToasts.stay, store = m.sessions
        guard let a = store.sessions.first(where: { $0.title == "Email templates" }), let b = store.sessions.first(where: { $0.title == "Invoice export" }) else { return check("toast: the demo's chats are there", false) }
        let width = w.contentView!.bounds.width, first = NSPoint(x: width - 14 - DoneToastCard.width / 2, y: Theme.topLine + 8 + 24), open = m.dockTabs
        DoneToasts.stay = 60
        cards.clear(); await rest(0.4)
        cards.done(a); await rest(0.5)
        check("toast: it stands in the window", cards.items.map(\.title) == ["Email templates"], "\(cards.items.map(\.title))")
        await click(w, first)
        check("toast: a click on it opens its chat", m.selection == .session(a.id) && cards.items.isEmpty, "\(String(describing: m.selection))")
        await rest(0.5); check("toast: and it is gone from the window", drawn(w) == 0, "\(drawn(w))")
        // Opened another way while its card stands there, alone and with a second one, and with the panel on its way in or out.
        for (name, two, panel) in [("from the list", false, false), ("from the list, with another card there", true, false), ("while the panel opens", false, true), ("while the panel closes", true, true)] {
            m.selection = was; await rest(0.4)
            cards.done(b); if two { cards.say("Report saved", "On this Mac", symbol: "tray") }
            await rest(0.6)
            let stood = drawn(w)
            if panel { withAnimation(.snappy(duration: 0.2)) { m.showDock.toggle() } }
            m.selection = .session(b.id); await rest(0.9)
            check("toast: its chat opened \(name), the card is gone from the window", stood == (two ? 2 : 1) && drawn(w) == (two ? 1 : 0), "\(stood), then \(drawn(w))")
            cards.clear(); await rest(0.6)
            check("toast: \(name): with the last one gone nothing is left", drawn(w) == 0, "\(drawn(w))")
        }
        m.showDock = false; m.selection = .session(a.id); await rest(0.4)
        cards.done(a); check("toast: none for the chat that is open", cards.items.isEmpty)
        DoneToasts.stay = 0.6
        // The Mac's own pointer can be over this spot (the window is under the desktop's icons, and still hears of it): then the card
        // rightly stays, until it is told that the pointer left.
        var pointer = false
        func letGo() { if cards.held { pointer = true; cards.hold(false) } }
        func gone() async -> Bool { for _ in 0..<40 where !cards.items.isEmpty { letGo(); await rest(0.1) }; return cards.items.isEmpty }
        let began = Date()
        cards.done(b); await rest(0.3); check("toast: it stays for its time", cards.items.count == 1)
        let went = await gone(), took = Date().timeIntervalSince(began)
        check("toast: and goes by itself, not before its time", went && took >= 0.6, String(format: "%.1f s, pointer there: %@", took, pointer ? "yes" : "no"))
        await rest(0.6); check("toast: with its time over it is gone from the window", drawn(w) == 0, "\(drawn(w))")
        if pointer { print("NOTE  toast: the real pointer was over the card") }
        cards.done(b); cards.hold(true); await rest(1.2); check("toast: not while the pointer is on it", cards.items.count == 1)
        cards.hold(false); let left = await gone(); check("toast: a moment after it left", left)
        // The dot of the demo's working chat, as the window draws it: down and up again within one round.
        func find(_ v: NSView) -> LayerAnimView? { if let l = v as? LayerAnimView, case .dot = l.kind { return l }; return v.subviews.lazy.compactMap(find).first }
        if let dot = w.contentView.flatMap(find)?.layer?.sublayers?.first, !LayerAnimView.still {
            var seen: [Float] = []
            for _ in 0..<30 { if let o = dot.presentation()?.opacity { seen.append(o) }; await rest(0.1) }
            let steps = zip(seen, seen.dropFirst()).map { abs($0 - $1) }.max() ?? 1
            check("dots: the working one fades and comes back, softly", (seen.min() ?? 1) < 0.45 && (seen.max() ?? 0) > 0.85 && steps < 0.4, "\(seen.map { String(format: "%.2f", $0) }.joined(separator: " "))")
        } else { check("dots: the working chat's dot is in the window", LayerAnimView.still) }
        // View › Sort Chats By.
        func item(_ m: NSMenu?, _ title: String) -> (NSMenu, Int)? {
            guard let m else { return nil }
            m.delegate?.menuNeedsUpdate?(m); m.update()
            for (i, x) in m.items.enumerated() { if x.title == title { return (m, i) }; if let y = item(x.submenu, title) { return y } }
            return nil
        }
        let sort = UserDefaults.standard.string(forKey: SidebarSort.key)
        for s in [SidebarSort.unread, .activity] {
            if let (menu, i) = item(NSApp.mainMenu, s.title) { menu.performActionForItem(at: i); await rest(0.4); check("sort: View › Sort Chats By › \(s.title) sorts by it", SidebarSort.current == s, "\(SidebarSort.current)") }
            else { check("sort: \(s.title) is in the View menu", false, NSApp.mainMenu?.items.map(\.title).joined(separator: ", ") ?? "no menu") }
        }
        UserDefaults.standard.set(sort, forKey: SidebarSort.key)
        (DoneToasts.stay, m.selection, m.dockTabs) = (stay, was, open)
        await rest(0.5)
    }

    /// A film and a picture in the chat, as wide as its text: the chat follows when the panel opens or the window gets narrower.
    private static func narrower(_ w: NSWindow) async {
        let m = AppModel.shared, was = w.contentView!.bounds.size, tabs = m.dockTabs, tab = m.dockTab
        (m.dockTabs, m.dockTab, m.showDock) = ([], nil, false)
        m.selection = .session(LookFiles.chat("media").id)
        await rest(1.2)
        func ends() -> CGFloat { ScrollFollow.current?.transcriptScrollView().map { $0.convert($0.bounds, to: nil).maxX } ?? 0 }
        func holds() -> CGFloat { ScrollFollow.current?.transcriptScrollView()?.documentView?.frame.width ?? 0 }
        let wide = holds()
        check("narrower: the chat has the page's whole width", abs(ends() - was.width) < 2 && wide > 700, "\(ends()) of \(was.width), \(wide)")
        m.openDock(.tasks); await rest(0.9)
        let panel = was.width - MainPanels.panel(shown, in: was.width - RailView.shownWidth - bar)
        check("narrower: with a film in it, it ends where the side panel begins", abs(ends() - panel) < 3 && holds() <= wide - 250, "\(ends()) of \(panel), \(holds())")
        w.setContentSize(NSSize(width: 1000, height: was.height)); await rest(0.9)
        let less = 1000 - MainPanels.panel(shown, in: 1000 - RailView.shownWidth - bar)
        check("narrower: and in a narrower window too", abs(ends() - less) < 3, "\(ends()) of \(less), \(holds())")
        w.setContentSize(was)
        (m.dockTabs, m.dockTab, m.showDock) = (tabs, tab, false)
        m.selection = .session(LookDemo.calendar.id)
        await rest(0.9)
    }

    private static func beside(_ w: NSWindow) async {
        let m = AppModel.shared, out = LookDemo.root.appendingPathComponent("out"), pic = out.appendingPathComponent("calendar.png").path
        func find<V: NSView>(_ v: NSView, _ t: V.Type) -> V? { (v as? V) ?? v.subviews.lazy.compactMap { find($0, t) }.first }
        func scroll() -> ZoomableImage.Scroll? { w.contentView.flatMap { find($0, ZoomableImage.Scroll.self) } }
        /// From the top left, as the clicks are.
        func place(_ r: NSRect, in v: NSView) -> NSRect { let r = v.convert(r, to: nil); return NSRect(x: r.minX, y: w.contentView!.bounds.height - r.maxY, width: r.width, height: r.height) }
        func picture() -> NSRect {
            guard let v = scroll()?.documentView as? NSImageView, let i = v.image else { return .zero }
            return place(ZoomableImage.Scroll.picture(i.size, in: v.bounds), in: v)
        }
        func middle(_ r: NSRect) -> NSPoint { NSPoint(x: r.midX, y: r.midY) }
        func open(_ path: String, with tabs: [DockTab] = []) async { m.dockTabs = tabs; ArtifactWidgets.showInPanel(ArtifactRef(path: path)); await rest(0.9) }
        func there() -> Bool { m.showDock && m.dockTab == .artifact }
        func now() -> String { "\(m.dockTabs.map(\.key)) \(m.dockTab?.key ?? "-") \(m.showDock)" }
        (m.fullArtifact, m.dockArtifact, m.dockTabs, m.dockTab, m.showDock) = (nil, nil, [], nil, false)

        await open(pic, with: [.files])
        var r = picture()
        check("beside a picture: there is room around it", r.width > 200 && r.height > 60 && r.minY > Theme.topLine + 60, "\(r)")
        await click(w, middle(r)); check("beside a picture: a click on the picture itself leaves it", there(), now())
        if let v = view(w, middle(r)), let d = event(w, .leftMouseDown, middle(r), 2), let u = event(w, .leftMouseUp, middle(r), 2) { v.mouseDown(with: d); v.mouseUp(with: u) }
        await rest(0.3)
        check("beside a picture: a double-click on it still zooms", there() && (scroll()?.magnification ?? 0) > 2, "\(scroll()?.magnification ?? 0)")
        scroll()?.magnification = 1; await rest(0.2)
        let under = NSPoint(x: r.midX, y: r.maxY + 40)
        if let v = view(w, under), let d = event(w, .leftMouseDown, under, 2), let u = event(w, .leftMouseUp, under, 2) { v.mouseDown(with: d); v.mouseUp(with: u) }
        await rest(0.3); check("beside a picture: the second click of the double-click that opened it leaves it", there(), now())
        await drag(w, under, by: 50); check("beside a picture: a pull leaves it", there(), now())
        await click(w, NSPoint(x: w.contentView!.bounds.width - max(4, PanelInset.edge - 8) - 27, y: Theme.topLine + 2)); check("beside a picture: a click that just misses its buttons leaves it", there(), now())
        await click(w, under); check("beside a picture: a click there closes its tab, and the next one shows", m.dockTabs == [.files] && m.dockTab == .files && m.showDock, now())

        await open(pic); r = picture()
        await click(w, NSPoint(x: r.midX, y: r.minY - 40)); check("beside a picture: the only tab closed closes the panel", m.dockTabs.isEmpty && m.dockTab == nil && !m.showDock, now())
        await open(pic); r = picture()
        await click(w, NSPoint(x: r.minX - 6, y: r.midY)); check("beside a picture: also at the panel's very edge", m.dockTabs.isEmpty && !m.showDock, now())

        m.fullArtifact = ArtifactRef(path: pic); await rest(0.9); r = picture()
        await click(w, middle(r)); check("beside a picture over the page: a click on it leaves it", m.fullArtifact != nil && r.width > 300, "\(r)")
        let room = scroll().map { place($0.bounds, in: $0) } ?? .zero
        await click(w, r.minX - room.minX > 20 ? NSPoint(x: r.minX - 10, y: r.midY) : NSPoint(x: r.midX, y: r.minY - 10))
        check("beside a picture over the page: a click there closes it", m.fullArtifact == nil && !m.showDock, "\(r) in \(room)")

        // An SVG is drawn by a web view: with its size said, and with only its shape.
        for (name, size) in [("with a size", "width='300' height='100' viewBox='0 0 300 100'"), ("with a shape", "viewBox='0 0 300 100'")] {
            // A file for each: with one name for both, a busy Mac kept the page of the first, which then had two counters and counted each
            // click twice (26 Dec 2026).
            let file = out.appendingPathComponent("beside \(name).svg"), svg = "<svg xmlns='http://www.w3.org/2000/svg' \(size)><rect width='300' height='100' fill='teal'/></svg>"
            try? svg.write(to: file, atomically: true, encoding: .utf8)
            m.dockArtifact = nil
            await open(file.path)
            guard let v = w.contentView.flatMap({ find($0, WKWebView.self) }) else { check("beside an SVG \(name): it is there", false); continue }
            // The web view's own process takes seconds to start on a busy Mac: first the page counts its clicks, then come the clicks.
            func js(_ s: String) async -> Int { ((try? await v.evaluateJavaScript(s)) as? Int) ?? -1 }
            func wait(_ ok: () async -> Bool) async -> Double { let t = Date(); while -t.timeIntervalSinceNow < 8 { if await ok() { break }; await rest(0.05) }; return -t.timeIntervalSinceNow }
            let ready = await wait { await js("document.images[0] && document.images[0].naturalWidth && document.images[0].src.endsWith('\(Data(svg.utf8).base64EncodedString())') ? 1 : 0") == 1 }
            _ = await js("if (window.seen === undefined) addEventListener('click', function () { seen++ }); window.seen = 0; 1")
            let r = place(v.bounds, in: v)
            await click(w, middle(r)); let on = await wait { await js("seen") == 1 }; await rest(0.2); let still = there(), clicks = await js("seen")
            await click(w, NSPoint(x: r.midX, y: r.midY + 100)); let gone = await wait { !m.showDock }
            check("beside an SVG \(name): a click on it leaves it, one beside it closes it and the panel", on < 8 && still && m.dockTabs.isEmpty && !m.showDock, "\(still) \(now()) \(r)")
            print(String(format: "      beside an SVG: there after %.2f s, the click on it after %.2f s, closed after %.2f s", ready, on, gone), "clicks \(clicks)")
            try? FileManager.default.removeItem(at: file)
        }

        // Written again while it stands there: the new one shows by itself.
        let again = out.appendingPathComponent("beside again.svg")
        func drawing(_ color: String) -> String { "<svg xmlns='http://www.w3.org/2000/svg' width='300' height='100'><rect width='300' height='100' fill='\(color)'/></svg>" }
        try? drawing("teal").write(to: again, atomically: true, encoding: .utf8)
        await open(again.path)
        try? drawing("tomato").write(to: again, atomically: true, encoding: .utf8)
        let new = Data(drawing("tomato").utf8).base64EncodedString(), began = Date()
        var came = false
        while !came, -began.timeIntervalSinceNow < 15 {
            await rest(0.3)
            guard let v = w.contentView.flatMap({ find($0, WKWebView.self) }) else { continue }
            came = ((try? await v.evaluateJavaScript("document.images[0] && document.images[0].src.endsWith('\(new)') ? 1 : 0")) as? Int) == 1
        }
        check("beside a drawing: written again it shows the new one by itself", came && there(), now())
        try? FileManager.default.removeItem(at: again)

        // A page you are typing in isn't taken from under your hands.
        let form = out.appendingPathComponent("beside form.html")
        try? "<title>one</title><input autofocus>".write(to: form, atomically: true, encoding: .utf8)
        await open(form.path)
        func title() async -> String { ((try? await w.contentView.flatMap({ find($0, WKWebView.self) })?.evaluateJavaScript("document.title")) as? String) ?? "" }
        for _ in 0..<40 where await title() != "one" { await rest(0.2) }
        if let v = w.contentView.flatMap({ find($0, WKWebView.self) }) { await click(w, middle(place(v.bounds, in: v))) }
        try? "<title>two</title><input autofocus>".write(to: form, atomically: true, encoding: .utf8)
        await rest(5); let held = await title()
        for _ in 0..<60 where await title() != "two" { await rest(0.3) }
        let then = await title()
        check("beside a page: one you just clicked in waits, then shows the new version", held == "one" && then == "two", "\(held) \(then)")
        try? FileManager.default.removeItem(at: form)
        (m.fullArtifact, m.dockArtifact, m.dockTabs, m.dockTab, m.showDock) = (nil, nil, [], nil, false)
        await rest(0.4)
    }

    /// "Start again" on a page whose server has stopped: the request goes to the chat the page is in, once, whichever chat is open.
    private static func startAgain() async {
        let m = AppModel.shared, store = m.sessions, home = NSTemporaryDirectory() + "cc-start-again"
        let a = Account(id: "antigravity:" + home, provider: .antigravity, home: home, host: nil, name: "s", email: "s@test.example")
        let saved = m.accounts.setForTests([a]), c = store.create(provider: .antigravity, cwd: "/tmp", accountId: a.id, title: "Face"), e = GoalTests.Paper()
        c.engine = e; c.engineId = "x"
        defer { store.delete(c); m.accounts.restoreForTests(saved) }
        guard let port = (47_000...47_900).shuffled().first(where: { !PageShots.answers($0) }), let url = URL(string: "http://localhost:\(port)/face") else { return }
        let ref = ArtifactRef(path: "", title: "Face", widget: .desktop, options: ["url": url.absoluteString, "page": "1"])
        let page = LivePage(FilePlace(chat: c.id, item: "again", file: ref.id), ref, url, .remote)
        let p = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 340), styleMask: .borderless, backing: .buffered, defer: false)
        p.isReleasedWhenClosed = false
        p.contentView = NSHostingView(rootView: AddressPage(page: page, width: 560, seat: .window).environmentObject(m).frame(width: 560, height: 340))
        p.orderBack(nil)
        for _ in 0..<100 { if page.trouble == .stopped { break }; await rest(0.1) }
        await rest(0.3)
        // The card is 87 high in the middle: a line of 16, one of 15, the button of 26 under them.
        await click(p, NSPoint(x: 280, y: 200)); await rest(0.6)
        check("again: the button asks the page's own chat, with the address", page.trouble == .stopped && e.sent.count == 1 && e.sent.first?.contains(url.absoluteString) == true && page.askedAt != nil && m.selection != .session(c.id), "\(String(describing: page.trouble)) \(e.sent)")
        await click(p, NSPoint(x: 280, y: 200)); await rest(0.4)
        check("again: and only once", e.sent.count == 1, "\(e.sent.count)")
        p.close()
    }

    /// Who did a deploy stands in its row: a click there opens that chat, and only that; one beside it opens the deploy's address.
    private static func deploys() async {
        let m = AppModel.shared, store = m.sessions, was = m.selection, there = NSTemporaryDirectory() + "deploy-click", instead = Browsers.instead
        let here = store.create(provider: .claude, cwd: "/tmp", accountId: "", title: "Asks for it"), other = store.create(provider: .codex, cwd: there, accountId: "", title: "Ships it")
        for s in [here, other] { s.items = [TItem(kind: .user, text: "Ship it"), TItem(kind: .assistant, text: "Out.")] }
        var web: [String] = []
        Browsers.instead = { web.append($0.url.absoluteString) }
        let pr = "https://github.com/o/r/pull/12", site = "https://harbor.example/site"
        PRStore.shared.show(PRInfo(number: 12, state: "MERGED", isDraft: false, url: pr, title: "x"), for: there)
        defer {
            Browsers.instead = instead
            PRStore.shared.show(nil, for: there)
            m.selection = was
            store.delete(here); store.delete(other)
        }
        let said = "<artifact kind=\"deploy\" title=\"Site\" url=\"\(site)\" state=\"live\" time=\"40s\" cost=\"$0.02\" by=\"\(other.id.uuidString)\"/>\n<artifact kind=\"deploy\" title=\"Faster check\" url=\"\(pr)\" state=\"merged\"/>"
        // As the chat draws it: two tags under one another are one widget.
        let ref = Artifacts.pieces(said).lazy.compactMap { p -> ArtifactRef? in if case .file(_, let r) = p { return r }; return nil }.first
        guard let ref, DeployRow.rows(ref).count == 2 else { check("deploys: a click on who did it opens that chat, and not the address", false, "not two rows in one widget"); return }
        func long(_ t: String, _ f: NSFont) -> CGFloat { (t as NSString).size(withAttributes: [.font: f]).width }
        let body = NSFont.systemFont(ofSize: 13), after = 12 + 14 + 10 + long("Site", body) + 9
        let behindNumber = 12 + 14 + 10 + long("Faster check", body) + 7 + long("#12", NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)) + 9
        /// A click in the widget at this width: the chat that is open then, and the addresses that went to a browser.
        func at(_ width: CGFloat, _ x: CGFloat, _ y: CGFloat) async -> (chat: SidebarItem?, web: [String]) {
            m.selection = .session(here.id); web = []
            let p = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 70), styleMask: .borderless, backing: .buffered, defer: false)
            p.isReleasedWhenClosed = false
            p.contentView = NSHostingView(rootView: DeployWidget(ref: ref).environment(\.widgetPlace, FilePlace(chat: here.id, item: "said", file: ref.id)).environment(\.readingWidth, width)
                .environmentObject(m).frame(width: width, height: 70, alignment: .topLeading))
            p.orderBack(nil)
            await rest(0.5)
            await click(p, NSPoint(x: x, y: y)); await rest(0.4)
            p.close()
            return (m.selection, web)
        }
        let named = await at(700, after + 40, 17), branch = await at(700, behindNumber + 40, 52), sign = await at(500, after + 10, 17), title = await at(700, 12 + 14 + 10 + 8, 17)
        check("deploys: a click on who did it opens that chat, and not the address", named.chat == .session(other.id) && named.web.isEmpty, "\(String(describing: named))")
        check("deploys: so it does for a pull request whose chat was found by its branch", branch.chat == .session(other.id) && branch.web.isEmpty, "\(String(describing: branch))")
        check("deploys: and on the agent's sign alone, in a narrow chat", sign.chat == .session(other.id) && sign.web.isEmpty, "\(String(describing: sign))")
        check("deploys: a click beside it opens the address, and the chat stays", title.chat == .session(here.id) && title.web == [site], "\(String(describing: title))")
    }

    /// A picture an agent took of its page opens the page itself, to try out; one that may be of another page stays a picture with
    /// the page a click away; and the page has its line before there is any picture.
    private static func pages(_ w: NSWindow) async {
        let m = AppModel.shared, out = URL(fileURLWithPath: PageShots.place(LookDemo.root.path, "/")).appendingPathComponent("out"), file = out.appendingPathComponent("try.html"), pic = out.appendingPathComponent("calendar.png").path, chat = LookDemo.calendar!
        try? "<!doctype html><title>Try it</title><body style='margin:0'><button style='width:100%;height:300px' onclick=\"document.title='pressed'\">Press</button>".write(to: file, atomically: true, encoding: .utf8)
        func web(_ v: NSView) -> WKWebView? { (v as? WKWebView) ?? v.subviews.lazy.compactMap(web).first }
        func title(_ v: WKWebView?) async -> String { ((try? await v?.evaluateJavaScript("document.title")) as? String) ?? "none" }
        func call(_ name: String, _ input: [String: String]) -> TItem { var i = TItem(kind: .tool); (i.toolName, i.toolInput, i.status) = (name, JSONText.encode(input), "done"); return i }
        func read(_ path: String, _ kept: String) -> TItem { var i = call("Read", ["file_path": path]); i.meta["images"] = kept; return i }
        func clear() { (m.showDock, m.dockArtifact, m.fullArtifact) = (false, nil, nil); m.dockTabs.removeAll { $0 == .artifact } }
        /// These calls as a chat shows them, in a window of their own, with where the page's line is.
        func show(_ calls: [TItem]) async -> (NSWindow, CGFloat) {
            let pages = PageBook().runs([.tools(calls)], in: calls, "/tmp").values.first
            let host = NSHostingView(rootView: VStack(alignment: .leading, spacing: 0) { RunPages(calls: calls, pages: pages, session: chat) }.environmentObject(m).environment(\.readingWidth, 600).padding(10).frame(width: 620, alignment: .leading).fixedSize())
            let p = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
            p.isReleasedWhenClosed = false
            p.contentView = host
            p.orderBack(nil)
            await rest(0.5)
            p.setContentSize(host.fittingSize)
            await rest(0.2)
            return (p, host.fittingSize.height - 10 - 12)
        }
        let shot = call("Bash", ["command": "bin/pageshot \(file.path) /tmp/try.png 620"]), early = call("Bash", ["command": "node look.mjs \(file.path) phone"])

        clear()
        var (p, line) = await show([shot, read("/tmp/try.png", pic)])
        check("pages: under the picture stands the page's line", line > 60, "\(line)")
        await click(p, NSPoint(x: 60, y: 30)); await rest(0.9)
        check("pages: a click on the picture of a page opens the page, not the picture", m.showDock && m.dockTab == .artifact && m.dockArtifact?.path == file.path, "\(String(describing: m.dockArtifact))")
        let live = w.contentView.flatMap(web), before = await title(live)
        if let live { let r = live.convert(live.bounds, to: nil); await click(w, NSPoint(x: r.midX, y: w.contentView!.bounds.height - r.maxY + 150)) }
        let after = await title(live)
        check("pages: it is live: its button works in the panel", before == "Try it" && after == "pressed", "\(before), then \(after)")
        // Changed by the agent and opened again: as it is now.
        try? "<!doctype html><title>Second try</title><button>Press</button>".write(to: file, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: file.path)
        await click(p, NSPoint(x: 60, y: line)); await rest(0.9)
        let anew = await title(w.contentView.flatMap(web))
        check("pages: its line opens it too, as it is after a change", m.dockArtifact?.path == file.path && anew == "Second try", anew)
        p.close(); clear(); await rest(0.4)

        // The page was open before, but another command made the picture.
        (p, line) = await show([early, call("Bash", ["command": "python3 sheet.py /tmp/try.png"]), read("/tmp/try.png", pic)])
        await click(p, NSPoint(x: 60, y: 30)); await rest(0.7)
        check("pages: a picture that may be of something else stays a picture", m.dockArtifact?.path == pic && m.dockArtifact?.name == "try.png", "\(String(describing: m.dockArtifact))")
        let word = ("Live page" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width + 14
        for v in [w.contentView!] { v.layoutSubtreeIfNeeded() }
        await click(w, NSPoint(x: w.contentView!.bounds.width - max(4, PanelInset.edge - 8) - 2 * 26 - 4 - word / 2, y: Theme.topLine + 16)); await rest(0.7)
        check("pages: with the page one click beside it", m.dockArtifact?.path == file.path && m.dockArtifact?.options["picture"] == pic, "\(String(describing: m.dockArtifact))")
        p.close(); clear(); await rest(0.3)

        (p, line) = await show([early])
        await click(p, NSPoint(x: 60, y: line)); await rest(0.4)
        check("pages: there before the agent has looked at any picture", line < 30 && m.dockArtifact?.path == file.path, "\(line) \(String(describing: m.dockArtifact))")
        let least = p.contentView!.fittingSize.height
        let word2 = NSPoint(x: 10 + 5 + 7 + 11 + 6 + ("Second try" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12.5)]).width + 7 + 20, y: line)
        await click(p, word2); await rest(0.4)
        let still = p.contentView!.fittingSize.height
        p.close(); clear()
        FileOnPage.allShown = true          // as with the pointer on the line
        (p, line) = await show([early])
        await click(p, word2); await rest(1)
        let grown = p.contentView!.fittingSize.height
        let inside = await title(p.contentView.flatMap(web))
        FileOnPage.allShown = false
        check("pages: Here, under the pointer only, shows the page live in the chat", still == least && grown > least + 20 && inside == "Second try" && m.dockArtifact == nil, "\(still) \(least) \(grown) \(inside)")
        p.close(); clear()

        // Looked at and never given: the app puts it there, live, with its two signs and the rest.
        do {
            var look = early; look.at = Date().addingTimeInterval(-60)
            let pages = PageBook().runs([.tools([look])], in: [look], LookDemo.root.path).values.first
            FileOnPage.allShown = true
            let host = NSHostingView(rootView: VStack(alignment: .leading, spacing: 0) { RunPages(calls: [look], pages: pages, session: chat) }.environmentObject(m).environment(\.readingWidth, 600).padding(10).frame(width: 620, alignment: .leading).fixedSize())
            let g = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
            g.isReleasedWhenClosed = false
            g.contentView = host
            g.orderBack(nil)
            for _ in 0..<60 { await rest(0.1); g.setContentSize(host.fittingSize); if let v = web(host), v.alphaValue == 1, await title(v) == "Second try" { break } }
            await rest(0.6); g.setContentSize(host.fittingSize); await rest(0.2)
            let there = await title(web(host)), foot = host.fittingSize.height - 25
            check("given: the page nobody gave is in the chat, live", pages?.given?.file == PageShots.place(file.path, "/") && there == "Second try", "\(String(describing: pages?.given)) \(there)")
            await click(g, NSPoint(x: 575, y: foot)); await rest(0.5)
            check("signs: the arrow to the corner opens it beside the chat", m.showDock && m.dockArtifact?.path == pages?.given?.file && m.fullArtifact == nil, "\(String(describing: m.dockArtifact)) at \(foot)")
            clear(); await rest(0.3)
            await click(g, NSPoint(x: 547, y: foot)); await rest(0.5)
            check("signs: the other shows it over the whole window", m.fullArtifact?.path == pages?.given?.file, "\(String(describing: m.fullArtifact))")
            FileOnPage.allShown = false
            g.close(); clear(); await rest(0.3)
        }

        (p, line) = await show([shot, read("/tmp/1.png", pic), read("/tmp/2.png", pic), read("/tmp/3.png", pic)])
        await click(p, NSPoint(x: 60, y: 30)); await rest(0.4)
        check("pages: a click on \"3 pictures\" opens the three, at the newest", m.dockArtifact?.widget == .carousel && m.dockArtifact?.paths.count == 3 && m.dockArtifact?.options["at"] == "2" && m.dockArtifact?.options["titles"] == "1.png|2.png|3.png", "\(String(describing: m.dockArtifact))")
        p.close(); clear()

        // One on the picture opens its page; the number in its corner says four, and opens them all.
        (p, line) = await show([read("/tmp/1.png", pic), shot, read("/tmp/try.png", pic)])
        await click(p, NSPoint(x: 10 + 12 + 150 * 1360 / 820 - 6 - 24, y: 10 + 150 - 6 - 8)); await rest(0.4)
        check("pages: the number on a page's picture opens the pictures", m.dockArtifact?.widget == .carousel && m.dockArtifact?.paths.count == 2, "\(String(describing: m.dockArtifact))")
        await click(p, NSPoint(x: 60, y: 30)); await rest(0.4)
        check("pages: and the picture itself its page", m.dockArtifact?.path == file.path, "\(String(describing: m.dockArtifact))")
        p.close(); clear()
        try? FileManager.default.removeItem(at: file)
    }

    /// Questions from outside, as files in this run's own data folder: a click in the list goes to one on the page, and a
    /// double click on Yes answers only that one.
    private static func questions(_ w: NSWindow) async {
        let m = AppModel.shared, q = OutsideQuestions.shared, index = NeedsYouIndex.shared, fm = FileManager.default
        let before = (m.selection, m.railPage)
        q.start()       // the launch does it once the limits are read
        OutsideQuestionTests.put(12, in: q.folder)
        for _ in 0..<60 where index.outside.count < 12 { await rest(0.05) }
        m.railPage = .needsYou
        await rest(1)
        /// How far down the page is.
        func down() -> CGFloat {
            func all(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(all) }
            return w.contentView.map(all)?.max { $0.frame.width < $1.frame.width }?.contentView.bounds.minY ?? -1
        }
        func row(_ n: Int) async { await click(w, NSPoint(x: RailView.width + 90, y: 90 + 28 * CGFloat(n))); await rest(0.6) }
        await row(9)
        let far = down()
        check("questions: a click in the list opens the page at that question", m.selection == .needsYou && far > 100, "\(far)")
        await row(0)
        check("questions: and goes to another while the page is open", down() < far - 100, "\(down()) \(far)")

        let yes = NSPoint(x: RailView.width + bar + 47, y: 174)
        func answers() -> Int { (try? fm.contentsOfDirectory(atPath: q.answers.path))?.count ?? 0 }
        try? Data().write(to: q.answers)
        await click(w, yes)
        check("questions: Yes that can't be saved leaves the row", index.outside.count == 12, "\(index.outside.count)")
        try? fm.removeItem(at: q.answers)
        for n in [1, 2] {
            if let v = view(w, yes), let d = event(w, .leftMouseDown, yes, n), let u = event(w, .leftMouseUp, yes, n) { v.mouseDown(with: d); v.mouseUp(with: u) }
            await rest(0.09)
        }
        await rest(0.5)
        check("questions: a double click on Yes answers one and not the next as well", answers() == 1 && index.outside.count == 11, "\(answers()) \(index.outside.count)")
        await rest(0.4)
        await click(w, yes)
        check("questions: a click after a moment answers the next", answers() == 2 && index.outside.count == 10, "\(answers()) \(index.outside.count)")
        for f in (try? fm.contentsOfDirectory(at: q.folder, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: f) }
        for _ in 0..<60 where !index.outside.isEmpty { await rest(0.05) }
        (m.selection, m.railPage) = before
        await rest(0.5)
    }

    private static var shown: Double { UserDefaults.standard.double(forKey: "dockWidth") }
    private static var bar: CGFloat { CGFloat(UserDefaults.standard.object(forKey: "sidebarWidth") as? Double ?? RailView.panelWidth) }
    /// The side panel's tabs: opened anywhere on their part of the line, pulled to other places, closed.
    private static func tabs(_ w: NSWindow, _ word: (String, [String]) -> NSPoint, _ tab: ([String]) -> CGFloat, _ line: CGFloat) async {
        let m = AppModel.shared, before = (m.dockTabs, m.dockTab)
        func keys() -> String { m.dockTabs.map(\.key).joined(separator: " ") + ", open: " + (m.dockTab?.key ?? "none") }
        let names = ["Tasks", "Files", "Skills", "Activity"], wide = names.map { TabRow.name($0) + TabRow.around }
        m.dockTabs = [.tasks, .files, .skills, .activity]
        await rest(0.4)
        // Events posted here never pass the window server, so what it moves the window by is read.
        let beside = NSPoint(x: tab(names) + TabRow.plus + 14, y: 10)
        func own() -> [Bool?] { names.indices.map { movesWindow(w, NSPoint(x: word(names[$0], Array(names[..<$0])).x, y: 10)) } + [movesWindow(w, NSPoint(x: tab(names) - TabRow.field / 2, y: 10))] }
        check("tabs: a pull on one is the tab's, and beside them it moves the window", movesWindow(w, beside) == nil || movesWindow(w, beside) == true && own().allSatisfy { $0 == false },
              movesWindow(w, beside) == nil ? "this macOS doesn't tell" : "\(own().map { $0.map { $0 ? "window" : "tab" } ?? "?" })")
        await press(w, NSPoint(x: tab(["Tasks"]) + 2, y: 41)); check("tabs: a press under a word and before it still opens it", m.dockTab == .files, keys())
        await press(w, word("Skills", ["Tasks", "Files"]), by: 3); check("tabs: a hand that shakes three points still opens it", m.dockTab == .skills && m.dockTabs[2] == .skills, keys())
        await press(w, word("Files", ["Tasks"]), by: wide[2] / 2 + 4)
        check("tabs: pulled over the next one's middle it takes its place, and the open one stays open", m.dockTabs == [.tasks, .skills, .files, .activity] && m.dockTab == .skills, keys())
        await press(w, word("Files", ["Tasks", "Skills"]), by: -400); check("tabs: pulled far to the left it is the first", m.dockTabs == [.files, .tasks, .skills, .activity], keys())
        await press(w, word("Files", []), by: wide[0] / 2 - 6); check("tabs: let go too early it goes back", m.dockTabs == [.files, .tasks, .skills, .activity], keys())
        await press(w, NSPoint(x: tab(["Files", "Tasks", "Skills"]) - TabRow.field / 2, y: line + 9))
        check("tabs: the open one's × closes it, also a little off it, and the next one opens", m.dockTabs == [.files, .tasks, .activity] && m.dockTab == .activity, keys())
        // The × takes a pull as the name does: the tab goes along and stays open. Let go where it was, it is not closed either.
        await press(w, NSPoint(x: tab(["Files", "Tasks", "Activity"]) - TabRow.field / 2, y: line), by: -400)
        check("tabs: pulled by its × a tab moves, and doesn't close", m.dockTabs == [.activity, .files, .tasks], keys())
        await press(w, NSPoint(x: tab(["Activity"]) - TabRow.field / 2, y: line), by: 12)
        check("tabs: pulled a little by its × and let go, it is still there", m.dockTabs == [.activity, .files, .tasks], keys())
        // From a new tab in the middle, the pick takes its place.
        m.dockTabs = [.files, .empty, .tasks]; m.dockTab = .empty
        m.openDock(.skills); check("tabs: a pick takes the empty tab's place in the middle too", m.dockTabs == [.files, .skills, .tasks] && m.dockTab == .skills, keys())
        m.dockTabs = [.files, .empty, .tasks]; m.dockTab = .empty
        m.openDock(.files); check("tabs: one that is there already opens, and the empty one goes", m.dockTabs == [.files, .tasks] && m.dockTab == .files, keys())
        // More than fit: pulled to the end, the row comes along and the tab lands last.
        let many: [DockTab] = [.tasks, .files, .skills, .activity, .info, .terminal, .browser]
        m.dockTabs = many; m.dockTab = .tasks
        await rest(0.5)
        await press(w, word("Files", ["Tasks"]), by: 225, hold: 1.6)
        check("tabs: pulled to the end of a row that goes on there, it goes along to the last place", m.dockTabs.last == .files && m.dockTabs.count == many.count, keys())
        check("tabs: also in a row that scrolls a pull is the tab's", movesWindow(w, NSPoint(x: word("Files", ["Tasks"]).x, y: 10)) != true)
        // Where the row stands, and how far it can go.
        func row() -> (at: CGFloat, end: CGFloat, wide: CGFloat) {
            func all(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(all) }
            guard let sv = w.contentView.map(all)?.first(where: { $0.frame.height == Theme.topLine && $0.window != nil }), let d = sv.documentView else { return (-1, -1, 0) }
            return (sv.contentView.bounds.minX, d.frame.width - sv.contentView.bounds.width, sv.contentView.bounds.width)
        }
        func send(_ t: NSEvent.EventType, _ x: CGFloat) { if let e = event(w, t, NSPoint(x: tab([]) + x, y: line)) { give(w, e) } }
        /// From the pressed place to another one, and held there.
        func pull(_ from: CGFloat, _ to: CGFloat, _ hold: Double) async {
            for k in 1...8 { await rest(0.03); send(.leftMouseDragged, from + (to - from) * CGFloat(k) / 8) }
            await rest(hold)
        }
        m.dockTabs = many; m.dockTab = .browser
        await rest(0.6)
        var r = row()
        check("tabs: an opened one out of sight comes into sight", r.end > 60 && abs(r.at - r.end) < 1, "\(r)")
        let last = r.wide - TabRow.field - 20
        send(.leftMouseDown, last)
        await pull(last, 6, 1.4); r = row(); let there = r.at
        await pull(6, r.wide - 6, 1.4); r = row()
        send(.leftMouseUp, r.wide - 6); await rest(0.5)
        check("tabs: pulled to the first end and back, the row goes along both ways", abs(there) < 1 && abs(r.at - r.end) < 1 && m.dockTabs == many, "\(there), then \(r), \(keys())")
        // Taken near an end and pulled away from it: the row stays.
        m.dockTab = .tasks; await rest(0.5); m.dockTab = .info; await rest(0.6)
        let stood = row().at
        send(.leftMouseDown, 12); await pull(12, 22, 0.5); r = row(); send(.leftMouseUp, 22); await rest(0.4)
        check("tabs: one taken near an end and pulled away from it leaves the row alone", stood > 20 && abs(r.at - stood) < 1, "\(stood) \(r)")
        // Pulled right after another one was opened, while the row is still on its way or just there.
        var held: [CGFloat] = []
        for wait in [0.05, 0.25, 0.6] {
            m.dockTabs = many; m.dockTab = .tasks; await rest(0.5)
            m.dockTab = .browser; await rest(wait)
            send(.leftMouseDown, 120); await pull(120, 6, 1.3); held.append(row().at); send(.leftMouseUp, 6); await rest(0.4)
        }
        check("tabs: a pull right after another tab was opened isn't put back", held.allSatisfy { abs($0) < 1 }, "\(held)")
        // Closed down to what fits, the row starts at its beginning again.
        m.dockTabs = [.tasks, .files]; m.dockTab = .tasks
        await rest(0.5)
        await press(w, word("Files", ["Tasks"])); check("tabs: after many were closed the first ones are back in their places", m.dockTab == .files, keys())
        // A side chat gets its name with the first question, or a shorter one later. The other tabs move up at once.
        if let s = m.sessions.sessions.first(where: { !$0.state.busy }) {
            let title = s.title
            s.title = "btw: Which weeks are read ahead?"
            m.dockTabs = [.chat(s.id), .files, .tasks]; m.dockTab = .chat(s.id)
            await rest(0.4)
            s.title = "btw: Ox"; await rest(0.3)
            // After a chat's tab, which has a sign before its name.
            func files() -> NSPoint { let p = word("Files", ["Ox"]); return NSPoint(x: p.x + TabRow.sign, y: p.y) }
            await press(w, files()); check("tabs: a chat that gets another name has it on its tab at once", m.dockTab == .files, keys())
            // And in the middle of a pull, so that the row no longer fits.
            m.dockTabs = [.chat(s.id), .files, .tasks, .skills, .activity]
            await rest(0.4)
            let from = files()
            func send(_ t: NSEvent.EventType, _ x: CGFloat) { if let e = event(w, t, NSPoint(x: x, y: from.y)) { give(w, e) } }
            send(.leftMouseDown, from.x)
            for k in 1...4 { await rest(0.03); send(.leftMouseDragged, from.x + 10 * CGFloat(k)) }
            await rest(0.05)
            s.title = "btw: Which weeks are read ahead, and which come later?"; await rest(0.3)
            for k in 5...12 { await rest(0.03); send(.leftMouseDragged, from.x + 10 * CGFloat(k)) }
            await rest(0.05); send(.leftMouseUp, from.x + 120); await rest(0.5)
            check("tabs: a name that changes during a pull doesn't drop the tab", m.dockTabs.firstIndex(of: .files) ?? 0 > 1 && m.dockTabs.count == 5, keys())
            s.title = title
        }
        (m.dockTabs, m.dockTab) = before
        await rest(0.4)
    }

    /// The projects hidden (⌃⌘R; the pin at their foot is in SlimListTest): the logo in the head, your icon and the pages in one line at the list's foot.
    private static func projectsHidden(_ w: NSWindow, _ line: CGFloat) async {
        let m = AppModel.shared, list = NSPoint(x: 92, y: line)
        m.toggleRail(); await rest(0.4); check("projects: ⌃⌘R hides them, and only them", !m.showRail && m.showSidebar)
        await click(w, list); check("projects: the list's button hides only the list", !m.showRail && !m.showSidebar)
        await click(w, list); check("projects: and brings only the list back", !m.showRail && m.showSidebar)
        let foot = 800 - 6 - 40 - 16 as CGFloat, start = Slim.side - 2
        await click(w, NSPoint(x: start + 4.5 * 30, y: foot)); check("projects hidden: Jobs is in the line at the list's foot", m.railPage == .jobs, "\(m.railPage)")
        await click(w, NSPoint(x: start + 15, y: foot)); check("projects hidden: the first sign there leads back to the chats", m.railPage == .chats, "\(m.railPage)")
        // The list that slides out at the window's edge stays while a drop-down opened from it is there.
        let calm = !RootView.opened
        NotificationCenter.default.post(name: SidebarShots.open, object: "switcher"); await rest(0.6)
        let open = RootView.opened
        NotificationCenter.default.post(name: SidebarShots.open, object: ""); await rest(0.8)
        check("projects hidden: an open drop-down of projects is noticed, and that it closed", calm && open && !RootView.opened, "\(calm) \(open) \(RootView.opened)")
        m.toggleRail(); await rest(0.4); check("projects: and brings them back", m.showRail && m.showSidebar)
    }

    /// Through the app's own queue, as the window server delivers it: what takes its presses in AppKit (RailPress) looks at
    /// the event under way. Pulled `dx` sideways, and held there for a while before it is let go.
    private static func press(_ w: NSWindow, _ p: NSPoint, by dx: CGFloat = 0, hold: Double = 0) async {
        func send(_ t: NSEvent.EventType, _ x: CGFloat) { if let e = event(w, t, NSPoint(x: x, y: p.y)) { give(w, e) } }
        send(.leftMouseDown, p.x)
        if dx != 0 { for k in 1...8 { await rest(0.03); send(.leftMouseDragged, p.x + dx * CGFloat(k) / 8) } }
        await rest(max(0.05, hold))
        send(.leftMouseUp, p.x + dx)
        await rest(0.45)
    }

    /// Whether macOS takes a press at `p` (from the top left) to move the window. Nil when this macOS doesn't tell.
    private static func movesWindow(_ w: NSWindow, _ p: NSPoint) -> Bool? {
        typealias Make = @convention(c) (UnsafeRawPointer, UInt32, UnsafeMutablePointer<UnsafeRawPointer?>) -> Int32
        typealias Has = @convention(c) (UnsafeRawPointer, UnsafePointer<CGPoint>) -> Bool
        let ask = NSSelectorFromString("_lastDragRegionData"), any = UnsafeMutableRawPointer(bitPattern: -2)
        guard w.responds(to: ask), let d = w.perform(ask)?.takeUnretainedValue() as? Data, !d.isEmpty,
              let make = dlsym(any, "CGSNewRegionWithData"), let has = dlsym(any, "CGSPointInRegion") else { return nil }
        var r: UnsafeRawPointer?
        guard d.withUnsafeBytes({ unsafeBitCast(make, to: Make.self)($0.baseAddress!, UInt32(d.count), &r) }) == 0, let r else { return nil }
        defer { Unmanaged<AnyObject>.fromOpaque(r).release() }
        var at = CGPoint(x: p.x, y: (w.contentView?.bounds.height ?? 0) - p.y)
        return unsafeBitCast(has, to: Has.self)(r, &at)
    }

    /// ⌃B and ⌃⇧B, pressed for real, with a Greek keyboard too, and in the terminal, which keeps ⌃B for itself.
    private static func sideKeys(_ w: NSWindow) async {
        let m = AppModel.shared
        func key(_ c: String, _ mods: NSEvent.ModifierFlags, _ code: UInt16 = 11, again: Bool = false) async {
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                           context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: again, keyCode: code) else { return }
            NSApp.sendEvent(e)
            await rest(0.5)
        }
        (m.showSidebar, m.showDock) = (true, false)
        await rest(0.4)
        await key("b", .control); check("keys: ⌃B hides the left sidebar", !m.showSidebar && !m.showDock)
        await key("b", .control, again: true); check("keys: held down it does it once", !m.showSidebar)
        await key("β", .control); check("keys: and shows it again, on a Greek keyboard", m.showSidebar && !m.showDock)
        await key("B", [.control, .shift]); check("keys: ⌃⇧B shows the right one", m.showDock && m.showSidebar)
        await key("Β", [.control, .shift]); check("keys: and hides it, on a Greek keyboard", !m.showDock && m.showSidebar)
        await key("i", [.option, .command], 34); await key("s", [.control, .command], 1); check("keys: ⌥⌘I and ⌃⌘S still work", m.showDock && !m.showSidebar)
        (m.showSidebar, m.showDock) = (true, false)
        await rest(0.4)
        let t = CoworkerTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 200)), was = w.firstResponder
        w.contentView?.addSubview(t)
        t.startProcess(executable: "/bin/cat", args: [], environment: nil, execName: nil)
        await rest(0.4)
        w.makeFirstResponder(t)
        await key("b", .control)
        t.selectAll(nil)
        let text = t.getSelection() ?? ""
        check("keys: in the terminal ⌃B goes to the program there", m.showSidebar && text.contains("^B"), "\(m.showSidebar) \(text.prefix(40))")
        await key("B", [.control, .shift]); check("keys: and ⌃⇧B works from it", m.showDock)
        t.terminate()
        w.makeFirstResponder(was)
        t.removeFromSuperview()
        (m.showSidebar, m.showDock) = (true, false)
        await rest(0.4)
        await terminal(w)
    }

    /// The Terminal tab keeps the keyboard when you click in it: the chat's box took it back as the button came up.
    private static func terminal(_ w: NSWindow) async {
        let m = AppModel.shared, before = (m.dockTabs, m.dockTab), store = TerminalStore.shared
        m.dockTabs = [.files, .terminal]; m.dockTab = .files; m.showDock = true
        await rest(0.6)
        TerminalStore.show()
        for _ in 0..<60 where store.currentView?.window !== w || w.firstResponder !== store.currentView { await rest(0.05) }
        guard let v = store.currentView, v.window === w else { check("terminal: its tab shows a shell", false); return }
        func holder() -> String { String(describing: w.firstResponder.map { type(of: $0) }) }
        check("terminal: a press on its tab opens it with the keyboard in it", w.firstResponder === v, holder())
        let box = v.convert(v.bounds, to: nil), middle = NSPoint(x: box.midX, y: box.midY)
        let hit = w.contentView?.hitTest(middle)
        check("terminal: a click in it leaves the keyboard there", hit.map(FocusOnClick.skips) == true, String(describing: hit.map { type(of: $0) }))
        w.makeFirstResponder(nil)
        check("terminal: a click beside its text gives it the keyboard", store.takes(w, NSPoint(x: box.minX - 5, y: box.midY)) && w.firstResponder === v, holder())
        w.makeFirstResponder(nil)
        check("terminal: one on the page is the chat's", !store.takes(w, NSPoint(x: box.minX - 80, y: box.midY)) && w.firstResponder !== v, holder())
        w.makeFirstResponder(v)
        var text = ""
        // The shell may still be starting: it shows what was typed once it is there.
        for (c, code) in [("q", UInt16(12)), ("z", 6), ("q", 12), ("z", 6)] {
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                        context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code) { NSApp.sendEvent(e) }
            await rest(0.1)
        }
        for _ in 0..<50 {
            v.selectAll(nil); text = v.getSelection() ?? ""
            if text.contains("qzqz") { break }
            await rest(0.2)
        }
        check("terminal: what is typed shows in it", text.contains("qzqz"), String(text.suffix(80)))
        if let s = m.selectedSession {
            let saved = s.config
            s.config = SessionConfig()
            let busy = await TerminalToolTests.call(s, "terminal_run", ["command": "echo skip"])
            check("terminal: MCP leaves a half typed line alone", busy.failed && busy.text.contains("typing"), busy.text)
            s.config = saved
        }
        m.dockTab = .files
        await rest(0.3)
        check("terminal: with another tab open a click is not its own", !store.takes(w, middle))
        m.closeDockTab(.terminal)
        await TerminalToolTests.window(w, check)
        (m.dockTabs, m.dockTab) = before
        (m.showSidebar, m.showDock) = (true, false)
        await rest(0.4)
    }

    /// ⌘W, as pressed (CloseKey.swift): one tab, then one chat, never the window.
    private static func closeKey(_ w: NSWindow) async {
        let m = AppModel.shared, was = m.selection
        func key(_ c: String = "w", _ mods: NSEvent.ModifierFlags = .command, _ code: UInt16 = 13, again: Bool = false, to: NSWindow? = nil) async {
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: (to ?? w).windowNumber,
                                           context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: again, keyCode: code) else { return }
            NSApp.sendEvent(e)
            await rest(0.5)
        }
        func chat(_ title: String) -> AgentSession {
            let s = m.sessions.create(provider: .claude, cwd: "/tmp", title: title)
            s.append(TItem(id: UUID().uuidString, kind: .assistant, text: "Done."))
            return s
        }
        check("close: the main window is known as such", CloseKey.isMain(w), w.identifier?.rawValue ?? "no name")
        let first = chat("Close one"), second = chat("Close two"), busy = chat("Close busy")
        m.selection = .session(first.id); await rest(0.3)
        m.selection = .session(second.id); await rest(0.3)
        for t in m.dockTabs { m.closeDockTab(t) }
        m.openDock(.files); m.openDock(.tasks); await rest(0.4)
        await key(); check("close: ⌘W closes the side panel's open tab, and only that", m.dockTabs == [.files] && m.showDock && w.isVisible, "\(m.dockTabs.map(\.key))")
        await key("ς"); check("close: on a Greek keyboard too, and the panel goes with the last one", m.dockTabs.isEmpty && !m.showDock && w.isVisible, "\(m.dockTabs.map(\.key))")
        check("close: the chat is still open", m.selection == .session(second.id) && second.archivedAt == nil)
        m.showDock = true; await rest(0.3)
        await key(); check("close: a panel without a tab closes", !m.showDock && second.archivedAt == nil && w.isVisible)
        await key("w", again: true); check("close: held down it goes no further", m.selection == .session(second.id) && second.archivedAt == nil)
        await key(); check("close: with no tab the chat closes, and the one before it is there", second.archivedAt != nil && m.selection == .session(first.id) && w.isVisible, "\(String(describing: m.selection))")
        check("close: a card at the top right says so", DoneToasts.shared.items.first?.chat == second.id && DoneToasts.shared.items.first?.symbol == "archivebox", "\(DoneToasts.shared.items.map(\.title))")
        CloseKey.reopen(); await rest(0.3)
        check("close: brought back, its card is gone", DoneToasts.shared.items.isEmpty, "\(DoneToasts.shared.items.map(\.title))")
        await rest(0.5); check("close: from the window too", drawn(w) == 0, "\(drawn(w))")
        check("close: Reopen Closed Chat brings it back", second.archivedAt == nil && m.selection == .session(second.id))
        m.selection = .session(busy.id); busy.state = .running; m.showDock = false; await rest(0.3)
        await key(); check("close: a chat at work is left, not archived", busy.archivedAt == nil && busy.state == .running && m.selection == .session(second.id) && w.isVisible)
        busy.state = .idle; busy.goal = Goal(text: "Ship it")
        m.selection = .session(busy.id); await rest(0.3)
        await key(); check("close: one on the way to its goal too, and the goal goes on", busy.archivedAt == nil && busy.goal?.runs == true && m.selection == .session(second.id))
        busy.goal = nil
        m.selection = .accounts; await rest(0.3)
        await key(); check("close: a page closes to the chat before it", m.selection == .session(second.id) && w.isVisible, "\(String(describing: m.selection))")
        // The × in a page's corner (TopLine.swift), with the panel's button before it.
        let cross = NSPoint(x: w.contentView!.bounds.width - SidePanelButton.edge - 13, y: WindowTopBar.line / 2), panel = NSPoint(x: cross.x - SidePanelButton.cross, y: cross.y)
        m.selection = .skills; m.railPage = .jobs; m.selection = .jobs; m.showDock = false; await rest(0.6)
        await click(w, panel); check("cross: on a page the panel's button stands before it", m.showDock && m.selection == .jobs, "\(m.showDock) \(String(describing: m.selection))")
        await click(w, panel); check("cross: and closes the panel from the same spot", !m.showDock && m.selection == .jobs, "\(m.showDock) \(String(describing: m.selection))")
        await click(w, cross); check("cross: it closes the page, past the one before it, to the chat", m.selection == .session(second.id) && second.archivedAt == nil && w.isVisible, "\(String(describing: m.selection))")
        check("cross: the list beside it shows the chats again", m.railPage == .chats, "\(m.railPage)")
        m.showDock = false; await rest(0.4)
        await click(w, cross); check("cross: a chat has none, its corner is the panel's button", !m.pageCloses && m.showDock && m.selection == .session(second.id), "\(String(describing: m.selection))")
        m.showDock = false; m.railPage = .activity; m.selection = .accounts; await rest(0.4)
        await click(w, cross); check("cross: a list of something else stays", m.selection == .session(second.id) && m.railPage == .activity, "\(m.railPage)")
        m.railPage = .chats; await rest(0.4)
        ChatWindows.shared.show(first.id); await rest(0.4)
        let own = ChatWindows.shared.window(first.id)
        await key(to: own); check("close: a chat in a window of its own is not the main window's", m.selection == .session(second.id) && first.archivedAt == nil && w.isVisible)
        ChatWindows.shared.close(first.id)
        // Many times over: it ends on a chat, with the window there.
        for _ in 0..<12 { await key() }
        check("close: twelve times in a row the window is still there", w.isVisible && NSApp.isRunning && m.selectedSession != nil, "\(String(describing: m.selection))")
        let file = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items) ?? []
        let closers = file.filter { $0.keyEquivalent.lowercased() == "w" && $0.keyEquivalentModifierMask == .command && !$0.isAlternate }.map(\.title)
        check("close: one menu item has ⌘W, and it is Close Tab", closers == ["Close Tab"], "\(closers)")
        while !CloseKey.closed.isEmpty { CloseKey.reopen() }
        // Back goes to the page it went to before, for the checks after these.
        m.selection = .session(LookDemo.files.id); m.selection = was
        for s in [first, second, busy] { m.sessions.delete(s) }
        m.showDock = false
        await rest(0.8)
        check("close: with all of them back no card is left in the window", drawn(w) == 0, "\(drawn(w)), \(DoneToasts.shared.items.map(\.title))")
        DoneToasts.shared.clear(); await rest(0.5)
    }

    /// The notice of a chat at a usage limit, with real presses on its checkbox and its buttons (AutoContinue.swift). Agents of paper take
    /// what is sent.
    private static func limit(_ w: NSWindow) async {
        let store = AppModel.shared.sessions, d = UserDefaults.standard, was = (d.bool(forKey: Prefs.goOnAfterLimit), LookDemo.accounts())
        defer { d.removeObject(forKey: Prefs.goOnAfterLimit); if !was.0 { d.set(false, forKey: Prefs.goOnAfterLimit) }; AppModel.shared.accounts.restoreForTests(was.1) }
        // As the pictures have it, whatever the parts before left open.
        (AppModel.shared.showDock, AppModel.shared.showSidebar, AppModel.shared.showRail) = (false, true, true)
        w.setContentSize(NSSize(width: 1240, height: 800))
        AutoContinueShots.pages().first { $0.name == "room" }?.show()
        await rest(1.2)
        let chats = store.sessions.filter { $0.atLimit != nil }, papers = chats.map { s in let e = GoalTests.Paper(); s.engine = e; s.engineId = "x"; s.autoAccount = false; return e }
        /// A button of AppKit's waits for the mouse to come up in a loop of its own: that is in the queue before it goes down.
        func hit(_ p: NSPoint) async {
            guard let down = event(w, .leftMouseDown, p), let up = event(w, .leftMouseUp, p) else { return }
            NSApp.postEvent(up, atStart: false)
            give(w, down)
            await rest(0.45)
        }
        /// The notice's checkbox. Its buttons are drawn by the app (InkButtonStyle), so no view of AppKit's says where they are. With
        /// long words the controls stand in a line under them, at its left.
        func controls() -> [NSPoint] {
            func all(_ v: NSView) -> [NSButton] { (v as? NSButton).map { [$0] } ?? v.subviews.flatMap(all) }
            let high = w.contentView!.bounds.height
            return all(w.contentView!).filter { !$0.isHiddenOrHasHiddenAncestor }.map { b in let r = b.convert(b.bounds, to: nil); return NSPoint(x: r.minX + min(9, r.width / 2), y: high - r.midY) }
                .filter { $0.y > high - 130 && $0.y < high - 80 && $0.x > 300 }.sorted { $0.x < $1.x }
        }
        let first = controls()
        guard chats.count == 4, first.count == 1 else { check("limit: the notice has its checkbox", false, "\(chats.count) chats, controls \(first)"); return }
        check("limit: off, four chats wait for you", chats.allSatisfy { store.limitRest($0)?.goesOn == false } && store.pausedChats.count >= 4, "\(store.pausedChats.map(\.title))")
        await hit(first[0])
        check("limit: a press on the checkbox turns it on for every chat", SessionStore.autoContinues && chats.allSatisfy { store.limitRest($0)?.goesOn == true }, "\(SessionStore.autoContinues) \(first)")
        if let box = controls().first { await hit(box) }
        check("limit: and another turns it off again", !SessionStore.autoContinues && chats.allSatisfy { store.limitRest($0)?.goesOn == false } && papers.allSatisfy(\.sent.isEmpty), "\(SessionStore.autoContinues) \(controls())")
        if let box = controls().first { await hit(NSPoint(x: 1094, y: box.y)) }     // Continue all, where the picture "room" has it
        for _ in 0..<5 { store.tenSeconds(primary: true); await rest(0.3) }
        check("limit: Continue all sends each chat on, once", papers.allSatisfy { $0.sent.count == 1 } && chats.allSatisfy { store.limitRest($0) == nil && $0.state.busy }, "\(papers.map(\.sent.count)) \(chats.map { "\($0.state)" })")
        check("limit: and the notice is gone", controls().isEmpty, "\(controls())")
        for s in chats { (s.engine, s.goal, s.state) = (nil, nil, .idle) }
    }

    private static func rest(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    /// How many cards the window really has at its top right, by their lines that run down (DoneToasts.swift).
    private static func drawn(_ w: NSWindow) -> Int {
        func count(_ v: NSView) -> Int { (v is RunDown.Line ? 1 : 0) + v.subviews.map(count).reduce(0, +) }
        return w.contentView.map(count) ?? 0
    }

    /// The view the window hands a click at `p` (from the top left) to.
    /// Where a chat runs, under the text box and on its top line: one click opens the menu and changes nothing, only its second row takes the
    /// chat to this Mac.
    private static func cloudPlace(_ w: NSWindow) async {
        let m = AppModel.shared, cloud = CloudHandoff.shared, was = m.showDock
        guard let s = m.selectedSession else { check("place: a chat", false); return }
        m.showDock = false
        await rest(0.5)
        func menu() -> NSWindow? { NSApp.windows.first { String(describing: Swift.type(of: $0)).contains("Popover") && $0.isVisible } }
        let keys = m.project(of: s).map { !$0.isAssistant } ?? false
        /// Its rows from the top. The arrow stands over or under them, so they are counted from the content's own corner.
        func row(_ k: Int) async {
            guard let p = menu(), let c = p.contentView else { return }
            // The third one, Cloud Keys, stands under a line.
            let high = c.bounds.height, top = c.convert(NSPoint(x: 0, y: c.isFlipped ? 0 : high), to: nil).y, line: CGFloat = keys ? 9 : 0, step = (high - 10 - line) / (keys ? 3 : 2)
            await click(p, NSPoint(x: 90, y: high - (top - 5 - step * (CGFloat(k) + 0.5) - (k > 1 ? line : 0))))
            await rest(0.5)
        }
        let list = RailView.shownWidth + (m.showSidebar ? bar : 0)
        let word = UnderFit.wide(m.workspaces.workspace(for: s.cwd)?.name ?? ""), page = w.contentView?.bounds.width ?? 0, tall = w.contentView?.bounds.height ?? 0
        // The box is in the middle of the page once that is wider.
        let left = list + max(0, (page - list - 880) / 2)
        let under = NSPoint(x: left + 20 + UnderLine.edge + FootWord.pad * 2 + FootWord.sign + FootWord.gap + word + 20, y: tall - 6 - UnderLine.height / 2), top = NSPoint(x: page - 81, y: 14)
        for (name, at) in [("under the text box", under), ("on the top line", top)] {
            cloud.mark(s.id, true)
            await rest(0.5)
            await click(w, at); await rest(0.4)
            check("place: \(name) a click only opens the menu", menu() != nil && cloud.place(s) == .next, "\(menu() != nil) \(String(describing: cloud.place(s)))")
            await row(0)
            check("place: \(name) Cloud in it leaves everything as it is", menu() == nil && cloud.place(s) == .next, "\(menu() != nil) \(String(describing: cloud.place(s)))")
            await click(w, at); await rest(0.4)
            await row(1)
            check("place: \(name) Bring to this Mac takes it off the cloud", menu() == nil && cloud.place(s) == .mac, "\(menu() != nil) \(String(describing: cloud.place(s)))")
            menu()?.close()
            await rest(0.4)
        }
        if keys {
            cloud.mark(s.id, true)
            await rest(0.5)
            await click(w, under); await rest(0.4)
            await row(2)
            await rest(0.8)
            check("place: Cloud Keys opens the project's keys and leaves the chat where it is", menu() == nil && m.cloudKeys?.workspace.id == m.project(of: s)?.id && w.attachedSheet != nil && cloud.place(s) == .next, "\(menu() != nil) \(m.cloudKeys?.workspace.name ?? "-")")
            m.cloudKeys = nil
            await rest(0.8)
            check("place: and Done closes them", w.attachedSheet == nil)
        }
        cloud.mark(s.id, false)
        m.showDock = was
        await rest(0.5)
    }

    private static func view(_ w: NSWindow, _ p: NSPoint) -> NSView? {
        guard let c = w.contentView, let frame = c.superview else { return nil }
        return frame.hitTest(frame.convert(NSPoint(x: p.x, y: c.bounds.height - p.y), from: nil))
    }

    private static func event(_ w: NSWindow, _ t: NSEvent.EventType, _ p: NSPoint, _ count: Int = 1) -> NSEvent? {
        NSEvent.mouseEvent(with: t, location: NSPoint(x: p.x, y: (w.contentView?.bounds.height ?? 0) - p.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: t == .leftMouseUp ? 0 : 1)
    }

    /// A press, a pull and a release on a tab go to the window itself. macOS mixes the real pointer's way into what waits in the
    /// app's queue, and the checks missed whenever somebody moved the mouse meanwhile (25 Dec 2026).
    private static func give(_ w: NSWindow, _ e: NSEvent) {
        RailPress.V.pretend = e.type == .leftMouseDown
        w.sendEvent(e)
        RailPress.V.pretend = false
    }

    private static func click(_ w: NSWindow, _ p: NSPoint) async {
        guard let v = view(w, p), let d = event(w, .leftMouseDown, p), let u = event(w, .leftMouseUp, p) else { return }
        // A text field waits for the button to come up in a loop of its own.
        let field = v is NSTextField || v is NSTextView
        if field { NSApp.postEvent(u, atStart: true) }
        v.mouseDown(with: d)
        if !field { v.mouseUp(with: u) }
        await rest(0.4)
    }

    private static func drag(_ w: NSWindow, _ p: NSPoint, by dx: CGFloat) async {
        guard let v = view(w, p), let d = event(w, .leftMouseDown, p) else { return }
        v.mouseDown(with: d)
        for k in 1...6 {
            if let e = event(w, .leftMouseDragged, NSPoint(x: p.x + dx * CGFloat(k) / 6, y: p.y)) { v.mouseDragged(with: e) }
            await rest(0.03)
        }
        if let u = event(w, .leftMouseUp, NSPoint(x: p.x + dx, y: p.y)) { v.mouseUp(with: u) }
        await rest(0.3)
    }
}
