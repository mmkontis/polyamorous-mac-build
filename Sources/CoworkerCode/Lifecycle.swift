import Foundation
import AppKit

/// One app works on the data at a time, and the CLIs it starts never outlive it.
///
/// What went wrong before (4 Dec 2026): a killed app left its `claude` processes running (a CLI whose input closes
/// finishes its turn first), and a screenshot run of a developer build on the real data resumed sessions as well, so
/// some sessions had two or three agents working at once and two apps saving the same file.
@MainActor
enum Lifecycle {
    nonisolated(unsafe) private static var lockFD: Int32 = -1
    nonisolated(unsafe) private static var termSource: DispatchSourceSignal?

    /// This instance holds the data folder's lock: no other Coworker Code is working on the same sessions.
    static let ownsData: Bool = {
        let fd = open(Paths.support.appendingPathComponent("instance.lock").path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { return true }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 { close(fd); return false }
        lockFD = fd            // held until the process ends
        return true
    }()

    /// Developer runs (--shot, --units, …) never continue or clean up sessions.
    static var developerRun: Bool { CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") } }

    /// Ends a test that would change what is yours. Those on made-up chats leave them in the data folder, so they take a
    /// scratch one. They and a few more also set the app up as they need it (widths, orders, your name and icon): as the
    /// app itself they would change your settings for good, and those are not in the data folder. A bare build has its own.
    static func keepYours(_ args: [String]) {
        let madeUp = ["--browser-modes-bench", "--window-test", "--tag-test", "--branch-test", "--cloud-click", "--slim-test", "--move-drag-test", "--ten-pages", "--look-shots", "--chat-shots", "--triggers", "--lanes-live"]
        let setsUp = madeUp + ["--switch-end", "--rail-drag-test", "--rail-project-drag-test", "--render-torture", "--bench-weight", "--agents"]
        if args.contains(where: setsUp.contains), Bundle.main.bundleIdentifier == SecretStore.service {
            print("This check changes settings, and here they are the app's. Run it with .build/debug/CoworkerCode.")
            exit(2)
        }
        if args.contains(where: madeUp.contains), ProcessInfo.processInfo.environment["COWORKER_CODE_SUPPORT"]?.isEmpty != false {
            print("Set COWORKER_CODE_SUPPORT to an empty folder first.")
            exit(2)
        }
    }

    /// The app as people run it: the one that continues interrupted sessions and ends orphans.
    static var isPrimary: Bool { ownsData && !developerRun }

    /// A SIGTERM (an install, `kill`) quits like ⌘Q: the CLIs are ended and the sessions saved first.
    static func handleTerminate() {
        guard termSource == nil else { return }
        // A handler instead of SIG_IGN only to learn who sent it (Diagnostics); the quit itself runs on the main queue.
        var sa = sigaction()
        sa.__sigaction_u.__sa_sigaction = { _, info, _ in Diagnostics.termSender = info?.pointee.si_pid ?? 0 }
        sa.sa_flags = SA_SIGINFO
        sigemptyset(&sa.sa_mask)
        sigaction(SIGTERM, &sa, nil)
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        src.setEventHandler {
            Diagnostics.cleanExit("SIGTERM from \(Diagnostics.senderName())")
            MainActor.assumeIsolated { DraftStore.shared.flush(wait: true); UploadCenter.shared.flush(); AppModel.shared.writeLayouts(); AppModel.shared.sessions.stopAll(quitting: true) }
            exit(0)
        }
        src.resume()
        termSource = src
    }

    /// The session id a CLI process was started for, read from its command line (the MCP config carries it).
    nonisolated static func sessionId(inCommand cmd: String) -> UUID? {
        guard let r = cmd.range(of: #"COWORKER_SESSION[\\"': =]{1,8}[0-9A-Fa-f-]{36}"#, options: .regularExpression) else { return nil }
        return UUID(uuidString: String(cmd[r].suffix(36)))
    }

    /// Ends CLIs an earlier run of the app left behind (parent gone, still working a turn nobody sees) for these
    /// sessions. Returns the sessions they belonged to: each was mid-turn when its app went away.
    static func stopOrphans(of ids: Set<UUID>) async -> Set<UUID> {
        // Processes launchd adopted whose arguments name a session. Checked one by one: a CLI's arguments run over
        // many lines (its system prompt), so a ps listing can't be read line by line, and every CLI carries the MCP
        // flag in its config (skipping those skipped them all: four copies of one chat kept working, 6 Dec 2026).
        let r = await Shell.run("/usr/bin/pgrep", ["-P", "1", "-f", "COWORKER_SESSION"], timeout: 10)
        var pids: [Int32] = []
        var owners: Set<UUID> = []
        for p in r.out.split(whereSeparator: \.isNewline).compactMap({ Int32($0.trimmingCharacters(in: .whitespaces)) }) where p != getpid() {
            // The app itself serving MCP is not a CLI.
            if executablePath(p).hasSuffix("/CoworkerCode") { continue }
            let c = await Shell.run("/bin/ps", ["-o", "command=", "-p", String(p)], timeout: 5)
            guard let id = sessionId(inCommand: c.out), ids.contains(id) else { continue }
            kill(p, SIGTERM)
            pids.append(p)
            owners.insert(id)
        }
        guard !pids.isEmpty else { return [] }
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        for pid in pids where kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        NSLog("Coworker Code: ended %d CLI process(es) left by an earlier run", pids.count)
        return owners
    }

    /// A process's executable, from the kernel ("" if it is gone).
    nonisolated static func executablePath(_ pid: Int32) -> String {
        var buf = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : ""
    }
}
