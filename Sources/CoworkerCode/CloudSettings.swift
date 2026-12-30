import SwiftUI

/// Settings › Sessions: what happens to working agents when the Mac sleeps (SleepGuard.swift, CloudHandoff.swift).
struct CloudSleepSettings: View {
    @AppStorage(CloudPrefs.keepAwake) private var keepAwake = true
    @AppStorage(CloudPrefs.reachable) private var reachable = true
    @AppStorage(CloudPrefs.handoff) private var handoff = false
    @AppStorage(CloudPrefs.sounds) private var sounds = true
    @AppStorage(CloudPrefs.phonePush) private var phone = true
    @State private var check = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Keep the Mac awake while chats work or wait for a usage limit", isOn: $keepAwake)
                .help("While a chat works, or waits for a limit to reset with Auto-continue on, the Mac doesn't go to sleep by itself. The screen may still turn off. Closing the lid is the setting above.")
            TimelineView(.periodic(from: .now, by: 5)) { _ in
                Text(SleepGuard.words(enabled: keepAwake, SleepGuard.needs(), refused: SleepGuard.shared.refused != nil))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        if PhoneLink.installed {
            Toggle("Keep the Mac reachable for your phone", isOn: $reachable)
                .help("While a phone or browser is signed in, the Mac doesn't go to sleep by itself. The screen may still turn off. With the lid closed it stays awake only with “Keep working after the lid closes” set to “Until the work is done”, and then Sleep in the Apple menu does nothing either.")
        }
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Continue in the cloud when the Mac sleeps", isOn: $handoff)
                .help("When the Mac sleeps mid-turn, each Claude Code chat working on this Mac moves to your Agents VPS machine with its transcript and uncommitted changes, keeps working there, and comes back when the Mac wakes.")
            Text(handoff ? (check.isEmpty ? "Claude Code chats on this Mac continue on the Agents VPS (\(CloudHandoff.machineName)) while it sleeps, and come back on wake. At a usage limit they go on there with your next account that has room, or here once the Mac is awake. Others stop and continue on wake." : check)
                 : "Off: running turns stop when the Mac sleeps and continue on wake.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if handoff {
                Toggle("Play a sound when work moves to the cloud and when it comes back", isOn: $sounds)
                Toggle("Tell my phone when a cloud turn ends", isOn: $phone)
                    .disabled(CloudNotify.pushPath == nil)
                    .help(CloudNotify.phoneHelp)
                if CloudNotify.pushPath == nil {
                    Text("Phone push isn't available yet: no Humanlike app can receive one (docs/cloud/phone-push.md).")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .task(id: handoff) { check = handoff ? await CloudHandoff.shared.readiness() : "" }
    }
}
