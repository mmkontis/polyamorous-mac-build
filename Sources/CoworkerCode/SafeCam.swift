import SwiftUI
import AppKit
import AVFoundation
import CoreImage
import Network

// Safe Cam: this Mac's camera, live on your phone. The switch is in the panel behind the phone at the sidebar's foot (PhoneDevices.swift).
//
// While it is on, a socket to the link (server/phone/mac/cam.mjs, which has the line to the phone and says how the two talk) is open, and the phone
// shows a camera. The camera itself runs only while somebody looks, so its green light says the truth. Pictures go from here to the phone and are
// kept nowhere. The Mac doesn't go to sleep by itself meanwhile (SleepGuard); with the lid closed its own camera sees nothing.

/// How fast pictures go out. The phone says which one it has shown: a few are under way at most, so on a slow net there are fewer and smaller
/// ones, and what you see is never old.
struct CamPace {
    static let most = 3, apart = 0.08, lost = 2.5
    /// How wide the pictures are, from a good net to a poor one.
    static let wide: [CGFloat] = [960, 640, 480]
    private var away: [(n: UInt32, at: TimeInterval)] = []
    private var last: TimeInterval = -1, quick = 0
    private(set) var step = 0
    private(set) var next: UInt32 = 1

    /// Whether the next one may go. One that was never answered stops counting after a while.
    mutating func may(_ now: TimeInterval) -> Bool {
        if let f = away.first, now - f.at > Self.lost { away.removeAll { now - $0.at > Self.lost }; slower() }
        return away.count < Self.most && now - last >= Self.apart
    }
    mutating func went(_ now: TimeInterval) -> UInt32 {
        let n = next
        next = next == .max ? 1 : next + 1
        away.append((n, now)); last = now
        return n
    }
    mutating func got(_ n: UInt32, _ now: TimeInterval) {
        guard let i = away.firstIndex(where: { $0.n == n }) else { return }
        let took = now - away[i].at
        // Those before it were passed by for it.
        away.removeFirst(i + 1)
        if took > 0.9 { slower() } else if took < 0.35 { quick += 1; if quick >= 60, step > 0 { step -= 1; quick = 0 } } else { quick = 0 }
    }
    private mutating func slower() { step = min(step + 1, Self.wide.count - 1); quick = 0 }
}

/// What goes over the socket.
enum CamWire {
    static func frame(_ kind: UInt8, _ body: Data) -> Data {
        var d = Data(capacity: body.count + 5)
        withUnsafeBytes(of: UInt32(body.count + 1).bigEndian) { d.append(contentsOf: $0) }
        d.append(kind); d.append(body)
        return d
    }
    static func picture(_ n: UInt32, _ jpeg: Data) -> Data {
        var d = Data(capacity: jpeg.count + 4)
        withUnsafeBytes(of: n.bigEndian) { d.append(contentsOf: $0) }
        d.append(jpeg)
        return frame(1, d)
    }
    static func why(_ words: String) -> Data { frame(2, (try? JSONSerialization.data(withJSONObject: ["why": words])) ?? Data("{}".utf8)) }

    enum Word: Equatable { case on, off, got(UInt32) }
    /// The whole lines in what has come, taken out of it.
    static func words(_ held: inout Data) -> [Word] {
        var out: [Word] = []
        while let i = held.firstIndex(of: 10) {
            let l = String(decoding: held[held.startIndex..<i], as: UTF8.self)
            held = Data(held[held.index(after: i)...])
            if l == "on" { out.append(.on) } else if l == "off" { out.append(.off) } else if l.hasPrefix("got "), let n = UInt32(l.dropFirst(4)) { out.append(.got(n)) }
        }
        if held.count > 4096 { held = Data() }
        return out
    }
}

/// What sees. The real one is the camera; the checks have a made-up one.
protocol CamEye: AnyObject {
    /// Starts it. `each` gets a picture as often as there is one, on a queue of its own. Returns why it can't.
    func open(_ each: @escaping @Sendable (CIImage) -> Void) async -> String?
    func close()
}

/// The Mac's camera: its own, or while that one is under a closed lid, one that is plugged in.
final class MacEye: NSObject, CamEye, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "safe-cam", qos: .userInitiated)
    private var session: AVCaptureSession?
    private var each: (@Sendable (CIImage) -> Void)?

    static func pick() -> AVCaptureDevice? {
        // Not an iPhone nearby (.continuityCamera): that is the one in your pocket.
        let all = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external], mediaType: .video, position: .unspecified).devices.filter { !$0.isSuspended }
        return all.first { $0.deviceType == .builtInWideAngleCamera } ?? all.first
    }

    func open(_ each: @escaping @Sendable (CIImage) -> Void) async -> String? {
        let shut = await MainActor.run { LidGuard.lidClosed() == true }
        return await withCheckedContinuation { c in
            queue.async {
                self.stop()
                guard let d = Self.pick() else { return c.resume(returning: shut ? "The lid is closed, so the camera sees nothing" : "No camera was found") }
                guard let i = try? AVCaptureDeviceInput(device: d) else { return c.resume(returning: "The camera can't be used now") }
                let s = AVCaptureSession(), out = AVCaptureVideoDataOutput()
                s.beginConfiguration()
                if s.canSetSessionPreset(.hd1280x720) { s.sessionPreset = .hd1280x720 }
                out.alwaysDiscardsLateVideoFrames = true
                out.setSampleBufferDelegate(self, queue: self.queue)
                guard s.canAddInput(i), s.canAddOutput(out) else { s.commitConfiguration(); return c.resume(returning: "The camera can't be used now") }
                s.addInput(i); s.addOutput(out)
                s.commitConfiguration()
                self.each = each; self.session = s
                s.startRunning()
                c.resume(returning: s.isRunning ? nil : "The camera can't be used now")
            }
        }
    }
    func close() { queue.async { self.stop() } }
    private func stop() { session?.stopRunning(); session = nil; each = nil }

    func captureOutput(_ output: AVCaptureOutput, didOutput b: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let p = CMSampleBufferGetImageBuffer(b) else { return }
        each?(CIImage(cvPixelBuffer: p))
    }
}

/// The socket and the pace, off the main thread: a busy window doesn't hold up the picture.
final class CamLine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "safe-cam-line", qos: .userInitiated)
    private let c: NWConnection
    private let paint = CIContext(options: [.cacheIntermediates: false])
    private var pace = CamPace(), held = Data(), over = false
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    /// Somebody looks, or nobody does any more.
    var looks: (@Sendable (Bool) -> Void)?
    /// The link went away.
    var ended: (@Sendable () -> Void)?
    /// When the last picture came from the camera: one that stopped by itself is started again.
    private var seen: TimeInterval = 0

    init(_ path: String) { c = NWConnection(to: .unix(path: path), using: .tcp) }

    func open() {
        c.stateUpdateHandler = { [weak self] s in
            switch s { case .failed, .cancelled, .waiting: self?.end(); default: break }
        }
        c.start(queue: queue)
        listen()
    }
    private func listen() {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] d, _, done, e in
            guard let self, !self.over else { return }
            if let d {
                self.held.append(d)
                for w in CamWire.words(&self.held) {
                    switch w {
                    case .on: self.pace = CamPace(); self.seen = self.now; self.looks?(true)
                    case .off: self.looks?(false)
                    case .got(let n): self.pace.got(n, self.now)
                    }
                }
            }
            if done || e != nil { self.end() } else { self.listen() }
        }
    }
    /// On this queue.
    private func end() {
        guard !over else { return }
        over = true
        c.cancel()
        ended?()
    }
    func close() { queue.async { self.end() } }
    func say(_ why: String) { queue.async { self.c.send(content: CamWire.why(why), completion: .idempotent) } }

    /// A picture from the camera: most are let go by, so that none has to wait. The camera's queue waits while one is made, and passes the rest by.
    func show(_ i: CIImage) {
        queue.sync {
            seen = now
            guard !over, pace.may(now), let j = Self.jpeg(i, wide: CamPace.wide[pace.step], paint) else { return }
            let n = pace.went(now)
            c.send(content: CamWire.picture(n, j), completion: .contentProcessed { _ in })
        }
    }
    /// How long the camera has shown nothing.
    var still: TimeInterval { queue.sync { now - seen } }
    func begun() { queue.async { self.seen = self.now } }

    static func jpeg(_ i: CIImage, wide: CGFloat, _ paint: CIContext) -> Data? {
        guard i.extent.width > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let by = min(1, wide / i.extent.width)
        return paint.jpegRepresentation(of: i.transformed(by: CGAffineTransform(scaleX: by, y: by)), colorSpace: space,
                                        options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.55])
    }
}

@MainActor
final class SafeCam: ObservableObject {
    static let shared = SafeCam()
    static let key = "safeCam"

    /// What it reaches outside the app.
    struct Hands {
        /// macOS's leave for the camera, asked for once.
        var leave: () async -> Bool
        var eye: () -> CamEye
        var path: String
        var keep: (Bool) -> Void
    }
    private static let real = Hands(leave: { await BrowserMedia.macOS("camera") }, eye: { MacEye() },
                                    path: PhoneLink.file.deletingLastPathComponent().appendingPathComponent("cam.sock").path,
                                    keep: { UserDefaults.standard.set($0, forKey: key) })
    /// Test runs never open this Mac's camera.
    var hands = Lifecycle.isPrimary ? SafeCam.real : SafeCam.none
    static let none = Hands(leave: { true }, eye: { MacEye() }, path: "", keep: { _ in })

    @Published private(set) var on = false
    /// Somebody looks now: the camera runs.
    @Published private(set) var watched = false
    /// macOS keeps the camera from the app.
    @Published private(set) var blocked = false
    private(set) var busy = false
    private var line: CamLine?
    private var eye: CamEye?
    private var timer: Timer?
    private var starting = false

    /// As it was when the app was last open.
    func start() {
        guard Lifecycle.isPrimary, UserDefaults.standard.bool(forKey: Self.key) else { return }
        Task { await turn(true) }
    }

    func turn(_ want: Bool) async {
        guard !busy, want != on else { return }
        if want {
            busy = true
            let may = await hands.leave()
            busy = false
            blocked = !may
            guard may else { return }
        }
        blocked = false
        on = want
        hands.keep(want)
        timer?.invalidate(); timer = nil
        if want {
            connect()
            timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in MainActor.assumeIsolated { SafeCam.shared.tick() } }
        } else {
            look(false)
            line?.close(); line = nil
        }
        if Lifecycle.isPrimary { SleepGuard.shared.stageChanged() }
    }

    /// The link may start after the app, or anew.
    private func tick() {
        guard on else { return }
        if line == nil { connect() }
        // Another app took the camera, or the lid went down and up: it is opened again.
        if watched, !starting, let l = line, l.still > 5 { run() }
    }

    private func connect() {
        guard !hands.path.isEmpty, FileManager.default.fileExists(atPath: hands.path) else { return }
        let l = CamLine(hands.path)
        l.looks = { [weak l] yes in Task { @MainActor in let me = SafeCam.shared; if let l, me.line === l { me.look(yes) } } }
        l.ended = { [weak l] in Task { @MainActor in let me = SafeCam.shared; if let l, me.line === l { me.line = nil; me.look(false) } } }
        line = l
        l.open()
    }

    private func look(_ yes: Bool) {
        let yes = yes && on
        guard yes != watched else { return }
        watched = yes
        if yes { run() } else { eye?.close(); eye = nil }
    }

    private func run() {
        guard let l = line else { return }
        starting = true
        let e = eye ?? hands.eye()
        eye = e
        Task {
            let why = await e.open { [weak l] in l?.show($0) }
            l.begun()
            starting = false
            // Nobody looks any more: it was closed while it opened.
            if eye !== e { e.close(); if watched, line != nil { run() }; return }
            if let why { l.say(why) }
        }
    }

    /// For pictures and checks.
    func demo(on: Bool, watched: Bool = false, blocked: Bool = false) {
        guard Lifecycle.developerRun else { return }
        (self.on, self.watched, self.blocked) = (on, watched, blocked)
    }
}

// MARK: - Its row in the panel

struct SafeCamRow: View {
    @ObservedObject private var cam = SafeCam.shared
    @State private var hovering = false

    static func words(on: Bool, watched: Bool, blocked: Bool) -> String {
        blocked ? "macOS blocks the camera" : watched ? "On your phone now" : on ? "Runs while you look" : "See this Mac on your phone"
    }

    var body: some View {
        Button {
            if cam.blocked, !cam.on, let u = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Camera"), AVCaptureDevice.authorizationStatus(for: .video) != .authorized {
                NSWorkspace.shared.open(u)
            } else { Task { await cam.turn(!cam.on) } }
        } label: {
            HStack(spacing: 0) {
                Image(systemName: "video").font(.system(size: 12)).foregroundStyle(cam.on ? Theme.text1 : Theme.text2)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.text1.opacity(0.06)))
                    .padding(.trailing, 10)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Safe Cam").font(.system(size: 12.5)).foregroundStyle(Theme.text1)
                    Text(Self.words(on: cam.on, watched: cam.watched, blocked: cam.blocked)).font(.system(size: 11))
                        .foregroundStyle(cam.blocked ? Theme.failed : cam.watched ? Theme.online : Theme.text3)
                }
                .lineLimit(1)
                Spacer(minLength: 4)
                Capsule().fill(cam.on ? Theme.accent : Theme.text1.opacity(0.18)).frame(width: 24, height: 14)
                    .overlay(alignment: cam.on ? .trailing : .leading) { Circle().fill(.white).frame(width: 10, height: 10).padding(2) }
            }
            .padding(.horizontal, 8).frame(height: DeviceRow.height)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hovering ? Theme.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .animation(.snappy(duration: 0.2), value: cam.on)
        .help("Your phone shows this Mac's camera, live. It runs only while you look, and nothing is saved. The Mac stays awake; keep the lid open")
        .accessibilityLabel("Safe Cam").accessibilityValue(cam.on ? "On" : "Off")
    }
}

// MARK: - Checks

@MainActor
enum SafeCamTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        var p = CamPace()
        var sent = 0
        for i in 0..<10 where p.may(Double(i) * 0.1) { _ = p.went(Double(i) * 0.1); sent += 1 }
        check("safe cam: without an answer only a few pictures go out", sent == CamPace.most, "\(sent)")
        p.got(3, 0.5)
        check("safe cam: the newest one shown stands for those before it", p.may(1) && p.next == 4, "")
        var q = CamPace()
        check("safe cam: not faster than a dozen a second", q.may(0) && q.went(0) == 1 && !q.may(0.05) && q.may(0.09), "")
        check("safe cam: an answer that got lost doesn't stop it, and the pictures get smaller", { for t in [0.1, 0.2] { _ = q.went(t) }; return !q.may(1) && q.may(4) && q.step == 1 }(), "\(q.step)")
        for i in 0..<60 { let t = 5 + Double(i); _ = q.went(t); q.got(q.next - 1, t + 0.1) }
        check("safe cam: on a good net they are large again", q.step == 0, "\(q.step)")
        for i in 0..<5 { let t = 100 + Double(i) * 2; _ = q.went(t); q.got(q.next - 1, t + 1.5) }
        check("safe cam: on a poor one as small as they get", q.step == CamPace.wide.count - 1, "\(q.step)")

        var held = Data("on\ngot 7\ngo".utf8)
        let first = CamWire.words(&held); held.append(Data("t 8\nhello\noff\n".utf8))
        check("safe cam: words that come in pieces are read whole, others passed by", first == [.on, .got(7)] && CamWire.words(&held) == [.got(8), .off] && held.isEmpty, "\(first)")
        check("safe cam: a picture is sent as the link reads it", Array(CamWire.picture(258, Data([9, 8]))) == [0, 0, 0, 7, 1, 0, 0, 1, 2, 9, 8], "\(Array(CamWire.picture(258, Data([9, 8]))))")
        let j = CamLine.jpeg(CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 1280, height: 720)), wide: 960, CIContext()), r = j.flatMap { NSBitmapImageRep(data: $0) }
        check("safe cam: a picture is a JPEG as wide as it was asked for", r?.pixelsWide == 960 && r?.pixelsHigh == 540 && j?.starts(with: [0xFF, 0xD8]) == true, "\(r?.pixelsWide ?? 0)")
        typealias G = SleepGuard
        check("safe cam: the Mac stays awake for it", G.wantAwake(enabled: false, G.Needs(cam: true)) && !G.mayIdleSleep(enabled: false, G.Needs(cam: true)), "")
        check("safe cam: off until you turn it on, and a test run has none", !SafeCam.shared.on && SafeCam.shared.hands.path.isEmpty, "")
    }

    /// A made-up camera: a picture every 30 ms.
    final class Pretend: CamEye, @unchecked Sendable {
        nonisolated(unsafe) static var open = 0
        private var t: DispatchSourceTimer?
        func open(_ each: @escaping @Sendable (CIImage) -> Void) async -> String? {
            Self.open += 1
            let s = DispatchSource.makeTimerSource(queue: .global())
            s.schedule(deadline: .now(), repeating: 0.03)
            s.setEventHandler { each(CIImage(color: .blue).cropped(to: CGRect(x: 0, y: 0, width: 1280, height: 720))) }
            s.resume(); t = s
            return nil
        }
        func close() { if t != nil { t?.cancel(); t = nil; Self.open -= 1 } }
    }

    /// The whole way to the link's end of the socket, with a made-up camera.
    static func live(_ check: (String, Bool, String) -> Void) async {
        let cam = SafeCam.shared, path = "/tmp/cam-\(ProcessInfo.processInfo.processIdentifier).sock", was = cam.hands
        final class End: @unchecked Sendable { var c: NWConnection?; var got = Data(); let q = DispatchQueue(label: "cam-end")
            var bytes: Data { q.sync { got } }
            func read() { c?.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { d, _, done, e in if let d { self.got.append(d) }; if !done, e == nil { self.read() } } } }
        let end = End(), params = NWParameters.tcp
        params.requiredLocalEndpoint = .unix(path: path)
        guard let l = try? NWListener(using: params) else { return check("safe cam: a socket for the check", false, "") }
        l.newConnectionHandler = { c in end.c = c; c.start(queue: end.q); end.read() }
        l.start(queue: end.q)
        func till(_ f: () -> Bool) async -> Bool { for _ in 0..<100 { if f() { return true }; try? await Task.sleep(for: .milliseconds(50)) }; return f() }
        func say(_ t: String) { end.c?.send(content: Data((t + "\n").utf8), completion: .idempotent) }
        _ = await till { FileManager.default.fileExists(atPath: path) }
        var kept: Bool?
        cam.hands = SafeCam.Hands(leave: { false }, eye: { Pretend() }, path: path, keep: { kept = $0 })
        await cam.turn(true)
        check("safe cam: where macOS says no it stays off and says so", !cam.on && cam.blocked && kept == nil, "")
        cam.hands.leave = { true }
        await cam.turn(true)
        let met = await till { end.c != nil }
        check("safe cam: turned on it meets the link, with the camera still off", met && cam.on && kept == true && !cam.watched && Pretend.open == 0, "")
        say("on")
        let few = await till { end.bytes.count > 3000 }
        try? await Task.sleep(for: .milliseconds(500))
        func count(_ d: Data) -> Int { var n = 0, i = d.startIndex; while i + 5 <= d.endIndex { let s = d[i..<(i + 4)].reduce(0) { $0 << 8 | Int($1) }; i += 4 + s; if i <= d.endIndex { n += 1 } }; return n }
        check("safe cam: somebody looks, and a few pictures go out", few && cam.watched && Pretend.open == 1 && count(end.bytes) == CamPace.most, "\(count(end.bytes))")
        say("got 3")
        check("safe cam: more when they are shown", await till { count(end.bytes) == CamPace.most * 2 }, "\(count(end.bytes))")
        say("off")
        check("safe cam: nobody looks, and the camera goes off", await till { !cam.watched && Pretend.open == 0 }, "\(Pretend.open)")
        say("on"); _ = await till { Pretend.open == 1 }
        end.q.sync { end.c?.cancel() }
        check("safe cam: also when the link goes away", await till { !cam.watched && Pretend.open == 0 }, "\(Pretend.open)")
        await cam.turn(false)
        check("safe cam: turned off it is off", !cam.on && kept == false, "")
        l.cancel()
        try? FileManager.default.removeItem(atPath: path)
        cam.hands = was
    }
}
