import SwiftUI
import Combine

/// Republishes changes of a set of sessions, at most every 0.4 s (streaming text changes them many times a second).
@MainActor
final class RunsWatcher: ObservableObject {
    private var bag: AnyCancellable?
    private var ids: [UUID] = []

    func watch(_ runs: [AgentSession]) {
        guard runs.map(\.id) != ids else { return }
        ids = runs.map(\.id)
        bag = Publishers.MergeMany(runs.flatMap { [$0.objectWillChange.map { _ in () }.eraseToAnyPublisher(), $0.pulse.objectWillChange.map { _ in () }.eraseToAnyPublisher()] })
            .throttle(for: .milliseconds(400), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] in self?.objectWillChange.send() }
    }
}

/// The fan-out compare screen: one card per run (what it did, files changed, time, tests), then Test all, Judge and
/// Merge. Each run's conversation is a tab.
struct CompareView: View {
    let groupId: UUID
    @EnvironmentObject var sessions: SessionStore
    @StateObject private var watcher = RunsWatcher()
    @State private var tab: UUID?

    var body: some View {
        if let g = sessions.fan(groupId) {
            let runs = sessions.runs(g)
            let _ = watcher.watch(runs)
            VStack(spacing: 0) {
                CompareHeader(group: g, runs: runs)
                RunTabs(runs: runs, picked: g.picked, tab: $tab)
                if let id = tab, let run = runs.first(where: { $0.id == id }) {
                    RunPane(session: run).id(run.id)
                } else {
                    CompareBoard(group: g, runs: runs, open: { tab = $0 })
                }
            }
            .background(Color(nsColor: .textBackgroundColor).opacity(0.35))
            .task(id: g.id) {
                // Files change while runs work: re-read them every few seconds while any run is busy.
                await sessions.refreshStats(g)
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    guard let fresh = sessions.fan(groupId) else { return }
                    for r in sessions.runs(fresh) where r.state.busy { await sessions.refreshStats(r, in: fresh) }
                }
            }
        } else {
            EmptyHint(symbol: "square.stack.3d.up", title: "Nothing to compare", detail: "These versions may have been deleted.")
        }
    }
}

struct CompareHeader: View {
    let group: FanGroup
    let runs: [AgentSession]

    var body: some View {
        Text(group.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text1).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 8)
            .modifier(PageTopLine(inset: 20, middle: 20))
            .help(subtitle)
    }

    var subtitle: String {
        let done = runs.filter { RunInfo.finished($0) }.count
        let state = group.preparing ? "making copies of the repo" : "\(done) done"
        return "\(runs.count) versions, \(state)\n\(group.prompt.clipped(600))"
    }
}

struct RunTabs: View {
    let runs: [AgentSession]
    let picked: UUID?
    @Binding var tab: UUID?
    @EnvironmentObject var accounts: AccountStore

    var body: some View {
        HStack(spacing: 2) {
            tabButton(selected: tab == nil, action: { tab = nil }) {
                Text("Compare")
            }
            ForEach(Array(runs.enumerated()), id: \.element.id) { n, r in
                tabButton(selected: tab == r.id, action: { tab = r.id }) {
                    HStack(spacing: 6) {
                        Text("Version \(n + 1)")
                        BusySign(session: r) { EmptyView() }
                        if picked == r.id { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.ink) }
                    }
                }
                .help("\(RunInfo.made(r, accounts))\nOpen its chat")
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.stroke).frame(height: 1) }
    }

    func tabButton<L: View>(selected: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> L) -> some View {
        Button(action: action) {
            label()
                .font(.callout.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Theme.text1 : Theme.text2)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(selected ? Theme.ink : .clear).frame(height: 1.5)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// One run's conversation inside the compare screen, with its own composer.
struct RunPane: View {
    @ObservedObject var session: AgentSession
    var body: some View {
        VStack(spacing: 0) {
            TranscriptView(session: session)
            BannerArea(session: session)
            Composer(session: session)
        }
    }
}

struct CompareBoard: View {
    let group: FanGroup
    let runs: [AgentSession]
    var open: (UUID) -> Void

    var columns: [GridItem] {
        let n = runs.count == 4 ? 2 : min(3, max(1, runs.count))
        return Array(repeating: GridItem(.flexible(minimum: 220), spacing: 12, alignment: .top), count: n)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let note = group.note {
                        Label(note, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                        ForEach(Array(runs.enumerated()), id: \.element.id) { i, r in
                            RunCard(run: r, group: group, index: i, open: { open(r.id) })
                        }
                    }
                    if group.judgeSessionId != nil { VerdictBanner(group: group, runs: runs) }
                    ActionBar(group: group, runs: runs)
                    if let m = group.mergeNote {
                        Label(m, systemImage: group.merged == nil ? "exclamationmark.triangle" : "arrow.triangle.merge")
                            .font(.caption).foregroundStyle(group.merged == nil ? Color.orange : .secondary)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 24).padding(.vertical, 18)
                .frame(maxWidth: 1180)
                .frame(maxWidth: .infinity)
            }
            FanComposer(runs: runs)
        }
    }
}

/// What a run card shows, worked out from the run's own transcript (inherited rows from the parent are skipped).
struct RunInfo {
    var title = ""
    var description = ""
    var points: [String] = []
    var steps = 0
    var model = ""
    var seconds = 0.0
    var turnStart: Date?
    var running = false

    /// Who made it: "Opus 5.5 on minas@…".
    @MainActor static func made(_ run: AgentSession, _ accounts: AccountStore) -> String {
        let m = run.config.model.isEmpty ? (run.info?.model ?? "") : run.config.model
        return [m.isEmpty ? run.provider.name : ModelCatalog.name(m), accounts.account(run.accountId).map { "on " + $0.label }].compactMap { $0 }.joined(separator: " ")
    }

    @MainActor static func own(_ run: AgentSession) -> [TItem] { run.items.filter { $0.meta["inherited"] != "1" } }

    @MainActor static func finished(_ run: AgentSession) -> Bool {
        !run.state.busy && own(run).contains { $0.kind == .result }
    }

    @MainActor init(_ run: AgentSession, preparing: Bool) {
        let own = Self.own(run)
        steps = own.filter { $0.kind == .tool && $0.parent == nil && !Checklist.hides($0) }.count
        let m = run.config.model.isEmpty ? (run.info?.model ?? "") : run.config.model
        model = m.isEmpty ? "Default model" : ModelCatalog.name(m)
        seconds = own.filter { $0.kind == .result }.compactMap { $0.meta["duration"].flatMap(Double.init) }.reduce(0, +)
        running = run.state.busy
        if running { turnStart = own.last { $0.kind == .user }?.at }
        let last = own.last { $0.kind == .assistant && $0.parent == nil && !$0.text.trimmed.isEmpty }
        let (summary, rest) = RunSummary.split(last?.text ?? "")

        if running {
            title = summary.map(\.title).flatMap { $0.isEmpty ? nil : $0 } ?? "Working…"
            description = summary?.description ?? rest.split(separator: "\n").first.map { String($0).trimmed.clipped(140) } ?? ""
            let tools = own.filter { $0.kind == .tool && $0.parent == nil }.suffix(3)
            points = tools.map { t in Self.step(t) + (t.status == "running" ? "…" : "") }
        } else if case .failed(let why) = run.state {
            title = "Stopped with an error"
            description = why.clipped(160)
        } else if let summary, !summary.title.isEmpty {
            title = summary.title
            description = summary.description
            points = summary.points
        } else if let g = RunSummary.guess(rest) {
            title = g.title
            description = g.description
            points = g.points
        } else if run.queued != nil {
            title = "Waiting for an account"
            description = run.banner ?? ""
        } else {
            title = preparing ? "Making its own copy of the repo…" : "Not started"
        }
    }

    /// "Edit · webhooks.ts", "Bash · pnpm test".
    static func step(_ t: TItem) -> String {
        var s = ToolStyle.summary(t)
        if s.contains("/") && !s.contains(" ") { s = (s as NSString).lastPathComponent }
        return ToolStyle.title(t) + (s.isEmpty ? "" : " · " + s.clipped(38))
    }

    func durationText(_ now: Date) -> String {
        var total = seconds
        if running, let t = turnStart { total += max(0, now.timeIntervalSince(t)) }
        let s = Int(total.rounded())
        if s < 60 { return "\(s)s" }
        if s < 3600 { return String(format: "%dm %02ds", s / 60, s % 60) }
        return "\(s / 3600)h \((s % 3600) / 60)m"
    }
}

struct RunCard: View {
    @ObservedObject var run: AgentSession
    let group: FanGroup
    let index: Int
    var open: () -> Void
    @EnvironmentObject var sessions: SessionStore
    @EnvironmentObject var accounts: AccountStore

    var body: some View {
        let info = RunInfo(run, preparing: group.preparing)
        let picked = group.picked == run.id
        let judged = group.verdict?.pick == run.id
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Version \(index + 1)").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text1)
                    Text(info.model).font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1)
                }
                Spacer(minLength: 6)
                RunStatusLabel(run: run, steps: info.steps)
            }
            .help("Version \(index + 1), on \(accounts.account(run.accountId).map { "\($0.name)\($0.email.map { " (\($0))" } ?? "")" } ?? "an account Auto picks"), \(run.provider.name)")

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(info.title).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    if judged {
                        Image(systemName: "checkmark.seal.fill").font(.caption).foregroundStyle(Theme.ink)
                            .help("The judge's pick")
                    }
                }
                if !info.description.isEmpty {
                    Text(info.description).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .help("Open its chat")

            if !info.points.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(info.points.enumerated()), id: \.offset) { _, p in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Circle().fill(Color.secondary).frame(width: 4, height: 4).offset(y: -2)
                            Text(p).font(.caption).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            FilesBlock(stats: sessions.fanStats[run.id], estimated: group.copy(run.id) == nil)

            HStack(spacing: 6) {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Label(info.durationText(ctx.date), systemImage: "clock")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .help("Time the agent spent on it")
                }
                Spacer()
                TestBadge(result: group.test(run.id))
            }

            if picked {
                Button { } label: { Label("Picked", systemImage: "checkmark").frame(maxWidth: .infinity) }
                    .buttonStyle(SolidButtonStyle(fill: Theme.ink, text: Theme.onInk))
                    .help("Merge brings its changes into your copy")
            } else {
                Button { sessions.pick(group, run) } label: { Text("Pick").frame(maxWidth: .infinity) }
                    .buttonStyle(SolidButtonStyle(fill: Theme.soft, text: Theme.text1))
                    .disabled(run.state.busy || group.merged != nil)
                    .help(run.state.busy ? "Wait for it to finish" : "Choose this version to merge")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.soft))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(picked ? Theme.ink : .clear, lineWidth: 1.5))
        .contextMenu {
            Button("Open Conversation", action: open)
            if let c = group.copy(run.id) {
                Button("Show Its Copy in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: c.path) }
            }
            if let t = group.test(run.id), !t.output.isEmpty {
                Button("Copy Test Output") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(t.output, forType: .string)
                }
            }
        }
    }
}

struct RunStatusLabel: View {
    @ObservedObject var run: AgentSession
    var steps: Int

    var body: some View {
        Group {
            switch run.state {
            case .starting:
                HStack(spacing: 4) { ProgressView().controlSize(.mini); Text("Starting") }.foregroundStyle(Theme.text2)
            case .running:
                HStack(spacing: 4) { ProgressView().controlSize(.mini); Text(steps > 0 ? "Step \(steps)" : "Thinking") }.foregroundStyle(Theme.text2)
            case .waiting:
                Label("Needs you", systemImage: "hand.raised.fill").foregroundStyle(Theme.needsYou)
            case .failed:
                Label("Failed", systemImage: "xmark.circle.fill").foregroundStyle(Theme.failed)
            case .idle:
                if run.queued != nil {
                    Label("Queued", systemImage: "hourglass").foregroundStyle(.secondary)
                } else if RunInfo.finished(run) {
                    Label("Done", systemImage: "checkmark").foregroundStyle(Theme.done)
                } else if run.banner != nil {
                    HStack(spacing: 4) { ProgressView().controlSize(.mini); Text("Preparing") }.foregroundStyle(.secondary)
                } else {
                    Text("Not started").foregroundStyle(Theme.text3)
                }
            }
        }
        .font(.caption)
    }
}

struct FilesBlock: View {
    var stats: [FileStat]?
    var estimated: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Rectangle().fill(Theme.stroke).frame(height: 1).padding(.bottom, 6)
            if let stats {
                let add = stats.map(\.added).reduce(0, +), del = stats.map(\.removed).reduce(0, +)
                HStack(spacing: 6) {
                    Text(stats.isEmpty ? "No files changed" : "\(stats.count) file\(stats.count == 1 ? "" : "s") changed")
                    Spacer()
                    if !stats.isEmpty {
                        Text("+\(add)").foregroundStyle(.green)
                        Text("−\(del)").foregroundStyle(.red)
                    }
                }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                ForEach(stats.prefix(6)) { f in
                    HStack(spacing: 8) {
                        (Text(f.folder).foregroundColor(.secondary) + Text(f.name))
                            .lineLimit(1).truncationMode(.head)
                        Spacer(minLength: 4)
                        if f.binary {
                            Text("bin").foregroundStyle(Theme.text3)
                        } else {
                            Text("+\(f.added)").foregroundStyle(.green).opacity(f.added == 0 ? 0 : 1).frame(minWidth: 26, alignment: .trailing)
                            Text("−\(f.removed)").foregroundStyle(.red).opacity(f.removed == 0 ? 0 : 1).frame(minWidth: 22, alignment: .trailing)
                        }
                    }
                    .font(.system(size: 11, design: .monospaced))
                    .help(f.path)
                }
                if stats.count > 6 {
                    Text("and \(stats.count - 6) more").font(.caption2).foregroundStyle(Theme.text3)
                }
            } else {
                Text("Reading changes…").font(.caption).foregroundStyle(Theme.text3)
            }
        }
        .help(estimated ? "Counted from its own edits: the versions share one folder."
                        : "Changes in its own copy of the repo, since it started.")
    }
}

struct TestBadge: View {
    var result: TestResult?

    var body: some View {
        Group {
            if let r = result {
                switch r.state {
                case .running:
                    HStack(spacing: 4) { ProgressView().controlSize(.mini); Text("Testing…") }.modifier(BadgeStyle(color: .secondary))
                case .passed:
                    Label(r.badge, systemImage: "checkmark").modifier(BadgeStyle(color: .green))
                case .failed:
                    Text(r.badge).modifier(BadgeStyle(color: .red))
                case .error:
                    Text(r.badge).modifier(BadgeStyle(color: .orange))
                }
            } else {
                Text("Not tested").modifier(BadgeStyle(color: .secondary, faint: true))
            }
        }
        .help(tooltip)
    }

    var tooltip: String {
        guard let r = result else { return "Test all runs each version's tests in its own copy of the repo." }
        var lines = r.commands
        if r.seconds > 0 { lines.append(String(format: "Took %.0fs", r.seconds)) }
        if r.state != .running, !r.output.isEmpty { lines.append(r.output.suffixClipped(600)) }
        return lines.joined(separator: "\n")
    }
}

struct BadgeStyle: ViewModifier {
    var color: Color
    var faint = false
    func body(content: Content) -> some View {
        content
            .font(.caption2.weight(faint ? .regular : .semibold))
            .padding(.horizontal, 8).padding(.vertical, 2.5)
            .background(Capsule().fill(color.opacity(faint ? 0.08 : 0.14)))
            .foregroundStyle(color)
    }
}

struct VerdictBanner: View {
    let group: FanGroup
    let runs: [AgentSession]
    @EnvironmentObject var sessions: SessionStore
    @EnvironmentObject var accounts: AccountStore
    @EnvironmentObject var model: AppModel

    var body: some View {
        let judge = group.judgeSessionId.flatMap { sessions.session($0) }
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.seal").font(.system(size: 14)).foregroundStyle(Theme.text2)
            VStack(alignment: .leading, spacing: 4) {
                if let v = group.verdict {
                    Text(headline(v)).font(.callout.weight(.semibold))
                    ForEach(Array(v.reasons.enumerated()), id: \.offset) { _, r in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Circle().fill(Color.secondary).frame(width: 4, height: 4).offset(y: -2)
                            Text(r).font(.caption).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let risk = v.risk { Text("Risk: " + risk).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                } else if judge?.state.busy == true {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Judging with \(ModelCatalog.name(group.judgeModel))…").font(.callout)
                    }
                } else if case .failed(let why) = judge?.state {
                    Text("The judge stopped: " + why.clipped(200)).font(.callout).foregroundStyle(.red)
                } else {
                    Text("The judge has not answered yet.").font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let v = group.verdict, let pick = v.pick, group.picked != pick, group.merged == nil, let run = sessions.session(pick) {
                Button("Pick It") { sessions.pick(group, run) }.controlSize(.small)
            }
            if let judge {
                Button("Open") { model.selection = .session(judge.id) }.controlSize(.small)
                    .help("The judge's full answer")
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.soft))
    }

    func headline(_ v: Verdict) -> String {
        let name = ModelCatalog.name(v.model)
        guard let n = v.pickNumber else { return "\(name) didn't pick one" }
        return "\(name) picks version \(n)"
    }
}

struct ActionBar: View {
    let group: FanGroup
    let runs: [AgentSession]
    @EnvironmentObject var sessions: SessionStore
    @EnvironmentObject var accounts: AccountStore
    @State private var editCommand = false
    @State private var command = ""
    @State private var merging = false
    @State private var mergeError: String?

    var body: some View {
        let busy = runs.contains { $0.state.busy } || group.preparing
        let testing = group.tests.values.contains { $0.state == .running }
        let judging = group.judgeSessionId.flatMap { sessions.session($0) }?.state.busy == true
        let pickedRun = group.picked.flatMap { sessions.session($0) }
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                Button { Task { await sessions.testAll(group) } } label: {
                    Label(testing ? "Testing…" : "Test all", systemImage: "testtube.2")
                }
                .buttonStyle(SolidButtonStyle(fill: Theme.soft, text: Theme.text1))
                .disabled(!group.isolated || busy || testing)
                .help(!group.isolated ? "The versions share one folder, so their tests can't run separately."
                      : busy ? "Wait for them to finish." : "Runs each version's tests in its own copy of the repo.")
                Button { command = group.testCommand; editCommand = true } label: {
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).frame(width: 18, height: 26)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .disabled(!group.isolated)
                .help("Which test command runs")
                .popover(isPresented: $editCommand, arrowEdge: .bottom) { commandPopover }
            }

            HStack(spacing: 6) {
                Button { Task { await sessions.judge(group) } } label: {
                    Label(judging ? "Judging…" : "Judge", systemImage: "checkmark.seal")
                }
                .buttonStyle(SolidButtonStyle(fill: Theme.soft, text: Theme.text1))
                .disabled(busy || judging || runs.count < 2)
                .help("A model reads every version's changes and test results, then picks one with reasons.")
                JudgeModelChip(group: group)
            }

            if !group.isolated { Text("They share one folder.").font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1) }
            Spacer(minLength: 8)

            Button {
                merging = true
                Task {
                    let msg = await sessions.merge(group)
                    merging = false
                    if sessions.fan(group.id)?.merged == nil { mergeError = msg }
                }
            } label: {
                Label(group.merged != nil ? "Merged" : (merging ? "Merging…" : "Merge" + (pickedRun.flatMap { p in runs.firstIndex { $0.id == p.id } }.map { " version \($0 + 1)" } ?? "")),
                      systemImage: "arrow.triangle.merge")
            }
            .buttonStyle(SolidButtonStyle(fill: Theme.ink, text: Theme.onInk))
            .disabled(pickedRun == nil || !group.isolated || group.merged != nil || merging || pickedRun?.state.busy == true)
            .help(pickedRun == nil ? "Pick a version first." : !group.isolated ? "They share your folder: their changes are already there."
                  : "Brings the picked version's changes into \(Paths.tilde(group.repo ?? "")) as uncommitted edits. Nothing is committed.")
        }
        .alert("Couldn't merge", isPresented: Binding(get: { mergeError != nil }, set: { if !$0 { mergeError = nil } })) {
            Button("OK") { mergeError = nil }
        } message: { Text(mergeError ?? "") }
    }

    var commandPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Test command").font(.callout.weight(.semibold))
            TextField("Found for each version", text: $command).textFieldStyle(.roundedBorder).frame(width: 300)
                .onSubmit { save() }
            let planned = sessions.plannedTests(group)
            Text(planned.isEmpty ? "Nothing detected yet: no test setup near the changed files."
                 : "Detected: " + planned.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(width: 300, alignment: .leading)
            Text("Leave it empty to run the tests nearest each version's changed files. A command you type runs in the chat's folder of every copy.")
                .font(.caption2).foregroundStyle(Theme.text3).fixedSize(horizontal: false, vertical: true).frame(width: 300, alignment: .leading)
            HStack {
                Spacer()
                Button("Save") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
    }

    func save() {
        sessions.updateFan(group.id) { $0.testCommand = command.trimmed }
        editCommand = false
    }
}

/// The judge's model: a chip with the provider's mark, and the five main models in a popover.
struct JudgeModelChip: View {
    let group: FanGroup
    @EnvironmentObject var sessions: SessionStore
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                ProviderLogo(provider: ModelCatalog.provider(of: group.judgeModel), size: 11)
                Text(ModelCatalog.name(group.judgeModel)).font(.caption)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).opacity(0.5)
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("The model that judges. It runs on the account Auto picks, like any chat.")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Judge with").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 4)
                ForEach(SessionStore.judges(sessions.session(group.parentId))) { m in
                    Button {
                        sessions.updateFan(group.id) { $0.judgeModel = m.id }
                        UserDefaults.standard.set(m.id, forKey: Prefs.judgeModel)
                        open = false
                    } label: {
                        HStack(spacing: 8) {
                            ProviderLogo(provider: m.provider, size: 13)
                            Text(m.name).font(.callout)
                            Spacer()
                            if m.id == group.judgeModel { Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(Theme.ink) }
                        }
                        .padding(.vertical, 4).padding(.horizontal, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
            .frame(width: 220)
        }
    }
}

/// Sends one follow-up to every run at once.
struct FanComposer: View {
    let runs: [AgentSession]
    @EnvironmentObject var sessions: SessionStore
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Reply to all \(runs.count) versions…").foregroundStyle(Theme.text3).padding(.top, 1).padding(.leading, 5).allowsHitTesting(false)
                }
                TextEditor(text: $text)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .frame(height: min(160, max(22, CGFloat(text.split(separator: "\n", omittingEmptySubsequences: false).count) * 18)))
                    .focused($focused)
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) || press.modifiers.contains(.option) { return .ignored }
                        submit()
                        return .handled
                    }
            }
            Button(action: submit) {
                Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold)).frame(width: 26, height: 26)
                    .background(Circle().fill(text.trimmed.isEmpty ? Theme.ink.opacity(0.15) : Theme.ink))
                    .foregroundStyle(Theme.onInk)
            }
            .buttonStyle(.plain)
            .disabled(text.trimmed.isEmpty)
            .help("Send this to every version (Return)")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(focused ? 0.18 : 0.1)))
        .shadow(color: .black.opacity(0.06), radius: 10, y: 3)
        .padding(.horizontal, 20).padding(.bottom, 16).padding(.top, 4)
        .frame(maxWidth: 880)
        .frame(maxWidth: .infinity)
    }

    func submit() {
        let t = text.trimmed
        guard !t.isEmpty else { return }
        text = ""
        for r in runs { Task { await sessions.sendToRun(r, t) } }
    }
}

/// A fan-out in the sidebar: one row under its parent session; its runs open as tabs of the compare screen.
struct FanRow: View {
    let group: FanGroup
    var depth: Int
    @EnvironmentObject var sessions: SessionStore
    @EnvironmentObject var accounts: AccountStore
    @StateObject private var watcher = RunsWatcher()

    var body: some View {
        let runs = sessions.runs(group)
        let _ = watcher.watch(runs)
        let busy = runs.contains { $0.state.busy } || group.preparing
        HStack(spacing: 7) {
            if depth > 0 { Color.clear.frame(width: CGFloat(depth) * 11) }
            Image(systemName: "square.stack.3d.up").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).frame(width: 11)
            // One line, the same height as every other sidebar row; the accounts are in the tooltip.
            Text(group.title).lineLimit(1)
            Spacer(minLength: 4)
            HStack(spacing: 3) {
                ForEach(Array(Set(runs.map(\.provider))).sorted { $0.rawValue < $1.rawValue }) { p in ProviderLogo(provider: p, size: 9) }
            }
            if busy { ProgressView().controlSize(.mini) }
            else if group.merged != nil { Image(systemName: "arrow.triangle.merge").font(.caption).foregroundStyle(.secondary) }
            Text("×\(runs.count)").font(.caption).foregroundStyle(Theme.text3)
        }
        .help("\(runs.count) runs of “\(group.prompt.clipped(200))” on " + runs.map { accounts.account($0.accountId)?.label ?? $0.provider.short }.joined(separator: " · "))
    }
}
