import Foundation
import AppKit
import Network

/// Starts again what failed API calls stopped (SessionStore.resumeNetPaused): when the Mac wakes (after a short
/// wait for Wi-Fi) and when the network comes back after being down.
@MainActor
final class NetWatch {
    static let shared = NetWatch()
    private let monitor = NWPathMonitor()
    private var wasDown = false
    /// The Mac has no network now: what that stopped goes on by itself when it is back.
    var down: Bool { wasDown }
    /// Paused chats are about to go on, or do so one after another right now (goOn).
    private var returning = 0
    var bringsBack: Bool { wasDown || returning > 0 }
    /// How long a network that is back gets to settle.
    static var settle: UInt64 = 5_000_000_000
    private var started = false

    func start() {
        guard !started, Lifecycle.isPrimary else { return }
        started = true
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { NetWatch.shared.goOn("The Mac woke up") { try? await Task.sleep(nanoseconds: 20_000_000_000) } }
        }
        monitor.pathUpdateHandler = { path in
            let up = path.status == .satisfied
            Task { @MainActor in NetWatch.shared.changed(up: up) }
        }
        monitor.start(queue: DispatchQueue(label: "co.humanlike.coworker-code.net"))
    }

    func changed(up: Bool) {
        if !up { wasDown = true; return }
        guard wasDown else { return }
        wasDown = false
        goOn("The network is back") { try? await Task.sleep(nanoseconds: Self.settle) }
    }

    /// Every paused chat continues, once `first` is over.
    func goOn(_ why: String, after first: @escaping @MainActor () async -> Void) {
        returning += 1
        Task {
            await first()
            await AppModel.shared.sessions.resumeNetPaused(why)
            returning -= 1
        }
    }
}

extension AgentSession {
    /// It is paused and goes on by itself: the Mac slept, or the network is away or only just back. After ten failed tries on
    /// a network that is there (the API is down) nothing says when, so whoever waits for it is told that it failed.
    var netComesBack: Bool { netPaused && archivedAt == nil && (SleepGuard.shared.wasPaused(id) || NetWatch.shared.bringsBack) }
}
