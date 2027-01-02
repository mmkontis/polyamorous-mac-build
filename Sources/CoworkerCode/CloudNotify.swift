import AppKit
import UserNotifications

/// Sounds and notices for the cloud hand-off (CloudHandoff.swift calls these).
///   handoffStarted   the Mac is still awake (inside the sleep window): a sound, and a push to the phone once one exists
///   cameBack         the Mac is awake and the cloud turn's result is back: a sound, and a banner when the app is behind
///   machineFinishCommand  a shell line the cloud run ends with, so the machine itself tells the phone when the turn
///                    ends while the Mac sleeps (a closed Mac can't play a sound). Nil while there is no push path.
/// What a phone push still needs is written down in docs/cloud/phone-push.md: no Humanlike app can receive one today.
@MainActor
enum CloudNotify {
    nonisolated static let leaveSound = "Submarine"
    nonisolated static let backSound = "Glass"
    nonisolated static let failSound = "Basso"

    static let phoneHelp = "Not available yet: no Humanlike app can receive a push today (the Coworker Android app has no Firebase Cloud Messaging). What it needs is in docs/cloud/phone-push.md. Once it exists, the cloud machine tells your phone when a turn it took over ends, since a closed Mac can't."

    /// A setting that is on unless turned off (UserDefaults.bool reads an unset key as off).
    nonisolated static func on(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    private static var lastLeave = Date.distantPast

    /// A session's turn is leaving for the cloud. Several at once make one sound.
    static func handoffStarted(_ s: AgentSession) {
        guard !s.quiet else { return }
        if Date().timeIntervalSince(lastLeave) > 3 {
            lastLeave = Date()
            play(leaveSound)
        }
        // A push from the Mac would arrive while the Mac can still be seen; the phone hears from the machine instead,
        // when the turn ends (machineFinishCommand).
    }

    /// The cloud turn ended and its result was applied on this Mac (ok), or it couldn't be (not ok: the session says why).
    static func cameBack(_ s: AgentSession, ok: Bool) {
        guard !s.quiet else { return }
        play(ok ? backSound : failSound)
        guard !NSApp.isActive, UserDefaults.standard.bool(forKey: Prefs.notify), Bundle.main.bundleIdentifier != nil else { return }
        let title = ok ? "Back from the cloud" : "Back from the cloud, with a problem"
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let c = UNMutableNotificationContent()
            c.title = title
            c.body = s.title
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
    }

    /// The shell line a detached cloud run ends with to push to the phone, or nil when there is no push path (today).
    /// When one exists it goes here and nowhere else: the run passes its token as an environment variable for that
    /// run only, like the Claude token, never written to the machine's disk.
    static func machineFinishCommand(title: String, session: UUID) -> String? {
        guard on(CloudPrefs.phonePush), let path = pushPath else { return nil }
        let body = JSONText.encode(["title": "Cloud turn finished", "body": title.clipped(120), "session": session.uuidString] as JSON)
        return "curl -fsS -m 10 -X POST \(Launcher.q(path.url)) -H \"authorization: Bearer $\(path.tokenEnv)\" -H 'content-type: application/json' --data \(Launcher.q(body)) >/dev/null 2>&1 || true"
    }

    /// Where pushes go and the environment variable the run carries the token in. None exists yet
    /// (docs/cloud/phone-push.md); fill this in once the Node endpoint and the Android receiver ship.
    nonisolated static let pushPath: (url: String, tokenEnv: String)? = nil

    private static func play(_ name: String) {
        guard on(CloudPrefs.sounds) else { return }
        SoundService.chime(name)
    }

    /// `--units`: the sounds exist on this Mac, nothing is pushed without a push path, and the copy has no long dashes.
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let missing = [leaveSound, backSound, failSound].filter { !FileManager.default.fileExists(atPath: "/System/Library/Sounds/\($0).aiff") }
        check("cloud sounds: the three system sounds load", missing.isEmpty, missing.joined(separator: ", "))
        check("phone push: no command while there is no push path", machineFinishCommand(title: "t", session: UUID()) == nil, "")
        check("phone push: the setting help has no long dashes", !phoneHelp.contains("\u{2014}") && !phoneHelp.contains("\u{2013}"), "")
    }
}
