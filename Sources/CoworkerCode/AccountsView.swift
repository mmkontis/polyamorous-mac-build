import SwiftUI
import AppKit

/// Accounts in tabs: Subscriptions (every Claude Code and Codex profile on this Mac, one row each with its
/// limits), VPS (the Agents VPS machines and the accounts that run there) and Vault (keys, tokens and logins kept in
/// the Keychain) and Guests (who works on your credit). Drag a session (from the sidebar) onto a row to move it to that account.
enum AccountsTab: String, CaseIterable, Identifiable {
    case subscriptions = "Subscriptions", vps = "VPS", vault = "Vault", guests = "Guests"
    var id: String { rawValue }
    /// Guests only where there is somebody to let them in (GuestsTab.swift).
    @MainActor static var shown: [AccountsTab] { allCases.filter { $0 != .guests || GuestList.canHost } }
}

struct AccountsView: View {
    @EnvironmentObject var accounts: AccountStore
    @EnvironmentObject var usage: UsageMonitor
    @EnvironmentObject var vps: AgentsVPS
    @ObservedObject var vault = VaultStore.shared
    @ObservedObject private var guests = GuestList.shared
    @AppStorage("accountsTab") private var tab = AccountsTab.subscriptions.rawValue

    var body: some View {
        let _ = usage.snapshots.count
        let picked = AccountsTab(rawValue: tab) ?? .subscriptions, current = AccountsTab.shown.contains(picked) ? picked : .subscriptions
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                AccountsHeader()
                AccountsTabBar(selection: $tab, counts: [
                    .subscriptions: accounts.accounts.filter { !$0.isVPS }.count,
                    .vps: accounts.accounts.filter(\.isVPS).count,
                    .vault: vault.rows(accounts: accounts).count,
                    .guests: guests.count,
                ])
                .padding(.top, 14)
                Group {
                    switch current {
                    case .subscriptions: SubscriptionsTab()
                    case .vps: VPSTab()
                    case .vault: VaultTab()
                    case .guests: GuestsTab()
                    }
                }
                .padding(.top, 18)
            }
            .pageBody()
        }
        .task { await guests.refresh() }
    }
}

struct AccountsHeader: View {
    @EnvironmentObject var accounts: AccountStore
    @EnvironmentObject var usage: UsageMonitor
    @EnvironmentObject var model: AppModel
    @State private var showRouting = false

    var body: some View {
        SettingsHead(tab: .accounts) {
            HStack(spacing: 4) {
                if accounts.refreshing || !usage.loading.isEmpty { ProgressView().controlSize(.small).padding(.trailing, 4) }
                QuietIcon(symbol: "arrow.clockwise", size: 12, help: usage.lastRefresh.map { "Read usage again (⌘R). Last read \(Dates.clock($0))." } ?? "Read usage again (⌘R)") {
                    Task { await accounts.refresh(); await usage.refreshAll(force: true) }
                }
                .disabled(accounts.refreshing || !usage.loading.isEmpty)
                QuietIcon(symbol: "slider.horizontal.3", size: 12, help: "Which account the next chat takes") { showRouting.toggle() }
                    .popover(isPresented: $showRouting, arrowEdge: .bottom) { RoutingPanel() }
                Button("Add") { model.showAddAccount = true }.buttonStyle(InkButtonStyle(height: 28)).padding(.leading, 6)
                    .help("Add a Claude Code or Codex account, or a server")
            }
        }
    }
}

/// Underlined tabs with a small count after each name.
struct AccountsTabBar: View {
    @Binding var selection: String
    var counts: [AccountsTab: Int]

    var body: some View {
        // Button tabs: the selected one gets a light see-through gray fill, never the blue accent.
        HStack(spacing: 6) {
            ForEach(AccountsTab.shown) { t in
                let on = selection == t.rawValue
                Button { selection = t.rawValue } label: {
                    HStack(spacing: 5) {
                        Text(t.rawValue).font(.callout.weight(.medium))
                        Text("\(counts[t] ?? 0)").font(.caption.monospacedDigit()).foregroundStyle(Theme.text3)
                    }
                    .foregroundStyle(on ? Color.primary : Color.secondary)
                    .padding(.horizontal, 13).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(on ? 0.1 : 0)))
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            Spacer()
            if selection == AccountsTab.subscriptions.rawValue { LeftOrUsed() }
        }
    }
}

// MARK: - Subscriptions

struct SubscriptionsTab: View {
    @EnvironmentObject var accounts: AccountStore
    @EnvironmentObject var usage: UsageMonitor
    @State private var showNotes = false

    var body: some View {
        let _ = usage.snapshots.count
        let outlooks = Router.outlooks(provider: nil).filter { !$0.account.isVPS }
        VStack(alignment: .leading, spacing: 24) {
            if !accounts.hints.isEmpty { Suggestions() }
            ForEach(Provider.allCases) { p in
                let list = outlooks.filter { $0.account.provider == p }
                if !list.isEmpty { TimelineView(.everyMinute) { t in ProviderList(provider: p, outlooks: list, now: t.date) } }
            }
            HStack(spacing: 14) {
                Button { showNotes.toggle() } label: {
                    Label("Where sign-ins are kept", systemImage: "info.circle").font(.caption)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .popover(isPresented: $showNotes, arrowEdge: .bottom) { TokenNotes().padding(16).frame(width: 400) }
                Text("Drag a row to change the order. Drag a chat onto a row to move it there.").font(.caption).foregroundStyle(Theme.text3)
            }
        }
    }
}

/// One provider: its app icon, how many accounts are ready and who makes their order, then every account as a row, the next one
/// first: number, name, and what is left of its five hours and its week. Then the signed-out ones and second profiles.
struct ProviderList: View {
    var provider: Provider
    var outlooks: [Outlook]
    var now = Date()
    @ObservedObject private var drag = AccountDrag.shared
    @ObservedObject private var room = AccountRoom.shared
    @AppStorage(LimitNumber.key) private var used = false
    @Environment(\.narrowPage) private var narrow

    var body: some View {
        let dup = { (o: Outlook) in o.reason.hasPrefix("Same account") }
        let made = AccountOrder.shown(outlooks.filter { $0.state != .signedOut && !dup($0) }, provider)
        // While one is dragged, as it would be when let go.
        let live = drag.id != nil && Set(drag.order) == Set(made.map(\.id)) ? drag.order.compactMap { id in made.first { $0.id == id } } : made
        let out = outlooks.filter { $0.state == .signedOut && !dup($0) }
        let dups = outlooks.filter(dup)
        let rows = live + out + dups, ids = live.map(\.id)
        // The order they are taken in: a number for each that can run.
        let place = Dictionary(uniqueKeysWithValues: live.filter(\.usable).enumerated().map { ($1.id, $0 + 1) })
        let limits = [StripLimit.five, .week].filter { l in live.contains { !Guests.isGuest($0.account) && CLIRoom.window($0, l, now: now) != nil } }
        // The plan once, in the header, when every account here has the same one.
        let plans = Set(live.filter { !Guests.isGuest($0.account) }.compactMap { AccountLabel.plan($0.snapshot?.plan ?? $0.account.plan) })
        let common = plans.count == 1 ? plans.first : nil
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                ProviderAppIcon(provider: provider, size: 20)
                Text(provider.name).font(.headline).fixedSize()
                Text(([common].compactMap { $0 } + ["\(live.filter(\.usable).count) of \(outlooks.count) ready"]).joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).fixedSize()
                    .help("Signed in, not limited, not a duplicate of another profile")
                Spacer()
                if live.count > 1 { AutoOrderButton(provider: provider, auto: AccountOrder.ids(provider) == nil) }
            }
            ListBox {
                if !narrow, !limits.isEmpty { heads(limits); Divider() }
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, o in
                    AccountRow(outlook: o, commonPlan: common, place: place[o.id], limits: limits, order: ids, now: now)
                        .opacity(drag.id == o.id ? 0.45 : 1)
                    if i < rows.count - 1 { Divider().padding(.leading, 14) }
                }
            }
            if let line = AccountLimits.outlook(provider) { Text(line).font(.caption).foregroundStyle(Theme.text3) }
        }
    }

    /// Over the two limits, what all accounts have of them together.
    private func heads(_ limits: [StripLimit]) -> some View {
        let r = room.shown.rooms.first { $0.provider == provider }
        return HStack(spacing: 14) {
            Text("Account").padding(.leading, AccountRow.number + 10).frame(maxWidth: .infinity, alignment: .leading)
            ForEach(limits, id: \.self) { l in
                let all = (l == .five ? r?.five : r?.week).map { LimitNumber.percent($0.left * 100, used: used) }
                HStack(spacing: 5) {
                    Text(l == .five ? "5 hours" : "Week").foregroundStyle(Theme.text2)
                    if let all, outlooks.count > 1 { Text("\(all)% \(used ? "used" : "left") in all").monospacedDigit() }
                }
                .frame(width: AccountRow.cell, alignment: .leading)
            }
            Color.clear.frame(width: AccountRow.end + 34, height: 1)
        }
        .font(.caption).foregroundStyle(Theme.text3).lineLimit(1)
        .padding(.horizontal, 14).padding(.vertical, 7)
    }
}

/// One account on one line: its number in the order, name and email, a bar for the 5-hour and the weekly window, then the one
/// thing to do with it (Sign In, Cancel, Remove) and its menu. While signing in, the bars give way to a status line. A pull on it
/// changes the order.
struct AccountRow: View {
    let outlook: Outlook
    var commonPlan: String? = nil
    /// Its number in the order they are taken; none for one that can't run now.
    var place: Int? = nil
    var limits: [StripLimit] = [.five, .week]
    /// Every account that can be put in order, as shown.
    var order: [String] = []
    var now = Date()
    @EnvironmentObject var accounts: AccountStore
    @EnvironmentObject var usage: UsageMonitor
    @EnvironmentObject var sessions: SessionStore
    @State private var targeted = false
    @Environment(\.narrowPage) private var narrow

    static let cell: CGFloat = 172, number: CGFloat = 16, end: CGFloat = 58
    @State private var hovering = false

    var duplicate: Bool { outlook.reason.hasPrefix("Same account") }

    var body: some View {
        let a = outlook.account
        let snap = outlook.snapshot
        let mine = sessions.sessions.filter { $0.accountId == a.id }.count
        let signedOut = outlook.state == .signedOut
        // The email once: the second line only says what the first doesn't (another email, the sessions on it).
        let ends = place != nil && AccountOrder.ids(a.provider) == nil ? outlook.ends.map { "goes first, its week ends in \(StripWords.until($0, now))" } : nil
        let old = signedOut || duplicate ? nil : AccountLimits.note(outlook, now).flatMap { $0 == "off" ? nil : $0 }
        let second = ([a.email.flatMap { $0 == a.label ? nil : $0 }, ends, old] + (mine > 0 ? ["\(mine) chat\(mine == 1 ? "" : "s")"] : []))
            .compactMap { $0 }.joined(separator: " · ")
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                if order.contains(a.id) { handle.padding(.trailing, -4) } else { Color.clear.frame(width: Self.number, height: 1).padding(.trailing, -4) }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(a.label).font(.callout.weight(.medium)).foregroundStyle(signedOut || outlook.state == .limited ? .secondary : .primary).lineLimit(1).truncationMode(.middle).help(a.label)
                        Group {
                            if let plan = AccountLabel.plan(snap?.plan ?? a.plan), !signedOut, plan != commonPlan, !Guests.isGuest(a) { Text(plan) }
                            if let h = a.hostLabel { Text(h) }
                        }
                        .font(.caption).foregroundStyle(Theme.text3).fixedSize()
                    }
                    if !second.isEmpty {
                        Text(second).font(.caption).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.middle)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                if !narrow { middle(a, snap, signedOut: signedOut) }
                ZStack(alignment: .trailing) { if !narrow { Color.clear.frame(width: Self.end, height: 1) }; trailing(a, signedOut: signedOut) }
                menu(a, signedOut: signedOut).frame(width: 20)
            }
            // Beside the open side panel: the limits under the name, so the row's buttons stay on the page.
            if narrow { middle(a, snap, signedOut: signedOut).padding(.leading, Self.number + 10) }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(targeted ? Theme.hover : .clear)
        .opacity(duplicate || outlook.state == .off ? 0.55 : 1)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(tooltip(snap))
        .modifier(Pull(account: a, order: order))
        .onDrop(of: [.text], delegate: AccountDrop(account: a, takesChats: !signedOut, targeted: $targeted) { ids in
            Task { for id in ids { if let s = sessions.session(id) { await sessions.move(s, to: a) } } }
        })
        .animation(.snappy(duration: 0.15), value: targeted)
    }

    /// Its number, and under the pointer the sign that it can be pulled.
    private var handle: some View {
        ZStack {
            if hovering {
                Image(systemName: "line.3.horizontal").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.text2)
            } else if let place {
                Text("\(place)").font(.system(size: 12, weight: place == 1 ? .semibold : .regular).monospacedDigit()).foregroundStyle(place == 1 ? Theme.text1 : Theme.text3)
            }
        }
        .frame(width: Self.number, height: 18)
        .help(place != 1 ? "Drag to change the order" : AccountOrder.ids(outlook.account.provider) == nil ? "The next chat goes here. Drag to change the order." : "First in your order. Drag to change it.")
        .accessibilityLabel(place.map { "Number \($0)" } ?? "Not in use now")
    }

    /// Only a row with a place among the others can be pulled.
    private struct Pull: ViewModifier {
        let account: Account
        let order: [String]
        func body(content: Content) -> some View {
            if order.count > 1, order.contains(account.id) {
                content.onDrag { AccountDrag.shared.begin(account.id, in: order) }
            } else { content }
        }
    }

    @ViewBuilder func middle(_ a: Account, _ snap: LimitSnapshot?, signedOut: Bool) -> some View {
        let span: CGFloat? = narrow ? nil : Self.cell * CGFloat(max(1, limits.count)) + 14 * CGFloat(max(0, limits.count - 1))
        if accounts.signIn[a.id] != nil {
            SignInLine(account: a).frame(width: span, alignment: .leading)
        } else if duplicate {
            Text(outlook.reason).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(width: span, alignment: .leading)
        } else if signedOut {
            Text(a.isVPS ? "Signed out. Add it again on the VPS tab." : Guests.isGuest(a) ? "Your time as a guest is over" : "Signed out").font(.caption).foregroundStyle(Theme.text3).lineLimit(1)
                .frame(width: span, alignment: .leading)
        } else if Guests.isGuest(a), let w = snap?.windows.first {
            // Dollars in place of the two limits.
            CreditBar(left: w.left, words: snap?.plan ?? "").frame(width: span, alignment: .leading)
        } else if limits.contains(where: { CLIRoom.window(outlook, $0, now: now) != nil }) {
            HStack(spacing: 14) {
                ForEach(limits, id: \.self) { l in
                    if narrow { LimitCell(outlook, l, now: now, named: true).frame(maxWidth: .infinity, alignment: .leading) }
                    else { LimitCell(outlook, l, now: now).frame(width: Self.cell, alignment: .leading) }
                }
            }
            .frame(width: span, alignment: .leading)
        } else if outlook.state == .limited {
            Text(outlook.freesAt.map { "back in " + StripWords.until($0, now) } ?? "limited").font(.caption).foregroundStyle(Theme.failed).fixedSize()
                .frame(width: span, alignment: .leading)
        } else {
            HStack(spacing: 6) {
                if usage.loading.contains(a.id) { ProgressView().controlSize(.mini) }
                Text(snap?.error ?? "No usage reading yet").font(.caption).foregroundStyle(Theme.text3).lineLimit(1).help(snap?.error ?? "")
            }
            .frame(width: span, alignment: .leading)
        }
    }

    @ViewBuilder func trailing(_ a: Account, signedOut: Bool) -> some View {
        let signing = accounts.signIn[a.id]?.running == true
        if signing {
            Button("Cancel") { accounts.cancelSignIn(a.id) }.controlSize(.small)
        } else if duplicate {
            Button("Remove") { accounts.remove(a) }.controlSize(.small)
                .help(AccountStore.isOwn(a) ? "Moves this profile's folder to the Trash" : "Takes it off this list; the folder stays")
        } else if signedOut {
            if Guests.isGuest(a) {
                Button("Remove") { accounts.remove(a) }.controlSize(.small).help("Takes it off this list. With a new invite you come in again")
            } else if !a.isVPS {
                Button("Sign In") { accounts.startSignIn(a) }.controlSize(.small)
                    .help("Opens the official sign-in in your browser for this profile (\(Paths.tilde(a.home)))")
            }
        } else if outlook.state == .off {
            Text(outlook.state.title).font(.caption).foregroundStyle(Theme.text3)
        }
    }

    @ViewBuilder func menu(_ a: Account, signedOut: Bool) -> some View {
        if signedOut || duplicate {
            Menu {
                Button(AccountStore.isOwn(a) ? "Remove Profile (Folder to Trash)" : "Remove from List") { accounts.remove(a) }
            } label: { Image(systemName: "ellipsis").frame(width: 18, height: 18) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        } else {
            AccountActions(account: a)
        }
    }

    func tooltip(_ snap: LimitSnapshot?) -> String {
        var lines = [outlook.reason]
        // Every limit there is, also the one of a single model (Fable's week), which the row has no place for.
        let all = (snap?.windows ?? []) + (snap?.scoped ?? [])
        lines += all.map { w in "\(w.label): \(Int(w.left.rounded()))% left" + (w.resetsAt.flatMap { $0 > Date() ? $0 : nil }.map { ", resets in \(Dates.until($0))" } ?? "") }
        if let r = snap?.retryAt, r > Date() {
            lines.append("Live from chats until \(Dates.clock(r)): Anthropic limits how often usage can be read directly.")
        } else if let at = snap?.at {
            lines.append("Read \(Dates.clock(at))" + (snap?.source == "session" ? " from a running chat" : ""))
        }
        if let burn = outlook.burn, burn > 0.5 {
            lines.append("Recent pace \(Int(burn.rounded()))%/h" + (outlook.runsOutAt.map { ", full around \(Dates.clock($0))" } ?? ""))
        }
        if outlook.state != .signedOut { lines.append("Drag a chat here to move it to \(outlook.account.label).") }
        return lines.joined(separator: "\n")
    }
}

/// The sign-in in one quiet line: a spinner and where to finish it, with small links to open the page again or enter
/// the code some pages show. It clears itself a moment after the sign-in succeeds.
struct SignInLine: View {
    let account: Account
    @EnvironmentObject var accounts: AccountStore
    @State private var code = ""
    @State private var entering = false

    var body: some View {
        if let sign = accounts.signIn[account.id] {
            let link = sign.text.range(of: #"https://\S+"#, options: .regularExpression).map { String(sign.text[$0]) }
            HStack(spacing: 10) {
                if sign.running {
                    ProgressView().controlSize(.mini)
                    if entering {
                        TextField("Code from the page", text: $code).textFieldStyle(.roundedBorder).controlSize(.small)
                            .frame(maxWidth: 220).onSubmit { send() }
                        Button("Send") { send() }.controlSize(.small).disabled(code.trimmed.isEmpty)
                        Button("Back") { entering = false }.buttonStyle(.link)
                    } else {
                        Text("Finish signing in on \(account.provider.signInSite)").foregroundStyle(.secondary).lineLimit(1)
                        if let link, let url = URL(string: link) {
                            Button("Open page") { Browsers.open(url) }.buttonStyle(.link).help(link)
                        }
                        if account.provider == .claude { Button("Enter code") { entering = true }.buttonStyle(.link) }
                    }
                } else if sign.ok == true {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("Signed in").foregroundStyle(.secondary)
                } else {
                    let failed = sign.ok == false
                    Image(systemName: failed ? "exclamationmark.circle.fill" : "info.circle")
                        .foregroundStyle(failed ? Color.orange : Color.secondary)
                    Text(failed ? "The sign-in didn't finish" : firstLine(sign.text)).foregroundStyle(.secondary).lineLimit(1)
                    if failed, !account.isVPS { Button("Try again") { accounts.startSignIn(account) }.buttonStyle(.link) }
                    Button("Dismiss") { accounts.signIn[account.id] = nil }.buttonStyle(.link)
                }
            }
            .font(.caption)
            .help(sign.text)
            .task(id: sign.ok) {
                guard sign.ok == true else { return }
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                if accounts.signIn[account.id]?.ok == true { accounts.signIn[account.id] = nil }
            }
        }
    }

    func send() {
        guard !code.trimmed.isEmpty else { return }
        accounts.sendSignInInput(account.id, code.trimmed)
        code = ""
        entering = false
    }

    func firstLine(_ t: String) -> String {
        t.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
    }
}

extension Provider {
    /// Where its sign-in is finished, as people know it.
    var signInSite: String {
        switch self { case .claude: return "claude.ai"; case .codex: return "ChatGPT"; case .antigravity: return "Google" }
    }
}

// MARK: - VPS

/// The Agents VPS: connection, machines, and the accounts that run there. Adding an account opens a sheet.
struct VPSTab: View {
    @EnvironmentObject var vps: AgentsVPS
    @EnvironmentObject var accounts: AccountStore
    @EnvironmentObject var usage: UsageMonitor
    @State private var pasted = ""
    @State private var adding = false

    var body: some View {
        let _ = usage.snapshots.count
        let onVPS = Router.outlooks(provider: nil).filter { $0.account.isVPS }
        VStack(alignment: .leading, spacing: 10) {
            if !vps.hasKey {
                Text("Cloudflare machines that run Claude Code and Codex for you. Connect with the HumanlikeAI project key; it's kept in the Vault.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Use the Key from HumanlikeAI") { if vps.importFromEnvFiles() { Task { await vps.refresh() } } }
                        .buttonStyle(InkButtonStyle(height: 24))
                    SecureField("or paste a key", text: $pasted).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                    Button("Connect") { vps.setKey(pasted); pasted = ""; Task { await vps.refresh() } }.disabled(pasted.isEmpty)
                }
            } else {
                HStack(spacing: 8) {
                    Circle().fill(Color.green).frame(width: 7, height: 7)
                    Text("Connected to Agents VPS").font(.callout)
                    if vps.busy { ProgressView().controlSize(.small) }
                    Spacer()
                    Button { adding = true } label: { Label("Add VPS Account…", systemImage: "plus") }
                    Menu {
                        Button("Refresh") { Task { await vps.refresh() } }
                        Button("Copy URL") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(vps.url, forType: .string) }
                        Divider()
                        Button("Forget Key", role: .destructive) { vps.forget() }
                    } label: { Image(systemName: "ellipsis").frame(width: 18, height: 18) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help(vps.url)
                }
                caption("Machines")
                ListBox {
                    if vps.machines.isEmpty {
                        empty("No machines yet. One starts with the first VPS chat.")
                    }
                    ForEach(Array(vps.machines.enumerated()), id: \.element.id) { i, m in
                        HStack(spacing: 8) {
                            Circle().fill(m.state == "awake" ? Color.green : (m.state == "starting" ? .orange : .secondary)).frame(width: 7, height: 7)
                            Text(m.key).font(.callout.monospaced())
                            Text(m.state).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            if m.state == "awake" { Button("Sleep") { Task { await vps.sleep(m.key) } }.controlSize(.small) }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .help([m.display, m.size].compactMap { $0 }.joined(separator: " · "))
                        if i < vps.machines.count - 1 { Divider().padding(.leading, 30) }
                    }
                }
                caption("GitHub")
                ListBox { CloudGitHubRow() }
                caption("Accounts on the VPS")
                ListBox {
                    if onVPS.isEmpty { empty("None yet. Add one; it shows here with the same 5h and week bars as Subscriptions.") }
                    ForEach(Array(onVPS.enumerated()), id: \.element.id) { i, o in
                        AccountRow(outlook: o)
                        if i < onVPS.count - 1 { Divider().padding(.leading, 38) }
                    }
                }
            }
            // The connected/no-machines status is already on screen; show the others (errors, progress).
            if !vps.status.isEmpty, !vps.status.hasPrefix("Connected") { Text(vps.status).font(.caption).foregroundStyle(.secondary) }
        }
        .sheet(isPresented: $adding) { AddVPSAccountSheet() }
        .task { if vps.hasKey && vps.machines.isEmpty { await vps.refresh() } }
    }

    func caption(_ t: String) -> some View {
        Text(t.uppercased()).font(.caption2.weight(.medium)).foregroundStyle(Theme.text3).tracking(0.6).padding(.top, 12)
    }

    func empty(_ t: String) -> some View {
        Text(t).font(.callout).foregroundStyle(Theme.text3).frame(maxWidth: .infinity).padding(20)
    }
}

/// Adds a Claude Code or Codex account that runs on a VPS machine.
struct AddVPSAccountSheet: View {
    @EnvironmentObject var vps: AgentsVPS
    @EnvironmentObject var accounts: AccountStore
    @Environment(\.dismiss) private var dismiss
    @State private var provider: Provider = .claude
    @State private var source = ""
    @State private var machine = "main"
    @State private var codexName = "Codex"
    @State private var working = false
    @State private var progress = ""
    @State private var deviceCode: AgentsVPS.DeviceCode?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add VPS Account").font(.title3.weight(.semibold))
            Picker("", selection: $provider) {
                ForEach(Provider.addableCases) { p in Text(p.name).tag(p) }
            }
            .pickerStyle(.segmented).labelsHidden().disabled(working)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                if provider == .claude {
                    GridRow {
                        Text("Shares limits with").foregroundStyle(.secondary)
                        Picker("", selection: $source) {
                            ForEach(accounts.accounts(for: .claude).filter { !$0.isVPS }) { a in
                                Text(a.label).tag(a.id)
                            }
                        }
                        .labelsHidden()
                    }
                } else {
                    GridRow {
                        Text("Name").foregroundStyle(.secondary)
                        TextField("Codex", text: $codexName).textFieldStyle(.roundedBorder)
                    }
                }
                GridRow {
                    Text("Machine").foregroundStyle(.secondary)
                    TextField("main", text: $machine).textFieldStyle(.roundedBorder)
                }
            }
            Label(provider == .claude
                  ? "You sign in once in your browser. The token goes into the Vault and reaches the machine only during a run."
                  : "Shows a one-time code to enter on ChatGPT. The sign-in stays on the machine and never passes through this Mac. If ChatGPT refuses the code, turn on device code sign-in for Codex in ChatGPT › Settings › Security.",
                  systemImage: "info.circle")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let code = deviceCode, working {
                HStack(spacing: 10) {
                    Text(code.code).font(.title3.monospaced().weight(.semibold)).textSelection(.enabled)
                    Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(code.code, forType: .string) }
                    Button("Open Sign-in Page") { if let u = URL(string: code.url) { Browsers.open(u) } }
                }
                .controlSize(.small)
                .help("Enter this code on \(code.url). It expires in 15 minutes.")
            }
            if !progress.isEmpty { Text(progress).font(.caption).foregroundStyle(.secondary) }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(working ? "Waiting…" : "Sign In") { go() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || machine.trimmed.isEmpty || (provider == .claude && source.isEmpty))
            }
        }
        .padding(22)
        .frame(width: 480)
        .task { if source.isEmpty { source = accounts.accounts(for: .claude).first { !$0.isVPS }?.id ?? "" } }
    }

    func go() {
        working = true
        let key = "cc-" + machine.trimmed.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }
        Task {
            var added: Account?
            if provider == .claude, let local = accounts.account(source) {
                added = await vps.addClaudeAccount(from: local, machine: key, progress: { progress = $0 })
                if let added { await accounts.addSaved(added) }
            } else if provider == .codex {
                added = await vps.addCodexAccount(name: codexName, machine: key, progress: { progress = $0 }, onCode: { deviceCode = $0 })
                if let added {
                    await accounts.addSaved(added)
                    AppModel.shared.usage.mirror(added.id)
                }
            }
            working = false
            deviceCode = nil
            if added != nil { dismiss() }
        }
    }
}

struct RoutingPanel: View {
    @AppStorage(Prefs.autoRoute) private var autoRoute = true
    @AppStorage(Prefs.autoContinue) private var autoContinue = true
    @AppStorage(Prefs.goOnAfterLimit) private var goOn = true
    @AppStorage(Prefs.reserve) private var reserve = 1.0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Routing").font(.headline)
            Toggle(isOn: $autoRoute) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Auto-route chats")
                    Text("New chats start on the first account in the list with room; a chat you come back to after an hour may move to it.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Toggle(isOn: $autoContinue) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Switch at limits")
                    Text("A chat that hits a limit continues on another account.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: Binding(get: { goOn }, set: { AppModel.shared.sessions.setAutoContinue($0) })) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Auto-continue")
                    Text("With no account left, chats go on by themselves once a limit resets.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Stepper("Keep \(Int(reserve))% of the 5 hours free", value: $reserve, in: 1...30)
            Divider()
            Text("On Auto, an account whose week ends within a day goes first, for what is left of it is lost. Then the one with the most left for the time until its reset. Chats that work at once are spread over the accounts. A week is used to its last percent.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .padding(16)
        .frame(width: 330)
    }
}

struct Suggestions: View {
    @EnvironmentObject var accounts: AccountStore
    @State private var busy: String?

    var body: some View {
        HStack(spacing: 8) {
            Text("Suggested").font(.caption).foregroundStyle(.secondary)
            ForEach(accounts.hints) { h in
                Button {
                    busy = h.email
                    Task {
                        let name = "H" + (h.email.split(separator: "@").first.map(String.init) ?? "x")
                        let a = await accounts.create(provider: h.provider, name: name, email: h.email, host: nil)
                        accounts.startSignIn(a, email: h.email)
                        busy = nil
                    }
                } label: {
                    Label(h.email, systemImage: busy == h.email ? "hourglass" : "plus")
                        .font(.caption).padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Capsule().strokeBorder(Theme.stroke))
                }
                .buttonStyle(.plain)
                .help(h.note)
            }
        }
    }
}

struct AccountActions: View {
    let account: Account
    @EnvironmentObject var accounts: AccountStore
    @EnvironmentObject var usage: UsageMonitor
    @State private var confirmEverywhere = false
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        Menu {
            Button("Read Usage Now") { Task { await usage.refresh(account) } }
            let order = AccountOrder.current(account.provider)
            if let i = order.firstIndex(of: account.id), order.count > 1 {
                Button("Use First") { AccountOrder.set(account.provider, AccountOrder.moved(order, account.id, to: order[0])) }.disabled(i == 0)
                Button("Move Up") { AccountOrder.set(account.provider, AccountOrder.stepped(order, account.id, by: -1)) }.disabled(i == 0)
                Button("Move Down") { AccountOrder.set(account.provider, AccountOrder.stepped(order, account.id, by: 1)) }.disabled(i == order.count - 1)
                Divider()
            }
            Toggle("Use for Auto-route", isOn: Binding(get: { account.routing }, set: { var a = account; a.routing = $0; accounts.update(a) }))
            Button("Rename…") { newName = account.name; renaming = true }
            if account.host == nil {
                Button("Show Profile Folder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: account.home) }
            }
            Divider()
            if Guests.isGuest(account) {
                Button("Leave", role: .destructive) { accounts.remove(account) }
            } else {
                Button(account.isVPS ? "Sign Out on the VPS" : "Sign Out on This Mac", role: .destructive) { Task { await accounts.signOut(account) } }
                Button("Sign Out Everywhere…") { confirmEverywhere = true }
            }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).frame(width: 18, height: 18)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Account actions")
        .alert("Rename \(account.name)", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") { var a = account; a.name = newName.trimmed.isEmpty ? a.name : newName.trimmed; accounts.update(a) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Sign \(account.email ?? account.name) out everywhere?", isPresented: $confirmEverywhere) {
            Button("Sign Out Here, Then Open \(account.provider == .claude ? "claude.ai" : "ChatGPT")", role: .destructive) {
                Task {
                    await accounts.signOut(account)
                    Browsers.open(account.provider == .claude
                        ? URL(string: "https://claude.ai/settings/account")!
                        : URL(string: "https://chatgpt.com/#settings/Security")!)
                }
            }
        } message: {
            Text(account.provider == .claude
                 ? "This Mac's sign-in is revoked first. Then, signed in as this account on claude.ai, choose Log out of all devices under Settings › Account. That ends every session, other people's Claude Code sign-ins and setup-token tokens included."
                 : "This Mac's Codex sign-in is revoked first. Then, signed in as this account on ChatGPT, open Settings › Security › Active sessions and choose Log out all (it can take 30 minutes). OpenAI says that list does not cover Codex CLI sign-ins on other machines, so also change the account's password.")
        }
    }
}

struct Detail: View {
    var label: String
    var value: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(.caption).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
            Text(value).font(.caption).textSelection(.enabled)
        }
    }
}

struct TokenNotes: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Claude Code: in the macOS Keychain, one item per profile folder (“Claude Code-credentials-” plus a hash of the folder). \(AppInfo.name) reads it only to ask Anthropic for that account's usage, and never copies or stores it.")
            Text("Codex: in auth.json inside the profile folder (plain JSON readable only by your user), or in the Keychain item “Codex Auth” when Codex uses the keyring.")
            Text("VPS: a long-lived Claude token in the Vault (this Mac's Keychain), sent to the machine only while a run is going.")
            Text("Claude desktop app profiles (Blue, Green, Red, Diamond, Rainbow): the app signs in its own sessions, so the command-line tool in those folders stays signed out until you press Sign In here.")
        }
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Add Account, one question per step: pick Claude Code or Codex (one click opens the official sign-in), finish in the
/// browser while the sheet waits, then keep or change the name it suggests. Nothing to type first: the email is typed
/// on claude.ai or ChatGPT and the name comes from it. A Claude desktop copy or an SSH server sit behind small links.
struct AddAccountSheet: View {
    enum Step { case pick, apps, server, guest, waiting, done }
    enum Mark { case waiting, ok, failed }

    @EnvironmentObject var accounts: AccountStore
    @Environment(\.dismiss) private var dismiss
    @State private var step: Step = .pick
    @State private var provider: Provider = .claude
    @State private var accountId: String?
    @State private var made = false
    @State private var starting: Provider?
    @State private var name = ""
    @State private var suggested = ""
    @State private var host = ""
    @State private var busy = false
    @State private var message = ""
    @State private var entering = false
    @State private var code = ""

    init() {}

    /// Opens on a later step, for the screenshot check (--sheet-shots).
    init(step: Step, account: Account? = nil, name: String = "") {
        _step = State(initialValue: step)
        _accountId = State(initialValue: account?.id)
        _provider = State(initialValue: account?.provider ?? .claude)
        _name = State(initialValue: name)
        _suggested = State(initialValue: name)
    }

    var account: Account? { accounts.account(accountId) }
    var sign: SignInState? { accountId.flatMap { accounts.signIn[$0] } }

    var body: some View {
        Group {
            switch step {
            case .pick: pick
            case .apps: sub("Copy from a Claude app") { CopyFromApps { follow($0, made: false) }; footer { Spacer(); cancelButton } }
            case .server: sub("Add an SSH server") { server }
            case .guest: GuestJoinView { GuestJoin.shared.close(); dismiss() }
            case .waiting: waiting
            case .done: done
            }
        }
        .padding(24)
        .frame(width: 440)
        .onChange(of: sign?.ok) { _, ok in if step == .waiting, ok == true { enterDone() } }
        .onChange(of: account?.email) { _, _ in
            // The email arrives a moment after the sign-in: follow it unless the name was changed by hand.
            guard step == .done, name == suggested else { return }
            suggested = suggestedName
            name = suggested
            rename(name)
        }
    }

    // MARK: steps

    var pick: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Add an account").font(.title2.weight(.semibold))
            Text("The sign-in opens in your browser.").font(.callout).foregroundStyle(.secondary).padding(.top, 3)
            VStack(spacing: 8) {
                ForEach(Provider.addableCases) { p in
                    ProviderChoice(provider: p, busy: starting == p) { connect(p) }.disabled(starting != nil)
                }
            }
            .padding(.top, 18)
            footer {
                Button("Copy from a Claude app") { step = .apps }.buttonStyle(.link)
                Button("SSH server") { step = .server }.buttonStyle(.link)
                Button("Guest invite") { GuestJoin.shared.step = .ask; step = .guest }.buttonStyle(.link).help("Somebody gave you credit or a seat, by link or by mail")
                Spacer()
                cancelButton
            }
        }
    }

    var waiting: some View {
        let failed = sign?.ok == false
        let link = sign.flatMap { s in s.text.range(of: #"https://\S+"#, options: .regularExpression).map { String(s.text[$0]) } }
        return VStack(spacing: 0) {
            VStack(spacing: 16) {
                mark(failed ? .failed : .waiting)
                VStack(spacing: 5) {
                    Text(failed ? "The sign-in didn't finish" : "Finish in your browser").font(.title3.weight(.semibold))
                    Text(failed ? "Nothing was signed in. Try again, or cancel." : provider == .claude
                         ? "Sign in on claude.ai with any email. This moves on by itself."
                         : "Sign in with ChatGPT. This moves on by itself.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(failed ? lastLine(sign?.text ?? "") : "")
                }
                if !failed {
                    if entering {
                        HStack(spacing: 6) {
                            TextField("Code from the page", text: $code).textFieldStyle(.roundedBorder).onSubmit(sendCode)
                            Button("Send", action: sendCode).disabled(code.trimmed.isEmpty)
                        }
                        .frame(width: 290)
                    } else {
                        HStack(spacing: 18) {
                            if let link, let url = URL(string: link) {
                                Button("Open the page again") { Browsers.open(url) }.help(link)
                            }
                            if provider == .claude { Button("The page shows a code?") { entering = true } }
                        }
                        .buttonStyle(.link).font(.callout)
                    }
                }
            }
            .frame(maxWidth: .infinity).padding(.top, 6)
            footer {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                if failed, let a = account {
                    Button("Try Again") { accounts.startSignIn(a, email: made ? nil : a.email) }.keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    var done: some View {
        let a = account
        let twin = a.flatMap { a in accounts.accounts.first {
            $0.id != a.id && $0.provider == a.provider && !$0.isVPS && $0.email != nil && $0.email?.lowercased() == a.email?.lowercased()
        } }
        let line = [a?.email, AccountLabel.plan(a?.plan)].compactMap { $0 }.joined(separator: " · ")
        return VStack(spacing: 0) {
            VStack(spacing: 16) {
                mark(.ok)
                VStack(spacing: 5) {
                    Text(twin == nil ? "Connected" : "Already connected").font(.title3.weight(.semibold))
                    Text(twin.map { "\(a?.email ?? "This account") is already here as \($0.name)." } ?? (line.isEmpty ? "Signed in" : line))
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                // No name to type: accounts show as their emails everywhere.
            }
            .frame(maxWidth: .infinity).padding(.top, 6)
            footer {
                Spacer()
                if twin != nil {
                    Button("Remove This Copy") { if let a { accounts.remove(a) }; dismiss() }
                    Button("Keep Both", action: finish).keyboardShortcut(.defaultAction)
                } else {
                    Button("Done", action: finish).keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    var server: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Host, as in ~/.ssh/config", text: $host).textFieldStyle(.roundedBorder).onSubmit(addHost)
            Text("Adds every Claude Code and Codex profile on that machine. For the Agents VPS use the VPS tab.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.orange) }
            footer {
                Spacer()
                cancelButton
                Button(busy ? "Adding…" : "Add", action: addHost).keyboardShortcut(.defaultAction)
                    .disabled(busy || host.trimmed.isEmpty)
            }
        }
    }

    // MARK: parts

    var cancelButton: some View { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction) }

    func footer<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 14) { content() }.font(.callout).padding(.top, 22)
    }

    func sub<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Button { step = .pick; message = "" } label: {
                    Image(systemName: "chevron.left").font(.body.weight(.semibold)).frame(width: 18, height: 18)
                }
                .buttonStyle(.borderless).help("Back")
                Text(title).font(.title3.weight(.semibold))
            }
            content()
        }
    }

    /// The provider's icon with a small badge: a spinner while waiting, a check when signed in.
    func mark(_ m: Mark) -> some View {
        ProviderAppIcon(provider: provider, size: 52)
            .overlay(alignment: .bottomTrailing) {
                Group {
                    switch m {
                    case .waiting: ProgressView().controlSize(.small)
                    case .ok: Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(.white, .green)
                    case .failed: Image(systemName: "exclamationmark.circle.fill").font(.system(size: 20)).foregroundStyle(.white, .orange)
                    }
                }
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                .offset(x: 8, y: 8)
            }
            .padding(.bottom, 4)
    }

    // MARK: actions

    func connect(_ p: Provider) {
        starting = p
        Task {
            // No email: it is typed on claude.ai or ChatGPT. The folder gets the next free number.
            let a = await accounts.create(provider: p, name: "", email: nil, host: nil)
            accounts.startSignIn(a)
            starting = nil
            follow(a, made: true)
        }
    }

    func follow(_ a: Account, made: Bool) {
        provider = a.provider
        accountId = a.id
        self.made = made
        entering = false
        code = ""
        step = .waiting
    }

    func enterDone() {
        suggested = suggestedName
        name = suggested
        rename(name)
        step = .done
    }

    /// Cancelling a sign-in that never finished takes the empty profile it made away again.
    func cancel() {
        if let a = account {
            accounts.cancelSignIn(a.id)
            accounts.signIn[a.id] = nil
            if made, !accounts.isSignedIn(a.id) { accounts.remove(a) }
        }
        dismiss()
    }

    func finish() {
        rename(name)
        dismiss()
    }

    func sendCode() {
        guard let id = accountId, !code.trimmed.isEmpty else { return }
        accounts.sendSignInInput(id, code.trimmed)
        code = ""
        entering = false
    }

    func addHost() {
        guard !host.trimmed.isEmpty else { return }
        busy = true
        Task {
            message = await accounts.addHost(host.trimmed)
            busy = false
            if message.hasPrefix("Added") { dismiss() }
        }
    }

    func rename(_ n: String) {
        guard var a = account, !n.trimmed.isEmpty, a.name != n.trimmed else { return }
        a.name = n.trimmed
        accounts.update(a)
    }

    /// The part of the email before @, or the provider and folder number when there's no email (Codex).
    var suggestedName: String {
        if let a = account, a.name != "New account" { return a.name }
        if let e = account?.email, let local = e.split(separator: "@").first, !local.isEmpty {
            return local.prefix(1).uppercased() + local.dropFirst()
        }
        let n = ((account?.home ?? "") as NSString).lastPathComponent.split(separator: "-").last.map(String.init) ?? ""
        return provider.short + (n.isEmpty ? "" : " " + n)
    }

    func lastLine(_ t: String) -> String {
        t.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty } ?? "Try again, or cancel."
    }
}

/// One provider to connect, as a full-width row: icon, name, where you sign in, and an arrow. One click starts it.
struct ProviderChoice: View {
    var provider: Provider
    var busy: Bool
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: action) {
            HStack(spacing: 12) {
                ProviderAppIcon(provider: provider, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(provider.name).font(.body.weight(.medium))
                    Text(provider == .claude ? "Sign in with your Claude account" : "Sign in with ChatGPT")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.right").font(.callout.weight(.semibold))
                        .foregroundStyle(hover ? Theme.text1 : Theme.text3)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(shape.fill(Theme.card)).background(shape.fill(hover ? Theme.hover : .clear))
            .overlay(shape.strokeBorder(Theme.stroke))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(.snappy(duration: 0.12), value: hover)
    }
}

/// The Claude desktop copies' accounts (Red, Green, Diamond…), each with Copy: Coworker Code makes its own profile for
/// that account in its folder and opens the sign-in. The app's own folder, sign-in and sessions stay untouched.
struct CopyFromApps: View {
    var picked: (Account) -> Void
    @EnvironmentObject var accounts: AccountStore
    @EnvironmentObject var model: AppModel
    @State private var working: String?

    var body: some View {
        let apps = AccountStore.claudeAppProfiles()
        VStack(alignment: .leading, spacing: 12) {
            Text("Makes a profile of \(AppInfo.name)'s own for the same account. The app keeps its own sign-in.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if apps.isEmpty {
                Text("No Claude desktop copies found.").font(.callout).foregroundStyle(Theme.text3)
            } else {
                ListBox {
                    ForEach(Array(apps.enumerated()), id: \.element.path) { i, app in
                        row(app)
                        if i < apps.count - 1 { Divider().padding(.leading, 44) }
                    }
                }
            }
        }
    }

    func row(_ app: (name: String, path: String, email: String?)) -> some View {
        let copied = accounts.accounts.first { $0.home.hasPrefix(CoworkerProfiles.folder) && app.email != nil && $0.email?.lowercased() == app.email?.lowercased() }
        return HStack(spacing: 10) {
            ProviderAppIcon(provider: .claude, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text("Claude " + app.name).font(.callout.weight(.medium))
                Text(app.email ?? "Not signed in").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let copied {
                Text("Added as \(copied.name)").font(.caption).foregroundStyle(Theme.text3)
            } else if working == app.path {
                ProgressView().controlSize(.small)
            } else {
                Button("Copy") {
                    working = app.path
                    Task {
                        let a = await accounts.copyIn(name: app.name, email: app.email)
                        accounts.startSignIn(a, email: app.email)
                        working = nil
                        model.selection = .accounts
                        picked(a)
                    }
                }
                .controlSize(.small)
                .disabled(app.email == nil || working != nil)
                .help(app.email == nil ? "That app isn't signed in, so there's no account to copy" : "Make \(AppInfo.name)'s own profile for \(app.email!)")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }
}

/// The free resets an account holds (Codex gives one now and then): a small sign and how many, the rest under the pointer.
/// They were read and stood nowhere, so you had to ask an agent for them (26 Dec 2026). nil when there is none.
struct FreeResets: View {
    let count: Int
    let until: Date?

    init?(_ s: LimitSnapshot?, now: Date = Date()) {
        guard let left = s?.resetsLeft(now: now) else { return nil }
        (count, until) = (left.count, left.until)
    }

    var words: String {
        let f = DateFormatter()
        f.dateFormat = "d MMM"
        return "\(count) free reset\(count == 1 ? "" : "s") for these limits" + (until.map { (count == 1 ? ", until " : ", the first until ") + f.string(from: $0) } ?? "")
    }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "arrow.counterclockwise").font(.system(size: 9.5, weight: .medium))
            Text("\(count)").font(.system(size: 11).monospacedDigit())
        }
        .foregroundStyle(Theme.text2).fixedSize().contentShape(Rectangle())
        .help(words)
        .accessibilityElement(children: .ignore).accessibilityLabel(words)
    }
}
