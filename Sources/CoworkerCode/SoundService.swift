import AppKit
import CoreAudio

/// macOS's sound service (coreaudiod) can freeze. Then a call to it never comes back, and one from the main thread takes
/// the whole window with it: on 1 Jan 2027 the little sound of a chat that went to the cloud, or came back, did so four
/// times, until the app was force quit. So nothing here waits for it on the main thread.
enum SoundService {
    /// A short sound of macOS ("Glass"), from a program of its own: when the service is frozen that one stands still, not
    /// this app. One at a time, and it is ended after ten seconds.
    static func chime(_ name: String) { chimes.play("/usr/bin/afplay", ["/System/Library/Sounds/\(name).aiff"]) }
    static func beep() { DispatchQueue.global(qos: .utility).async { NSSound.beep() } }
    private static let chimes = Chimes()

    final class Chimes: @unchecked Sendable {
        private let queue = DispatchQueue(label: "coworker.chime", qos: .userInitiated)
        private var now: Process?

        /// `most`: how long it may take, in seconds. `done` says whether it was played, or left out because one still was.
        func play(_ program: String, _ args: [String], most: Double = 10, done: (@Sendable (Bool) -> Void)? = nil) {
            queue.async { [self] in
                guard now?.isRunning != true else { done?(false); return }
                let p = Process()
                p.executableURL = URL(fileURLWithPath: program)
                p.arguments = args
                p.standardInput = FileHandle.nullDevice
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                guard (try? p.run()) != nil else { done?(false); return }
                now = p
                queue.asyncAfter(deadline: .now() + most) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
                done?(true)
            }
        }
    }

    /// Whether the service answers, asked on a thread of its own. Anything that plays from this app asks first.
    static func answers(within limit: Double = 2) async -> Bool { await probe.answers(within: limit) }
    private static let probe = Probe {
        var at = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        _ = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &at, 0, nil, &size, &device)
    }

    final class Probe: @unchecked Sendable {
        private let ask: @Sendable () -> Void
        private let lock = NSLock()
        private var asking = false
        init(_ ask: @escaping @Sendable () -> Void) { self.ask = ask }

        private var waits: Bool { lock.withLock { asking } }

        func answers(within limit: Double) async -> Bool {
            // One question at a time: while the service is frozen they would pile up, a thread each.
            let first = lock.withLock { () -> Bool in defer { asking = true }; return !asking }
            if first {
                Thread.detachNewThread { [self] in
                    ask()
                    lock.withLock { asking = false }
                }
            }
            let end = ProcessInfo.processInfo.systemUptime + limit
            while waits {
                guard ProcessInfo.processInfo.systemUptime < end else { return false }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            return true
        }
    }

    // MARK: checks (`--units`)

    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        final class Box<T>: @unchecked Sendable { var v: T; init(_ v: T) { self.v = v } }
        func wait<T: Sendable>(_ none: T, _ work: @escaping @Sendable () async -> T) -> T {
            let box = Box(none), s = DispatchSemaphore(value: 0)
            Task.detached { box.v = await work(); s.signal() }
            _ = s.wait(timeout: .now() + 8)
            return box.v
        }
        let open = DispatchSemaphore(value: 0)
        // Once open it stays open: a question asked just after gets through too.
        let frozen = Probe { open.wait(); open.signal() }
        check("sound: a service that answers is found at once", wait(false) { await Probe {}.answers(within: 2) }, "")
        let t = ProcessInfo.processInfo.systemUptime
        let no = wait([true]) { return [await frozen.answers(within: 0.2), await frozen.answers(within: 0.2)] }
        let took = ProcessInfo.processInfo.systemUptime - t
        check("sound: a frozen one is given up on, each time", no == [false, false] && took < 4, "\(no) \(took)")
        open.signal()
        check("sound: and it is found again once it goes on", wait(false) { await frozen.answers(within: 4) }, "")

        let chimes = Chimes(), one = Box(false), two = Box(true), three = Box(false), s = DispatchSemaphore(value: 0)
        let t2 = ProcessInfo.processInfo.systemUptime
        chimes.play("/bin/sleep", ["30"], most: 0.4) { one.v = $0; s.signal() }
        chimes.play("/bin/sleep", ["30"], most: 0.4) { two.v = $0; s.signal() }
        let left = ProcessInfo.processInfo.systemUptime - t2
        _ = s.wait(timeout: .now() + 8); _ = s.wait(timeout: .now() + 8)
        check("sound: a chime that stands still holds nobody up, and the next one is left out", left < 0.2 && one.v && !two.v, "\(left) \(one.v) \(two.v)")
        for _ in 0..<40 where !three.v { usleep(150_000); chimes.play("/usr/bin/true", []) { three.v = $0; s.signal() }; _ = s.wait(timeout: .now() + 4) }
        check("sound: it is ended, and the one after that plays", three.v, "")
    }
}
