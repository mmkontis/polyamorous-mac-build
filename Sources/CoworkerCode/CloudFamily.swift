import Foundation

/// Send to Cloud for a chat and all that works under it (30 Dec 2026). Sub-chats used to stay on the Mac with their chat, because the
/// machine has each folder once and a second chat's files replaced the first one's in the middle of its work.
///
/// Now chats share a folder there as they do here:
/// - Those that leave together are stopped together. The first one of a folder brings the files as they stand, the others begin in them.
/// - One that comes later, while others work there, brings only what changed here since (`GitSync.joining`).
/// - The first one back brings the folder as it is by then, half-done work of the others too. From there on both sides are the same
///   again (`moved`), so each one brings back only what is new, and GitSync.apply joins it with what was changed here.
/// - A chat whose agent waits for its sub-chats waits there with a script (`waiter`), which reads how their runs ended.
extension CloudHandoff {
    /// How a chat's folder is made ready on the machine.
    enum Way: Equatable {
        case fresh                       // nobody works in it: checked out as it is here
        case shared                      // others do, and it is the same as here
        case joined(GitSync.Snapshot)    // others do; what changed here since that snapshot is laid over it
    }

    // MARK: who goes

    /// Something to go on with over there: a turn, or work that a finished turn left running.
    static func atWork(_ s: AgentSession) -> Bool { s.state.busy || s.background > 0 }

    /// Send to Cloud on `s` takes these along: the chat itself and everything under it, as far as each is at work here.
    func family(_ s: AgentSession) -> [AgentSession] {
        let store = AppModel.shared.sessions
        var out: [AgentSession] = [], seen: Set<UUID> = [], next = [s]
        while let c = next.popLast() {
            // One that you keep on this Mac stays, and what is under it: it may hold the page you are looking at.
            guard seen.insert(c.id).inserted, c === s || !stays.contains(c.id) else { continue }
            if c.provider == .claude, c.kind != .fan, Self.atWork(c), !inCloud(c), !asking.contains(c.id) { out.append(c) }
            next += store.treeChildren(of: c).filter { !$0.isDraft && $0.archivedAt == nil }.reversed()
        }
        return out
    }

    /// Its rows in a chat's menu, the same as the button on its top line (CloudButton). With nothing at work it goes on there (CloudNext.swift).
    func menu(_ s: AgentSession) -> [MenuEntry] {
        var out: [MenuEntry] = []
        let there = inCloud(s), go = family(s)
        if place(s) == .back { out.append(.item("Coming Back to This Mac…", "icloud.and.arrow.down", disabled: true) {}) }
        else if there { out.append(.item("Bring to This Mac", "icloud.and.arrow.down") { self.recall(s) }) }
        if asking.contains(s.id) {
            out.append(.item("Cancel Move to Cloud", "icloud.slash") { self.keepHere(s) })
        } else if go.isEmpty, goesNext(s) {
            // One that is there has that row already.
            if !there { out.append(.item("Bring to This Mac", "icloud.and.arrow.down") { self.keepHere(s) }) }
        } else if !go.isEmpty || !there && s.provider == .claude && s.kind != .fan {
            out.append(.item("Send to Cloud", "icloud.and.arrow.up") { self.pick(s) })
        }
        return out
    }

    /// The lowest ones first: a chat that waits for its sub-chats has to know which of them are there.
    static func lowestFirst(_ list: [AgentSession]) -> [[AgentSession]] {
        let store = AppModel.shared.sessions
        func depth(_ s: AgentSession) -> Int {
            var n = 0, cur = store.session(s.parentId)
            while let c = cur, n < 50 { n += 1; cur = store.session(c.parentId) }
            return n
        }
        return Dictionary(grouping: list, by: depth).sorted { $0.key > $1.key }.map(\.value)
    }

    /// Its agent started this one and will ask for its report, which can't be had from there: so the chat stays as well.
    func waitsFor(_ s: AgentSession, going: Set<UUID>, staying: Set<UUID>) -> AgentSession? {
        AppModel.shared.sessions.children(of: s).first {
            $0.startedByAgent && $0.archivedAt == nil && records[$0.id] == nil && (staying.contains($0.id) || $0.state.busy && !going.contains($0.id))
        }
    }
    static func waiting(_ k: AgentSession) -> String { "it waits for “\(k.title.clipped(60))”, which stays on this Mac" }

    /// What a turn asked of other chats with the app's tools keeps it here no more than those that are over once called (doneOnceCalled):
    /// its own sub-sessions go along and are waited for there, or it stays with them.
    nonisolated static let ofOtherChats = Set(["start_session", "wait_for_session", "get_session", "list_sessions", "send_message", "stop_session", "open_session", "show_session"].map { "mcp__coworker-code__" + $0 })

    // MARK: one folder, several chats

    nonisolated static func key(_ machine: String, _ root: String) -> String { machine + "|" + root }

    /// The chats that have this folder there.
    func mates(_ key: String, but id: UUID? = nil) -> [Record] {
        records.values.filter { r in r.session != id && r.git.map { Self.key(r.machine, $0.root) } == key }
    }

    /// When this Mac and the machine were last the same in that folder.
    func ground(_ key: String) -> GitSync.Snapshot? { grounds[key] ?? mates(key).first?.git }

    /// They are the same again: every chat that is still there counts from here.
    func moved(_ key: String, to snap: GitSync.Snapshot) async {
        grounds[key] = snap
        for r in mates(key) {
            note(r.session) { $0.git = snap }
            await GitSync.keep(snap.commit, root: snap.root, id: r.sid)
        }
    }

    /// Why a chat can't join those in its folder there, in the words of the machine's script (GitSync.joining).
    func clash(_ out: String, _ key: String, but id: UUID) -> String? {
        guard let line = out.split(separator: "\n").first(where: { $0.hasPrefix("clash ") }) else { return nil }
        let who = who(key, but: id)
        return line.hasSuffix("commits") ? "\(who) made commits in the same folder there, and there are new ones here too" : "the same files are being changed there by \(who)"
    }
    func who(_ key: String, but id: UUID) -> String {
        let names = mates(key, but: id).compactMap { AppModel.shared.sessions.session($0.session)?.title }.sorted()
        return names.isEmpty ? "another chat" : ListFormatter.localizedString(byJoining: names.prefix(3).map { "“\($0.clipped(60))”" })
    }

    // MARK: a chat that waits for its sub-chats

    /// What a chat hears about the sub-sessions its agent started. `since`: when its turn began; reports from before that it has read.
    func kin(_ s: AgentSession, on machine: String, since: Date?) -> String {
        let mine = AppModel.shared.sessions.children(of: s).filter { $0.startedByAgent && $0.archivedAt == nil }
        var there: [(chat: AgentSession, sid: String)] = []
        for k in mine { if let r = records[k.id], r.machine == machine { there.append((k, r.sid)) } }
        let from = since ?? .distantFuture
        let done = mine.filter { !inCloud($0) && !$0.state.busy && $0.updated >= from }.sorted { $0.updated > $1.updated }.prefix(5)
        var out: [String] = []
        if !there.isEmpty {
            out.append("Sub-sessions you started moved here too and go on by themselves, in the same files: "
                       + there.map { "“\($0.chat.title.clipped(80))” (its id on the Mac was \($0.chat.id.uuidString), here it is \($0.sid))" }.joined(separator: ", ")
                       + ". Don't do their work again. Where you would call wait_for_session, run this with a timeout of 600000 ms: bash \(Self.runsDir)/bin/wait.sh "
                       + there.map { $0.sid }.joined(separator: " ") + " (one id or several). It prints the report of each that is done; run it again while it says that one is still at work.")
        }
        for k in done {
            guard let said = k.lastRow(where: { $0.kind == .assistant && $0.meta["inherited"] != "1" && !$0.text.trimmed.isEmpty })?.text.trimmed else { continue }
            out.append("Your sub-session “\(k.title.clipped(80))” is done. In case you haven't read it yet, its report:\n\(said.suffixClipped(6000))")
        }
        return out.isEmpty ? "" : "\n\n" + out.joined(separator: "\n\n")
    }

    /// Waits for runs on the machine, by their session ids, and prints what each said last. Nine minutes at most: a command of
    /// Claude's may take ten.
    nonisolated static let waiter = #"""
    #!/bin/bash
    # Coworker Code: waits for sub-sessions that work on this machine and prints the report of each.
    end=$(($(date +%s) + ${CC_WAIT:-540}))
    for sid in "$@"; do
      D="$HOME/.coworker-cloud/$sid"
      while :; do
        s=$(cat "$D/status" 2>/dev/null || echo none); p=$(cat "$D/pid" 2>/dev/null)
        case "$s" in done|refused) break;; esac
        if [ "$s" = running ] && [ -n "$p" ] && ! kill -0 "$p" 2>/dev/null; then
          sleep 1; [ "$(cat "$D/status")" = running ] && { s=died; break; }; continue
        fi
        if [ "$(date +%s)" -ge "$end" ]; then s=open; break; fi
        sleep 2
      done
      echo "== $sid"
      if [ "$s" = open ]; then echo "Still at work. Run this again to go on waiting for it."; continue; fi
      python3 -I - "$D/run.log" <<'READ'
    import json, sys
    said, back = "", False
    try: rows = open(sys.argv[1], "rb")
    except OSError: rows = []
    for raw in rows:
        try: m = json.loads(raw.decode("utf-8", "replace"))
        except ValueError: continue
        if not isinstance(m, dict): continue
        if m.get("type") == "coworker_cloud": back = m.get("subtype") == "spent"
        if m.get("type") == "assistant" and not m.get("parent_tool_use_id"):
            parts = (m.get("message") or {}).get("content") or []
            text = "\n".join(c.get("text") or "" for c in parts if isinstance(c, dict) and c.get("type") == "text").strip()
            if text: said = text
        if m.get("type") == "result" and not m.get("is_error") and str(m.get("result") or "").strip(): said = str(m["result"]).strip()
    if back: print("It didn't finish here: its accounts ran out, so it goes on on the Mac. What it said last:")
    print(said[-12000:] or "It ended without a report.")
    READ
    done
    """#
}
