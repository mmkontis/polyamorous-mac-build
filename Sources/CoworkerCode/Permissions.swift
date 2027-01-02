import AppKit
import ApplicationServices
import IOKit.hid
import SwiftUI

/// --permissions: what macOS lets this app do, printed with no question on the screen. Claude Code and the tools it starts work in
/// the app's name, for macOS asks about the app that started a program and not about the program: what is allowed here is allowed
/// in a chat. Codex's computer use is an app of its own ("Codex Computer Use") with its own answers. macOS keeps an answer for an
/// app's id and signature, so an update signed with the same certificate keeps them; the installed app has the Developer ID.
/// Run it on the signed build and started by itself, `open -n -g --stdout FILE "Coworker Code.app" --args --permissions`: in a
/// terminal it answers for the terminal.
enum Permissions {
    static let flag = "--permissions"

    static func report() -> Never {
        func line(_ name: String, _ state: String) { print(name.padding(toLength: 30, withPad: " ", startingAt: 0) + state) }
        line("All files", FileAccess.full() ? "allowed" : "not allowed: macOS asks again after every start")
        line("Screen recording", CGPreflightScreenCaptureAccess() ? "allowed" : "not allowed")
        line("Accessibility", AXIsProcessTrusted() ? "allowed" : "not allowed")
        line("Input monitoring", input(kIOHIDRequestTypeListenEvent))
        line("Send keys and clicks", input(kIOHIDRequestTypePostEvent))
        for (name, id) in [("Finder", "com.apple.finder"), ("Safari", "com.apple.Safari"), ("System Events", "com.apple.systemevents")] {
            line("AppleScript to " + name, script(id))
        }
        exit(0)
    }

    private static func input(_ type: IOHIDRequestType) -> String {
        switch IOHIDCheckAccess(type) {
        case kIOHIDAccessTypeGranted: return "allowed"
        case kIOHIDAccessTypeDenied: return "not allowed"
        default: return "macOS will ask"
        }
    }

    /// A signed app needs this right before macOS asks you whether it may control another app by AppleScript. Without it macOS
    /// refuses every app you have not allowed yet, with no question, and still answers here that it would ask.
    private static let mayAsk: Bool = {
        guard let me = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(me, "com.apple.security.automation.apple-events" as CFString, nil) as? Bool == true
    }()

    /// macOS answers only about an app that is open.
    private static func script(_ id: String) -> String {
        let to = NSAppleEventDescriptor(bundleIdentifier: id)
        guard let desc = to.aeDesc else { return "unknown" }
        let s = AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, false)
        switch Int(s) {
        case Int(noErr): return "allowed"
        case Int(errAEEventNotPermitted): return "not allowed"
        case Int(errAEEventWouldRequireUserConsent): return mayAsk ? "macOS will ask" : "refused without a question"
        case Int(procNotFound): return "unknown, it isn't open"
        default: return "error \(s)"
        }
    }
}

/// macOS asks "… would like to access data from other apps" in this app's name whenever a program in a chat reads another app's
/// folder, and keeps that Allow only until the app quits: after each update it asked again (27 Dec 2026). Full Disk Access holds for
/// good, over updates too, and covers Desktop, Documents and Downloads. Only the user can give it, in System Settings.
enum FileAccess {
    /// Readable only with Full Disk Access. Looking asks nothing, and puts the app on the list there.
    static let probe = Paths.home + "/Library/Application Support/com.apple.TCC/TCC.db"
    static let settings = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!

    static func full(_ path: String = probe) -> Bool {
        let f = open(path, O_RDONLY)
        guard f >= 0 else { return false }
        close(f)
        return true
    }
}

/// Settings › Chats: whether macOS goes on asking about files.
struct FileAccessSetting: View {
    @State private var full = FileAccess.full()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent("Full Disk Access") {
                if full { Text("Allowed") } else { Button("Allow…") { NSWorkspace.shared.open(FileAccess.settings) } }
            }
            Text(full ? "macOS doesn't ask about files again, also after updates."
                      : "Without it macOS asks about other apps' files again after every start. Turn on \(AppInfo.name) in the list that opens. Agents can then read all your files, mail and messages too.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in full = FileAccess.full() }
    }
}
