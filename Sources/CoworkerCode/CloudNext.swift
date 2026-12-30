import AppKit
import SwiftUI

/// Send to Cloud with nothing at work (30 Dec 2026). It was grey then, for there is no turn to move. Now the next one goes: it begins
/// here, where the message gets all it goes out with (pictures, the goal, what other chats said), and moves as soon as the agent has it,
/// as a turn does that is sent there in the middle (`send`). Until then a pill over the text box says so, and takes it back.
///
/// On a project it is the same for all its chats: what works goes now; with nothing at work the next message in it goes, whichever chat
/// that is written in, a new one too. Once: like every turn in the cloud it comes back here when it ends.
extension CloudHandoff {
    // MARK: picked

    /// Send to Cloud on a chat, whatever it is doing.
    func pick(_ s: AgentSession) {
        guard family(s).isEmpty else { send(s); return }
        Task {
            var why: String? = Self.noMachine
            if remote() != nil { why = await obstacle(s, next: true) }
            if let why { tell("Can't move to the cloud: \(why)", "icloud.slash"); return }
            // It began to work meanwhile.
            guard family(s).isEmpty else { send(s); return }
            mark(s.id, true)
            tell("Its next message runs in the cloud")
            await wake()
        }
    }

    /// The same on a project.
    func pick(_ w: Workspace) {
        let go = atWork(in: w)
        guard go.isEmpty else {
            guard remote() != nil else { tell("Can't move to the cloud: " + Self.noMachine, "icloud.slash"); return }
            send(go)
            tell(go.count == 1 ? "1 chat goes to the cloud" : "\(go.count) chats go to the cloud")
            return
        }
        Task {
            var why: String? = Self.noMachine
            if remote() != nil { why = await Git.root(of: w.path) == nil ? "its folder isn't a git repository" : nil }
            if let why { tell("Can't move to the cloud: \(why)", "icloud.slash"); return }
            mark(w.id, true)
            tell("The next message in \(w.name.clipped(40)) runs in the cloud")
            await wake()
        }
    }

    static let noMachine = "the Agents VPS isn't connected (Accounts › Agents VPS)"

    /// The machine is up by the time the message is written. Nothing is lost when it can't be: the turn asks for it again.
    private func wake() async { try? await remote()?.ensure(waitSeconds: 60) }

    private func tell(_ text: String, _ symbol: String = "icloud.and.arrow.up") {
        Toast.show(text, symbol: symbol, tint: .secondary, url: nil, near: NSEvent.mouseLocation)
    }

    // MARK: who goes with the next turn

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

    /// The project whose next message goes, when this chat could be the one. Nobody's own turns count there: not a job's, nor a sub-session's.
    private func project(for s: AgentSession) -> UUID? {
        guard !nexts.isEmpty, s.provider == .claude, s.kind != .fan, !s.side, !s.quiet, !s.unattended,
              AppModel.shared.accounts.account(s.accountId)?.host == nil,
              let w = AppModel.shared.project(of: s), nexts.contains(w.id) else { return nil }
        return w.id
    }

    /// Its next turn goes to the cloud.
    func goesNext(_ s: AgentSession) -> Bool { nexts.contains(s.id) || project(for: s) != nil }

    /// Taken back: the next turn stays here as well.
    func keepHere(_ s: AgentSession) {
        if let p = project(for: s) { mark(p, false) }
        mark(s.id, false)
    }
    func keepHere(_ w: Workspace) { mark(w.id, false) }

    /// A turn began on this Mac (ClaudeEngine, its first line). The one that was to go goes.
    func turnBegan(_ s: AgentSession) {
        guard !nexts.isEmpty, !inCloud(s), goesNext(s) else { return }
        keepHere(s)
        if let hook = goHook { hook(s) } else { send(s) }
    }

    // MARK: the menus

    /// Its row in a project's menu.
    func menu(_ w: Workspace) -> [MenuEntry] {
        if w.isAssistant || w.isArchived { return [] }
        if nexts.contains(w.id), atWork(in: w).isEmpty { return [.item("Keep on This Mac", "icloud.slash") { self.keepHere(w) }] }
        return [.item("Send to Cloud", "icloud.and.arrow.up") { self.pick(w) }]
    }
}

/// Over the text box of a chat whose next message goes to the cloud; the cross keeps it here.
struct CloudNextPill: View {
    let session: AgentSession
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "cloud").font(.system(size: 11, weight: .medium))
            Text("Next message runs in the cloud").font(.system(size: 12)).lineLimit(1)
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
