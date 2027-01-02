import AppKit
import CoreMedia
import SwiftUI
import VideoToolbox

// An iPhone simulator or an Android emulator live in the chat (<artifact kind="simulator" ids="UDID|emulator-5554"/>), in the frames of
// PhoneStand.swift: you see its screen and tap, swipe and type in it, without the Simulator app or an emulator's window.
//
// Both give the same thing, H.264 as a stream: Android by its own `screenrecord`, an iPhone by a small program of ours
// (Resources/phone-screen), which also takes the touches. When that one can't, after an update of Xcode, there are pictures in its place, one a
// second and without touch. Nothing runs while the phone is out of sight.

// MARK: - Which phones a tag means

enum PhoneTag {
    /// The phones of a tag, four at most. Without a name: the iPhone that runs.
    nonisolated static func ids(_ options: [String: String]) -> [String] {
        let raw = ["ids", "id", "udid", "serial", "devices", "device"].lazy.compactMap { options[$0]?.trimmed }.first { !$0.isEmpty } ?? "iphone"
        var out: [String] = []
        for p in raw.split(whereSeparator: { $0 == "|" || $0 == "," }).map(\.trimmed) where !p.isEmpty {
            for id in p.lowercased() == "both" ? ["iphone", "android"] : [p] where !out.contains(id) { out.append(id) }
        }
        return Array(out.prefix(4))
    }

    /// An iPhone goes by its UDID, an Android phone by its serial (emulator-5554) or by what its emulator is called.
    nonisolated static func android(_ id: String) -> Bool {
        let s = id.lowercased()
        return UUID(uuidString: id) == nil && !["iphone", "ipad", "ios", "booted", "apple"].contains { s.hasPrefix($0) }
    }

    /// Any phone of its kind, whichever runs.
    nonisolated static func whichever(_ id: String) -> Bool { ["iphone", "ios", "ipad", "booted", "apple", "android", "emulator"].contains(id.lowercased()) }
}

extension ArtifactRef {
    var phones: [String] { PhoneTag.ids(options) }
}

/// A simulator as its tools name it.
struct PhoneFacts: Equatable {
    var key: String, name: String, on: Bool
    /// An iPhone's model ("iPhone-17"), the name of an emulator.
    var model = ""
}

// MARK: - Xcode's and Android's tools

enum PhoneTools {
    enum Found: Equatable { case on(PhoneFacts), off(PhoneFacts), gone, noTools }

    /// The Xcode in use. Asked without `xcrun`, which puts up a window about developer tools on a Mac that has none.
    static var developer: String? {
        let fm = FileManager.default, chosen = ProcessInfo.processInfo.environment["DEVELOPER_DIR"] ?? (try? fm.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link"))
        return [chosen, "/Applications/Xcode.app/Contents/Developer"].compactMap { $0 }.first { fm.isExecutableFile(atPath: $0 + "/usr/bin/simctl") }
    }

    private static func sdk(_ tool: String) -> String? {
        let env = ProcessInfo.processInfo.environment
        return [env["ANDROID_HOME"], env["ANDROID_SDK_ROOT"], Paths.home + "/Library/Android/sdk"].compactMap { $0.map { $0 + "/" + tool } }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    static var adb: String? { sdk("platform-tools/adb") ?? Shell.which("adb") }
    static var emulator: String? { sdk("emulator/emulator") ?? Shell.which("emulator") }

    /// Our program beside the app's own. A test run has none there and says where it is.
    static var screen: String? {
        let own = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/phone-screen").path, told = ProcessInfo.processInfo.environment["PHONE_SCREEN"]
        return [CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") } ? told : nil, own].compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func simctl(_ args: [String], timeout: TimeInterval = 20) async -> ShellResult? {
        guard let d = developer else { return nil }
        var env = Shell.baseEnv()
        env["DEVELOPER_DIR"] = d
        return await Shell.run(d + "/usr/bin/simctl", args, env: env, timeout: timeout)
    }

    /// What `simctl list devices -j` says: those that run first.
    nonisolated static func iphones(_ json: String) -> [PhoneFacts] {
        guard let all = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any], let by = all["devices"] as? [String: [[String: Any]]] else { return [] }
        let list = by.sorted { $0.key > $1.key }.flatMap { $0.value }.compactMap { d -> PhoneFacts? in
            guard let id = d["udid"] as? String, let name = d["name"] as? String, d["isAvailable"] as? Bool ?? true else { return nil }
            let model = (d["deviceTypeIdentifier"] as? String)?.components(separatedBy: "SimDeviceType.").last ?? ""
            return PhoneFacts(key: id, name: name, on: d["state"] as? String == "Booted", model: model)
        }
        return list.filter(\.on) + list.filter { !$0.on }
    }

    /// What `adb devices` says is there and ready.
    nonisolated static func androids(_ text: String) -> [String] {
        text.split(separator: "\n").compactMap { l in
            let p = l.split(whereSeparator: { $0 == "\t" || $0 == " " })
            return p.count >= 2 && p[1] == "device" ? String(p[0]) : nil
        }
    }

    static func find(_ id: String, android: Bool) async -> Found { android ? await findAndroid(id) : await findPhone(id) }

    private static func findPhone(_ id: String) async -> Found {
        guard let r = await simctl(["list", "devices", "-j"]) else { return .noTools }
        let low = id.lowercased(), all = iphones(r.out).filter { $0.model.hasPrefix("iP") }
        let mine = PhoneTag.whichever(id) ? all.filter { low != "ipad" || $0.model.hasPrefix("iPad") } : all.filter { $0.key.lowercased() == low || $0.name.lowercased() == low }
        return mine.first.map { $0.on ? .on($0) : .off($0) } ?? .gone
    }

    private static func findAndroid(_ id: String) async -> Found {
        guard let adb else { return .noTools }
        let on = androids(await Shell.run(adb, ["devices"], timeout: 15).out)
        if let s = on.contains(id) ? id : PhoneTag.whichever(id) ? on.first : nil { return .on(PhoneFacts(key: s, name: await avd(s) ?? s, on: true)) }
        for s in on where s.hasPrefix("emulator-") { if let n = await avd(s), n == id { return .on(PhoneFacts(key: s, name: n, on: true)) } }
        // Off: it can be started when its name is known, from the tag or from when it ran.
        let known = await MainActor.run { PhoneLives.shared.names[id] }
        guard let emulator else { return .gone }
        let all = await Shell.run(emulator, ["-list-avds"], timeout: 15).out.split(separator: "\n").map(\.trimmed)
        guard let name = all.first(where: { $0 == id }) ?? known.flatMap({ k in all.first { $0 == k } }) ?? (PhoneTag.whichever(id) ? all.first : nil) else { return .gone }
        return .off(PhoneFacts(key: id, name: name, on: false))
    }

    /// What an emulator is called, from itself.
    private static func avd(_ serial: String) async -> String? {
        guard serial.hasPrefix("emulator-"), let adb else { return nil }
        let n = await Shell.run(adb, ["-s", serial, "emu", "avd", "name"], timeout: 5).out.split(whereSeparator: \.isNewline).first?.trimmed
        return n?.isEmpty == false ? n : nil
    }

    /// Turns it on, with no window of its own.
    static func start(_ p: PhoneFacts, android: Bool) async {
        guard android else { _ = await simctl(["boot", p.key], timeout: 90); return }
        guard let emulator else { return }
        // It goes on running when the app is closed, as a simulator does.
        _ = await Shell.run("/bin/sh", ["-c", "nohup \"$0\" \"$@\" >/dev/null 2>&1 </dev/null &", emulator] + Self.emulatorWords(p), timeout: 10)
    }

    /// How an emulator is started. Without a window it draws with the processor unless it is told to use the graphics chip: it took 76 s to
    /// start that way in place of 24, and sent a tenth of the pictures, seconds late (1 Jan 2027).
    nonisolated static func emulatorWords(_ p: PhoneFacts) -> [String] {
        ["-avd", p.name, "-no-window", "-no-boot-anim", "-gpu", "host"] + (p.key.hasPrefix("emulator-") ? ["-port", String(p.key.dropFirst(9))] : [])
    }
}

// MARK: - The video

/// Cuts a stream of H.264 into its units (Annex B), whichever way the reads cut it.
struct VideoUnits {
    private var held: [UInt8] = [], from: Int?, looked = 0

    /// The units that are whole now: a unit ends where the next one begins.
    mutating func add(_ d: UnsafeRawBufferPointer) -> [[UInt8]] {
        held.append(contentsOf: d)
        var out: [[UInt8]] = [], i = looked, start = from
        let n = held.count
        held.withUnsafeBufferPointer { b in
            while i + 2 < n {
                if b[i + 2] > 1 { i += 3; continue }
                guard b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 else { i += 1; continue }
                if let s = start, let u = Self.unit(b, s, i) { out.append(u) }
                i += 3
                start = i
            }
        }
        let drop = start ?? max(0, n - 2)
        held.removeFirst(min(drop, n))
        from = start == nil ? nil : 0
        looked = max(0, min(i, n) - drop)
        return out
    }

    /// Nothing more came for a while: what is held is whole.
    mutating func rest() -> [UInt8]? {
        defer { held = []; from = nil; looked = 0 }
        guard from != nil else { return nil }
        return held.withUnsafeBufferPointer { Self.unit($0, 0, $0.count) }
    }

    /// Without the zeros that belong to the next one's beginning.
    private static func unit(_ b: UnsafeBufferPointer<UInt8>, _ from: Int, _ to: Int) -> [UInt8]? {
        var e = to
        while e > from, b[e - 1] == 0 { e -= 1 }
        return e > from ? Array(b[from..<e]) : nil
    }
}

/// The stream's pictures. Used on the thread that reads it.
final class PhoneVideo {
    private var units = VideoUnits(), sps: [UInt8] = [], pps: [UInt8] = [], format: CMVideoFormatDescription?, session: VTDecompressionSession?
    private var frame: [[UInt8]] = [], good = false
    /// A unit is a whole picture (Android): shown at once, not when the next one begins.
    private let eager: Bool
    private let shows: (CVPixelBuffer) -> Void

    init(eager: Bool, _ shows: @escaping (CVPixelBuffer) -> Void) { (self.eager, self.shows) = (eager, shows) }
    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    func add(_ d: UnsafeRawBufferPointer) { for u in units.add(d) { take(u) } }
    func rest() {
        if let u = units.rest() { take(u) }
        submit()
    }

    private func take(_ u: [UInt8]) {
        switch u[0] & 31 {
        case 7: submit(); if u != sps { sps = u; format = nil }
        case 8: submit(); if u != pps { pps = u; format = nil }
        case 1, 5:
            // Its first bit says that it begins at the picture's first corner: a new picture.
            if u.count > 1, u[1] & 0x80 != 0 { submit() }
            frame.append(u)
            if eager { submit() }
        default: submit()
        }
    }

    private func submit() {
        guard !frame.isEmpty else { return }
        let parts = frame
        frame = []
        if format == nil { make() }
        if parts[0][0] & 31 == 5 { good = true }
        // After something went wrong the next whole picture is waited for.
        guard good, let session, let format else { return }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(parts.reduce(0) { $0 + $1.count + 4 })
        for u in parts {
            let n = UInt32(u.count)
            bytes += [UInt8(truncatingIfNeeded: n >> 24), UInt8(truncatingIfNeeded: n >> 16), UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)]
            bytes += u
        }
        var block: CMBlockBuffer?, sample: CMSampleBuffer?, size = bytes.count
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block,
              CMBlockBufferReplaceDataBytes(with: bytes, blockBuffer: block, offsetIntoDestination: 0, dataLength: size) == noErr,
              CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else { return }
        let shows = shows
        let r = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            if status == noErr, let image { shows(image) }
        }
        if r != noErr { good = false; self.format = nil }
    }

    private func make() {
        if let session { VTDecompressionSessionInvalidate(session) }
        (session, good) = (nil, false)
        guard !sps.isEmpty, !pps.isEmpty else { return }
        var f: CMVideoFormatDescription?
        sps.withUnsafeBufferPointer { s in
            pps.withUnsafeBufferPointer { p in
                guard let s0 = s.baseAddress, let p0 = p.baseAddress else { return }
                let sets = [s0, p0], sizes = [s.count, p.count]
                CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2, parameterSetPointers: sets, parameterSetSizes: sizes,
                                                                    nalUnitHeaderLength: 4, formatDescriptionOut: &f)
            }
        }
        guard let f else { return }
        let want: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
                                     kCVPixelBufferMetalCompatibilityKey: true]
        var s: VTDecompressionSession?
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: f, decoderSpecification: nil, imageBufferAttributes: want as CFDictionary, outputCallback: nil,
                                           decompressionSessionOut: &s) == noErr, let s else { return }
        VTSessionSetProperty(s, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        (format, session) = (f, s)
    }
}

// MARK: - What goes to the phone

/// Lines for a phone that takes them one at a time: a move takes the place of the move before it, so that the finger isn't behind your
/// hand on a busy Mac. Down, up and keys all go.
struct PhoneLine {
    private(set) var waiting: [(move: Bool, text: String)] = []
    private(set) var busy = false

    /// What to send now, if anything.
    mutating func add(_ text: String, move: Bool = false) -> String? {
        if move, waiting.last?.move == true { waiting[waiting.count - 1].text = text } else { waiting.append((move, text)) }
        return next()
    }
    /// The phone is through with the last one.
    mutating func done() -> String? { busy = false; return next() }

    private mutating func next() -> String? {
        guard !busy, !waiting.isEmpty else { return nil }
        busy = true
        return waiting.removeFirst().text
    }
}

enum PhoneKeys {
    /// A Mac key as a keyboard's own number for it (USB HID), which an iPhone reads in the language it is set to.
    nonisolated static let hid: [UInt16: Int] = [
        0: 4, 1: 22, 2: 7, 3: 9, 4: 11, 5: 10, 6: 29, 7: 27, 8: 6, 9: 25, 10: 100, 11: 5, 12: 20, 13: 26, 14: 8, 15: 21, 16: 28, 17: 23, 18: 30, 19: 31, 20: 32, 21: 33, 22: 35,
        23: 34, 24: 46, 25: 38, 26: 36, 27: 45, 28: 37, 29: 39, 30: 48, 31: 18, 32: 24, 33: 47, 34: 12, 35: 19, 36: 40, 37: 15, 38: 13, 39: 52, 40: 14, 41: 51, 42: 49, 43: 54,
        44: 56, 45: 17, 46: 16, 47: 55, 48: 43, 49: 44, 50: 53, 51: 42, 54: 231, 55: 227, 56: 225, 58: 226, 59: 224, 60: 229, 61: 230, 62: 228, 76: 88, 115: 74, 116: 75, 117: 76,
        119: 77, 121: 78, 123: 80, 124: 79, 125: 81, 126: 82]
    /// Keys without a letter, as Android counts them.
    nonisolated static let android: [UInt16: Int] = [36: 66, 76: 66, 48: 61, 51: 67, 115: 122, 116: 92, 117: 112, 119: 123, 121: 93, 123: 21, 124: 22, 125: 20, 126: 19]

    /// Text as Android's `input text` takes it. nil where it has a letter that can't be typed that way: it knows only plain ones.
    nonisolated static func typed(_ s: String) -> String? {
        guard !s.isEmpty, s.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 127 }) else { return nil }
        return "input text '" + s.replacingOccurrences(of: "'", with: "'\\''").replacingOccurrences(of: " ", with: "%s") + "'"
    }
}

// MARK: - An emulator's own line

/// The line an Android emulator opens on this Mac for commands. A touch is one short line there. `input` starts a program in the phone for
/// each: on a busy Mac half a second goes by between the finger's down and its first move, and a swipe is taken for a long press.
final class PhoneConsole {
    private let fd: Int32

    /// nil for a phone that isn't an emulator, or one that doesn't let us in.
    init?(_ serial: String, token: String? = try? String(contentsOfFile: NSHomeDirectory() + "/.emulator_console_auth_token", encoding: .utf8)) {
        guard serial.hasPrefix("emulator-"), let port = UInt16(serial.dropFirst(9)) else { return nil }
        fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1, most = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        setsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &on, 4)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &most, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &most, socklen_t(MemoryLayout<timeval>.size))
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let joined = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard joined == 0, let hello = answer() else { return nil }
        if hello.contains("Authentication required") { guard let token, say("auth " + token.trimmed) else { return nil } }
    }
    deinit { if fd >= 0 { close(fd) } }

    /// false: it didn't take the line.
    func say(_ line: String) -> Bool {
        let d = Array((line + "\n").utf8)
        return send(fd, d, d.count, 0) == d.count && answer() != nil
    }
    func touch(_ x: Int, _ y: Int, down: Bool) -> Bool { say("event mouse \(x) \(y) 0 \(down ? 1 : 0)") }

    /// What it says up to its OK. nil when it says no, or nothing.
    private func answer() -> String? {
        var all = "", b = [UInt8](repeating: 0, count: 2048)
        while all.utf8.count < 20_000 {
            let n = recv(fd, &b, b.count, 0)
            guard n > 0 else { return nil }
            all += String(decoding: b[..<n], as: UTF8.self)
            // By its bytes: it ends a line with two of them, which count as one letter, so the text never ends in "\n" alone.
            guard all.utf8.last == 10, let last = all.split(whereSeparator: \.isNewline).last else { continue }
            if last == "OK" { return all }
            if last.hasPrefix("KO") { return nil }
        }
        return nil
    }
}

// MARK: - The line to one phone

/// The programs that bring one phone's pictures and take its touches, for as long as it is looked at.
final class PhoneStream: @unchecked Sendable {
    struct Screen: Equatable {
        var width: Int, height: Int, camera = 0
        /// Held the way it was made, which is how an emulator's own line counts.
        var upright = false
    }
    let facts: PhoneFacts, android: Bool
    /// Android: its screen as it is held now. Touches are counted in it.
    let screen: Screen
    private let lock = NSLock()
    private var programs: [Process] = [], ended = false, pictures = 0, said = "", newest: CVPixelBuffer?, hopping = false
    private var hand: FileHandle?, line = PhoneLine(), half = "", console: PhoneConsole?     // the console only on `writing`
    private let writing = DispatchQueue(label: "phone.hand")
    private let shows: @MainActor (CVPixelBuffer) -> Void, over: @MainActor (PhoneStream) -> Void

    init(_ facts: PhoneFacts, android: Bool, screen: Screen, shows: @escaping @MainActor (CVPixelBuffer) -> Void, over: @escaping @MainActor (PhoneStream) -> Void) {
        (self.facts, self.android, self.screen, self.shows, self.over) = (facts, android, screen, shows, over)
    }

    /// Whether any picture came, and what the program said when none did.
    var came: Bool { lock.lock(); defer { lock.unlock() }; return pictures > 0 }
    var words: String { lock.lock(); defer { lock.unlock() }; return said }
    var touches: Bool { android || !words.contains("no touch") }

    /// The size Android's recorder is asked for: 1,600 points high at most, in the eights its encoders like.
    nonisolated static func asked(_ s: Screen, most: Int = 1600) -> String {
        let k = min(1, Double(most) / Double(max(s.width, s.height, 1)))
        func eight(_ n: Int) -> Int { max(8, Int((Double(n) * k / 8).rounded()) * 8) }
        return "\(eight(s.width))x\(eight(s.height))"
    }

    /// false: there is no program for it.
    func begin(sized: Bool) -> Bool {
        if android {
            guard let adb = PhoneTools.adb else { return false }
            // Without an end: by itself it stops after three minutes. Older ones don't take that, and begin anew then.
            let size = sized ? ["--size", Self.asked(screen), "--time-limit", "0"] : []
            guard run(adb, ["-s", facts.key, "exec-out", "screenrecord", "--output-format=h264", "--bit-rate", "10000000"] + size + ["-"], video: true) else { return false }
            // The touches, one shell for all of them. It also says when the phone is turned; it ends by itself once nobody reads.
            _ = run(adb, ["-s", facts.key, "shell"], video: false)
            if screen.upright { writing.async { [self] in console = PhoneConsole(facts.key) } }
            write("while sleep 2; do x=$(dumpsys window displays 2>/dev/null | grep -m1 -o 'cur=[0-9]*x[0-9]*'); echo \"$x\" || exit; done &\n")
            return true
        }
        guard let tool = PhoneTools.screen else { return false }
        return run(tool, [facts.key, "1600"], video: true)
    }

    private func run(_ exe: String, _ args: [String], video: Bool) -> Bool {
        let p = Process(), out = Pipe(), into = Pipe(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        var env = Shell.baseEnv()
        if let d = PhoneTools.developer { env["DEVELOPER_DIR"] = d }
        p.environment = env
        p.standardOutput = out
        p.standardError = video ? err : FileHandle.nullDevice
        p.standardInput = video && android ? FileHandle.nullDevice : into
        do { try p.run() } catch { return false }
        lock.lock(); programs.append(p); lock.unlock()
        if !(video && android) { hand = into.fileHandleForWriting }
        if video {
            err.fileHandleForReading.readabilityHandler = { [weak self] h in
                let d = h.availableData
                guard !d.isEmpty, let self else { h.readabilityHandler = nil; return }
                self.lock.lock(); self.said = String((self.said + String(decoding: d, as: UTF8.self)).suffix(2000)); self.lock.unlock()
            }
            read(out)
        } else {
            out.fileHandleForReading.readabilityHandler = { [weak self] h in
                let d = h.availableData
                guard !d.isEmpty, let self else { h.readabilityHandler = nil; return }
                self.heard(String(decoding: d, as: UTF8.self))
            }
        }
        return true
    }

    private func read(_ pipe: Pipe) {
        let video = PhoneVideo(eager: android) { [weak self] in self?.drawn($0) }
        Thread.detachNewThread { [self] in
            let fd = pipe.fileHandleForReading.fileDescriptor, room = 1 << 18
            let bytes = UnsafeMutableRawPointer.allocate(byteCount: room, alignment: 16)
            defer { bytes.deallocate() }
            var open = false
            while true {
                var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let r = poll(&p, 1, open ? 60 : 5000)
                // The last picture of a movement has no next one that says it is whole.
                if r == 0 { if open { video.rest(); open = false }; continue }
                if r < 0 { if errno == EINTR { continue }; break }
                let n = Darwin.read(fd, bytes, room)
                if n <= 0 { break }
                autoreleasepool { video.add(UnsafeRawBufferPointer(start: bytes, count: n)) }
                open = true
            }
            video.rest()
            try? pipe.fileHandleForReading.close()
            end()
        }
    }

    /// The newest picture goes to the screen, and those that came while the app was busy are left out.
    private func drawn(_ b: CVPixelBuffer) {
        lock.lock()
        pictures += 1
        newest = b
        let hop = !hopping && !ended
        if hop { hopping = true }
        lock.unlock()
        guard hop else { return }
        DispatchQueue.main.async { [self] in
            lock.lock(); let b = newest, off = ended; newest = nil; hopping = false; lock.unlock()
            if let b, !off { MainActor.assumeIsolated { shows(b) } }
        }
    }

    func end() {
        lock.lock()
        let first = !ended, all = programs
        ended = true
        programs = []
        lock.unlock()
        guard first else { return }
        // Its input ends, and so does our own program; the others are ended.
        writing.async { [self] in try? hand?.close(); hand = nil; console = nil }
        for p in all where p.isRunning { p.terminate() }
        DispatchQueue.main.async { [self] in MainActor.assumeIsolated { over(self) } }
    }

    // MARK: touches and keys

    private func write(_ s: String) { writing.async { [self] in try? hand?.write(contentsOf: Data(s.utf8)) } }

    /// What Android's shell says, a line at a time: a read can end in the middle of one.
    private func heard(_ s: String) {
        half += s
        guard let end = half.lastIndex(of: "\n") else { return }
        let whole = half[..<end].split(separator: "\n").map(\.trimmed)
        half = String(half[half.index(after: end)...])
        for l in whole {
            if l == "." { send { $0.done() } }
            // Turned: its recorder goes on with the old shape, so a new one is started.
            else if l.hasPrefix("cur="), let now = Self.size(String(l.dropFirst(4))), now.0 != screen.width || now.1 != screen.height { self.end() }
        }
    }

    nonisolated static func size(_ s: String) -> (Int, Int)? {
        let p = s.split(separator: "x").compactMap { Int($0) }
        return p.count == 2 && p[0] > 0 && p[1] > 0 ? (p[0], p[1]) : nil
    }

    /// One at a time: each says when it is done.
    private func send(_ change: (inout PhoneLine) -> String?) {
        lock.lock(); let s = change(&line); lock.unlock()
        if let s { write(s + " >/dev/null 2>&1; echo .\n") }
    }

    /// d down, m moved, u up, at a place from 0 to 1. `edge`: the iPhone's swipe from below its screen.
    func touch(_ what: String, _ at: CGPoint, edge: Int = 0) {
        let x = min(0.999, max(0.001, at.x)), y = min(0.999, max(0.001, at.y))
        guard android else { write(String(format: "%@ %.4f %.4f %d\n", locale: Locale(identifier: "en_US_POSIX"), what, x, y, edge)); return }
        let verb = what == "d" ? "DOWN" : what == "u" ? "UP" : "MOVE", px = Int(x * CGFloat(screen.width)), py = Int(y * CGFloat(screen.height))
        writing.async { [self] in
            if let console {
                if console.touch(px, py, down: what != "u") { return }
                self.console = nil
            }
            send { $0.add("input motionevent \(verb) \(px) \(py)", move: what == "m") }
        }
    }

    func hid(_ usage: Int, _ down: Bool) { if !android { write("k \(usage) \(down ? 1 : 0)\n") } }
    func input(_ s: String) { if android { send { $0.add(s) } } }
    func home() { if android { input("input keyevent 3") } else { write("b home\n") } }

    func paste(_ text: String) {
        if android {
            // In pieces: a line has an end.
            for l in text.prefix(4000).split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if l.offset > 0 { input("input keyevent 66") }
                if let t = PhoneKeys.typed(String(l.element)) { input(t) }
            }
            return
        }
        // Onto the iPhone's own clipboard, then ⌘V. Not as a word of the command: those can be read by every program.
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            guard let d = PhoneTools.developer else { return }
            let p = Process(), into = Pipe()
            p.executableURL = URL(fileURLWithPath: d + "/usr/bin/simctl")
            p.arguments = ["pbcopy", facts.key]
            p.environment = Shell.baseEnv().merging(["DEVELOPER_DIR": d]) { $1 }
            p.standardInput = into
            let end = ProgramEnd(p)
            guard (try? p.run()) != nil else { return }
            try? into.fileHandleForWriting.write(contentsOf: Data(text.prefix(100_000).utf8))
            try? into.fileHandleForWriting.close()
            end.wait()
            write("k 227 1\nk 25 1\nk 25 0\nk 227 0\n")
        }
    }
}

// MARK: - One phone

/// What a phone looks like: the shape of its screen, how round its corners are, and what sits at its top.
struct PhoneLook: Codable, Equatable {
    enum Top: String, Codable { case island, notch, camera, none }
    var width = 1206.0, height = 2622.0
    /// The screen's corners, in parts of its shorter side.
    var round = 0.154
    var top = Top.island
    /// Android: how far down the camera's middle is, in parts of the width.
    var camera = 0.0

    var shape: CGFloat { height > 0 ? width / height : 0.46 }

    nonisolated static let android = PhoneLook(width: 1080, height: 2400, round: 0.085, top: .none)

    /// By the iPhone's model ("iPhone-17", "iPad-Pro-11-inch-M5").
    nonisolated static func of(_ model: String) -> PhoneLook {
        var l = PhoneLook()
        let m = model.lowercased()
        if m.hasPrefix("ipad") { return PhoneLook(width: 1668, height: 2420, round: m.contains("pro") || m.contains("air") || m.contains("mini") ? 0.03 : 0, top: .none) }
        if m.contains("-se") || m.range(of: #"^iphone-[678](s|-|$)"#, options: .regularExpression) != nil || m.hasPrefix("ipod") { return PhoneLook(width: 750, height: 1334, round: 0, top: .none) }
        // Those before the 15 but for the 14 Pro, and the e's.
        let n = m.range(of: #"^iphone-\d+"#, options: .regularExpression).flatMap { Int(m[$0].dropFirst(7)) }
        if m.hasPrefix("iphone-x") || (n ?? 99) < 14 || n == 14 && !m.contains("pro") || m.range(of: #"^iphone-\d+e"#, options: .regularExpression) != nil {
            (l.width, l.height, l.round, l.top) = (1170, 2532, 0.121, .notch)
        }
        // One that folds has no island we know the place of.
        if m.contains("duo") || m.contains("fold") { l.top = .none; l.round = 0.06 }
        return l
    }
}

@MainActor
final class PhoneLive: ObservableObject {
    enum State: Equatable { case looking, off, starting, live, gone, noTools }

    let id: String, android: Bool
    @Published private(set) var state = State.looking
    @Published private(set) var name: String
    @Published private(set) var look: PhoneLook
    /// The last picture, kept while nothing runs.
    private(set) var picture: CVPixelBuffer?
    private var kept: [CVPixelBuffer] = []
    private let eyes = NSHashTable<PhoneScreenView>.weakObjects()
    private var link: PhoneStream?, loop: Task<Void, Never>?, off: PhoneFacts?, startedAt = Date.distantPast
    /// Links that ended without a picture, one after the other.
    private var empty = 0

    init(_ id: String) {
        let droid = PhoneTag.android(id), kind = droid ? "Android" : "iPhone"
        (self.id, android) = (id, droid)
        name = PhoneTag.whichever(id) ? kind : PhoneLives.shared.names[id].map(Self.words) ?? kind
        look = PhoneLives.shared.looks[id] ?? (droid ? .android : PhoneLook())
    }

    /// "Pixel_9_API_36" is written for programs.
    nonisolated static func words(_ name: String) -> String { name.replacingOccurrences(of: "_", with: " ") }

    var touches: Bool { state == .live && link?.touches == true }

    // MARK: who looks

    func watch(_ v: PhoneScreenView) {
        eyes.add(v)
        v.show(picture)
        if loop == nil { loop = Task { await run() } }
    }
    func leave(_ v: PhoneScreenView) { eyes.remove(v) }

    /// As long as it stands somewhere: on while it is in sight, off a few seconds after.
    private func run() async {
        var unseen = 0
        while true {
            unseen = eyes.allObjects.contains { $0.seen } ? 0 : unseen + 1
            if unseen == 0 { if link == nil { await connect() } } else if unseen >= 5 {
                link?.end()
                if eyes.allObjects.isEmpty { break }
            }
            let wait = unseen > 0 || link != nil ? 600 : state == .off || state == .gone || state == .noTools ? 3000 : 1000
            try? await Task.sleep(for: .milliseconds(wait))
        }
        loop = nil
    }

    private func connect() async {
        switch await PhoneTools.find(id, android: android) {
        case .noTools: now(.noTools)
        case .gone: now(Date().timeIntervalSince(startedAt) < 120 ? .starting : .gone)
        case .off(let p):
            off = p
            named(p)
            now(Date().timeIntervalSince(startedAt) < 120 ? .starting : .off)
        case .on(let p):
            named(p)
            var screen = PhoneStream.Screen(width: 0, height: 0)
            if android {
                guard let s = await measure(p.key) else { if state != .live { now(.starting) }; return }
                screen = s
                look.width = Double(s.width); look.height = Double(s.height)
                // Held upright: the camera is where the status bar is made room for.
                let hole = s.camera > 0 && s.height > s.width
                look.top = hole ? .camera : .none
                look.camera = hole ? Double(s.camera) / 2 / Double(s.width) : 0
            }
            if empty >= 2 { await still(p.key); return }
            let l = PhoneStream(p, android: android, screen: screen, shows: { [weak self] in self?.shows($0) }, over: { [weak self] in self?.over($0) })
            link = l
            if !l.begin(sized: empty == 0) { link = nil; empty = 2 }
        }
    }

    /// Said only when it is another: it is looked at every few seconds.
    private func now(_ s: State) { if state != s { state = s } }

    private func named(_ p: PhoneFacts) {
        let n = Self.words(p.name)
        if name != n { name = n }
        if android { if p.name != p.key { PhoneLives.shared.names[id] = p.name } } else {
            PhoneLives.shared.names[id] = p.name
            let l = PhoneLook.of(p.model)
            if look.top != l.top || look.round != l.round { look = l }
        }
    }

    private func measure(_ serial: String) async -> PhoneStream.Screen? {
        guard let adb = PhoneTools.adb else { return nil }
        let r = await Shell.run(adb, ["-s", serial, "shell", "d=$(dumpsys window displays); for k in cur init; do echo \"$d\" | grep -m1 -o \"$k=[0-9]*x[0-9]*\"; done; dumpsys display | grep -m1 -o 'DisplayCutout{insets=Rect(0, [0-9]*'"], timeout: 15)
        let l = r.out.split(separator: "\n").map(\.trimmed)
        guard let s = l.first(where: { $0.hasPrefix("cur=") }).flatMap({ PhoneStream.size(String($0.dropFirst(4))) }) else { return nil }
        let hole = l.first { $0.hasPrefix("DisplayCutout") }?.components(separatedBy: ", ").last.flatMap { Int($0) } ?? 0
        return .init(width: s.0, height: s.1, camera: hole, upright: l.contains("init=\(s.0)x\(s.1)"))
    }

    private func shows(_ b: CVPixelBuffer) {
        picture = b
        // The screen reads a picture for a moment after the next has come: its room isn't given away before that.
        kept.append(b)
        if kept.count > 3 { kept.removeFirst() }
        empty = 0
        for v in eyes.allObjects { v.show(b) }
        if state != .live { state = .live }
        let w = Double(CVPixelBufferGetWidth(b)), h = Double(CVPixelBufferGetHeight(b))
        // An iPhone's picture says its shape; Android's is rounded to what the encoder likes.
        if !android, abs(w / h - look.width / look.height) > 0.004 { (look.width, look.height) = (w, h) }
        if PhoneLives.shared.looks[id] != look { PhoneLives.shared.looks[id] = look }
    }

    private func over(_ l: PhoneStream) {
        guard link === l else { return }
        link = nil
        // One that is being turned off isn't one that can't be seen.
        if !l.came, !l.words.contains("error: off") { empty += 1 }
    }

    /// Without a stream: a picture at a time.
    private func still(_ key: String) async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("phone-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        if android { _ = await Shell.run("/bin/sh", ["-c", "\"$0\" -s \"$1\" exec-out screencap -p > \"$2\"", PhoneTools.adb ?? "adb", key, file.path], timeout: 15) }
        else { _ = await PhoneTools.simctl(["io", key, "screenshot", "--type=png", file.path], timeout: 15) }
        guard let data = try? Data(contentsOf: file), let rep = NSBitmapImageRep(data: data), let image = rep.cgImage else { return }
        var b: CVPixelBuffer?
        let want: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]()]
        guard CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA, want as CFDictionary, &b) == kCVReturnSuccess, let b else { return }
        CVPixelBufferLockBaseAddress(b, [])
        if let c = CGContext(data: CVPixelBufferGetBaseAddress(b), width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b),
                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        CVPixelBufferUnlockBaseAddress(b, [])
        let n = empty
        shows(b)
        empty = n                   // it goes on with pictures
    }

    // MARK: what you do

    func start() {
        guard let p = off else { return }
        startedAt = Date()
        state = .starting
        let android = android
        Task.detached { await PhoneTools.start(p, android: android) }
    }
    /// Reload: from the beginning, with the stream.
    func again() {
        empty = 0
        link?.end()
    }
    func touch(_ what: String, _ at: CGPoint, edge: Int = 0) { link?.touch(what, at, edge: edge) }
    func hid(_ usage: Int, _ down: Bool) { link?.hid(usage, down) }
    func input(_ s: String) { link?.input(s) }
    func home() { link?.home() }
    func paste(_ s: String) { link?.paste(s) }

    func copyPicture() {
        guard let picture else { return }
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(picture, options: nil, imageOut: &image)
        guard let image else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([NSImage(cgImage: image, size: .zero)])
    }
}

/// Every phone once, wherever and however often it is shown.
@MainActor
final class PhoneLives {
    static let shared = PhoneLives()
    /// Its shape from the last time, so that the chat doesn't move when it comes; and an emulator's name by its serial.
    let looks = KeptBits<PhoneLook>("phone-looks.json", most: 60), names = KeptBits<String>("phone-names.json", most: 60)
    private var all: [String: PhoneLive] = [:]

    func phone(_ id: String) -> PhoneLive {
        if let p = all[id] { return p }
        let p = PhoneLive(id)
        all[id] = p
        return p
    }
}
