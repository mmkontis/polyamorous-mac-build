import AppKit
import SwiftUI

/// ⌘W in the main window closes one thing and never the window: macOS's own Close took the only window away, and the app looked
/// crashed (Minas, 26 Dec 2026). In this order: a picture over the whole page, the side panel's open tab, the open chat. A chat
/// closed this way goes to Archived, and ⌥⌘T brings it back; one that still has something to do stays in the list and is only left.
/// Every other window closes as always. The window itself: ⇧⌘W, or its red button. Caught before the menu, for a Greek keyboard.
@MainActor
enum CloseKey {
    private static var monitor: Any?
    /// The chats ⌘W or an agent (PutAway.swift) put away, the last one last.
    private(set) static var closed: [UUID] = []

    nonisolated static func isClose(_ flags: NSEvent.ModifierFlags, keyCode: UInt16, characters: String?) -> Bool {
        guard flags.intersection([.control, .command, .option, .shift]) == .command else { return false }
        let c = characters?.lowercased() ?? ""
        if c.count == 1, let u = c.unicodeScalars.first, u.isASCII, u.properties.isAlphabetic { return c == "w" }
        return keyCode == 13
    }

    static func isMain(_ w: NSWindow?) -> Bool { w?.identifier?.rawValue.hasPrefix(Onboarding.mainWindowId) == true }

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard isClose(e.modifierFlags, keyCode: e.keyCode, characters: e.charactersIgnoringModifiers) else { return e }
            return MainActor.assumeIsolated {
                guard isMain(e.window) else { return e }
                // Held down it closes one, not the whole list.
                if !e.isARepeat { close(in: e.window) }
                return nil
            }
        }
    }

    /// File › Close Tab.
    static func fromMenu() {
        guard let w = NSApp.keyWindow else { return }
        if isMain(w) { close(in: w) } else { w.performClose(nil) }
    }

    static func close(in w: NSWindow?) {
        let m = AppModel.shared
        if m.fullArtifact != nil { m.fullArtifact = nil; return }
        if m.showDock {
            withAnimation(.snappy(duration: 0.2)) { if let t = m.dockTab { m.closeDockTab(t) } else { m.showDock = false } }
            // The keyboard was in the tab that went: back to the chat with it.
            guard let s = m.selectedSession else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                if let w, w.firstResponder === w, m.selectedSession?.id == s.id { ComposerBus.shared.focus(s.id) }
            }
            return
        }
        guard let s = m.selectedSession else { _ = m.leavePage(); return }
        let stays = staysInList(s)
        // Nowhere else to go: a new chat takes its place, and a new chat itself stays.
        if !m.leavePage() {
            guard !s.isDraft else { return }
            m.newSession()
        }
        guard !stays else { return }
        withAnimation(.snappy(duration: 0.2)) { m.sessions.setArchived(s, true) }
        remember(s)
        if let w { tell("Chat archived. ⌥⌘T brings it back", in: w) }
    }

    /// ⌥⌘T brings this one back next.
    static func remember(_ s: AgentSession) {
        closed.removeAll { $0 == s.id }
        closed.append(s.id)
    }

    static func tell(_ text: String, in w: NSWindow) {
        Toast.show(text, symbol: "archivebox", tint: .secondary, url: nil, near: NSPoint(x: w.frame.minX + 60, y: w.frame.minY + 90))
    }

    /// Something in it, or in a chat under it, is under way, still to come or (`stuck`) waits for you.
    static func works(_ c: AgentSession, stuck: Bool = true) -> Bool {
        c.state.busy || c.background > 0 || c.held != nil || !c.upNext.isEmpty || c.goal?.runs == true || stuck && c.goal?.state == .blocked
            || AppModel.shared.sessions.treeChildren(of: c).contains { works($0, stuck: stuck) }
    }

    /// It has something to do yet, or a place of its own in the app: ⌘W leaves it where it is.
    static func staysInList(_ s: AgentSession) -> Bool {
        let m = AppModel.shared
        return s.isDraft || s.pinned || s.archivedAt != nil || s.id == m.assistantThread?.id || m.jobs.job(thread: s) != nil || m.jobs.owns(s)
            || ChatWindows.shared.open.contains(s.id) || works(s)
    }

    /// File › Reopen Closed Chat.
    static func reopen() {
        let m = AppModel.shared
        while let id = closed.popLast() {
            guard let s = m.sessions.session(id) else { continue }
            if s.archivedAt != nil { withAnimation(.snappy(duration: 0.2)) { m.sessions.setArchived(s, false) } }
            m.selection = .session(id)
            return
        }
    }
}
