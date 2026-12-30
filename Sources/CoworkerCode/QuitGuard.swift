import SwiftUI
import AppKit

/// ⌘Q asks first: a small card says what quitting means; ⌘Q again within 4 seconds quits, Esc (or waiting) stays.
/// Only the ⌘Q key asks: the menu bar's Quit button, an install (SIGTERM) and logging out quit at once.
@MainActor
enum QuitGuard {
    private static var armedUntil: Date?
    private static var monitor: Any?
    private static var timer: DispatchWorkItem?

    static func shouldTerminate() -> NSApplication.TerminateReply {
        guard !Lifecycle.developerRun, isCommandQ(NSApp.currentEvent) else { return .terminateNow }
        // The launch's wizard (the main window hidden behind it): quitting just quits.
        if OnboardingState.shared.holdsMain { return .terminateNow }
        if let until = armedUntil, until > Date() { disarm(); return .terminateNow }
        // No window to show the card in (only the menu bar is up): quit as asked.
        guard NSApp.windows.contains(where: { $0.isVisible && !($0 is NSPanel) && $0.canBecomeMain }) else { return .terminateNow }
        arm()
        return .terminateCancel
    }

    /// On any keyboard: the Q key reads ";" on the Greek one, so there ⌘Q quit at once, without the card.
    nonisolated static func isCommandQ(_ e: NSEvent?) -> Bool {
        guard let e, e.type == .keyDown, e.modifierFlags.contains(.command) else { return false }
        return SideKeys.letter(e) == "q"
    }

    static var armed: Bool { (armedUntil ?? .distantPast) > Date() }

    static func arm() {
        armedUntil = Date().addingTimeInterval(4)
        withAnimation(.snappy(duration: 0.15)) { AppModel.shared.quitConfirm = true }
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
                guard e.keyCode == 53 else { return e }      // Esc: stay
                MainActor.assumeIsolated { disarm() }
                return nil
            }
        }
        timer?.cancel()
        let w = DispatchWorkItem { disarm() }
        timer = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: w)
    }

    static func disarm() {
        armedUntil = nil
        timer?.cancel(); timer = nil
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        withAnimation(.snappy(duration: 0.15)) { AppModel.shared.quitConfirm = false }
    }

    /// The card's Quit button.
    static func quitNow() {
        disarm()
        NSApp.terminate(nil)        // a click, not ⌘Q: no second ask
    }
}

struct QuitConfirmCard: View {
    @EnvironmentObject var sessions: SessionStore

    var body: some View {
        let working = sessions.sessions.filter { $0.state.busy || $0.background > 0 }.count
        VStack(spacing: 10) {
            if let i = Brand.image(.nap) { Image(nsImage: i).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(width: 150).padding(.bottom, -2).accessibilityHidden(true) }
            Text("Quit \(AppInfo.name)?").font(.headline)
            if working > 0 {
                Text("\(working) agent\(working == 1 ? " is" : "s are") working. They pick up where they left off when you open it again.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button { QuitGuard.disarm() } label: { Text("Stay").frame(minWidth: 70) }
                    .help("Esc")
                Button { QuitGuard.quitNow() } label: { Text("Quit  ⌘Q").frame(minWidth: 56) }
                    .buttonStyle(InkButtonStyle(height: 24))
            }
            .controlSize(.regular)
            Text("⌘Q again to quit · Esc to stay").font(.caption).foregroundStyle(Theme.text3)
        }
        .padding(.horizontal, 22).padding(.vertical, 18)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.stroke))
        .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
    }
}
