import AppKit
import SwiftUI

/// The pages of `--look-shots DIR dots`: every state a chat's row has, Unread First, and the cards of chats that are done.
@MainActor
enum DotShots {
    static func pages() -> [LookShots.Page] {
        let m = AppModel.shared, d = UserDefaults.standard, store = m.sessions
        func named(_ t: String) -> AgentSession? { store.sessions.first { $0.title == t } }
        func states() {
            // Read all but two, one of them under another chat.
            for s in store.sessions { s.lastWorked = Date().addingTimeInterval(-3600); NeedsYouIndex.shared.markSeen(s.id) }
            for t in ["Email templates", "Test in landscape"] { named(t)?.lastWorked = Date().addingTimeInterval(20) }
            if let s = named("Invoice export") {
                s.held = HeldMessage(text: "go on", until: .distantFuture, say: "Every Claude account is limited. This chat goes on by itself at 17:00.")
                s.banner = s.held?.say
            }
            if let s = named("New post template") { s.lastWorked = Date().addingTimeInterval(20) }
            if let s = named("Offline tiles") { s.state = .failed("API Error: 500"); s.objectWillChange.send() }
            SidebarOrder.shared.forgetUnread()
            SidebarOrder.shared.noteActivity()
        }
        func toasts() {
            DoneToasts.stay = 600
            DoneToasts.shared.clear()
            for t in ["Offline tiles", "Login on iPad", "Email templates"] {
                guard let s = named(t) else { continue }
                if t == "Offline tiles" { s.items.insert(.error("API Error: 500 Internal server error"), at: s.items.count - 1) }
                DoneToasts.shared.done(s)
                if t == "Offline tiles" { s.items.removeAll { $0.kind == .error } }
            }
        }
        func page(_ name: String, _ size: NSSize = NSSize(width: 1240, height: 800), sort: SidebarSort = .activity, focus: Bool = false, bar: Look.Bar? = nil, cards: Bool = false) -> LookShots.Page {
            LookShots.Page(name: name, size: size, wait: 2.4) {
                DoneToasts.shared.clear()
                if let bar { Look.shared.bar = bar }
                m.railPage = .chats
                m.projectFocus = focus ? LookDemo.harbor.id : nil
                m.selection = .session(LookDemo.calendar.id)
                d.set(sort.rawValue, forKey: SidebarSort.key)
                states()
                if cards { toasts() }
            }
        }
        return [page("all"), page("unread-first", sort: .unread, focus: true, cards: true), page("recent", focus: true), page("full-bar", sort: .unread, focus: true, bar: .full),
                page("narrow", NSSize(width: 820, height: 640), sort: .unread, cards: true)]
    }
}
