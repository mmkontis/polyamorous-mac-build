import AppKit
import SwiftUI

/// The pages of `--look-shots DIR limit`: the notice of a chat at a usage limit (AutoContinue.swift), in each of its states.
@MainActor
enum AutoContinueShots {
    static func pages() -> [LookShots.Page] {
        let m = AppModel.shared, store = m.sessions
        /// `room`: an account is free again. `others`: how many more stopped.
        func page(_ name: String, _ size: NSSize = NSSize(width: 1240, height: 800), auto: Bool, room: Bool, others: Int, goal: Bool = true, settings: Bool = false) -> LookShots.Page {
            LookShots.Page(name: name, size: size, wait: 1.6) {
                LookDemo.limits()
                m.railPage = .chats
                m.projectFocus = nil
                let now = Date(), free = now.addingTimeInterval(40 * 60)
                if !room { for id in ["demo-claude", "demo-claude-2"] { m.usage.snapshots[id]?.limitedUntil = free } }
                UserDefaults.standard.set(auto, forKey: Prefs.goOnAfterLimit)
                let chats = [LookDemo.calendar!] + ["Invoice export", "Email templates", "Offline tiles"].compactMap { t in store.sessions.first { $0.title == t } }
                for (i, s) in chats.enumerated() {
                    (s.goal, s.held, s.atLimit, s.banner, s.persistent) = (nil, nil, nil, nil, false)
                    s.items.removeAll { $0.kind == .error }
                    guard i <= others else { continue }
                    s.updated = now
                    s.accountId = "demo-claude"
                    s.atLimit = free.addingTimeInterval(20)
                    s.append(.error("You've hit your 5-hour limit · resets \(Dates.clock(free)) (Europe/Athens)"))
                    if goal, i == 0 {
                        s.persistent = true
                        s.goal = Goal(text: "The booking page runs on the new calendar and old links work", state: auto ? .waiting : .paused, word: "The usage limit resets at \(Dates.clock(free))", nextAt: auto ? s.atLimit : nil)
                    } else {
                        s.held = HeldMessage(text: "go on", until: s.atLimit!, say: auto ? "This chat goes on by itself at \(Dates.clock(s.atLimit!))." : SessionStore.restWords(.claude, s.atLimit!), paused: auto ? nil : true)
                        s.banner = s.held?.say
                    }
                }
                m.selection = .session(LookDemo.calendar.id)
            }
        }
        /// The notice over the box when a goal stands still, and the next steps under an answer.
        func still(_ name: String, size: NSSize = NSSize(width: 1240, height: 800), _ state: Goal.State, _ word: String) -> LookShots.Page {
            LookShots.Page(name: name, size: size, wait: 1.6) {
                SuggestionButton.pointed = nil
                m.railPage = .chats
                m.projectFocus = nil
                let s = LookDemo.calendar!
                (s.held, s.atLimit, s.banner, s.persistent) = (nil, nil, nil, true)
                s.items.removeAll { $0.kind == .error }
                s.goal = Goal(text: "The booking page runs on the new calendar and old links work", state: state, word: word)
                s.append(TItem(kind: .assistant, text: "The booking page runs on the new calendar.\n\n<suggest about=\"Every old booking link opens the right day\">Redirect the old links</suggest>\n<suggest about=\"Covers time zones and full days\">Add calendar tests</suggest>\n<suggest>Open a pull request</suggest>"))
                m.selection = .session(s.id)
            }
        }
        /// A reached goal in its one line, and the next steps in their row under the answer.
        func steps(_ name: String, _ size: NSSize, pointed: String? = nil) -> LookShots.Page {
            LookShots.Page(name: name, size: size, wait: 1.6) {
                SuggestionButton.pointed = pointed
                m.railPage = .chats
                m.projectFocus = nil
                let s = LookDemo.calendar!
                (s.held, s.atLimit, s.banner, s.persistent, s.goal) = (nil, nil, nil, true, nil)
                s.items.removeAll { $0.kind == .error }
                s.append(TItem(kind: .assistant, text: "The website and its forms work, and both are tested.\n\n<suggest about=\"Puts the website and API server live, with the forms fixed\">Publish website and API</suggest>\n<suggest about=\"Brings back only the tag that counts results for the grant\">Restore the ad tag</suggest>\n<suggest site=\"github.com\">Open a pull request</suggest>"))
                var r = TItem(kind: .result, text: "")
                r.meta["duration"] = "165"
                s.append(r)
                var n = TItem.note("Goal reached: The old ads are gone from the website's code (scripts, toolbox, tag and guides), and so is everything else left of them, such as the empty form pages. Contact and sign-up still work, and all tests pass.")
                n.meta["goal"] = "reached"
                s.append(n)
                m.selection = .session(s.id)
            }
        }
        let question = "Which calendar should old bookings move to: the team's shared one, or each doctor's own? The shared one keeps every link as it is, the doctors' own ones need a new link for 214 bookings."
        return [
            steps("steps", NSSize(width: 1240, height: 800)),
            steps("steps-narrow", NSSize(width: 820, height: 720)),
            steps("steps-first-pointed", NSSize(width: 1240, height: 800), pointed: "Publish website and API"),
            steps("steps-pointed", NSSize(width: 1240, height: 800), pointed: "Restore the ad tag"),
            still("needs", .blocked, question),
            still("needs-narrow", size: NSSize(width: 820, height: 720), .blocked, question),
            still("paused", .paused, "3 turns in a row changed nothing"),
            page("goes", auto: true, room: false, others: 3),
            page("off", auto: false, room: false, others: 0, goal: false),
            page("ticked", auto: true, room: false, others: 0),
            page("room", auto: false, room: true, others: 3),
            page("narrow", NSSize(width: 820, height: 720), auto: false, room: true, others: 3),
        ]
    }
}
