import Foundation

/// macOS's font service (fontd) keeps what it knows in a folder among the caches. When that is deleted while it runs
/// (macOS clears caches on a full disk), it sleeps a second over every program that starts, one after the other: on
/// 1 Jan 2027 thirty-eight of them stood in that line, and the first word any program could draw came after 42 seconds.
/// So this app took half a minute to open, and every browser a chat started did too. Started again, the service makes the
/// folder anew and answers in 0.02 seconds. It belongs to the user, so that needs no password; open windows don't notice.
enum FontService {
    /// Looked at before the first window is made, and once a minute after that, also for the programs the chats start.
    static func begin() {
        mend()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.setEventHandler { mend() }
        t.schedule(deadline: .now() + 60, repeating: 60, leeway: .seconds(5))
        t.resume()
        timer = t
    }
    private static let queue = DispatchQueue(label: "coworker.font-service", qos: .utility)
    private static var timer: DispatchSourceTimer?

    static let folder: String? = {
        var b = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_CACHE_DIR, &b, b.count) > 1 else { return nil }
        return (String(cString: b) as NSString).appendingPathComponent("com.apple.FontRegistry")
    }()

    /// The service stands over a folder that is gone. `ran`: for how many seconds it has run; one just started makes it
    /// with the first program that asks. `tried`: started again for this before, and the folder didn't come: another
    /// macOS keeps it elsewhere, and then it is left alone.
    static func broken(there: Bool, ran: Double?, tried: Bool) -> Bool { !there && !tried && (ran ?? 0) > 45 }

    private static let triedKey = "fontServiceTried"
    private static var system: String { ProcessInfo.processInfo.operatingSystemVersionString }

    private static func mend() {
        guard let folder else { return }
        let d = UserDefaults.standard, there = FileManager.default.fileExists(atPath: folder)
        if there { if d.object(forKey: triedKey) != nil { d.removeObject(forKey: triedKey) }; return }
        // Only the user's own are listed.
        guard let s = ProcStats.Table.read().infos.first(where: { $0.value.name == "fontd" }) else { return }
        guard broken(there: there, ran: Date().timeIntervalSince1970 - Double(s.value.started), tried: d.string(forKey: triedKey) == system) else { return }
        d.set(system, forKey: triedKey)
        let done = kill(s.key, SIGTERM) == 0
        Diagnostics.write("Font service: its folder was gone, so every start of a program waited in line; \(done ? "started it again" : "it could not be ended (errno \(errno))")")
    }

    // MARK: checks (`--units`)

    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        check("fonts: the service is started again when its folder is gone", broken(there: false, ran: 3600, tried: false), "")
        check("fonts: not with its folder there, not when it has just begun, not twice for nothing",
              !broken(there: true, ran: 3600, tried: false) && !broken(there: false, ran: 5, tried: false)
              && !broken(there: false, ran: nil, tried: false) && !broken(there: false, ran: 3600, tried: true), "")
        check("fonts: the folder is among the user's own caches", folder?.hasSuffix("/C/com.apple.FontRegistry") == true, folder ?? "none")
    }
}
