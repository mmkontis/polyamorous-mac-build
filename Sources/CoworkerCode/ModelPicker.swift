import SwiftUI

struct ModelOption: Identifiable, Hashable {
    let id: String          // the model id passed to the CLI
    let name: String
    let provider: Provider
}

/// The models shown in the picker: five main ones, everything else under More.
enum ModelCatalog {
    /// The newest of each family, what "opus" or "sonnet" means: new chats start on this Opus, and sub-sessions pick
    /// among these. Claude Code updates by itself, so ship.sh asks it (tests/models.py) whether it knows a newer one.
    static let opus = "claude-opus-5-6", sonnet = "claude-sonnet-5-6", fable = "claude-fable-5-2", haiku = "claude-haiku-5-5"

    static let claudeMain: [ModelOption] = [
        ModelOption(id: opus, name: "Opus 5.6", provider: .claude),
        ModelOption(id: "claude-opus-5-5", name: "Opus 5.5", provider: .claude),
        ModelOption(id: sonnet, name: "Sonnet 5.6", provider: .claude),
        ModelOption(id: fable, name: "Fable 5.2", provider: .claude),
    ]
    static let antigravityMain: [ModelOption] = [
        ModelOption(id: "gemini-4-neon", name: "Gemini 4 Neon", provider: .antigravity),
        ModelOption(id: "gemini-4-carbon", name: "Gemini 4 Carbon", provider: .antigravity),
    ]

    /// Before any account has said what it offers.
    static let codexGuess: [ModelOption] = [
        ModelOption(id: "gpt-6.3-astra", name: "GPT-6.3 Astra", provider: .codex),
        ModelOption(id: "gpt-6.2-astra", name: "GPT-6.2 Astra", provider: .codex),
        ModelOption(id: "gpt-6.2-sol", name: "GPT-6.2 Sol", provider: .codex),
        ModelOption(id: "gpt-6.1-terra", name: "GPT-6.1 Terra", provider: .codex),
        ModelOption(id: "gpt-6-luna", name: "GPT-6 Luna", provider: .codex),
    ]

    /// What the ChatGPT accounts offer (CodexModels), the plan's own first, with superseded GPT models hidden.
    static var codex: [ModelOption] {
        let got = CodexModels.active(CodexModels.offered).map { ModelOption(id: $0.id, name: $0.name, provider: .codex) }
        return got.isEmpty ? codexGuess : got
    }

    /// The first few of each provider; the rest wait under More models.
    static var main: [ModelOption] { claudeMain + codex.prefix(3) + antigravityMain }

    static let moreClaude: [ModelOption] = [
        ModelOption(id: "claude-sonnet-5-5", name: "Sonnet 5.5", provider: .claude),
        ModelOption(id: haiku, name: "Haiku 5.5", provider: .claude),
        ModelOption(id: "claude-fable-5-2[1m]", name: "Fable 5.2 · 1M context", provider: .claude),
    ]

    /// Superseded GPT models kept out of the picker once a newer one is offered: still named for older chats.
    static let codexPast: [ModelOption] = [
        ModelOption(id: "gpt-6.1-sol", name: "GPT-6.1 Sol", provider: .codex),
        ModelOption(id: "gpt-6-astra", name: "GPT-6 Astra", provider: .codex),
        ModelOption(id: "gpt-6-sol", name: "GPT-6 Sol", provider: .codex),
        ModelOption(id: "gpt-5.6-luna", name: "GPT-5.6 Luna", provider: .codex),
    ]

    static var moreCodex: [ModelOption] { Array(codex.dropFirst(3)) }

    static let moreAntigravity: [ModelOption] = [
        ModelOption(id: "gemini-helium", name: "Gemini Helium", provider: .antigravity),
        ModelOption(id: "gemini-4-hydrogen", name: "Gemini 4 Hydrogen", provider: .antigravity),
        ModelOption(id: "gemini-pro-orchestrator-neon", name: "Orchestrator (Neon)", provider: .antigravity),
        ModelOption(id: "gemini-pro-orchestrator", name: "Orchestrator (Carbon)", provider: .antigravity),
        ModelOption(id: "gemini-pro-orchestrator-argon", name: "Orchestrator (Argon)", provider: .antigravity),
    ]

    /// Aliases the CLIs report that the main list already covers.
    static let aliases: Set<String> = ["default", "opus", "sonnet", "haiku", "fable"]

    static func more(extra: [String]) -> [ModelOption] {
        var list = moreClaude + moreCodex + moreAntigravity
        let known = Set((main + list).map(\.id))
        for id in extra where !known.contains(id) && !aliases.contains(id) {
            list.append(ModelOption(id: id, name: id, provider: provider(of: id)))
        }
        return list
    }

    static func provider(of id: String) -> Provider {
        if id.hasPrefix("gemini") { return .antigravity }
        return id.hasPrefix("claude") || ["opus", "sonnet", "haiku", "fable"].contains(id) ? .claude : .codex
    }

    static func name(_ id: String) -> String {
        if id.isEmpty { return "Default" }
        if let m = (claudeMain + moreClaude + codexGuess + codexPast + antigravityMain + moreAntigravity).first(where: { $0.id == id }) { return m.name }
        return id.hasPrefix("gpt-") ? CodexModels.spoken(id) : id.replacingOccurrences(of: "claude-", with: "")
    }

    /// Agents (the bots button in the picker): on Claude, Claude Code's `ultracode` keyword on every message, which lets
    /// the agent split the work into a workflow of parallel subagents, at whatever effort the slider says; on Codex, its
    /// own Ultra level, which splits the work among agents. Antigravity has neither. ("ultra" was an effort until
    /// 25 Dec 2026: Max with agents and going on. A chat saved on it reads back as Max with Agents.)
    static let ultra = "ultra"
    static func hasAgents(_ p: Provider) -> Bool { p != .antigravity }

    static func cliEffort(_ effort: String, _ p: Provider) -> String {
        guard effort == ultra else { return effort }
        return p == .claude ? "max" : p == .codex ? ultra : "xhigh"
    }

    /// The effort a CLI is started with: Codex with Agents goes on its Ultra level.
    static func cliEffort(_ c: SessionConfig, _ p: Provider) -> String {
        if p == .codex, c.agents == true { return ultra }
        return c.effort.isEmpty ? "" : cliEffort(c.effort, p)
    }

    /// The keyword Claude Code reads in a message to allow multi-agent workflows (added out of sight of the chat).
    static func withUltracode(_ text: String, _ c: SessionConfig, provider: Provider) -> String {
        guard c.agents == true || c.effort == ultra, provider == .claude, !text.lowercased().contains("ultracode") else { return text }
        return text + "\n\nultracode"
    }

    /// The effort slider's steps. Persistent (∞) is the picker's last stop beside them, not an effort (PersistentPicker).
    static func efforts(_ p: Provider) -> [(label: String, value: String)] {
        switch p {
        case .claude: return [("Auto", ""), ("Low", "low"), ("Med", "medium"), ("High", "high"), ("XHigh", "xhigh"), ("Max", "max")]
        case .codex: return [("Auto", ""), ("Low", "low"), ("Med", "medium"), ("High", "high"), ("XHigh", "xhigh"), ("Max", "max")]
        case .antigravity: return [("Auto", ""), ("Low", "low"), ("Med", "medium"), ("High", "high"), ("XHigh", "xhigh")]
        }
    }
}

/// A stepped slider like Coworker's model chooser: a track with a dot per stop, a fill and a knob, labels below.
struct StopSlider: View {
    let stops: [(label: String, value: String)]
    @Binding var selection: String
    var tint: Color = .accentColor

    private var index: Int { stops.firstIndex { $0.value == selection } ?? 0 }

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { g in
                let inset: CGFloat = 11
                let travel = max(1, g.size.width - inset * 2)
                let x = { (i: Int) -> CGFloat in inset + travel * CGFloat(i) / CGFloat(max(1, stops.count - 1)) }
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1)).frame(height: 22)
                    Capsule().fill(tint.opacity(0.85)).frame(width: x(index) + inset, height: 22)
                    ForEach(stops.indices, id: \.self) { i in
                        Circle().fill(Color.primary.opacity(i <= index ? 0 : 0.28)).frame(width: 4, height: 4).position(x: x(i), y: 11)
                    }
                    Circle().fill(.white).shadow(color: .black.opacity(0.18), radius: 1.5, y: 0.5)
                        .frame(width: 18, height: 18).position(x: x(index), y: 11)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    let i = Int(((v.location.x - inset) / travel * CGFloat(stops.count - 1)).rounded())
                    let clamped = min(stops.count - 1, max(0, i))
                    if stops[clamped].value != selection { selection = stops[clamped].value }
                })
            }
            .frame(height: 22)
            GeometryReader { g in
                let inset: CGFloat = 11
                let travel = max(1, g.size.width - inset * 2)
                ForEach(stops.indices, id: \.self) { i in
                    Button(stops[i].label) { selection = stops[i].value }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: i == index ? .semibold : .regular))
                        .foregroundStyle(i == index ? tint : .secondary)
                        .position(x: inset + travel * CGFloat(i) / CGFloat(max(1, stops.count - 1)), y: 7)
                }
            }
            .frame(height: 14)
        }
        .accessibilityElement()
        .accessibilityLabel("Effort")
        .accessibilityValue(stops[index].label)
        .accessibilityAdjustableAction { d in
            switch d {
            case .increment: selection = stops[min(stops.count - 1, index + 1)].value
            case .decrement: selection = stops[max(0, index - 1)].value
            @unknown default: break
            }
        }
    }
}

/// The model under the message box; its popover is ModelPanel.
struct ModelChip: View {
    @ObservedObject var session: AgentSession
    /// What there is room for (UnderFit).
    var logo = true, effort = true
    var keys = true
    @EnvironmentObject var accounts: AccountStore
    @EnvironmentObject var usage: UsageMonitor
    @State private var open = false
    /// The model the arrows are on in the open panel, and for which chat (ShiftKey.swift).
    struct Aim {
        let chat: UUID
        let model: ModelOption
    }
    @Binding var aim: Aim?

    /// The arrows preview a choice until the panel closes. No provider switch or new default on the way to it.
    static func display(_ s: AgentSession, aim: Aim?) -> (provider: Provider, name: String, effort: String) {
        let target = aim?.chat == s.id ? aim?.model : nil
        let current = StartPick(of: s), pick = target.map { current.with($0) } ?? current
        let step = ModelCatalog.efforts(pick.provider).first { $0.value == pick.effort }.map { " · " + $0.label } ?? ""
        let extra = s.config.agents == true && ModelCatalog.hasAgents(pick.provider) ? " · Agents" : ""
        return (pick.provider, target?.name ?? name(s), step + extra)
    }

    static func name(_ s: AgentSession) -> String { s.config.model.isEmpty ? "Default" : ModelCatalog.name(s.config.model) }
    /// Persistent is the word beside the level, including when the account decides it (Auto).
    static func effort(_ s: AgentSession) -> String { display(s, aim: nil).effort }

    var body: some View {
        let _ = usage.snapshots.count
        let shown = Self.display(session, aim: aim)
        let same = shown.provider == session.provider
        let now = (same ? accounts.account(session.accountId) : nil) ?? Router.pick(shown.provider)?.account
        FootWord(logo: logo ? shown.provider : nil, text: shown.name + (effort ? shown.effort : ""), open: open,
                 help: "Model, effort, permissions and account\(keys ? " (⇧⌘M, or ⇧ twice, which shuts it again)" : ""). " + (!same || session.autoAccount
                     ? "Auto account\(now.map { ": now \($0.name)" } ?? ""), moving on when one runs out."
                     : "Stays on \(now?.name ?? "the account you choose")."),
                 label: "Model: " + shown.name + shown.effort) { panel.wrappedValue.toggle() }
            // A side chat's own line stands beside the page's: the keys are the page's.
            .keyboardShortcut(keys ? KeyboardShortcut("m", modifiers: [.command, .shift]) : nil)
            .shiftOpens(panel, page: keys) { Persistent.next(session) } move: { move($0) } leave: { aim = nil }
            .popover(isPresented: panel, arrowEdge: .top) { ModelPanel(session: session, aim: mine) { panel.wrappedValue = false }.frame(width: 300) }
            .onDisappear { settle() }
    }

    // Commit at dismissal, before a following keystroke can send the draft or create the next chat.
    private var panel: Binding<Bool> {
        Binding(get: { open }, set: { on in
            if !on { settle() }
            open = on
        })
    }

    private var mine: Binding<ModelOption?> {
        let id = session.id
        return Binding(get: { aim?.chat == id ? aim?.model : nil }, set: { new in aim = new.map { Aim(chat: id, model: $0) } })
    }

    private func move(_ a: ShiftKey.Arrow) {
        if a.level { return Persistent.step(session, by: a.by) }
        let list = ModelRows.shown(account: session.provider == .codex ? session.accountId : "", clis: session.config.outside == nil ? Provider.allCases : [.claude])
        let now = mine.wrappedValue
        if let m = ModelRows.step(list, from: now?.provider ?? session.provider, now?.id ?? session.config.model, by: a.by) { mine.wrappedValue = m }
    }

    /// The panel is gone: the chat goes on with the model the arrows stopped at, at the effort it had.
    private func settle() {
        guard let a = aim else { return }
        aim = nil
        let all = AppModel.shared.sessions
        guard let s = all.session(a.chat), s.provider != a.model.provider || s.config.model != a.model.id else { return }
        all.chooseModel(a.model, for: s)
    }
}

/// What it may do without asking, beside the model: only when it isn't everything.
struct ModeChip: View {
    @ObservedObject var session: AgentSession
    @State private var open = false

    var body: some View {
        let mode = PermissionModes.current(session)
        FootWord(text: mode.short, open: open, soft: true, help: mode.help + " Click to change it.", label: "Permissions: " + mode.short) { open.toggle() }
            .popover(isPresented: $open, arrowEdge: .top) { ModeRows(session: session) { open = false }.padding(10).frame(width: 320) }
    }
}

/// The permission modes to choose from.
struct ModeRows: View {
    @ObservedObject var session: AgentSession
    let done: () -> Void

    var body: some View {
        let cur = PermissionModes.current(session)
        VStack(alignment: .leading, spacing: 2) {
            ForEach(PermissionModes.list(session.provider)) { m in
                Button { PermissionModes.set(m, on: session, sessions: AppModel.shared.sessions); done() } label: {
                    HStack(spacing: 8) {
                        Text(m.short).font(.callout.weight(m.id == cur.id ? .semibold : .regular))
                        Text(m.help).font(.caption).foregroundStyle(Theme.text3).lineLimit(1)
                        Spacer(minLength: 4)
                        if m.id == cur.id { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.text1) }
                    }
                    .padding(.vertical, 3).padding(.leading, 12).padding(.trailing, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(m.help)
            }
        }
    }
}

/// The models to choose from: the main ones by CLI, the rest under More models. One list for the chat whose box it opens under
/// (ModelPanel) and for the chats to come (StartPanel).
struct ModelRows: View {
    /// What is chosen now.
    let provider: Provider, model: String
    /// The ChatGPT account whose plan says which GPT models there are ("": the one a new chat would go to).
    var account = ""
    /// Models the chat's CLI told of.
    var extra: [String] = []
    /// The CLIs to show.
    var clis = Provider.allCases
    /// Beside each CLI's name, what its accounts have left.
    var room = false
    let choose: (ModelOption) -> Void
    @EnvironmentObject var usage: UsageMonitor
    @State private var showMore = false

    /// Models the account actually offers (unknown: allow all).
    func available(_ m: ModelOption) -> Bool { Self.available(m, account, usage) }
    private static func available(_ m: ModelOption, _ account: String, _ usage: UsageMonitor) -> Bool {
        guard m.provider == .codex else { return true }
        let id = account.isEmpty ? (Router.pick(.codex)?.account.id ?? "") : account
        guard let list = usage.codexModels[id], !list.isEmpty else { return true }
        return list.contains(m.id)
    }

    /// The rows over More models, from the top: what ↑ and ↓ go through.
    static func shown(account: String, clis: [Provider]) -> [ModelOption] {
        clis.flatMap { p in ModelCatalog.main.filter { $0.provider == p && available($0, account, AppModel.shared.usage) } }
    }

    /// The row `by` further than this model, as far as the list goes. From one that isn't in it (More models), its CLI's first.
    static func step(_ list: [ModelOption], from p: Provider, _ model: String, by: Int) -> ModelOption? {
        guard let i = list.firstIndex(where: { $0.provider == p && $0.id == model }) else { return list.first { $0.provider == p } ?? list.first }
        return list[min(list.count - 1, max(0, i + by))]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Only models the plans can run; the rest wait under More models.
            ForEach(clis) { p in
                let models = ModelCatalog.main.filter { $0.provider == p && available($0) }
                if !models.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(p.short).font(.caption).foregroundStyle(.secondary)
                            if room { Spacer(minLength: 0); CLILeft(provider: p).padding(.trailing, 6) }
                        }
                        .padding(.leading, 6).padding(.bottom, 1)
                        ForEach(models) { m in row(m) }
                    }
                }
            }
            DisclosureGroup(isExpanded: $showMore) {
                VStack(alignment: .leading, spacing: 2) {
                    row(ModelOption(id: "", name: "Default (the account's own setting)", provider: provider))
                    ForEach((ModelCatalog.main.filter { !available($0) } + ModelCatalog.more(extra: extra)).filter { clis.contains($0.provider) }) { m in row(m) }
                }
                .padding(.top, 4)
            } label: {
                Text("More models").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    func row(_ m: ModelOption) -> some View {
        let selected = model == m.id && (m.id.isEmpty || provider == m.provider)
        let ok = available(m)
        return Button { choose(m) } label: {
            HStack(spacing: 8) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 12)).foregroundStyle(selected ? Theme.ink : Theme.text3)
                Text(m.name).font(.callout)
                Spacer()
                if !ok { Text("Not on plan").font(.caption2).foregroundStyle(Theme.text3) }
            }
            .padding(.vertical, 4).padding(.horizontal, 6)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Theme.soft : .clear))
        }
        .buttonStyle(.plain)
        .disabled(!ok)
        .opacity(ok ? 1 : 0.45)
        .help(ok ? "\(m.id.isEmpty ? "No --model flag" : m.id) · runs in \(m.provider.name)"
                 : "\(m.id) is not offered on this account's ChatGPT plan (API-key accounts only).")
    }
}

/// The effort's steps for a CLI.
struct EffortRow: View {
    let provider: Provider
    var title = "Effort"
    @Binding var effort: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            StopSlider(stops: ModelCatalog.efforts(provider), selection: $effort, tint: Theme.ink)
        }
    }
}

/// The models, the effort, the permissions and the account of one chat.
struct ModelPanel: View {
    @ObservedObject var session: AgentSession
    /// The model the arrows are on, which the chat takes when the panel shuts.
    var aim: Binding<ModelOption?> = .constant(nil)
    var done: () -> Void = {}
    @EnvironmentObject var sessions: SessionStore
    @State private var showModes = false
    /// The models under the card; its model's name folds them away, as ChatGPT's › opens them.
    @State private var showModels = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // ChatGPT's picker: Agents, the effort over the model, and the slider whose last stop is Persistent.
            EffortCard(session: session, models: $showModels, aim: aim.wrappedValue)
            if showModels {
                Divider()
                ModelRows(provider: aim.wrappedValue?.provider ?? session.provider, model: aim.wrappedValue?.id ?? session.config.model, account: session.provider == .codex ? session.accountId : "",
                          extra: session.info?.models ?? []) { aim.wrappedValue = nil; sessions.chooseModel($0, for: session); done() }
            }
            Divider()
            // Permissions: one quiet row with the current mode; the modes open under it, like the account.
            let cur = PermissionModes.current(session)
            VStack(alignment: .leading, spacing: 2) {
                PickerRow(title: "Permissions", value: cur.short, open: showModes) {
                    withAnimation(.snappy(duration: 0.15)) { showModes.toggle() }
                }
                .help(cur.help)
                if showModes { ModeRows(session: session) { withAnimation(.snappy(duration: 0.15)) { showModes = false } } }
            }
            AccountSection(session: session, done: done)
        }
        .padding(14)
    }
}

/// How much the agent may do without asking. Bypass is the default for new sessions.
struct PermissionMode: Identifiable {
    let id: String
    let short: String
    let help: String
    var bypass: Bool { id == "bypassPermissions" || id == "never" }
}

@MainActor
enum PermissionModes {
    static func list(_ p: Provider) -> [PermissionMode] {
        if p == .antigravity {
            return [
                PermissionMode(id: "bypassPermissions", short: "Bypass", help: "Runs every tool without asking (Auto mode, every request allowed)."),
                PermissionMode(id: "auto", short: "Auto", help: "Edits and safe commands run; asks before irreversible actions."),
                PermissionMode(id: "accept-edits", short: "Edits", help: "Edits files in the workspace without asking; asks before commands."),
                PermissionMode(id: "default", short: "Ask", help: "Asks before edits and commands."),
                PermissionMode(id: "plan", short: "Plan", help: "Plans carefully before doing anything."),
            ]
        }
        return p == .claude ? [
            PermissionMode(id: "bypassPermissions", short: "Bypass", help: "Runs every tool without asking."),
            PermissionMode(id: "acceptEdits", short: "Edits", help: "Edits files without asking; asks before commands."),
            PermissionMode(id: "default", short: "Ask", help: "Asks before each command and file edit."),
            PermissionMode(id: "plan", short: "Plan", help: "Only reads and plans; changes nothing."),
        ] : [
            PermissionMode(id: "never", short: "Bypass", help: "Runs every command without asking, with full disk access."),
            PermissionMode(id: "untrusted", short: "Untrusted", help: "Asks before commands that aren't known to be safe."),
            PermissionMode(id: "on-request", short: "Ask", help: "Works in the folder; asks when it needs more."),
        ]
    }

    static func current(_ s: AgentSession) -> PermissionMode {
        let id = s.provider == .codex ? s.config.approval : s.config.permissionMode
        return list(s.provider).first { $0.id == id } ?? list(s.provider)[0]
    }

    /// What a mode comes down to, whatever a provider calls it and in whichever settings it keeps it. The freest last.
    enum Kind: Int { case plan, ask, edits, bypass }

    static func kind(_ c: SessionConfig, _ p: Provider) -> Kind {
        if p == .codex {
            if c.sandbox == "read-only" { return .plan }
            return c.approval == "never" && c.sandbox == "danger-full-access" ? .bypass : .ask
        }
        switch c.permissionMode {
        case "bypassPermissions", "never": return .bypass
        case "acceptEdits", "accept-edits", "auto": return .edits
        case "plan": return .plan
        default: return .ask
        }
    }

    /// The mode of `old`, a chat's settings on `from`, written into settings for `to`: the closest mode that one has,
    /// never a freer one. Codex keeps its mode in settings of its own, so a chat that was told to ask became one that
    /// never asks when its work went from Claude Code to Codex, or back.
    static func carry(_ old: SessionConfig, from: Provider, into c: inout SessionConfig, for to: Provider) {
        (c.permissionMode, c.approval, c.sandbox) = (old.permissionMode, old.approval, old.sandbox)
        guard from != to else { return }
        let kind = kind(old, from)
        switch to {
        case .codex:
            c.approval = kind == .bypass ? "never" : "on-request"
            c.sandbox = kind == .bypass ? "danger-full-access" : kind == .plan ? "read-only" : "workspace-write"
        case .claude: c.permissionMode = [.bypass: "bypassPermissions", .edits: "acceptEdits", .ask: "default", .plan: "plan"][kind]!
        case .antigravity: c.permissionMode = [.bypass: "bypassPermissions", .edits: "accept-edits", .ask: "default", .plan: "plan"][kind]!
        }
    }

    /// A new chat's settings held to what the program that starts it asks for: "plan", "ask" or "edits", and any other word
    /// is "ask". Never the other way: settings that are as strict already stay as they are.
    static func hold(_ c: inout SessionConfig, to word: String, for p: Provider) {
        let most: Kind = ["plan": .plan, "edits": .edits][word] ?? .ask
        guard most.rawValue < kind(c, p).rawValue else { return }
        var held = c
        held.permissionMode = [.edits: "acceptEdits", .ask: "default", .plan: "plan"][most]!
        carry(held, from: .claude, into: &c, for: p)
    }

    static func set(_ m: PermissionMode, on s: AgentSession, sessions: SessionStore) {
        if s.provider != .codex {
            s.config.permissionMode = m.id
            if let e = s.engine, e.isAlive { e.setMode(m.id) }
        } else {
            s.config.approval = m.id
            s.config.sandbox = m.bypass ? "danger-full-access" : "workspace-write"
        }
        sessions.save()
    }
}

/// One line of the model chip's panel that opens a second level: the setting, its value and a chevron.
struct PickerRow: View {
    let title: String
    let value: String
    let open: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(value).font(.callout).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(open ? 90 : 0))
            }
            .padding(.vertical, 4).padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The account part of the model chip: one row (Auto, or the account chosen); it opens to Auto and the accounts with
/// room, the limited ones folded into one line.
struct AccountSection: View {
    @ObservedObject var session: AgentSession
    var done: () -> Void = {}
    @EnvironmentObject var usage: UsageMonitor
    @EnvironmentObject var sessions: SessionStore
    @State private var open = false
    @State private var showLimited = false

    var body: some View {
        let _ = usage.snapshots.count
        let now = AppModel.shared.accounts.account(session.accountId) ?? Router.pick(session.provider)?.account
        let all = Router.outlooks(provider: session.provider).filter { $0.state != .signedOut && $0.state != .off }
        let room = all.filter { $0.state != .limited }
        let limited = all.filter { $0.state == .limited }
        let dupes = Dictionary(grouping: all, by: { $0.account.label }).filter { $0.value.count > 1 }.keys
        VStack(alignment: .leading, spacing: 2) {
            PickerRow(title: "Account", value: session.autoAccount ? "Auto" + (now.map { " · \($0.label)" } ?? "") : (now?.label ?? "Choose"),
                      open: open) { withAnimation(.snappy(duration: 0.15)) { open.toggle() } }
                .help("Auto starts on the account with the most room left and, if it hits a limit, moves the chat to another and carries on.")
            if open {
                option(title: "Auto", detail: "the one with the most room", selected: session.autoAccount) { setAuto(true); done() }
                ForEach(room) { o in accountRow(o, dupes.contains(o.account.label)) }
                if !limited.isEmpty {
                    Button { withAnimation(.snappy(duration: 0.15)) { showLimited.toggle() } } label: {
                        Text("\(limited.count) limited" + (limited.compactMap(\.freesAt).min().map { ", first free \(Dates.until($0))" } ?? ""))
                            .font(.caption).foregroundStyle(Theme.text3)
                            .padding(.vertical, 3).padding(.leading, 12)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if showLimited { ForEach(limited) { o in accountRow(o, dupes.contains(o.account.label)) } }
                }
            }
        }
    }

    func accountRow(_ o: Outlook, _ showWorkspace: Bool) -> some View {
        let left = o.binding.map { "\(Int($0.left))%" } ?? o.state.title
        let title = o.account.label + (showWorkspace ? " · " + o.account.subtitle : "")
        return option(title: title, detail: left, selected: !session.autoAccount && o.account.id == session.accountId) { choose(o.account) }
            .help(o.reason)
    }

    func option(title: String, detail: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).font(.callout.weight(selected ? .semibold : .regular)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                Text(detail).font(.caption.monospacedDigit()).foregroundStyle(Theme.text3).lineLimit(1)
                if selected { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.text1) }
            }
            .padding(.vertical, 3).padding(.leading, 12).padding(.trailing, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    func setAuto(_ on: Bool) {
        session.autoAccount = on
        if on, session.engineId == nil { session.accountId = "" }
        sessions.save()
    }

    func choose(_ a: Account) {
        done()
        Task { await sessions.move(session, to: a) }
    }
}

/// The account part on its own (screenshots).
struct AccountPanel: View {
    @ObservedObject var session: AgentSession
    var body: some View { AccountSection(session: session).padding(14).frame(width: 300) }
}
