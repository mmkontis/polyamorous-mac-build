import SwiftUI

/// Which build is running, for tying sessions, turns, bug reports and exits.log lines to it.
/// `version` (CFBundleShortVersionString) is in App.swift; the build number is CFBundleVersion, which `ship.sh`
/// raises for every build (`version.env`). A `swift build` binary run outside the app bundle says "dev".
extension AppInfo {
    static let build = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "dev"
    /// "0.1.0 (2)", the way it is written everywhere.
    static var label: String { "\(version) (\(build))" }

    /// Stamped on rows as `meta["app"]`: the build each turn ran on.
    static let rowKey = "app"

    /// A row stamped with the running build, when it is a turn's message or its end and has no stamp yet.
    static func stamped(_ item: TItem, label: String = AppInfo.label) -> TItem {
        guard item.kind == .user || item.kind == .result, item.meta[rowKey] == nil else { return item }
        var it = item
        it.meta[rowKey] = label
        return it
    }

    /// The builds a session's turns ran on, oldest first, each once ("0.1.0 (2), 0.1.0 (3)").
    static func turnBuilds(_ items: [TItem]) -> [String] {
        var seen: [String] = []
        for it in items where it.kind == .result {
            if let v = it.meta[rowKey], v != seen.last, !seen.contains(v) { seen.append(v) }
        }
        return seen
    }
}

/// Settings › Coworker Code: the running version and build, and the update line (Updater.swift).
struct AppVersionSettings: View {
    var body: some View {
        Section("\(AppInfo.name)") {
            LabeledContent("Version", value: AppInfo.label)
                .textSelection(.enabled)
            UpdateStatusRow()
            CLIUpdateRow()
        }
    }
}

@MainActor
enum AppVersionTests {
    static func unitChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { report(name, ok, detail) }
        CLIUpdaterTests.unitChecks(report)
        let u = AppInfo.stamped(TItem(kind: .user, text: "go"), label: "1.2.3 (45)")
        let r = AppInfo.stamped(TItem(kind: .result), label: "1.2.3 (45)")
        let t = AppInfo.stamped(TItem(kind: .tool), label: "1.2.3 (45)")
        check("version: a message and a turn's end get the build", u.meta["app"] == "1.2.3 (45)" && r.meta["app"] == "1.2.3 (45)")
        check("version: other rows stay unstamped", t.meta["app"] == nil)
        let again = AppInfo.stamped(r, label: "9.9.9 (99)")
        check("version: a stamped row keeps its first build", again.meta["app"] == "1.2.3 (45)")
        var old = TItem(kind: .result); old.meta = ["duration": "3"]
        check("version: turn builds list each build once, oldest first",
              AppInfo.turnBuilds([old, r, r, AppInfo.stamped(TItem(kind: .result), label: "1.2.3 (46)")]) == ["1.2.3 (45)", "1.2.3 (46)"])
        check("version: the label has the build", AppInfo.label.hasSuffix("(\(AppInfo.build))"))
        let s = AgentSession(provider: .claude, title: "v", accountId: "", cwd: NSTemporaryDirectory())
        check("version: a new session records the build it was made on", s.appVersion == AppInfo.label)
        s.append(TItem(kind: .result))
        check("version: appended turn ends carry the build", s.items.last?.meta["app"] == AppInfo.label)
        var rec = s.record
        let back = AgentSession(record: rec)
        check("version: the build survives a save", back.appVersion == AppInfo.label)
        rec.appVersion = nil
        if let d = try? JSONEncoder().encode(rec), let r2 = try? JSONDecoder().decode(SessionRecord.self, from: d) {
            check("version: an old session without one shows nothing", AgentSession(record: r2).appVersion == nil)
        } else {
            check("version: an old session without one shows nothing", false, "record did not round trip")
        }
        typealias U = AppUpdater
        let full: [String: Any] = ["SUFeedURL": "https://media.humanlike.co/coworker-code/appcast.xml", "SUPublicEDKey": "k"]
        check("updates: a release build with a feed and key starts", U.reasonNotToStart(info: full, bundlePath: "/x/Coworker Code.app", developerRun: false) == nil)
        check("updates: developer runs never update", U.reasonNotToStart(info: full, bundlePath: "/x/Coworker Code.app", developerRun: true) != nil)
        check("updates: a bare binary never updates", U.reasonNotToStart(info: full, bundlePath: "/x/.build/release", developerRun: false) != nil)
        check("updates: no key, no updates", U.reasonNotToStart(info: ["SUFeedURL": "https://x"], bundlePath: "/x/A.app", developerRun: false) != nil)
        check("updates: a found update downloads, a downloaded one waits for the quit",
              QuietUserDriver.choice(for: .notDownloaded) == .install && QuietUserDriver.choice(for: .downloaded) == .dismiss
              && QuietUserDriver.choice(for: .installing) == .dismiss)
        let now = Date()
        check("updates: the checked line reads plainly", U.ago(now, now: now) == "just now" && U.ago(now.addingTimeInterval(-300), now: now) == "5 min ago"
              && U.ago(now.addingTimeInterval(-7200), now: now) == "2 h ago")
        let line = AppUpdater.shared.line
        check("updates: the Settings line has no long dashes", !line.contains("\u{2014}") && !line.contains("\u{2013}"), line)
        let up = AppUpdater.shared, was = up.status
        func says(_ s: U.Status) -> String? { up.demo(s); return up.buttonWords }
        check("updates: the button says the version, and how far it is while it comes",
              says(.ready("0.1.0 (84)")) == "Update to 0.1.0 (84)" && says(.downloading("0.1.0 (84)", 0.42)) == "Downloading 0.1.0 (84), 42%"
              && says(.downloading("0.1.0 (84)", nil)) == "Downloading 0.1.0 (84)" && says(.idle(nil)) == nil, "\(says(.ready("0.1.0 (84)")) ?? "nothing")")
        up.demo(was)
        // 11 Dec 2026: Restart on an update downloaded long ago quits, and a helper opens the app again once the build
        // in the bundle changed. Run for real on a made-up app whose path has a space and a quote.
        do {
            let fm = FileManager.default
            let dir = NSTemporaryDirectory() + "cc reopen'\(UUID().uuidString.prefix(6))/Fake App.app"
            try? fm.createDirectory(atPath: dir + "/Contents", withIntermediateDirectories: true)
            let plist = dir + "/Contents/Info.plist"
            func setBuild(_ b: String) {
                (try? PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion": b], format: .xml, options: 0))
                    .map { try? $0.write(to: URL(fileURLWithPath: plist)) }
            }
            setBuild("1")
            let waiter = Process()
            waiter.executableURL = URL(fileURLWithPath: "/bin/sleep"); waiter.arguments = ["1"]
            try? waiter.run()
            let helper = Process(), out = Pipe()
            helper.executableURL = URL(fileURLWithPath: "/bin/sh")
            helper.arguments = ["-c", U.reopenScript(app: dir, version: "1", pid: waiter.processIdentifier, open: "/bin/echo opened")]
            helper.standardOutput = out
            let t0 = Date()
            try? helper.run()
            waiter.waitUntilExit()
            setBuild("2")
            helper.waitUntilExit()
            let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            check("updates: Restart's helper waits for the quit and the new build, then opens the app (path with a space and a quote)",
                  said.contains("opened " + dir) && Date().timeIntervalSince(t0) < 8, said)
            try? fm.removeItem(atPath: (dir as NSString).deletingLastPathComponent)
        }
        // 10 Dec 2026: 30 waited to go in while 31 was out, and the line still said 30.
        check("updates: a newer build on the feed than the one waiting is the one the line names",
              U.newer("0.1.0 (31)", than: "0.1.0 (30)") == "0.1.0 (31)" && U.newer("0.1.0 (30)", than: "0.1.0 (30)") == nil
              && U.newer("0.1.0 (29)", than: "0.1.0 (30)") == nil && U.newer("garbage", than: "0.1.0 (30)") == nil)
    }
}
