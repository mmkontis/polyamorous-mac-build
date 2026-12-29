import AppKit
import SwiftUI

/// The pages of `--look-shots DIR accounts`: nine made-up accounts with the limits this Mac had on 26 Dec 2026 (AccountOrder.swift).
@MainActor
enum AccountShots {
    private static var window: NSWindow?

    static func demo() {
        let now = Date(), hour = 3600.0
        // Left of the five hours and when they reset, the same for the week, in hours.
        let rows: [(String, Double, Double?, Double, Double)] = [
            ("alex", 97, 2.6, 99, 151.8), ("alex.work", 7, 4.3, 3, 65.8), ("studio", 0, 1.8, 79, 150.8), ("bookings", 0, 1, 33, 99.8), ("team", 0, 3.6, 8, 11.8),
            ("podcast", 100, nil, 5, 41.8), ("events", 100, nil, 5, 0.8), ("kitchen", 0, 3.6, 48, 82.8), ("harbor", 0, 1.1, 13, 23.8)]
        func account(_ n: String, _ p: Provider) -> Account {
            Account(id: "demo-\(p.rawValue)-" + n, provider: p, home: LookDemo.root.appendingPathComponent("accounts/\(p.rawValue)-" + n).path, host: nil, name: n, email: n + "@harbor.example", plan: p == .codex ? "pro" : "max")
        }
        AppModel.shared.accounts.setForTests(rows.map { account($0.0, .claude) } + [account("alex", .codex)])
        func at(_ h: Double?) -> Date? { h.map { now.addingTimeInterval($0 * hour) } }
        var snaps = Dictionary(uniqueKeysWithValues: rows.map { n, five, fiveIn, week, weekIn in
            ("demo-claude-" + n, LimitSnapshot(at: now, windows: [LimitWindow(key: "five_hour", label: "5h", used: 100 - five, resetsAt: at(fiveIn), minutes: 300),
                                                                  LimitWindow(key: "seven_day", label: "Week", used: 100 - week, resetsAt: at(weekIn), minutes: 10080)],
                                               plan: nil, status: "allowed", error: nil, source: "demo"))
        })
        snaps["demo-codex-alex"] = LimitSnapshot(at: now, windows: [LimitWindow(key: "codex.primary", label: "Week", used: 1, resetsAt: at(150), minutes: 10080)], plan: nil, status: nil, error: nil, source: "demo")
        AppModel.shared.usage.setForTests(snaps, ["demo-claude-alex": ["five_hour": [.init(t: now.addingTimeInterval(-3000), u: 0), .init(t: now.addingTimeInterval(-1200), u: 40), .init(t: now, u: 90)]]])
    }

    static func pages() -> [LookShots.Page] {
        let m = AppModel.shared, d = UserDefaults.standard
        func page(_ name: String, _ size: NSSize = NSSize(width: 1240, height: 860), used: Bool = false, _ then: @escaping () -> Void = {}) -> LookShots.Page {
            LookShots.Page(name: name, size: size, wait: 1.6) {
                demo()
                window?.close(); window = nil
                d.set(used, forKey: LimitNumber.key)
                AccountOrder.set(.claude, nil)
                m.railPage = .chats
                m.projectFocus = nil
                AccountStrip.openAccounts()
                then()
            }
        }
        return [
            page("auto"),
            page("used", used: true),
            page("yours") { AccountOrder.set(.claude, ["podcast", "events", "alex", "studio", "bookings", "team", "alex.work", "kitchen", "harbor"].map { "demo-claude-" + $0 }) },
            page("narrow", NSSize(width: 860, height: 860)),
            LookShots.Page(name: "settings", wait: 1.6, window: { window }) {
                demo()
                AccountOrder.set(.claude, nil)
                d.set(false, forKey: LimitNumber.key)
                let v = Form { AccountLimits() }.formStyle(.grouped).frame(width: 520, height: 480)
                    .environmentObject(m).environmentObject(m.accounts).environmentObject(m.usage).environmentObject(m.sessions)
                let w = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 520, height: 480), styleMask: [.titled, .closable], backing: .buffered, defer: false)
                w.isReleasedWhenClosed = false
                w.title = "Settings"
                w.contentView = NSHostingView(rootView: v)
                w.orderFront(nil)
                window = w
            },
        ]
    }
}
