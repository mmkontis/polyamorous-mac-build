import SwiftUI
import AppKit

struct MenuBarLabel: View {
    @EnvironmentObject var usage: UsageMonitor
    @EnvironmentObject var accounts: AccountStore

    /// The black kitten's wink, 16 points in a box of 18, in the menu bar's own color.
    @MainActor static let wink: NSImage? = {
        guard let p = Brand.image(.wink16) else { return nil }
        let i = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in p.draw(in: NSRect(x: 1, y: 1, width: 16, height: 16)); return true }
        i.isTemplate = true
        i.accessibilityDescription = AppInfo.name
        return i
    }()

    var body: some View {
        let _ = usage.snapshots.count
        let pick = Router.pick(.claude)
        HStack(spacing: 3) {
            if let i = Self.wink { Image(nsImage: i) } else { Image(systemName: "gauge.with.dots.needle.50percent") }
            if let b = pick?.binding { Text("\(Int(b.left))%") }
        }
    }
}

/// Every signed-in account, next up first, with a thin bar for each limit window: the menu bar's list, also shown
/// over the sidebar's account strip.
struct AccountsList: View {
    @EnvironmentObject var usage: UsageMonitor
    @EnvironmentObject var accounts: AccountStore

    var body: some View {
        let _ = usage.snapshots.count
        let list = Router.outlooks(provider: nil).filter { $0.state != .signedOut }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                BrandWord(width: 118)
                Spacer()
                Button { Task { await usage.refreshAll(force: true) } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Read every account's limits now")
            }
            if list.isEmpty {
                Text("No signed-in accounts yet.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(list) { o in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        ProviderLogo(provider: o.account.provider, size: 12)
                        Text("\(o.account.provider.short) · \(AccountLabel.short(o.account))").font(.callout.weight(.medium))
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Pill(text: o.state.title, color: Theme.state(o.state))
                    }
                    ForEach(o.snapshot?.windows ?? []) { w in
                        HStack(spacing: 8) {
                            Text(w.label).font(.caption2).foregroundStyle(.secondary).frame(width: 74, alignment: .leading)
                            UsageBar(used: w.used, height: 5)
                            Text("\(Int(w.used))%").font(.caption2.monospacedDigit()).frame(width: 32, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }
}

struct MenuBarPanel: View {
    @EnvironmentObject var usage: UsageMonitor
    @EnvironmentObject var accounts: AccountStore
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = usage.snapshots.count
        VStack(alignment: .leading, spacing: 12) {
            AccountsList()
            Divider()
            HStack {
                Button("Open \(AppInfo.name)") {
                    model.selection = .accounts
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "main")
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .font(.callout)
        }
        .padding(14)
        .frame(width: 320)
    }
}

/// Settings › Chats: keep working after the lid closes, up to 3 minutes or until the work is done (LidGuard.swift).
struct LidGraceSetting: View {
    @AppStorage(Prefs.lidGrace) private var on = false
    @AppStorage(Prefs.lidUntilDone) private var untilDone = false
    @State private var helper: Bool?
    @State private var busy = false
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Keep working after the lid closes", isOn: Binding(get: { on }, set: { want in
                if want && helper != true { Task { await install() } } else { on = want }
            }))
            .disabled(busy)
            .help("While an agent works, or your phone is to reach it, the Mac doesn't sleep when the lid closes: running turns get up to 3 minutes to finish, or as long as they take. Then the Mac sleeps, and what was stopped continues when it wakes. Never on battery at 3% or less; nothing changes with an external display on.")
            Text(status).font(.caption).foregroundStyle(.secondary)
            if on {
                Picker("With the lid closed", selection: $untilDone) {
                    Text("Up to 3 minutes").tag(false)
                    Text("Until the work is done").tag(true)
                }
                .help("Until the work is done: also through a usage limit with Auto-continue on. A closed Mac at work gets warm, so not in a bag.")
            }
        }
        .task { helper = await LidGuard.shared.refreshHelper() }
    }

    private var status: String {
        if !message.isEmpty { return message }
        switch helper {
        case .none: return "Checking…"
        case .some(true): return on ? "On. Uses a sudoers rule for pmset disablesleep only." : "Ready (the password step is done)."
        case .some(false): return "Turning it on asks for your password once (a sudoers rule for pmset disablesleep only)."
        }
    }

    private func install() async {
        busy = true
        defer { busy = false }
        if let err = await LidGuard.shared.installHelper() { message = err; return }
        helper = true
        message = ""
        on = true
    }
}

struct SettingsView: View {
    @AppStorage(Prefs.autoRoute) private var autoRoute = true
    @AppStorage(Prefs.autoContinue) private var autoContinue = true
    @AppStorage(PRReviews.key) private var reviews = true
    @AppStorage(Prefs.goOnAfterLimit) private var goOn = true
    @AppStorage(Prefs.reserve) private var reserve = 1.0
    @AppStorage(Prefs.pollMinutes) private var poll = 5.0
    @AppStorage(Prefs.notify) private var notify = true
    @AppStorage(DoneToasts.key) private var toasts = true
    @AppStorage(Prefs.defaultFolder) private var folder = Paths.home
    @AppStorage(Prefs.decisionModel) private var decision = "rules"
    @AppStorage(Prefs.askBeforeActing) private var ask = false
    @AppStorage(Prefs.resumeInterrupted) private var resume = true
    @AppStorage(Prefs.idleMinutes) private var idle = 10.0
    @AppStorage(Prefs.textSize) private var textSize = 15.0

    var body: some View {
        Form {
            AccountLimits()
            AppVersionSettings()
            Section("Look") {
                LookRows()
                LookFoot().padding(.leading, -7)
            }
            Section("Routing") {
                Toggle("Auto-route new chats to the best account", isOn: $autoRoute)
                Toggle("When an account hits its limit, continue on another", isOn: $autoContinue)
                Toggle("Auto-continue: with no account left, chats go on by themselves once a limit resets", isOn: Binding(get: { goOn }, set: { AppModel.shared.sessions.setAutoContinue($0) }))
                Stepper("Keep \(Int(reserve))% of an account's 5 hours free (its week is used to the end)", value: $reserve, in: 1...30, step: 1)
                Stepper("Read limits every \(Int(poll)) minutes", value: $poll, in: 2...60, step: 1)
                Picker("Decision model", selection: $decision) {
                    Text("Built-in rules").tag("rules")
                    Text("jev-latest (TypeSafe), later").tag("jev-latest").disabled(true)
                    Text("Microsoft-Decision-1.1, later").tag("microsoft-decision").disabled(true)
                    Text("claude-haiku-5-5, later").tag("haiku").disabled(true)
                }
            }
            Section("Chats") {
                TextField("Default project folder", text: $folder)
                Toggle("Notify when a chat needs approval or finishes in the background", isOn: $notify)
                Toggle("Show a card in the window when another chat finishes", isOn: $toasts)
                    .help("At the top right, for a few seconds. A click opens the chat.")
                Toggle("Give reviewers' findings on a pull request to the chat that opened it", isOn: $reviews)
                Toggle("Ask before agents run tools (new chats)", isOn: $ask)
                    .help("Off: Claude Code runs in bypass mode and Codex never asks, with full access. Each chat can still change it in the inspector.")
                Stepper("Text size in chats: \(Int(textSize)) pt", value: $textSize, in: 12...20, step: 1)
                Picker("End agents with nothing to do", selection: $idle) {
                    Text("After 5 minutes").tag(5.0)
                    Text("After 10 minutes").tag(10.0)
                    Text("After 30 minutes").tag(30.0)
                    Text("After 2 hours").tag(120.0)
                    Text("Never").tag(0.0)
                }
                .help("Each one holds 170 to 340 MB of memory. The chat stays as it is, and its agent starts again with your next message.")
                MemoryGuardSetting()
                Toggle("Continue chats that were working when \(AppInfo.name) closed", isOn: $resume)
                    .help("After a quit, crash or update, each chat cut off mid-turn (in the last day) is told so and picks up where it stopped.")
                FileAccessSetting()
                LidGraceSetting()
                CloudSleepSettings()
            }
            ReadAloudSettings()
            LinearSettings()
            ReportSettings()
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 660)
        .background(FromTheTop())
        .navigationTitle("Settings")
    }
}

/// The settings open at their head, where the accounts are: by itself macOS puts the cursor in the first text field and
/// scrolls down to it.
private struct FromTheTop: NSViewRepresentable {
    final class Mark: NSView {
        override var acceptsFirstResponder: Bool { true }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.initialFirstResponder = self
        }
    }
    func makeNSView(context: Context) -> Mark { Mark() }
    func updateNSView(_ v: Mark, context: Context) {}
}
