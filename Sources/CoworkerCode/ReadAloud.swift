import SwiftUI
import AppKit
import AVFoundation
import CryptoKit

// Read aloud, as in HumanReader: Microsoft's neural voices with a mark for every word, the spoken word highlighted
// in the answer, a speed that changes at once without a pause (one AVAudioEngine player through a time-pitch unit,
// so the rate changes in place at every speed), and a floating player that stays on top.
//
// Voices come over Microsoft's speech socket: Edge's free read-aloud endpoint first (it has refused clients that
// aren't Edge since October 2026, so a refusal is remembered for 30 minutes), then Azure Speech with the key saved in
// Settings › Read Aloud (the same protocol, same voices). With neither, the Mac's own voice reads, with the same
// highlight.

struct SpeechMark: Codable, Equatable {
    let ms: Double
    let word: Int
}

struct SpeechAudio: Codable {
    let audio: Data
    let marks: [SpeechMark]
}

enum MicrosoftVoice {
    static let keyAccount = "azure-speech-key"
    static let regionKey = "speechRegion"
    static var region: String { UserDefaults.standard.string(forKey: regionKey).flatMap { $0.trimmed.isEmpty ? nil : $0.trimmed } ?? "northeurope" }
    static var hasAzureKey: Bool { SecretStore.has(keyAccount) || ProcessInfo.processInfo.environment["AZURE_SPEECH_KEY"] != nil }
    nonisolated(unsafe) static var edgeRefusedAt: Date?
    nonisolated(unsafe) private static var savedKey: String??
    /// The Azure Speech key: AZURE_SPEECH_KEY when set (checks), else the Keychain, read once.
    static func key() -> String? {
        if let k = ProcessInfo.processInfo.environment["AZURE_SPEECH_KEY"], !k.isEmpty { return k }
        if let k = savedKey { return k }
        let k = SecretStore.get(keyAccount)
        savedKey = .some(k)
        return k
    }
    static func forgetKey() { savedKey = nil }

    /// Where the last audio came from (Azure Speech, Edge or the cache), for the speech test.
    nonisolated(unsafe) static var lastSource = ""

    static func voice(for text: String) -> String {
        if text.range(of: "[\\u0370-\\u03ff\\u1f00-\\u1fff]", options: .regularExpression) != nil { return "el-GR-AthinaNeural" }
        return UserDefaults.standard.string(forKey: "readVoice") ?? "en-US-AvaNeural"
    }

    static func voiceName(_ v: String) -> String {
        if v == "el-GR-AthinaNeural" { return "Athina" }
        return v.split(separator: "-").last.map { String($0).replacingOccurrences(of: "Neural", with: "") } ?? v
    }

    /// Pieces of up to about 420 characters, ending on a sentence where it can. The first is one short sentence
    /// (at most about 120 characters), so the voice starts in about a second while the rest is fetched.
    static func chunks(_ text: String, limit: Int = 420) -> [String] {
        var out: [String] = [], chunk = ""
        for word in text.split(whereSeparator: { $0.isWhitespace }) {
            let w = String(word)
            let first = out.isEmpty
            if !chunk.isEmpty && chunk.count + w.count + 1 > (first ? 120 : limit) { out.append(chunk); chunk = "" }
            chunk += (chunk.isEmpty ? "" : " ") + w
            if chunk.count >= (first ? 30 : 160) && (w.hasSuffix(".") || w.hasSuffix("!") || w.hasSuffix("?") || w.hasSuffix(":")) { out.append(chunk); chunk = "" }
        }
        if !chunk.isEmpty { out.append(chunk) }
        return out
    }

    static func synthesize(_ text: String, voice: String) async throws -> SpeechAudio {
        let key = SHA256.hash(data: Data((voice + "\n" + text).utf8)).map { String(format: "%02x", $0) }.joined()
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("CoworkerCode/speech")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(key + ".json")
        if let d = try? Data(contentsOf: file), let cached = try? JSONDecoder().decode(SpeechAudio.self, from: d) { lastSource = "cache"; return cached }
        var result: SpeechAudio?
        let azureKey = MicrosoftVoice.key()
        // With a key, Azure Speech first (Edge's socket refuses this app and waits seconds to say so); Edge is for
        // when there is no key, or Azure fails.
        if let azureKey { result = try? await azure(text, voice: voice, key: azureKey); lastSource = result == nil ? lastSource : "Azure Speech" }
        if result == nil, edgeRefusedAt.map({ Date().timeIntervalSince($0) > 1800 }) ?? true {
            do { result = try await edge(text, voice: voice); lastSource = "Edge" } catch { edgeRefusedAt = Date() }
        }
        guard let result else { throw ReadError.noVoice }
        try? JSONEncoder().encode(result).write(to: file, options: .atomic)
        return result
    }

    enum ReadError: LocalizedError {
        case noVoice, empty
        var errorDescription: String? {
            switch self {
            case .noVoice: return "Microsoft's voices aren't reachable. Add an Azure Speech key in Settings › Read Aloud."
            case .empty: return "Microsoft returned no audio."
            }
        }
    }

    static func xml(_ t: String) -> String {
        t.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&apos;")
    }

    static func ssml(_ text: String, voice: String) -> String {
        let locale = voice.split(separator: "-").prefix(2).joined(separator: "-")
        return "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='\(locale)'><voice name='\(voice)'><prosody pitch='+0Hz' rate='+0%' volume='+0%'>\(xml(text))</prosody></voice></speak>"
    }

    /// Edge's read-aloud socket (HumanReader's MicrosoftSpeech.direct).
    static func edge(_ text: String, voice: String) async throws -> SpeechAudio {
        let token = "6A5AA1D4EAFF4E9FB37E23D68491D6F4"   // Edge's public client constant, not an account credential
        let ticks = Int64(Date().timeIntervalSince1970) + 11_644_473_600
        let rounded = (ticks - ticks % 300) * 10_000_000
        let hash = SHA256.hash(data: Data("\(rounded)\(token)".utf8)).map { String(format: "%02X", $0) }.joined()
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        var r = URLRequest(url: URL(string: "wss://speech.platform.bing.com/consumer/speech/synthesize/readaloud/edge/v1?TrustedClientToken=\(token)&Sec-MS-GEC=\(hash)&Sec-MS-GEC-Version=1-143.0.3650.96&ConnectionId=\(id)")!, timeoutInterval: 15)
        r.setValue("chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold", forHTTPHeaderField: "Origin")
        r.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 Edg/143.0.0.0", forHTTPHeaderField: "User-Agent")
        let config = "Content-Type:application/json; charset=utf-8\r\nPath:speech.config\r\n\r\n{\"context\":{\"synthesis\":{\"audio\":{\"metadataoptions\":{\"wordBoundaryEnabled\":\"true\",\"sentenceBoundaryEnabled\":\"false\"},\"outputFormat\":\"audio-24khz-48kbitrate-mono-mp3\"}}}}"
        return try await socket(r, [config, "X-RequestId:\(id)\r\nContent-Type:application/ssml+xml\r\nPath:ssml\r\n\r\n" + ssml(text, voice: voice)], text: text)
    }

    /// Azure Speech: the same messages, signed with the resource key.
    static func azure(_ text: String, voice: String, key: String) async throws -> SpeechAudio {
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        var r = URLRequest(url: URL(string: "wss://\(region).tts.speech.microsoft.com/cognitiveservices/websocket/v1?X-ConnectionId=\(id)")!, timeoutInterval: 20)
        r.setValue(key, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
        let ts = ISO8601DateFormatter().string(from: Date())
        let head = "X-RequestId: \(id)\r\nX-Timestamp: \(ts)\r\n"
        return try await socket(r, [
            "Path: speech.config\r\n\(head)Content-Type: application/json\r\n\r\n{\"context\":{\"system\":{\"name\":\"SpeechSDK\",\"version\":\"1.40.0\",\"build\":\"JavaScript\",\"lang\":\"JavaScript\"},\"os\":{\"platform\":\"macOS\",\"name\":\"macOS\",\"version\":\"15\"}}}",
            "Path: synthesis.context\r\n\(head)Content-Type: application/json\r\n\r\n{\"synthesis\":{\"audio\":{\"metadataOptions\":{\"wordBoundaryEnabled\":true,\"sentenceBoundaryEnabled\":false,\"bookmarkEnabled\":false,\"visemeEnabled\":false},\"outputFormat\":\"audio-24khz-48kbitrate-mono-mp3\"},\"language\":{\"autoDetection\":false}}}",
            "Path: ssml\r\n\(head)Content-Type: application/ssml+xml\r\n\r\n" + ssml(text, voice: voice),
        ], text: text)
    }

    private static func socket(_ request: URLRequest, _ messages: [String], text: String) async throws -> SpeechAudio {
        let session = URLSession(configuration: .ephemeral)
        let ws = session.webSocketTask(with: request)
        ws.resume()
        let timeout = Task { try await Task.sleep(nanoseconds: 30_000_000_000); ws.cancel(with: .goingAway, reason: nil) }
        defer { timeout.cancel(); ws.cancel(with: .normalClosure, reason: nil); session.invalidateAndCancel() }
        for m in messages { try await ws.send(.string(m)) }
        var audio = Data(), entries: [[String: Any]] = []
        while true {
            try Task.checkCancellation()
            switch try await ws.receive() {
            case .data(let frame):
                guard frame.count >= 2 else { continue }
                let n = Int(frame[frame.startIndex]) * 256 + Int(frame[frame.startIndex + 1])
                guard frame.count >= 2 + n else { continue }
                let headers = String(decoding: frame.subdata(in: (frame.startIndex + 2)..<(frame.startIndex + 2 + n)), as: UTF8.self).replacingOccurrences(of: " ", with: "")
                if headers.contains("Path:audio") { audio.append(frame.dropFirst(2 + n)) }
            case .string(let m):
                let header = String(m.prefix(200)).replacingOccurrences(of: " ", with: "")
                if header.contains("Path:turn.end") {
                    guard !audio.isEmpty else { throw ReadError.empty }
                    return SpeechAudio(audio: audio, marks: marks(entries, text: text))
                }
                if header.contains("Path:audio.metadata"), let r = m.range(of: "\r\n\r\n"),
                   let obj = try? JSONSerialization.jsonObject(with: Data(m[r.upperBound...].utf8)) as? [String: Any],
                   let meta = obj["Metadata"] as? [[String: Any]] { entries += meta }
            @unknown default: break
            }
        }
    }

    /// Word marks: when each word of `text` (counted as runs of non-space) starts, in ms of the audio.
    static func marks(_ entries: [[String: Any]], text: String) -> [SpeechMark] {
        let ns = text as NSString
        let words = ReadAloud.wordRanges(text)
        var cursor = 0, out: [SpeechMark] = []
        for e in entries where e["Type"] as? String == "WordBoundary" {
            guard let data = e["Data"] as? [String: Any], let tok = data["text"] as? [String: Any],
                  let spoken = tok["Text"] as? String, !spoken.isEmpty, let ticks = (data["Offset"] as? NSNumber)?.doubleValue else { continue }
            let r = ns.range(of: spoken, range: NSRange(location: cursor, length: ns.length - cursor))
            guard r.location != NSNotFound else { continue }
            cursor = NSMaxRange(r)
            guard let w = words.lastIndex(where: { $0.location <= r.location }), out.last?.word != w else { continue }
            out.append(SpeechMark(ms: ticks / 10_000, word: w))
        }
        return out
    }
}

// MARK: - The player

@MainActor
final class ReadAloud: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = ReadAloud()

    /// What is being read: an answer (its result row's id) or one reply.
    @Published private(set) var key: String?
    @Published private(set) var sessionId: UUID?
    /// Where each reply's words start in what is read, so each reply highlights its own words.
    private(set) var offsets: [String: Int] = [:]
    @Published private(set) var word: Int?
    @Published private(set) var playing = false
    @Published private(set) var loading = false
    @Published private(set) var voiceLabel = ""
    @Published var error: String?
    @Published var speed: Double = UserDefaults.standard.object(forKey: "readSpeed") as? Double ?? 1 {
        didSet {
            UserDefaults.standard.set(speed, forKey: "readSpeed")
            pitch.rate = Float(speed)          // in place: no restart, no gap
            if usingMac { restartMac() }
        }
    }
    @Published var floating = UserDefaults.standard.bool(forKey: "readFloating") {
        didSet { UserDefaults.standard.set(floating, forKey: "readFloating"); updatePanel() }
    }
    static let speeds: [Double] = [0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    private(set) var words: [String] = []
    private var text = ""
    /// Reading from a word further on (seek): the index of the first word of `text` in the whole answer, so the
    /// mark and "Read from here" keep counting over the whole answer.
    private(set) var wordBase = 0
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    private var format: AVAudioFormat?
    private struct Segment { var start: AVAudioFramePosition; var frames: AVAudioFramePosition; var rate: Double; var offset: Int; var marks: [SpeechMark] }
    private var segments: [Segment] = []
    private var scheduled: AVAudioFramePosition = 0
    private var pendingChunks = 0
    private var allQueued = false
    private var generation = 0
    private var task: Task<Void, Never>?
    private var timer: Timer?
    private var panel: NSPanel?
    // The Mac's own voice, when Microsoft's aren't reachable.
    private var synth: AVSpeechSynthesizer?
    private var usingMac = false
    private var macBase = 0                 // character offset the current utterance starts at
    private var ranges: [NSRange] = []

    private override init() {
        super.init()
        engine.attach(node)
        engine.attach(pitch)
        pitch.rate = Float(speed)
    }

    // MARK: words

    nonisolated static func wordRanges(_ text: String) -> [NSRange] {
        let ns = text as NSString
        return (try? NSRegularExpression(pattern: #"\S+"#))?.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range) ?? []
    }

    /// What is read of an answer: its text as it is drawn (markdown rendered, no code blocks, file cards or
    /// suggestion buttons), so word n spoken is word n highlighted.
    static func speakable(_ raw: String) -> String {
        let (_, rest) = RunSummary.split(raw)
        var parts: [String] = []
        for p in Artifacts.pieces(NextSteps.split(rest).text) {
            if case .text(_, let t) = p { parts.append(plain(t)) }
        }
        return parts.filter { !$0.trimmed.isEmpty }.joined(separator: "\n\n")
    }

    static func plain(_ markdown: String) -> String {
        MarkdownText.segments(markdown).filter { !$0.code }.map { MarkdownText.drawn($0) }.joined(separator: "\n\n")
    }

    static func wordCount(_ markdown: String) -> Int { wordRanges(plain(markdown)).count }

    // MARK: controls

    /// Reads the replies `items` (an answer's text, in order) as one, or pauses and resumes when they are being read.
    func toggle(key: String, items: [TItem], in session: AgentSession) {
        if self.key == key {
            if playing { pause() } else { resume() }
            return
        }
        var parts: [String] = [], offsets: [String: Int] = [:], at = 0
        for it in items {
            let t = Self.speakable(it.text)
            guard !t.trimmed.isEmpty else { continue }
            offsets[it.id] = at
            parts.append(t)
            at += Self.wordRanges(t).count
        }
        start(parts.joined(separator: "\n\n"), key: key, offsets: offsets, sessionId: session.id)
    }

    func isReading(_ key: String) -> Bool { self.key == key }

    /// Goes on from word `n` of what is being read (a double click on a word, or Read from here).
    func seek(to n: Int) {
        guard let key, let sid = sessionId else { return }
        let local = n - wordBase
        guard local >= 0 || n >= 0 else { return }
        // The whole answer again when going back before where this run started.
        let full = (fullText.isEmpty ? text : fullText), fullOffsets = offsets
        let all = Self.wordRanges(full)
        guard all.indices.contains(n) else { return }
        let suffix = (full as NSString).substring(from: all[n].location)
        start(suffix, key: key, offsets: fullOffsets, sessionId: sid)
        fullText = full
        wordBase = n
        word = n
    }
    private var fullText = ""

    func start(_ text: String, key: String, offsets: [String: Int], sessionId: UUID) {
        stop()
        wordBase = 0
        fullText = ""
        guard !text.trimmed.isEmpty else { return }
        generation += 1
        let g = generation
        self.text = text
        self.key = key
        self.offsets = offsets
        self.sessionId = sessionId
        ranges = Self.wordRanges(text)
        words = ranges.map { (text as NSString).substring(with: $0) }
        word = nil
        error = nil
        playing = true
        loading = true
        updatePanel()
        let voice = MicrosoftVoice.voice(for: text)
        task = Task { [weak self] in
            // A frozen sound service would take the window with it (SoundService.swift).
            guard await SoundService.answers() else {
                guard let self, g == self.generation else { return }
                self.stop()
                DoneToasts.shared.say("Can't read aloud right now", "The Mac's sound service doesn't answer. Try again in a few minutes", symbol: "speaker.slash")
                return
            }
            var offset = 0
            let chunks = MicrosoftVoice.chunks(text)
            for (i, c) in chunks.enumerated() {
                do {
                    let audio = try await MicrosoftVoice.synthesize(c, voice: voice)
                    guard let self, g == self.generation else { return }
                    try self.schedule(audio, offset: offset)
                    if i == 0 {
                        self.voiceLabel = MicrosoftVoice.voiceName(voice)
                        self.loading = false
                        try self.begin()
                    }
                } catch {
                    guard let self, g == self.generation else { return }
                    if i == 0 { self.startMac(); return }
                    self.error = error.localizedDescription
                    break
                }
                offset += c.split(whereSeparator: { $0.isWhitespace }).count
            }
            guard let self, g == self.generation else { return }
            self.allQueued = true
            if self.pendingChunks == 0 { self.finish() }
        }
    }

    private func schedule(_ a: SpeechAudio, offset: Int) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cc-read-\(UUID().uuidString).mp3")
        try a.audio.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forReading: url)
        let fmt = file.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(file.length)) else { throw MicrosoftVoice.ReadError.empty }
        try file.read(into: buffer)
        if format == nil || format != fmt {
            if engine.isRunning { engine.stop() }
            engine.disconnectNodeOutput(node)
            engine.disconnectNodeOutput(pitch)
            engine.connect(node, to: pitch, format: fmt)
            engine.connect(pitch, to: engine.mainMixerNode, format: fmt)
            format = fmt
        }
        segments.append(Segment(start: scheduled, frames: AVAudioFramePosition(buffer.frameLength), rate: fmt.sampleRate, offset: offset, marks: a.marks))
        scheduled += AVAudioFramePosition(buffer.frameLength)
        pendingChunks += 1
        let g = generation
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, g == self.generation else { return }
                    self.pendingChunks -= 1
                    if self.allQueued && self.pendingChunks == 0 { self.finish() }
                }
            }
        }
    }

    private func begin() throws {
        if !engine.isRunning { try engine.start() }
        if playing { node.play() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickWord() }
        }
    }

    private func tickWord() {
        guard !usingMac, let t = node.lastRenderTime, let p = node.playerTime(forNodeTime: t) else { return }
        let frame = p.sampleTime
        guard let seg = segments.last(where: { $0.start <= frame }) else { return }
        let ms = Double(frame - seg.start) / seg.rate * 1000
        guard let m = seg.marks.last(where: { $0.ms <= ms + 40 }) else { return }
        let w = wordBase + seg.offset + m.word
        if w != word { word = w }
    }

    func pause() {
        playing = false
        if usingMac { synth?.pauseSpeaking(at: .immediate) } else { node.pause() }
    }

    func resume() {
        playing = true
        if usingMac { synth?.continueSpeaking() } else { node.play() }
    }

    func stop() {
        generation += 1
        task?.cancel()
        task = nil
        timer?.invalidate()
        timer = nil
        node.stop()
        node.reset()
        if engine.isRunning { engine.stop() }
        synth?.stopSpeaking(at: .immediate)
        synth = nil
        usingMac = false
        segments = []
        scheduled = 0
        pendingChunks = 0
        allQueued = false
        key = nil
        offsets = [:]
        sessionId = nil
        word = nil
        playing = false
        loading = false
        updatePanel()
    }

    private func finish() { stop() }

    /// For screenshots: the player and the mark as they look while word `word` is read.
    func preview(_ text: String, key: String, offsets: [String: Int], word: Int, sessionId: UUID) {
        stop()
        self.text = text
        self.key = key
        self.offsets = offsets
        self.sessionId = sessionId
        ranges = Self.wordRanges(text)
        words = ranges.map { (text as NSString).substring(with: $0) }
        voiceLabel = "Ava"
        playing = true
        self.word = word
    }

    /// For tests: play silently.
    func setVolume(_ v: Float) { engine.mainMixerNode.outputVolume = v }

    func faster() { if let i = Self.speeds.firstIndex(where: { $0 > speed + 0.01 }) { speed = Self.speeds[i] } }
    func slower() { if let i = Self.speeds.lastIndex(where: { $0 < speed - 0.01 }) { speed = Self.speeds[i] } }

    // MARK: the Mac's own voice

    private func startMac() {
        usingMac = true
        loading = false
        voiceLabel = "Mac voice"
        error = MicrosoftVoice.hasAzureKey ? nil : "Microsoft's voices aren't reachable, so the Mac's own voice reads. Add an Azure Speech key in Settings › Read Aloud for them."
        macBase = 0
        speakMac(from: 0)
    }

    private func speakMac(from char: Int) {
        let s = AVSpeechSynthesizer()
        s.delegate = self
        synth = s
        macBase = char
        let ns = text as NSString
        let u = AVSpeechUtterance(string: ns.substring(from: min(char, ns.length)))
        u.voice = AVSpeechSynthesisVoice(language: text.range(of: "[\\u0370-\\u03ff]", options: .regularExpression) != nil ? "el-GR" : "en-US")
        u.rate = min(AVSpeechUtteranceMaximumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * Float(pow(speed, 0.62)))
        s.speak(u)
        if !playing { s.pauseSpeaking(at: .immediate) }
    }

    /// The Mac's voice can't change speed mid-sentence: it goes on from the word it is on, at the new speed.
    private func restartMac() {
        guard usingMac, let s = synth else { return }
        let from = word.flatMap { ranges.indices.contains($0 - wordBase) ? ranges[$0 - wordBase].location : nil } ?? macBase
        s.delegate = nil
        s.stopSpeaking(at: .immediate)
        speakMac(from: from)
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, willSpeakRangeOfSpeechString r: NSRange, utterance: AVSpeechUtterance) {
        MainActor.assumeIsolated {
            guard s === synth else { return }
            let at = macBase + r.location
            if let w = ranges.lastIndex(where: { $0.location <= at }).map({ wordBase + $0 }), w != word { word = w }
        }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        MainActor.assumeIsolated { if s === synth { finish() } }
    }

    // MARK: floating player

    private func updatePanel() {
        guard floating, key != nil else {
            panel?.orderOut(nil)
            return
        }
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 92),
                            styleMask: [.nonactivatingPanel, .titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            p.titleVisibility = .hidden
            p.titlebarAppearsTransparent = true
            p.isMovableByWindowBackground = true
            p.level = .floating
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.standardWindowButton(.miniaturizeButton)?.isHidden = true
            p.standardWindowButton(.zoomButton)?.isHidden = true
            p.contentView = NSHostingView(rootView: ReadAloudBar(floating: true).padding(.top, 14))
            if let screen = NSScreen.main?.visibleFrame {
                p.setFrameOrigin(NSPoint(x: screen.maxX - 440, y: screen.minY + 24))
            }
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: p, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.stop() }
            }
            panel = p
        }
        panel?.orderFrontRegardless()
    }
}

// MARK: - Controls

/// The player: play or pause, stop, the words being read, the speed (changes at once), float on top.
struct ReadAloudBar: View {
    var floating = false
    @ObservedObject var reader = ReadAloud.shared

    var body: some View {
        if reader.key != nil {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    BarButton(symbol: reader.playing ? "pause.fill" : "play.fill", help: reader.playing ? "Pause" : "Play") {
                        reader.playing ? reader.pause() : reader.resume()
                    }
                    BarButton(symbol: "stop.fill", help: "Stop reading") { reader.stop() }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(reader.loading ? "Getting the voice…" : "Reading aloud" + (reader.voiceLabel.isEmpty ? "" : " · " + reader.voiceLabel))
                            .font(.caption.weight(.medium))
                        Text(nearby).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 0) {
                        BarButton(symbol: "minus", help: "Slower") { reader.slower() }
                        Text(speedText).font(.caption.monospacedDigit().weight(.semibold)).frame(minWidth: 38)
                        BarButton(symbol: "plus", help: "Faster") { reader.faster() }
                    }
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                    .help("Speed changes at once, without a pause")
                    BarButton(symbol: reader.floating ? "pip.exit" : "pip.enter", help: reader.floating ? "Back in the window" : "Float on top of every app",
                              on: reader.floating) { reader.floating.toggle() }
                }
                if let e = reader.error {
                    Text(e).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(floating ? AnyShapeStyle(.regularMaterial) : AnyShapeStyle(Color.primary.opacity(0.045)),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    var speedText: String {
        let s = reader.speed
        return (s == s.rounded() ? String(Int(s)) : String(format: "%g", s)) + "×"
    }

    /// The word being read and the few after it.
    var nearby: String {
        guard let w = reader.word, reader.words.indices.contains(w) else { return reader.words.prefix(8).joined(separator: " ") }
        return reader.words[w..<min(reader.words.count, w + 9)].joined(separator: " ")
    }
}

struct BarButton: View {
    var symbol: String
    var help: String
    var on = false
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.primary.opacity(on ? 0.14 : hovering ? 0.08 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// Settings › Read Aloud: the Azure Speech key (Keychain) and its region.
struct ReadAloudSettings: View {
    @AppStorage(MicrosoftVoice.regionKey) private var region = "northeurope"
    @State private var key = ""
    @State private var saved = MicrosoftVoice.hasAzureKey

    var body: some View {
        Section("Read Aloud") {
            HStack {
                SecureField(saved ? "Azure Speech key saved" : "Azure Speech key", text: $key)
                Button(saved && key.isEmpty ? "Remove" : "Save") {
                    if key.trimmed.isEmpty { SecretStore.delete(MicrosoftVoice.keyAccount); saved = false }
                    else { saved = SecretStore.set(MicrosoftVoice.keyAccount, key.trimmed); key = "" }
                    MicrosoftVoice.forgetKey()
                }
                .disabled(!saved && key.trimmed.isEmpty)
            }
            TextField("Region", text: $region)
            Text("Microsoft's neural voices, with each word highlighted as it is read. Without a key the Mac's own voice reads.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The player above a chat's composer while one of its answers is read (in the window, not floating).
/// Read aloud in the composer's row: a small pill (play or pause, "Reading", the speed). A click on the speed makes it
/// faster (back to 1× after the fastest); stop shows under the pointer; the voice's other controls are in its menu.
struct ReadAloudPill: View {
    @ObservedObject var session: AgentSession
    @ObservedObject private var reader = ReadAloud.shared
    @State private var hovering = false

    var body: some View {
        if reader.sessionId == session.id && !reader.floating && reader.key != nil {
            HStack(spacing: 4) {
                Button { reader.playing ? reader.pause() : reader.resume() } label: {
                    Image(systemName: reader.playing ? "pause.fill" : "play.fill").font(.system(size: 9, weight: .semibold))
                        .frame(width: 16, height: 16).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(reader.playing ? "Pause" : "Play")
                Text(reader.loading ? "Getting the voice" : "Reading").font(.caption.weight(.medium))
                Button {
                    if ReadAloud.speeds.last.map({ reader.speed >= $0 - 0.01 }) == true { reader.speed = 1 } else { reader.faster() }
                } label: {
                    Text(speedText).font(.caption.monospacedDigit()).foregroundStyle(.secondary).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Faster (after the fastest, back to 1×)")
                if hovering {
                    Button { reader.stop() } label: {
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
                            .frame(width: 14, height: 14).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("Stop reading")
                }
            }
            .padding(.leading, 6).padding(.trailing, 9).frame(height: 24)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
            .onHover { hovering = $0 }
            .help(reader.error ?? (reader.voiceLabel.isEmpty ? "Reading aloud" : "Reading aloud with " + reader.voiceLabel))
            .contextMenu {
                Button("Stop") { reader.stop() }
                Button("Slower") { reader.slower() }
                Button("Faster") { reader.faster() }
                Divider()
                Button("Float on Top of Every App") { reader.floating = true }
            }
        }
    }

    var speedText: String {
        let s = reader.speed
        return (s == s.rounded() ? String(Int(s)) : String(format: "%g", s)) + "×"
    }
}

extension SelfTest {
    /// Microsoft's voice for real (Edge, else Azure Speech with the saved key or AZURE_SPEECH_KEY), then the player:
    /// words advance, and a speed change goes on from the same word at once, at the new pace. Plays silently.
    static func speechTest() async {
        var fails = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if !ok { fails += 1 }
            log("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : ": " + detail)")
        }
        let en = "\(AppInfo.name) reads each answer aloud with a Microsoft voice. The word being read is marked in the answer, and the speed changes at once, without a pause. It keeps going from the same word, at the new pace, until the answer ends or you stop it. A floating player can stay on top of every app while you work somewhere else."
        let t0 = Date()
        do {
            let a = try await MicrosoftVoice.synthesize(en, voice: "en-US-AvaNeural")
            check("an English voice with word marks", a.audio.count > 10_000 && a.marks.count > 40,
                  "\(a.audio.count) bytes, \(a.marks.count) word marks, \(String(format: "%.1fs", Date().timeIntervalSince(t0))), from \(MicrosoftVoice.lastSource)")
            let g = try await MicrosoftVoice.synthesize("Καλημέρα, αυτό είναι ένα σύντομο τεστ φωνής.", voice: "el-GR-AthinaNeural")
            check("a Greek voice with word marks", g.audio.count > 5_000 && g.marks.count >= 6, "\(g.audio.count) bytes, \(g.marks.count) marks")
        } catch {
            check("Microsoft's voice answers", false, error.localizedDescription)
        }
        if let k = MicrosoftVoice.key() {
            for label in ["cold", "warm"] {
                let t = Date()
                let a = try? await MicrosoftVoice.azure("\(AppInfo.name) reads each answer aloud.", voice: "en-US-AvaNeural", key: k)
                log(String(format: "INFO  Azure, one short sentence, %@: %.2fs, %d bytes", label, Date().timeIntervalSince(t), a?.audio.count ?? 0))
            }
        }
        let r = ReadAloud.shared
        r.speed = 1
        try? FileManager.default.removeItem(at: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("CoworkerCode/speech"))
        let tStart = Date()
        r.start(en, key: "test", offsets: ["test": 0], sessionId: UUID())
        r.setVolume(0)
        var waited = 0
        while r.loading && waited < 200 { try? await Task.sleep(nanoseconds: 50_000_000); waited += 1 }
        let firstAudio = Date().timeIntervalSince(tStart)
        check("the voice starts within 2.5 s", firstAudio < 2.5, String(format: "first audio after %.1fs, from %@", firstAudio, MicrosoftVoice.lastSource))
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        let w1 = r.word ?? -1
        r.speed = 2
        try? await Task.sleep(nanoseconds: 150_000_000)
        let wJust = r.word ?? -1
        try? await Task.sleep(nanoseconds: 1_850_000_000)
        let w2 = r.word ?? -1
        check("words advance while it reads", w1 >= 3, "word \(w1) after 2 s at 1x")
        check("a speed change goes on from the same word", wJust >= w1, "word \(w1) before, \(wJust) 0.15 s after")
        check("at 2x it reads about twice as fast", w2 - w1 >= Int(Double(w1) * 1.5), "\(w1) words in 2 s at 1x, \(w2 - w1) in 2 s at 2x")
        check("the voice used", !r.voiceLabel.isEmpty, r.voiceLabel)
        r.stop()
        check("stop clears the reader", r.key == nil && r.word == nil)
        log(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
        exit(fails == 0 ? 0 : 1)
    }
}
