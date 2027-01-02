import AppKit

/// Which browser agents use, and where the windows they open go: in the background, and with two screens on the one the
/// user isn't working on. The Safari driver places its own window (tools/driver-mcp, lib/place.mjs); this tells the rest.
@MainActor
enum AgentScreens {
    struct Screen: Equatable { var name: String; var frame: CGRect; var main = false }

    /// The Mac's screens, measured as windows are: from the top left corner of the main one, down.
    static func now() -> [Screen] {
        let all = NSScreen.screens
        guard let top = all.first?.frame.maxY else { return [] }
        return all.enumerated().map { i, s in
            Screen(name: s.localizedName, frame: CGRect(x: s.frame.minX, y: top - s.frame.maxY, width: s.frame.width, height: s.frame.height), main: i == 0)
        }
    }

    /// The app's own window, measured the same way.
    static func home() -> CGRect? {
        guard let top = NSScreen.screens.first?.frame.maxY,
              let w = NSApp.windows.filter({ $0.canBecomeMain && $0.isVisible && !($0 is NSPanel) }).max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else { return nil }
        return CGRect(x: w.frame.minX, y: top - w.frame.maxY, width: w.frame.width, height: w.frame.height)
    }

    /// The biggest screen without the app's window on it; nil with one screen.
    nonisolated static func away(_ screens: [Screen], home: CGRect?) -> Screen? {
        guard screens.count > 1 else { return nil }
        func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }
        let on = home.flatMap { h in screens.max { area($0.frame.intersection(h)) < area($1.frame.intersection(h)) }.flatMap { area($0.frame.intersection(h)) > 0 ? $0 : nil } }
            ?? screens.first(where: \.main) ?? screens[0]
        return screens.filter { $0 != on }.max { area($0.frame) < area($1.frame) }
    }

    /// Several sites at once. An agent left to itself goes through them one after the other, and a site that waits for you holds up the rest.
    nonisolated static let together = "When a task is on several sites or apps that don't wait for each other (sign up at three services, compare four shops), work on all of them at the same time: start one agent or sub-session for each, all in one message, and let each open a tab of its own, in the browser you would use anyway, and give that tab's id as tab on every call (only the driver's Chrome needs new_tab for a second one). Tell each one this, and to go on alone as far as it can. The user sees a live screen of every one of them side by side in the chat. Only the real mouse and keyboard are for one at a time. Two that would change the same thing, or need the same page one after the other, stay with one agent."

    /// For the agent's system prompt.
    nonisolated static func words(_ screens: [Screen], home: CGRect?) -> String {
        var t = "The user keeps working on this Mac while you do. Open web pages, apps and windows in the background: never take the focus, the pointer or the tab they are looking at, unless they ask to see it. When one of their skills or instructions says which browser to use, read it before the first web page and keep to it."
        if let s = away(screens, home: home) {
            let f = s.frame
            t += " There is a second screen. Unless they say otherwise, windows you open go on the one without Coworker Code's window: now “\(s.name)”, left \(Int(f.minX)), top \(Int(f.minY)), \(Int(f.width)) by \(Int(f.height)) points (from the main screen's top left corner). Check again when screens may have changed."
        }
        return t + "\n\n" + together
    }

    static var hint: String { words(now(), home: home()) }
}
