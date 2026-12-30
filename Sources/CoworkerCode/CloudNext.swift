import AppKit
import SwiftUI

/// Send to Cloud is one click (30 Dec 2026): on a chat's top line, in its menu, and on a project for all its chats. Nobody is asked, neither
/// you nor the agent.
///
/// - A chat at work goes in the middle of its turn (`send`). A quiet one that isn't done goes on by itself from its conversation: its turn
///   begins here, where it gets all it goes out with (pictures, the goal, what other chats said), and moves as soon as the agent has it.
/// - From then on each of its turns runs there. Between two it is back here, with its files, so it can be read and kept at any time.
///   It used to go once, and the next turn was on the Mac again.
/// - Bring Back, or Keep on This Mac, ends that.
extension CloudHandoff {
    // MARK: picked

    /// Said to a quiet chat that goes on because it was sent there.
    static let onPrompt = "(From Coworker Code, not from the user.) The user pressed Send to Cloud on this chat: it moves to a cloud machine, and you go on there by yourself from where the conversation stopped. Look at what was cut off or left open and do it, without asking first. If everything is done, say so in one line and start nothing new."

    /// Send to Cloud on a chat, whatever it is doing.
    func pick(_ s: AgentSession, again: Bool = false) {
        guard !asking.contains(s.id) else { return }
        told[s.id] = nil
        guard connected() != nil else { tell("Can't move to the cloud: \(Self.noMachine)", "icloud.slash"); return }
        stay(s.id, false)
        mark(s.id, true)
        guard family(s).isEmpty else { send(s); return }
        asking.insert(s.id)
        Task {
            let why = await ready([s], quiet: true)[s.id]
            asking.remove(s.id)
            if let why {
                // A click isn't lost to that: it stays picked, and goes by itself.
                if Self.opensSoon(why), goesNext(s) {
                    if !again { tell("The cloud has no start free right now. This chat goes by itself once it has") }
                    later(s)
                    return
                }
                mark(s.id, false)
                tell("Can't move to the cloud: \(why)", "icloud.slash")
                return
            }
            // Taken back meanwhile, or you wrote in it: that turn goes.
            guard goesNext(s), !inCloud(s) else { return }
            guard family(s).isEmpty else { send(s); return }
            let more = Self.isOpen(s)
            if more || !again { tell(more ? "It goes on in the cloud" : "It runs in the cloud from its next message") }
            if more { goOn(s) }
        }
    }

    /// The service starts only so many machines an hour, and says so. That passes within the hour, unlike its daily limit.
    static func opensSoon(_ why: String) -> Bool { why.contains("in the last hour") }

    /// Picked once more in a while, unless it was kept here or anything was said in it meanwhile.
    private func later(_ s: AgentSession) {
        let said = s.sends
        Task {
            try? await Task.sleep(for: .seconds(Self.again))
            guard AppModel.shared.sessions.session(s.id) === s, s.sends == said, goesNext(s), !inCloud(s), !Self.atWork(s) else { return }
            pick(s, again: true)
        }
    }
    static let again = 180.0

    /// Something is left to go on with, without you. Not when it is done, or waits for an answer.
    static func isOpen(_ s: AgentSession) -> Bool {
        if s.state == .waiting || s.hasOpenQuestion { return false }
        if AppModel.shared.sessions.isPaused(s) || !s.upNext.isEmpty { return true }
        return s.engineId != nil && s.held == nil && !Goals.reached(s) && s.goal?.state != .blocked && PlainQuestion.of(s) == nil
    }

    /// A quiet chat goes on by itself. Its turn moves as it begins (turnBegan).
    func goOn(_ s: AgentSession) {
        if let hook = onHook { hook(s); return }
        let store = AppModel.shared.sessions
        if store.isPaused(s) { store.continueAll([s]) }
        else if !s.upNext.isEmpty { store.resumeQueue(s) }
        else { Task { await store.send(s, Self.onPrompt, echo: false) } }
    }

    /// Send to Cloud on a project: what works goes now, what stands still and isn't done goes on there, the rest with its next message,
    /// new chats too.
    func pick(_ w: Workspace) {
        guard let remote = connected() else { tell("Can't move to the cloud: " + Self.noMachine, "icloud.slash"); return }
        for s in chats(in: w) { stay(s.id, false); told[s.id] = nil }
        mark(w.id, true)
        let go = atWork(in: w), still = standing(in: w)
        send(go)
        asking.formUnion(still.map(\.id))
        let n = go.count + still.count
        tell(n == 0 ? "Chats in \(w.name.clipped(40)) run in the cloud from their next message" : "\(n) chat\(n == 1 ? " goes" : "s go") to the cloud, the others with their next message")
        Task {
            guard !still.isEmpty else {
                if go.isEmpty { try? await remote.ensure(waitSeconds: 60) }
                return
            }
            let kept = await ready(still, quiet: true)
            asking.subtract(still.map(\.id))
            for s in still { if let why = kept[s.id], !why.isEmpty { if Self.opensSoon(why) { later(s) } else { stayed(s, why) } } }
            // One after the other: a dozen agents that start at the same moment are too much for the Mac.
            let on = still.filter { kept[$0.id] == nil && goesNext($0) && !inCloud($0) && !Self.atWork($0) }
            if let hook = onHook { on.forEach(hook) } else { AppModel.shared.sessions.continueAll(on) }
        }
    }

    /// The machine, also when the app has no key for it yet but this Mac does: nobody has to go to Accounts first.
    private func connected() -> CloudRemote? {
        if let r = remote() { return r }
        return AppModel.shared.vps.importFromEnvFiles() ? remote() : nil
    }

    static let noMachine = "the Agents VPS isn't connected (Accounts › Agents VPS)"

    private func tell(_ text: String, _ symbol: String = "icloud.and.arrow.up") {
        Toast.show(text, symbol: symbol, tint: .secondary, url: nil, near: NSEvent.mouseLocation)
    }

    // MARK: who goes

    /// The chats of a project that can work there: not a job's, a comparison's or what an agent started, which goes with its chat.
    func chats(in w: Workspace) -> [AgentSession] {
        AppModel.shared.sessions.sessions.filter { $0.archivedAt == nil && project(for: $0, marked: false) == w.id }
    }

    /// What works in a project and can go: every chat and sub-chat in it.
    func atWork(in w: Workspace) -> [AgentSession] {
        let model = AppModel.shared
        var out: [AgentSession] = []
        for s in model.sessions.workingSessions {
            guard s.provider == .claude, s.kind != .fan, !s.side, s.archivedAt == nil, !inCloud(s), !asking.contains(s.id) else { continue }
            if model.project(of: s)?.id == w.id { out.append(s) }
        }
        return out.sorted { $0.created < $1.created }
    }

    /// What stands still in it though it isn't done, and goes on with one word (SessionStore.isPaused).
    func standing(in w: Workspace) -> [AgentSession] {
        let store = AppModel.shared.sessions
        return chats(in: w).filter { !inCloud($0) && !asking.contains($0.id) && !Self.atWork($0) && store.isPaused($0) && store.limitRest($0) == nil }
            .sorted { $0.updated > $1.updated }
    }

    /// The project this chat goes with. Nobody's own turns count there: not a job's, nor a sub-session's.
    private func project(for s: AgentSession, marked: Bool = true) -> UUID? {
        guard s.provider == .claude, s.kind != .fan, !s.side, !s.quiet, !s.unattended, AppModel.shared.accounts.account(s.accountId)?.host == nil,
              let w = AppModel.shared.project(of: s), !marked || nexts.contains(w.id) else { return nil }
        return w.id
    }

    /// Its turns go to the cloud.
    func goesNext(_ s: AgentSession) -> Bool {
        guard !nexts.isEmpty else { return false }
        return nexts.contains(s.id) || !stays.contains(s.id) && project(for: s) != nil
    }

    /// Its turns stay here from now on, also when its project's go.
    func keepHere(_ s: AgentSession) {
        mark(s.id, false)
        if project(for: s) != nil { stay(s.id, true) }
    }
    func keepHere(_ w: Workspace) {
        mark(w.id, false)
        for s in chats(in: w) { mark(s.id, false); stay(s.id, false) }
    }

    /// Bring Back: out of the cloud in the middle of its turn, which goes on here.
    func recall(_ s: AgentSession) {
        keepHere(s)
        _ = stopCloud(s, back: true)
    }

    /// A turn began on this Mac (ClaudeEngine, its first line). It goes there when the chat's turns do.
    func turnBegan(_ s: AgentSession) {
        if hereOnce.remove(s.id) != nil { return }
        guard !inCloud(s), !asking.contains(s.id), goesNext(s) else { return }
        if let hook = goHook { hook(s) } else { send(family(s)) }
    }

    // MARK: the menus

    /// Its rows in a project's menu.
    func menu(_ w: Workspace) -> [MenuEntry] {
        if w.isAssistant || w.isArchived { return [] }
        let send = MenuEntry.item("Send All Chats to Cloud", "icloud.and.arrow.up") { self.pick(w) }
        guard nexts.contains(w.id) else { return [send] }
        let there = chats(in: w).filter { inCloud($0) }
        let back: MenuEntry = there.isEmpty ? .item("Keep on This Mac", "icloud.slash") { self.keepHere(w) }
            : .item("Bring All Back to This Mac", "icloud.and.arrow.down") { self.keepHere(w); there.forEach(self.recall) }
        return atWork(in: w).contains(where: { !goesNext($0) }) ? [send, back] : [back]
    }

    /// What the button on a chat's top line shows and does; nil where there is none.
    enum Place: Equatable { case mac, readying, next, cloud }
    func place(_ s: AgentSession) -> Place? {
        guard s.provider == .claude, s.kind != .fan, !s.side, AppModel.shared.accounts.account(s.accountId)?.host == nil else { return nil }
        if inCloud(s) { return .cloud }
        if asking.contains(s.id) { return .readying }
        return goesNext(s) ? .next : .mac
    }
}

/// Send to Cloud on a chat's top line, always in sight: one click there, one click back. A right-click has its project too.
struct CloudButton: View {
    @ObservedObject var session: AgentSession

    var body: some View {
        let cloud = CloudHandoff.shared
        if let place = cloud.place(session) {
            QuietIcon(symbol: Self.symbol(place), size: 13.5, on: place == .cloud, help: Self.help(place)) {
                switch place {
                case .mac: cloud.pick(session)
                case .readying: break
                case .next: cloud.keepHere(session)
                case .cloud: cloud.recall(session)
                }
            }
            .rightClickMenu { Self.menu(session) }
        }
    }

    static func symbol(_ p: CloudHandoff.Place) -> String {
        switch p {
        case .mac: return "icloud.and.arrow.up"
        case .readying: return "arrow.triangle.2.circlepath.icloud"
        case .next: return "cloud"
        case .cloud: return "cloud.fill"
        }
    }
    static func help(_ p: CloudHandoff.Place) -> String {
        switch p {
        case .mac: return "Send to Cloud: it goes on there by itself"
        case .readying: return "Getting the cloud machine ready"
        case .next: return "Runs in the cloud from its next message. Click to keep it on this Mac"
        case .cloud: return "Works in the cloud. Click to bring it back to this Mac"
        }
    }
    @MainActor static func menu(_ s: AgentSession) -> [MenuEntry] {
        let cloud = CloudHandoff.shared
        return cloud.menu(s) + (AppModel.shared.project(of: s).map { cloud.menu($0) } ?? [])
    }
}

/// Over the text box of a chat whose messages go to the cloud; the cross keeps it here.
struct CloudNextPill: View {
    let session: AgentSession
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "cloud").font(.system(size: 11, weight: .medium))
            Text("Runs in the cloud").font(.system(size: 12)).lineLimit(1)
            Button { CloudHandoff.shared.keepHere(session) } label: {
                Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold)).foregroundStyle(hovering ? Theme.text1 : Theme.text3)
                    .frame(width: 14, height: 14).contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { hovering = $0 }
            .help("Keep it on this Mac").accessibilityLabel("Keep it on this Mac")
        }
        .foregroundStyle(Theme.text2)
        .padding(.leading, 10).padding(.trailing, 7).padding(.vertical, 4)
        .background(Capsule().fill(Theme.hover))
        .padding(.horizontal, 20).padding(.bottom, 6)
        .frame(maxWidth: 880, alignment: .leading)
    }
}
