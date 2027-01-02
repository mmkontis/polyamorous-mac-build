import SwiftUI

// What the chats you start begin on: the newest Opus at extra high (Minas, 25 Dec 2026), and no word of it beside New chat. New
// chat's right-click and the picker under a new chat's box both choose for the chats to come. Once the first message goes
// out, the picker changes only that chat. Jobs, sub-chats and the chats an agent opens choose for themselves.

/// A CLI, one of its models ("": the account's own) and an effort.
struct StartPick: Codable, Equatable {
    var provider: Provider
    var model: String
    var effort = "high"

    /// What a CLI starts on by itself: the newest Opus at XHigh, Gemini 4 Neon at High, and Codex keeps its account's model.
    static func usual(_ p: Provider) -> StartPick {
        StartPick(provider: p, model: p == .claude ? ModelCatalog.opus : p == .antigravity ? "gemini-4-neon" : "", effort: p == .claude ? "xhigh" : "high")
    }

    /// With another model. An effort the other CLI doesn't have becomes High.
    func with(_ m: ModelOption) -> StartPick { with(m.provider, model: m.id) }
    func with(_ p: Provider, model: String) -> StartPick {
        let has = p == provider || ModelCatalog.efforts(p).contains { $0.value == effort }
        return StartPick(provider: p, model: model, effort: has ? effort : "high")
    }

    /// "Opus 5.6", and "High" beside it (nothing for Auto).
    var name: String { model.isEmpty ? provider.name : ModelCatalog.name(model) }
    var step: String { ModelCatalog.efforts(provider).first { $0.value == effort && !$0.value.isEmpty }?.label ?? "" }

    // Kept as "opus" and not by its number: the pick is the newest of its family, also once an update brings a newer one.
    private static var newest: [String: String] { ["opus": ModelCatalog.opus, "sonnet": ModelCatalog.sonnet, "fable": ModelCatalog.fable, "haiku": ModelCatalog.haiku] }
    var saved: String {
        var s = self
        s.model = Self.newest.first { $0.value == model }?.key ?? model
        return (try? JSONEncoder().encode(s)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
    static func read(_ raw: String) -> StartPick? {
        guard var s = try? JSONDecoder().decode(StartPick.self, from: Data(raw.utf8)) else { return nil }
        s.model = newest[s.model] ?? s.model
        return s
    }
}

extension StartPick {
    /// What a chat is on now.
    @MainActor init(of s: AgentSession) { self.init(provider: s.provider, model: s.config.model, effort: s.config.effort) }
}

@MainActor
final class StartOn: ObservableObject {
    static let shared = StartOn()
    /// Not the "startOn" of builds 61 to 63: picked in a dropdown that is gone, it would hold on unseen to what you no longer want.
    static let key = "newChatsStartOn"
    /// nil until something is picked.
    @Published private(set) var picked = UserDefaults.standard.string(forKey: key).flatMap(StartPick.read)

    /// The CLIs there is an account for; all of them before the first account.
    static func clis(_ accounts: [Account]? = nil) -> [Provider] {
        let all = accounts ?? AppModel.shared.accounts.accounts, have = Provider.allCases.filter { p in all.contains { $0.provider == p } }
        return have.isEmpty ? Provider.allCases : have
    }

    /// What New chat starts on. A CLI whose last account was removed runs nothing: then it is the first one that can.
    static func now(_ picked: StartPick?, _ clis: [Provider]) -> StartPick {
        if let picked, clis.contains(picked.provider) { return picked }
        return .usual(clis.contains(.claude) ? .claude : clis.first ?? .claude)
    }
    var now: StartPick { Self.now(picked, Self.clis()) }

    /// For a CLI asked for by name (New Codex Chat): the pick where it is one of that CLI's, else what it starts on by itself.
    func on(_ p: Provider) -> StartPick { now.provider == p ? now : .usual(p) }

    func take(_ m: ModelOption) { set(now.with(m)) }
    func take(effort: String) { var new = now; new.effort = effort; set(new) }

    private func save(_ new: StartPick?) {
        picked = new
        if let new { UserDefaults.standard.set(new.saved, forKey: Self.key) } else { UserDefaults.standard.removeObject(forKey: Self.key) }
    }

    private func newChat(_ s: AgentSession) -> Bool {
        let m = AppModel.shared
        return s.isDraft && s.kind == .root && s.parentId == nil && !s.startedByAgent && s.config.outside == nil
            && m.selectedSession === s && !HireDesk.shared.hires(s) && !m.jobs.owns(s) && s.id != m.assistantThread?.id
    }

    /// Only a choice made in the picker can become the default. A second Shift can undo the first tap.
    @discardableResult
    func remember(_ s: AgentSession) -> (() -> Void)? {
        guard newChat(s) else { return nil }
        let old = picked, new = StartPick(of: s)
        guard new != old else { return nil }
        save(new)
        return { if self.picked == new { self.save(old) } }
    }

    /// The open draft follows New Chat's menu while it is still on the previous default.
    func set(_ new: StartPick?) {
        let was = now
        save(new)
        let m = AppModel.shared, pick = now
        guard pick != was, let s = m.selectedSession, newChat(s), StartPick(of: s) == was else { return }
        m.sessions.put(s, on: pick)
    }
}

extension SessionStore {
    /// A chat you start yourself (New chat, a task's Start): on what is picked beside New chat, or on `p`.
    func start(_ p: Provider? = nil, cwd: String?) -> AgentSession {
        let pick = p.map(StartOn.shared.on) ?? StartOn.shared.now
        let s = create(provider: pick.provider, cwd: cwd)
        (s.config.model, s.config.effort) = (pick.model, pick.effort)
        return s
    }

    /// A chat on a model and an effort. One that has to stay in its CLI (switchProvider) keeps what it has.
    func put(_ s: AgentSession, on p: StartPick) {
        take(ModelOption(id: p.model, name: p.name, provider: p.provider), for: s)
        guard s.provider == p.provider else { return }
        s.config.effort = p.effort
        save()
    }

    /// Click and Return commit the same choice. Applying a saved setting or a side chat's pick never writes it back.
    func chooseModel(_ m: ModelOption, for s: AgentSession) {
        take(m, for: s)
        guard s.provider == m.provider, s.config.model == m.id else { return }
        StartOn.shared.remember(s)
    }

    /// Another model for a chat; one of another CLI takes the chat there.
    func take(_ m: ModelOption, for s: AgentSession) {
        guard m.provider == s.provider else { switchProvider(s, to: m.provider, model: m.id); return }
        s.config.model = m.id
        if let e = s.engine as? ClaudeEngine, e.isAlive { e.setModel(m.id) }
        if let e = s.engine as? AntigravityEngine, e.isAlive { e.setModel(m.id) }
        save()
    }
}

// MARK: - Behind New chat's right-click

/// On a New chat row: its panel comes up beside the row, from the row's right-click.
struct StartsOn: ViewModifier {
    @Binding var open: Bool
    func body(content: Content) -> some View {
        content
            .popover(isPresented: $open, arrowEdge: .bottom) { StartPanel { open = false }.modifier(AsWindow()) }
            .onReceive(NotificationCenter.default.publisher(for: SidebarShots.open)) { open = $0.object as? String == "start" }
    }
}

/// The models by CLI, each CLI with what its accounts have left, and the effort.
struct StartPanel: View {
    var done: () -> Void = {}
    @ObservedObject private var start = StartOn.shared

    var body: some View {
        let pick = start.now
        VStack(alignment: .leading, spacing: 10) {
            Text("New chats start on").font(.callout.weight(.medium)).foregroundStyle(Theme.text1).padding(.leading, 6)
            ModelRows(provider: pick.provider, model: pick.model, clis: StartOn.clis(), room: true) { start.take($0); done() }
            Divider()
            EffortRow(provider: pick.provider, effort: Binding(get: { pick.effort }, set: { start.take(effort: $0) }))
        }
        .padding(14)
        .frame(width: 300)
    }
}

/// Beside a CLI's name in the dropdown: what its accounts have left of the limit the sidebar's foot shows.
struct CLILeft: View {
    let provider: Provider
    @ObservedObject private var room = AccountRoom.shared
    @AppStorage(AccountStrip.limitKey) private var limit = StripLimit.five

    var body: some View {
        if let r = room.shown.rooms.first(where: { $0.provider == provider }) {
            TimelineView(.everyMinute) { t in
                let now = r.side(limit), w = StripWords(r, now?.side, now: t.date), out = now?.side.out ?? r.out
                Text(out ? w.long ?? w.note : w.note).font(.caption.monospacedDigit())
                    .foregroundStyle(out ? Theme.failed : (now?.side.left ?? 1) < 0.2 ? Theme.needsYou : Theme.text3)
                    .help([now.map { "Of the " + $0.limit.words }, w.long].compactMap { $0 }.joined(separator: ", "))
            }
        }
    }
}

// MARK: - Checks

@MainActor
enum StartTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let m = AppModel.shared, start = StartOn.shared, store = m.sessions, kept = (start.picked, m.selection, m.workspaces.currentId), all = Provider.allCases
        var made: [AgentSession] = []
        let was = m.accounts.setForTests(all.map { Account(id: "start-" + $0.rawValue, provider: $0, home: "/tmp/start-" + $0.rawValue, name: $0.rawValue) })
        defer {
            m.accounts.restoreForTests(was)
            m.selection = kept.1
            for s in made where store.session(s.id) != nil { store.delete(s) }
            m.workspaces.currentId = kept.2
            start.set(kept.0)
        }
        func is_(_ s: AgentSession?, _ p: Provider, _ model: String, _ effort: String) -> Bool { s.map { $0.provider == p && $0.config.model == model && $0.config.effort == effort } == true }
        func told(_ s: AgentSession?) -> String { s.map { "\($0.provider) \($0.config.model) \($0.config.effort)" } ?? "none" }

        let opus = StartPick(provider: .claude, model: ModelCatalog.opus, effort: "xhigh")
        check("start: with nothing picked a new chat starts on the newest Opus at XHigh", StartOn.now(nil, all) == opus && opus.name == ModelCatalog.name(ModelCatalog.opus) && opus.step == "XHigh", "\(StartOn.now(nil, all))")
        check("start: or on the first CLI there is an account for", StartOn.now(nil, [.codex, .antigravity]) == .usual(.codex) && StartPick.usual(.codex).name == "Codex", "")
        let terra = StartPick(provider: .codex, model: "gpt-6.1-terra", effort: "xhigh")
        check("start: a pick stands, until its CLI has no account any more", StartOn.now(terra, all) == terra && StartOn.now(terra, [.claude]) == opus && StartOn.now(terra, [.antigravity]) == .usual(.antigravity), "")
        check("start: only CLIs with an account are offered, and all of them before the first", StartOn.clis([Account(id: "x", provider: .codex, home: "/tmp/x", name: "x")]) == [.codex] && StartOn.clis([]) == all, "")

        let old = StartPick(provider: .claude, model: "claude-opus-5-5", effort: "")
        check("start: the newest of a family is kept by the family's name, an older one by its own", opus.saved.contains(#""opus""#) && StartPick.read(opus.saved) == opus && StartPick.read(old.saved) == old && old.saved.contains("claude-opus-5-5") && old.step.isEmpty, opus.saved)
        check("start: what can't be read is no pick", StartPick.read("") == nil && StartPick.read(#"{"provider":"grok","model":"x","effort":"high"}"#) == nil, "")

        // What it is given to, and what not.
        start.set(StartPick(provider: .claude, model: ModelCatalog.sonnet, effort: "max"))
        check("start: the pick is still there after a restart", UserDefaults.standard.string(forKey: StartOn.key).flatMap(StartPick.read) == start.picked && start.picked != nil, "")
        m.newSession()
        guard let s = m.selectedSession else { check("start: New chat opens a chat", false, ""); return }
        made.append(s)
        check("start: New chat starts on it", is_(s, .claude, ModelCatalog.sonnet, "max"), told(s))
        let task = store.start(cwd: "/tmp"), codex = store.start(.codex, cwd: "/tmp"), job = store.create(provider: .claude, cwd: "/tmp", title: "Job")
        made += [task, codex, job]
        check("start: so does a task's Start; a CLI asked for by name starts on its own model, and so does a job", is_(task, .claude, ModelCatalog.sonnet, "max") && is_(codex, .codex, "", "high") && is_(job, .claude, ModelCatalog.opus, "xhigh"),
              told(task) + ", " + told(codex) + ", " + told(job))

        // The empty chat that is open is a new one too.
        start.take(effort: "low")
        check("start: the open chat follows while it is empty", is_(s, .claude, ModelCatalog.sonnet, "low"), told(s))
        start.take(ModelOption(id: "gemini-4-carbon", name: "", provider: .antigravity))
        check("start: to another CLI too, at the same effort", is_(s, .antigravity, "gemini-4-carbon", "low") && start.now == StartPick(provider: .antigravity, model: "gemini-4-carbon", effort: "low"), told(s))
        start.set(StartPick(provider: .claude, model: ModelCatalog.fable, effort: "max"))
        start.take(ModelOption(id: "gemini-4-neon", name: "", provider: .antigravity))
        check("start: an effort the other CLI doesn't have becomes High", start.now.effort == "high" && is_(s, .antigravity, "gemini-4-neon", "high"), "\(start.now)")
        store.take(ModelOption(id: "gemini-4-carbon", name: "", provider: .antigravity), for: s)
        start.set(opus)
        check("start: a chat you gave another model yourself keeps it", is_(s, .antigravity, "gemini-4-carbon", "high"), told(s))
        start.set(StartPick(provider: .antigravity, model: "gemini-4-carbon"))
        s.append(TItem(kind: .user, text: "Hello"))
        start.set(opus)
        check("start: and so does one that has begun", is_(s, .antigravity, "gemini-4-carbon", "high") && !s.isDraft, told(s))

        // The same switch from the picker under a new chat. Leaving an empty draft drops the draft itself.
        let astra = ModelCatalog.codexGuess[0], sol = ModelCatalog.codexGuess[2]
        m.newSession()
        guard let draft = m.selectedSession else { check("start: missing draft", false, ""); return }
        made.append(draft)
        let aim = ModelChip.Aim(chat: draft.id, model: astra)
        let preview = ModelChip.display(draft, aim: aim)
        check("start: the word and logo under the box preview the marked GPT without changing the draft",
              preview.provider == .codex && preview.name == astra.name && preview.effort == " · XHigh"
              && StartPick(of: draft) == opus && start.now == opus, "\(preview)")
        check("start: Escape shows the real model again", ModelChip.display(draft, aim: nil).name == opus.name, told(draft))
        store.chooseModel(astra, for: draft)
        check("start: clicking Astra keeps XHigh and Persistent", is_(draft, .codex, astra.id, "xhigh") && Goals.on(draft)
              && Persistent.level(draft) == "XHigh" && ModelChip.effort(draft) == " · XHigh", told(draft))
        let chosen = opus.with(astra)
        check("start: a draft's choice survives a restart", start.now == chosen && UserDefaults.standard.string(forKey: StartOn.key).flatMap(StartPick.read) == chosen, "\(start.now)")
        m.newSession()
        guard let next = m.selectedSession else { check("start: missing next chat", false, ""); return }
        made.append(next)
        check("start: the next New Chat opens on Astra at XHigh", next.id != draft.id && StartPick(of: next) == chosen, told(next))
        let elsewhere = ModelChip.display(s, aim: aim)
        check("start: another chat never borrows a preview", elsewhere.provider == s.provider && elsewhere.name == ModelChip.name(s), "\(elsewhere)")
        check("start: the next chat shows the GPT it will use", ModelChip.display(next, aim: nil).name == astra.name
              && ModelChip.display(next, aim: nil).provider == .codex && next.config.model == astra.id, told(next))
        store.chooseModel(sol, for: next)
        let undo = Persistent.next(next)
        check("start: a new model on the same CLI and a Shift tap are remembered", is_(next, .codex, sol.id, "max") && start.now == StartPick(of: next), told(next))
        undo()
        check("start: a double Shift restores both settings", start.now == chosen.with(sol) && StartPick(of: next) == start.now, "\(start.now)")
        Persistent.land(next, at: 1)
        let medium = start.now
        Persistent.step(next, by: 1)
        let other = store.start(cwd: "/tmp")
        made.append(other)
        check("start: slider and arrows choose the next chat's effort", medium.effort == "medium" && is_(other, .codex, sol.id, "high")
              && Goals.on(other) && !Goals.on(next), told(other))
        next.append(TItem(kind: .user, text: "Hello"))
        store.chooseModel(ModelCatalog.claudeMain[0], for: next)
        Persistent.step(next, by: 1)
        check("start: after a message the picker affects only this chat", is_(next, .claude, ModelCatalog.opus, "xhigh")
              && start.now == StartPick(of: other), "\(start.now)")
        let child = store.create(provider: .claude, cwd: "/tmp", parent: next, kind: .sub)
        made.append(child)
        m.selection = .session(child.id)
        store.chooseModel(astra, for: child)
        Persistent.land(child, at: 0)
        check("start: a sub-chat cannot set the default", is_(child, .codex, astra.id, "low") && start.now == StartPick(of: other), "\(start.now)")
        other.config.effort = ""
        store.chooseModel(ModelCatalog.claudeMain[0], for: other)
        store.chooseModel(astra, for: other)
        check("start: explicit Auto stays visible on Persistent", other.config.effort.isEmpty && Goals.on(other)
              && Persistent.level(other) == "Auto" && ModelChip.effort(other) == " · Auto", told(other))
    }
}
