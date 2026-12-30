import AppKit
import SwiftUI

// archive_session: "if it's fixed, archive this session" had no way to happen, for only a person could archive a chat (30 Dec 2026).
// A chat that is told to put itself away does so in the middle of its own turn, so it goes later: once its answer is there and nothing
// in it is under way or waits for you. Another chat you name goes at once when it is at rest. Both come back with Unarchive or ⌥⌘T.

@MainActor
enum PutAway {
    /// Why it can't be archived, in words an agent can pass on; nil when it can.
    static func cant(_ s: AgentSession) -> String? {
        let m = AppModel.shared
        if s.side { return "“\(s.asked)” is a side chat. It goes where the chat it was asked on goes." }
        if s.kind == .fan { return "“\(s.title)” is one run of a comparison and stays with it." }
        if s.id == m.assistantThread?.id { return "The Assistant's chat stays where it is." }
        if m.jobs.job(thread: s) != nil || m.jobs.owns(s) { return "“\(s.title)” belongs to a job or an employee. Pause or delete that instead." }
        if s.archivedAt != nil { return "“\(s.title)” is in the archive already." }
        return nil
    }

    /// Asked to be archived: "done" when it went at once, "later" when it goes once its work is over.
    static func ask(_ s: AgentSession, own: Bool) -> String {
        guard own || CloseKey.works(s, stuck: false) else { go(s); return "done" }
        s.archiveWhenDone = true
        AppModel.shared.sessions.save()
        return "later"
    }

    /// Back in the list, or no longer about to go. What became of it: "back", "off" or "" when there was nothing to undo.
    static func undo(_ s: AgentSession) -> String {
        let store = AppModel.shared.sessions
        if s.archivedAt != nil { withAnimation(.snappy(duration: 0.2)) { store.setArchived(s, false) }; return "back" }
        guard s.archiveWhenDone else { return "" }
        s.archiveWhenDone = false
        store.save()
        return "off"
    }

    /// Its work is over and nothing in it asks for you: not a question, not an error, not a goal that is stuck or that you stopped.
    static func over(_ s: AgentSession) -> Bool {
        guard s.archiveWhenDone, cant(s) == nil, !CloseKey.works(s), FinishedChats.isDone(s), s.engine?.expectsWake != true, !s.state.isFailed, s.sends == 0 || s.stopped != s.sends else { return false }
        return (!Goals.on(s) || s.goal == nil || Goals.reached(s)) && Needs.of(s, unread: true) == nil
    }

    /// Every ten seconds (SessionStore.tenSeconds): those whose time has come. The one you are reading stays open on the page.
    static func tick() {
        for s in AppModel.shared.sessions.sessions where s.archiveWhenDone && over(s) { go(s) }
    }

    private static func go(_ s: AgentSession) {
        withAnimation(.snappy(duration: 0.2)) { AppModel.shared.sessions.setArchived(s, true) }
        CloseKey.remember(s)
        guard NSApp?.isActive == true, let w = NSApp.windows.first(where: { CloseKey.isMain($0) && $0.isVisible }) else { return }
        CloseKey.tell("“\(s.title.clipped(40))” archived. ⌥⌘T brings it back", in: w)
    }
}
