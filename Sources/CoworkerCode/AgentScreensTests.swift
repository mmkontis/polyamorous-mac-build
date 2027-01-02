import Foundation

/// Which screen an agent's windows go to, and which MCP servers a profile keeps.
@MainActor
enum AgentScreensTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let mac = AgentScreens.Screen(name: "Built-in", frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), main: true)
        let above = AgentScreens.Screen(name: "Desk", frame: CGRect(x: -96, y: -1080, width: 1920, height: 1080))
        let small = AgentScreens.Screen(name: "Side", frame: CGRect(x: 1728, y: 0, width: 1280, height: 800))
        let onMac = CGRect(x: 0, y: 33, width: 1728, height: 1084), onDesk = CGRect(x: 0, y: -1000, width: 1200, height: 800)
        check("screens: with one there is nothing to choose", AgentScreens.away([mac], home: onMac) == nil, "")
        check("screens: the app on the Mac sends windows to the other one", AgentScreens.away([mac, above], home: onMac) == above, "")
        check("screens: the app on the other one sends them to the Mac", AgentScreens.away([mac, above], home: onDesk) == mac, "")
        check("screens: of three, the biggest without the app", AgentScreens.away([mac, small, above], home: onMac) == above, "")
        check("screens: with no window of the app, not the main one", AgentScreens.away([mac, above], home: nil) == above, "")
        let one = AgentScreens.words([mac], home: onMac), two = AgentScreens.words([mac, above], home: onMac)
        check("screens: agents are told to stay in the background", one.contains("in the background") && !one.contains("second screen"), one)
        check("screens: several sites are worked on at once, each in a tab of its own", one.contains("at the same time") && one.contains("tab on every call") && two.contains(AgentScreens.together), one)
        check("screens: and where the other screen is", two.contains("“Desk”, left -96, top -1080, 1920 by 1080"), two)

        let safari: JSON = ["command": "node", "args": ["safari.mjs"]], harness: JSON = ["command": "node", "args": ["harness.mjs"]], own: JSON = ["command": "mine"]
        let old: JSON = ["safari": safari, "harness": harness]
        func names(_ j: JSON) -> [String] { j.keys.sorted() }
        check("profiles: a server taken out of the main profile leaves them too",
              names(ProfileSeed.followed(["safari": safari, "harness": harness, "own": own], old: old, main: ["safari": safari])) == ["own", "safari"], "")
        check("profiles: one they changed stays", names(ProfileSeed.followed(["harness": own], old: old, main: ["safari": safari])) == ["harness"], "")
        check("profiles: one put into the main profile comes to them, one they dropped doesn't",
              names(ProfileSeed.followed(["own": own], old: ["safari": safari], main: ["safari": safari, "linear": own])) == ["linear", "own"], "")
        check("profiles: the first time, only the one known to be gone goes",
              names(ProfileSeed.followed(["harness": harness, "own": own], old: ["safari": safari, "harness": NSNull()], main: ["safari": safari])) == ["own"], "")
        check("profiles: a changed command goes along",
              ProfileSeed.followed(["safari": safari], old: ["safari": safari], main: ["safari": own]).d("safari")?.s("command") == "mine", "")
    }
}
