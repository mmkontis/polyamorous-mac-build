import SwiftUI

// What the branch under the message box opens: where the chat works, the places it can go, and New.
// One line each: the sign of a branch or of a worktree, and its name. The whole name, the folder and what a click does show
// under the pointer.

/// What branches and worktrees are called on screen.
enum BranchWords {
    /// Agents put their own name before the branches they make (codex/…, claude/…). Every row began with it, and it says
    /// nothing about the work.
    static let makers = ["claude", "codex", "cursor", "copilot", "gemini", "antigravity", "jules", "devin"]
    static let noGit = "No Git", offName = "No branch"

    /// The name without its maker's, unless another branch would then be called the same.
    static func short(_ name: String, among all: Set<String> = []) -> String {
        guard let slash = name.firstIndex(of: "/"), makers.contains(String(name[..<slash])) else { return name }
        let rest = String(name[name.index(after: slash)...])
        let twin = all.contains(rest) || makers.contains { let n = $0 + "/" + rest; return n != name && all.contains(n) }
        return rest.isEmpty || twin ? name : rest
    }

    /// A worktree's own name: its folder's, or the one around it when its folder is only called like the project
    /// (~/.codex/worktrees/story-editor/HumanlikeAI).
    static func folder(_ path: String, main: String) -> String {
        let last = (path as NSString).lastPathComponent, up = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        return path != main && last == (main as NSString).lastPathComponent && !up.isEmpty && up != "/" ? up : last
    }

    static func changes(_ n: Int) -> String { n == 1 ? "1 change" : "\(n) changes" }

    /// Git's "detached HEAD", in words.
    static func offBranch(_ head: String) -> String {
        "Not on a branch\(head.isEmpty ? "" : ", but on one commit (\(head))"). Git calls this detached.\nNew commits here belong to no branch and are easy to lose. A new branch keeps them."
    }

    /// How long ago, as short as it goes: 5 min, 3 h, 2 d, 6 w, 1 y.
    static func age(_ d: Date?, now: Date) -> String {
        guard let d else { return "" }
        let m = max(0, Int(now.timeIntervalSince(d) / 60)), days = m / 1440
        return m < 1 ? "now" : m < 60 ? "\(m) min" : m < 1440 ? "\(m / 60) h" : days < 14 ? "\(days) d" : days < 365 ? "\(days / 7) w" : "\(days / 365) y"
    }
}

/// What the panel lists. Worked out apart from the view, so it can be checked.
struct BranchList: Equatable {
    enum Kind: Int, CaseIterable {
        case branch, worktree
        var word: String { self == .branch ? "Branch" : "Worktree" }
        /// The same under the message box, in the list and on New's two sides.
        var sign: String { self == .branch ? "arrow.triangle.branch" : "square.on.square.dashed" }
    }
    enum Choice: Equatable { case here, worktree(GitInfo.Worktree), branch(GitInfo.Branch), more, new }
    struct Row: Equatable, Identifiable {
        let id: String
        let choice: Choice
        /// Which of the two signs it has; nil: none of them (New, Show all).
        var kind: Kind?
        let title: String
        var note = ""
        var help = ""
    }

    var here: [Row] = []            // where the chat works now: one row, or none when what is typed isn't it
    var trees: [Row] = [], branches: [Row] = []
    var all = 0                     // the worktrees and branches there are, shown or not
    var more: [Row] = []            // what shows the rest, when some are left out
    var new: [Row] = []
    var places: [Row] { here + trees + branches + more }
    var rows: [Row] { places + new }

    /// How many show before "Show all".
    static let few = (trees: 4, branches: 3, alone: 6)

    /// What was typed, as a name git takes.
    static func name(_ typed: String) -> String { typed.split(whereSeparator: \.isWhitespace).joined(separator: "-") }

    /// Why a new one can't be called this, in words; git's own ("fatal: …") are for programmers.
    static func taken(_ name: String, _ kind: Kind, _ i: GitInfo) -> String? {
        if kind == .branch { return i.names.contains(name) || name == i.branch ? "There is a branch called “\(name)” already." : nil }
        guard name == i.branch || i.worktrees.contains(where: { $0.branch == name }) else { return nil }
        return name == i.branch ? "This folder is on “\(name)” already. Use another name." : "“\(name)” has a worktree already. It is in the list."
    }

    /// `whole`: with none left out. `working`: folders a chat is at work in. `moves`: the chat has not begun, so it
    /// goes there itself.
    static func make(_ i: GitInfo, typed: String = "", whole: Bool = false, working: Set<String> = [], moves: Bool = false, now: Date = Date()) -> BranchList {
        let words = typed.lowercased().split(whereSeparator: \.isWhitespace), name = name(typed), main = i.main
        func fits(_ all: String...) -> Bool { let t = all.joined(separator: " ").lowercased(); return words.allSatisfy { t.contains($0) } }
        func short(_ b: String) -> String { BranchWords.short(b, among: i.names) }
        func called(_ w: GitInfo.Worktree) -> String { w.branch.isEmpty ? BranchWords.folder(w.path, main: main) : short(w.branch) }
        /// The one named exactly so first, then the project's own, then the newest.
        func sorted(_ all: [(row: Row, when: Date?, first: Bool)]) -> [Row] {
            let typed = name.lowercased()
            func rank(_ r: (row: Row, when: Date?, first: Bool)) -> Int { !typed.isEmpty && r.row.title.lowercased() == typed ? 0 : r.first ? 1 : 2 }
            return all.sorted { (rank($0), -($0.when ?? .distantPast).timeIntervalSince1970) < (rank($1), -($1.when ?? .distantPast).timeIntervalSince1970) }.map(\.row)
        }
        var out = BranchList()

        let off = i.branch == "HEAD", folder = BranchWords.folder(i.root, main: main)
        let current = !off ? short(i.branch) : i.isWorktree ? folder : BranchWords.offName
        if fits(current, i.branch, folder) {
            out.here = [Row(id: "here", choice: .here, kind: i.isWorktree ? .worktree : .branch, title: current, note: i.changed > 0 ? BranchWords.changes(i.changed) : off && i.isWorktree ? "no branch" : "",
                            help: BranchChip.help(i))]
        }

        let there = moves ? "Click: this chat works there" : "Click: a new chat opens there"
        let trees = sorted(i.worktrees.filter { $0.path != i.root && fits(called($0), $0.branch, BranchWords.folder($0.path, main: main)) }.map { w in
            // The project's own folder is no copy: it has the sign it has under the message box.
            let busy = working.contains(w.path), none = w.branch.isEmpty, own = w.path == main
            let help = [none ? BranchWords.offBranch(w.head) : (own ? "Branch " : "Worktree on branch ") + w.branch, Paths.tilde(w.path), there].joined(separator: "\n")
            return (Row(id: "w:" + w.path, choice: .worktree(w), kind: own ? .branch : .worktree, title: called(w),
                        note: busy ? "working" : own ? "main folder" : none ? "no branch" : BranchWords.age(w.when, now: now), help: help), w.when, own)
        })
        let taken = Set(i.worktrees.map(\.branch))
        // One in a worktree is listed there, once.
        let branches = sorted(i.branches.filter { $0.name != i.branch && !taken.contains($0.name) && fits($0.name) }.map { b in
            (Row(id: "b:" + b.name, choice: .branch(b), kind: .branch, title: short(b.name), note: BranchWords.age(b.when, now: now),
                 help: "Branch \(b.name)\nClick: this folder switches to it"), b.when, b.name == i.base)
        })
        out.all = trees.count + branches.count
        let some = (trees: Array(trees.prefix(few.trees)), branches: Array(branches.prefix(trees.isEmpty ? few.alone : few.branches)))
        // One left out would take no less room behind a row of its own.
        if whole || !words.isEmpty || out.all - some.trees.count - some.branches.count < 2 { (out.trees, out.branches) = (trees, branches) } else {
            (out.trees, out.branches) = some
            out.more = [Row(id: "more", choice: .more, title: "Show all", note: out.all.formatted(), help: "Or type a part of its name")]
        }

        // A name that is taken already is above; it needs no second one.
        guard name.isEmpty || !i.names.contains(name) && !i.names.contains(where: { short($0) == name }) else { return out }
        out.new = [Row(id: "new", choice: .new, title: name.isEmpty ? "New…" : "New “\(name)”…", help: "A new branch, or a new worktree")]
        return out
    }
}

struct BranchPanel: View {
    @ObservedObject var session: AgentSession
    let info: GitInfo
    var reload: () async -> Void
    var done: () -> Void
    @EnvironmentObject var sessions: SessionStore
    @EnvironmentObject var model: AppModel
    @State private var typed: String
    @State private var picked: String?
    @State private var whole = false
    @State private var step: Step
    @State private var error: String?
    @State private var working = false
    /// What has the keys: the field, or the list itself while it has none.
    private enum Keys { case list, field }
    @FocusState private var focus: Keys?

    /// The list; a new one's name; or a branch this folder can't switch to now, offered in a worktree of its own.
    enum Step: Equatable { case list, name(BranchList.Kind), apart(String, why: String) }

    init(session: AgentSession, info: GitInfo, reload: @escaping () async -> Void, done: @escaping () -> Void, typed: String = "", step: Step = .list) {
        (self.session, self.info, self.reload, self.done) = (session, info, reload, done)
        _typed = State(initialValue: typed)
        _step = State(initialValue: step)
    }

    static let row: CGFloat = 28, word: CGFloat = 34, gap: CGFloat = 11, most: CGFloat = 336

    var body: some View {
        let l = BranchList.make(info, typed: step == .list ? typed : "", whole: whole, working: busy, moves: !startedHere)
        // Two or three names are read at a glance; more are found by typing. Return and the arrows work with and without.
        let many = l.all > 5 || !typed.isEmpty
        VStack(alignment: .leading, spacing: 0) {
            // One field for finding and for naming: it stays, so the cursor does too.
            if let hint = hint(many) { field(hint) }
            switch step {
            case .list: list(l).padding(.top, many ? 6 : 0)
            case .name(let kind): naming(kind).padding(.top, 8)
            case .apart(let branch, let why): apart(branch, why)
            }
            if let error {
                Text(error).font(.system(size: 12)).foregroundStyle(Theme.failed).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 4)
            }
        }
        .focusable(step == .list && !many).focusEffectDisabled().focused($focus, equals: .list)
        .task(id: step == .list && !many) { if step == .list, !many { await take(.list) } }
        .onKeyPress(.downArrow) { arrow(1, l) }
        .onKeyPress(.upArrow) { arrow(-1, l) }
        .onKeyPress(.return) { enter(l) }
        .onChange(of: typed) { picked = typed.isEmpty ? nil : BranchList.make(info, typed: typed).rows.first?.id; error = nil }
        .padding(8)
        .frame(width: 300)
        .disabled(working)
        .overlay(alignment: .topTrailing) { if working { ProgressView().controlSize(.small).padding(16) } }
    }

    // MARK: the list

    private func list(_ l: BranchList) -> some View {
        // As high as before anything was typed, so the field stays where it is while the list gets shorter.
        let whole = typed.isEmpty ? l : BranchList.make(info, whole: self.whole)
        let high = min(Self.most, high(whole)) + (whole.new.isEmpty ? 0 : Self.gap + CGFloat(whole.new.count) * Self.row)
        return VStack(alignment: .leading, spacing: 0) {
            if !l.places.isEmpty {
                ScrollViewReader { at in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            rows(l.here)
                            if loose(l) {
                                Text("New commits here are easy to lose. A new branch keeps them.").font(.system(size: 12)).foregroundStyle(.secondary)
                                    .padding(.leading, 28).padding(.trailing, 10).frame(height: Self.word, alignment: .top)
                            }
                            rows(l.trees + l.branches + l.more)
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .onChange(of: picked) { _, id in if keys, let id { at.scrollTo(id) } }
                }
            } else {
                Text("No branch or worktree is called that").font(.system(size: 13)).foregroundStyle(.secondary)
                    .padding(.leading, 28).frame(height: Self.row)
                Spacer(minLength: 0)
            }
            if !l.new.isEmpty {
                Hairline().padding(.horizontal, 6).frame(height: Self.gap)
                rows(l.new)
            }
        }
        .frame(height: high)
    }

    /// The last row was reached with the arrows: the list follows. Under the pointer it stays where it is.
    @State private var keys = false

    private func rows(_ some: [BranchList.Row]) -> some View {
        ForEach(some) { r in
            Button { choose(r) } label: {
                HStack(spacing: 0) {
                    Image(systemName: r.kind?.sign ?? (r.choice == .new ? "plus" : "chevron.down")).font(.system(size: r.choice == .more ? 9.5 : 11, weight: .medium))
                        .foregroundStyle(.secondary).frame(width: 16).padding(.trailing, 6)
                    Text(r.title).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 10)
                    Text(r.note).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    if r.choice == .here { Image(systemName: "checkmark").font(.system(size: 10.5, weight: .semibold)).padding(.leading, 8) }
                }
                .foregroundStyle(Theme.text1)
                .padding(.leading, 6).padding(.trailing, 10).frame(height: Self.row)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(picked == r.id ? Theme.hover : .clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { over in keys = false; if over { picked = r.id } else if picked == r.id, typed.isEmpty { picked = nil } }
            .help(r.help)
            .accessibilityLabel((r.kind.map { $0.word + " " } ?? "") + r.title + (r.note.isEmpty ? "" : ", " + r.note))
            .accessibilityAddTraits(r.choice == .here ? .isSelected : [])
            .id(r.id)
        }
    }

    /// It stands on no branch: the one state that needs a word.
    private func loose(_ l: BranchList) -> Bool { info.branch == "HEAD" && !l.here.isEmpty }

    private func high(_ l: BranchList) -> CGFloat {
        CGFloat(l.places.count) * Self.row + (loose(l) ? Self.word : 0)
    }

    /// Up and down go through the list, and between New's two sides.
    private func arrow(_ d: Int, _ l: BranchList) -> KeyPress.Result {
        if case .name(let kind) = step { step = .name(kind == .branch && !first ? .worktree : .branch); error = nil; return .handled }
        guard step == .list else { return .ignored }
        let ids = l.rows.map(\.id)
        keys = true
        if let id = picked, let i = ids.firstIndex(of: id) { picked = ids[(i + d + ids.count) % ids.count] } else { picked = d > 0 ? ids.first : ids.last }
        return .handled
    }

    private func enter(_ l: BranchList) -> KeyPress.Result {
        switch step {
        case .list: if let r = l.rows.first(where: { $0.id == picked }) { choose(r) }
        case .name: go()
        case .apart: return .ignored            // its button has Return
        }
        return .handled
    }

    /// The button's, by a click or Return. It asks the step now: SwiftUI keeps the action a shortcut had at first, and with it
    /// the side the switch was on then.
    private func go() {
        switch step {
        case .list: break
        case .name(let kind): Task { await create(kind, typed) }
        case .apart(let branch, _): Task { await create(.worktree, branch) }
        }
    }

    private func choose(_ r: BranchList.Row) {
        error = nil
        switch r.choice {
        case .here: done()
        case .worktree(let w): openWorktree(w.path)
        case .branch(let b): Task { await pick(b) }
        case .more: (whole, picked) = (true, nil)
        // What was typed stays as its name. While a chat works in this folder only a worktree can be made.
        case .new: step = .name(busy.contains(info.root) && !first ? .worktree : .branch)
        }
    }

    // MARK: a name, a question

    private func hint(_ many: Bool) -> String? {
        switch step {
        case .list: many ? "Find, or name a new one…" : nil
        case .name(let kind): kind == .branch ? "Name of the new branch" : "Name of the new worktree"
        case .apart: nil
        }
    }

    private func field(_ hint: String) -> some View {
        TextField("", text: $typed, prompt: Text(""))
            .textFieldStyle(.plain).font(.system(size: 13)).hint(hint, typed.isEmpty)
            .focused($focus, equals: .field)
            .task { await take(.field) }
            .accessibilityLabel(hint)
            .padding(.horizontal, 10).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.soft))
    }

    /// Before the first commit there is nothing a worktree could be a copy of.
    private var first: Bool { info.head.isEmpty }

    private func naming(_ kind: BranchList.Kind) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            KindSwitch(kind: kind, first: first) { step = .name($0); error = nil }
            // As high as the longer of the two, so nothing moves under the pointer.
            ZStack(alignment: .topLeading) {
                ForEach(BranchList.Kind.allCases, id: \.self) { k in
                    Text(Self.about(k, info, moves: !startedHere)).font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).opacity(k == kind ? 1 : 0).accessibilityHidden(k != kind)
                }
            }
            .padding(.horizontal, 10)
            buttons("Create", off: BranchList.name(typed).isEmpty)
        }
    }

    /// What Create does, in a few short sentences: first what sets the two apart.
    static func about(_ kind: BranchList.Kind, _ i: GitInfo, moves: Bool) -> String {
        let from = i.branch == "HEAD" ? "what is here" : BranchWords.short(i.branch, among: i.names), n = i.changed
        let some = n == 1 ? "Your 1 change" : "Your \(n) changes"
        if kind == .branch { return "Stays in this folder. Starts from \(from)." + (n > 0 ? " \(some) come\(n == 1 ? "s" : "") along." : "") }
        return "Makes a second folder, so two chats can work at once. Starts from \(from). " + (moves ? "This chat moves there." : "A new chat opens there.") + (n > 0 ? " \(some) stay\(n == 1 ? "s" : "") here." : "")
    }

    private func apart(_ branch: String, _ why: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Open \(BranchWords.short(branch, among: info.names)) in its own folder?").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text1)
                .lineLimit(2).padding(.horizontal, 10).padding(.top, 4)
            Text(why).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 10)
            buttons("Open", off: false).padding(.top, 2)
        }
    }

    private func buttons(_ title: String, off: Bool) -> some View {
        HStack(spacing: 6) {
            Spacer()
            Button("Cancel") { (step, typed, error) = (.list, "", nil) }.buttonStyle(SoftButtonStyle()).keyboardShortcut(.cancelAction)
            Button(title, action: go).buttonStyle(InkButtonStyle(height: 24)).disabled(off).keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 2).padding(.bottom, 2)
    }

    /// Asked for before macOS has put the view in its window, the keys go nowhere: asked again until they are there.
    private func take(_ k: Keys) async {
        for _ in 0..<20 where !Task.isCancelled {
            focus = k
            try? await Task.sleep(for: .milliseconds(40))
            if focus == k { return }
        }
    }

    // MARK: what a click does

    /// The session has a conversation, so it stays in its folder; a new one opens elsewhere instead.
    var startedHere: Bool { session.engineId != nil || session.rowCount > 0 }

    /// The checkouts a chat is at work in. Git names a folder by its real path; a chat may be in it by a link's.
    var busy: Set<String> {
        let at = sessions.sessions.filter(\.state.busy).map { Git.realPath($0.cwd) }
        return Set(info.worktrees.map(\.path).filter { w in at.contains { $0 == w || $0.hasPrefix(w + "/") && GitPlace.info($0)?.root ?? w == w } })
    }

    private func pick(_ b: GitInfo.Branch) async {
        if busy.contains(info.root) { step = .apart(b.name, why: "A chat is working in this folder, so it can't switch now."); return }
        if info.changed > 0 { step = .apart(b.name, why: "This folder has \(BranchWords.changes(info.changed)) that \(info.changed == 1 ? "is" : "are") not committed, so it can't switch now."); return }
        working = true
        let r = await Git.run(["switch", b.name], in: info.root, timeout: 30)
        working = false
        if !r.ok { error = r.err.trimmed.clipped(240); return }
        session.append(.note("Switched this folder to branch \(b.name)"))
        await reload()
        done()
    }

    private func create(_ kind: BranchList.Kind, _ typed: String) async {
        let name = BranchList.name(typed)
        guard !name.isEmpty, !working else { return }
        error = BranchList.taken(name, kind, info)
        guard error == nil else { return }
        working = true
        defer { working = false }
        guard await Git.run(["check-ref-format", "--branch", name], in: info.root, timeout: 10).ok else { error = "“\(name)” can't be a branch's name."; return }
        switch kind {
        case .branch:
            if busy.contains(info.root) { error = "A chat is working in this folder. Wait for it, or choose Worktree."; return }
            let r = await Git.run(["switch", "-c", name], in: info.root, timeout: 30)
            if !r.ok { error = r.err.trimmed.clipped(240); return }
            session.append(.note("Made branch \(name) and switched this folder to it"))
            await reload()
            done()
        case .worktree:
            let folder = await Git.copiesFolder(root: info.main)
            let path = (folder as NSString).appendingPathComponent(name.replacingOccurrences(of: "/", with: "-"))
            guard !FileManager.default.fileExists(atPath: path) else { error = "\(Paths.tilde(path)) is there already."; return }
            let r = await Git.run(info.names.contains(name) ? ["worktree", "add", path, name] : ["worktree", "add", "-b", name, path], in: info.root, timeout: 120)
            if !r.ok { error = r.err.trimmed.clipped(240); return }
            openWorktree(path)
        }
    }

    /// Before the first message the session moves there; after it, a new session opens there (a conversation
    /// can't change folders).
    private func openWorktree(_ path: String) {
        if startedHere {
            let s = sessions.create(provider: session.provider, cwd: path)
            s.config.model = session.config.model
            s.config.effort = session.config.effort
            s.config.agents = session.config.agents          // Ultra was an effort once; now it is Max with Agents
            model.selection = .session(s.id)
        } else {
            session.cwd = path
            sessions.save()
        }
        done()
    }
}

/// Branch or worktree: the Mac's own switch, with the signs the list has. SwiftUI's shows a sign or a word, not both.
private struct KindSwitch: NSViewRepresentable {
    let kind: BranchList.Kind
    let first: Bool
    let pick: (BranchList.Kind) -> Void

    final class Target: NSObject {
        var pick: (BranchList.Kind) -> Void = { _ in }
        @MainActor @objc func act(_ c: NSSegmentedControl) { BranchList.Kind(rawValue: c.selectedSegment).map(pick) }
    }
    func makeCoordinator() -> Target { Target() }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let all = BranchList.Kind.allCases
        let c = NSSegmentedControl(labels: all.map(\.word), trackingMode: .selectOne, target: context.coordinator, action: #selector(Target.act))
        c.segmentDistribution = .fillEqually
        for k in all {
            c.setImage(NSImage(systemSymbolName: k.sign, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .medium)), forSegment: k.rawValue)
        }
        c.setAccessibilityLabel("Branch or worktree")
        return c
    }

    func updateNSView(_ c: NSSegmentedControl, context: Context) {
        context.coordinator.pick = pick
        c.selectedSegment = kind.rawValue
        c.setEnabled(!first, forSegment: BranchList.Kind.worktree.rawValue)
        c.setToolTip("Another line of work in this folder", forSegment: 0)
        c.setToolTip(first ? "Possible after the project's first commit" : "A copy of the project in a folder of its own", forSegment: 1)
    }

    func sizeThatFits(_ p: ProposedViewSize, nsView c: NSSegmentedControl, context: Context) -> CGSize? {
        CGSize(width: p.width ?? c.intrinsicContentSize.width, height: c.intrinsicContentSize.height)
    }
}

/// A popover over the word it opened from stays there when what is in it gets taller or shorter. macOS keeps its top where
/// it was, so it came off the word, or covered it. `Mark` goes behind the word, `Stays` behind what the popover shows.
@MainActor
final class PopoverWord {
    fileprivate weak var view: NSView?
    fileprivate var frame: NSRect? { view.flatMap { v in v.window?.convertToScreen(v.convert(v.bounds, to: nil)) } }

    struct Mark: NSViewRepresentable {
        let word: PopoverWord
        func makeNSView(context: Context) -> NSView { let v = NSView(); word.view = v; return v }
        func updateNSView(_ v: NSView, context: Context) { word.view = v }
    }

    struct Stays: NSViewRepresentable {
        let word: PopoverWord
        func makeNSView(context: Context) -> V { V(word) }
        func updateNSView(_ v: V, context: Context) {}

        final class V: NSView {
            private let word: PopoverWord
            /// From the word's foot up to the popover's; nil while it isn't over the word.
            private var up: CGFloat?
            private var seen: [NSObjectProtocol] = []
            init(_ word: PopoverWord) { self.word = word; super.init(frame: .zero) }
            required init?(coder: NSCoder) { nil }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                seen.forEach(NotificationCenter.default.removeObserver)
                seen = []
                guard let window else { return }
                func on(_ name: Notification.Name, _ of: Any?, _ act: @escaping @MainActor (V, NSWindow, Any?) -> Void) {
                    seen.append(NotificationCenter.default.addObserver(forName: name, object: of, queue: .main) { [weak self] n in
                        let of = n.object
                        MainActor.assumeIsolated { if let self, let w = self.window { act(self, w, of) } }
                    })
                }
                on(NSPopover.didShowNotification, nil) { me, w, of in
                    guard let p = of as? NSPopover, p.contentViewController?.view.window === w else { return }
                    me.hold(w)
                    p.animates = false          // one step, not a slide on which its arrow is off the word
                }
                on(NSWindow.didResizeNotification, window) { me, w, _ in
                    guard let up = me.up, let at = me.word.frame, abs(w.frame.minY - at.minY - up) > 0.5 else { return }
                    w.setFrameOrigin(NSPoint(x: w.frame.minX, y: at.minY + up))
                }
                // With Reduce Motion the popover is there at once, before this view is in it, and that message is over.
                DispatchQueue.main.async { [weak self] in if let self, self.up == nil, let w = self.window, w.isVisible { self.hold(w) } }
            }
            private func hold(_ w: NSWindow) {
                guard let at = word.frame else { return }
                up = w.frame.midY > at.midY ? w.frame.minY - at.minY : nil
            }
            deinit { seen.forEach(NotificationCenter.default.removeObserver) }
        }
    }
}

/// Why a project has no branch under its message box, and the one thing to do about it.
struct NoGitPanel: View {
    /// The project's own, also for a chat that works in a folder inside it.
    let folder: String
    var reload: () async -> Void
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("This project doesn't use Git yet").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text1)
            Text("Git keeps earlier versions of your files, and lets several chats work at once, each on a copy of its own.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).font(.system(size: 12)).foregroundStyle(Theme.failed).fixedSize(horizontal: false, vertical: true) }
            Button("Set Up Git") {
                Task {
                    let r = await Git.run(["init", "-q"], in: folder, timeout: 20)
                    if r.ok { await reload() } else { error = r.err.trimmed.clipped(240) }
                }
            }
            .buttonStyle(InkButtonStyle(height: 24)).padding(.top, 4)
            .help("Your files stay as they are, and nothing leaves this Mac")
        }
        .padding(14)
        .frame(width: 280, alignment: .leading)
    }
}
