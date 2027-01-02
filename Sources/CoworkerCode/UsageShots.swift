import AppKit
import SwiftUI

/// The pages of `--look-shots DIR usage`: Analytics over a made-up month of the accounts of AccountShots. With USAGE_LEDGER set to a folder
/// that has copies of a ledger, limits.json and accounts.json, those are shown, for a look at real numbers. Nothing is asked online.
@MainActor
enum UsageShots {
    private static func demo() {
        let rec = UsageRecorder.shared
        guard !rec.running else { return }
        if let own = ProcessInfo.processInfo.environment["USAGE_LEDGER"] { real(URL(fileURLWithPath: own)); return }
        AccountShots.demo()
        let fm = FileManager.default, now = Date(), iso = ISO8601DateFormatter()
        var seed: UInt64 = 7
        func random(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        let names = ["alex", "alex.work", "studio", "bookings", "team", "podcast"], models = ["claude-opus-5-6", "claude-opus-5-6", "claude-opus-5-6", "claude-sonnet-5-6", "claude-fable-5-2", "claude-haiku-5-5"]
        for (k, n) in names.enumerated() {
            let home = LookDemo.root.appendingPathComponent("accounts/claude-" + n), dir = home.appendingPathComponent("projects/-harbor")
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var text = ""
            for i in 0..<(900 - k * 120) {
                let ago = i < 40 ? Double(random(3000)) : pow(Double(random(1000)) / 1000, 1.6) * 29 * 86400
                text += UsageTests.line("d\(k)-\(i)", iso.string(from: now.addingTimeInterval(-ago)), sid: "demo-\(k)-\(i % 7)", model: models[random(models.count)], input: 2, w1: 4000 + random(60_000), read: 90_000 + random(400_000), out: 300 + random(6000))
                    .replacingOccurrences(of: "/tmp/harbor", with: LookDemo.harbor.path)
            }
            try? Data(text.utf8).write(to: dir.appendingPathComponent("demo-\(k).jsonl"))
        }
        rec.start()
    }

    private static func real(_ folder: URL) {
        struct Saved: Decodable { var snapshots: [String: LimitSnapshot] }
        func data(_ f: String) -> Data { (try? Data(contentsOf: folder.appendingPathComponent(f))) ?? Data() }
        let snaps = (try? JSONDecoder.iso.decode(Saved.self, from: data("limits.json")))?.snapshots ?? [:]
        let known = (try? JSONSerialization.jsonObject(with: data("accounts.json"))) as? [[String: Any]] ?? []
        let list = snaps.keys.sorted().compactMap { id -> Account? in
            guard let c = id.firstIndex(of: ":"), let p = Provider(rawValue: String(id[..<c])) else { return nil }
            let home = String(id[id.index(after: c)...]), k = known.first { $0["id"] as? String == id }
            guard FileManager.default.fileExists(atPath: home) else { return nil }
            return Account(id: id, provider: p, home: home, host: nil, name: k?["name"] as? String ?? (home as NSString).lastPathComponent, email: k?["email"] as? String, plan: snaps[id]?.plan)
        }
        AppModel.shared.accounts.setForTests(list)
        AppModel.shared.usage.setForTests(snaps, [:])
        UsageRecorder.shared.start(at: folder)
    }

    static func pages() -> [LookShots.Page] {
        let m = AppModel.shared, d = UserDefaults.standard
        func page(_ name: String, _ range: UsageRange, _ tab: UsageList.Tab = .chats, size: NSSize = NSSize(width: 1240, height: 1180)) -> LookShots.Page {
            LookShots.Page(name: name, size: size, wait: UsageRecorder.shared.running ? 3 : 8) {
                demo()
                d.set(range.rawValue, forKey: UsageRange.key); d.set(tab.rawValue, forKey: "usageList")
                d.set(false, forKey: UsageView.part)
                m.projectFocus = nil
                m.selection = .analytics
            }
        }
        return [page("month", .month), page("today", .today, .now), page("models", .week, .models), page("projects", .all, .projects), page("narrow", .week, size: NSSize(width: 860, height: 1180))] + DelayTests.pages()
    }
}
