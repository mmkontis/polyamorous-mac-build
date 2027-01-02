import SwiftUI
import AppKit
import AVFoundation
import CoreAudio

// What an agent plays, in sight (Minas, 25 Dec 2026: "I still hear the voices … have a live thumbnail, so if that's a video, I can
// very easily hop in and check it"). While a command of a chat plays a video or a sound, one small card stands at the bottom right
// of the screen the app is on: the picture of this second, the file, the chat, and a sign that stops it. A click opens the chat
// with the file beside it. It goes by itself when the playing ends, and nothing is there while nothing plays.

/// One thing that plays: which process, which chat, what.
struct MediaItem: Equatable, Identifiable {
    enum Kind: Equatable { case video, sound, speech, other }
    var pid: Int32, key: String, chat: UUID
    var kind: Kind
    /// The file or the address, nil for spoken words and for a program that is only heard.
    var path: String?
    var name: String
    var started: Date
    /// Where it was begun, in seconds.
    var offset = 0.0
    var id: String { key }
}

/// From a process's arguments to what it plays. Nothing here asks the system.
enum MediaCommand {
    struct Found: Equatable { var kind: MediaItem.Kind; var path: String?; var name: String; var offset = 0.0 }

    static let players: Set<String> = ["afplay", "ffplay", "mpv", "mplayer", "vlc", "cvlc", "iina", "iina-cli", "play", "omxplayer", "quicktime player", "sox"]
    static let videos = ArtifactRef.videos.union(["webm", "mkv", "avi", "mpg", "mpeg", "ts", "gif"])
    static let sounds = ArtifactRef.sounds.union(["ogg", "opus", "oga", "wma", "m4b", "mid", "midi"])

    static let browsers: Set<String> = ["google chrome", "google chrome for testing", "google chrome canary", "chromium", "chrome", "chrome-headless-shell", "headless_shell", "microsoft edge", "brave browser",
                                        "arc", "firefox", "plugin-container", "safari", "com.apple.webkit.gpu", "com.apple.webkit.webcontent"]
    /// A browser, or a helper process of one (Chrome, Electron). Its page is heard for macOS as soon as it has opened the speaker,
    /// also when it is silent, muted (`--mute-audio`) or without a window, as in the tests agents run: a card for it said "Google
    /// Chrome Helper", with nothing to hear and nothing to open (Minas, 25 Dec 2026).
    static func browser(_ argv: [String], name: String) -> Bool {
        browsers.contains(((argv.first ?? name) as NSString).lastPathComponent.lowercased())
            || argv.contains { $0.hasPrefix("--utility-sub-type=") || ["--type=utility", "--type=renderer", "--type=gpu-process"].contains($0) }
    }

    /// `heard`: macOS says that this process is making sound now. It counts then, whatever program it is, but for a browser.
    static func read(_ argv: [String], name: String, heard: Bool = false) -> Found? {
        let exe = ((argv.first ?? name) as NSString).lastPathComponent.lowercased(), rest = Array(argv.dropFirst())
        let heard = heard && !browser(argv, name: name)
        if exe == "say" {
            if rest.contains(where: { $0 == "-o" || $0.hasPrefix("--output-file") || $0 == "-v" && rest.contains("?") }) { return nil }
            var words: [String] = [], i = 0
            while i < rest.count {
                if ["-v", "-r", "-a", "-f", "-n", "--quality", "--bit-rate", "--channels"].contains(rest[i]) { i += 2; continue }
                if !rest[i].hasPrefix("-") { words.append(rest[i]) }
                i += 1
            }
            let t = words.joined(separator: " ").trimmed
            return Found(kind: .speech, path: nil, name: t.isEmpty ? "Speech" : t)
        }
        // ffmpeg and sox write files most of the time: they count when they play to the speakers or into a window.
        let plays = players.contains(exe) && exe != "sox"
            || (exe == "ffmpeg" && rest.contains { ["audiotoolbox", "sdl", "sdl2", "opengl"].contains($0.lowercased()) })
            || (exe == "sox" && (rest.contains("-d") || rest.contains("--default-device")))
        guard plays || heard else { return nil }
        guard let file = file(rest) else {
            // A player without a file it can be known by (help, a device) is nothing to look at unless it is heard.
            return heard ? Found(kind: .other, path: nil, name: (argv.first.map { ($0 as NSString).lastPathComponent } ?? name)) : nil
        }
        let e = ext(file)
        return Found(kind: videos.contains(e) ? .video : sounds.contains(e) ? .sound : exe == "afplay" || exe == "play" ? .sound : heard ? .sound : .video,
                     path: file, name: title(file), offset: offset(rest))
    }

    /// The first argument that is a media file, else a web address.
    static func file(_ args: [String]) -> String? {
        let all = args.map { $0.hasPrefix("file://") ? (URL(string: $0)?.path ?? $0) : $0 }
        return all.first { !$0.hasPrefix("-") && !$0.contains("\n") && (videos.contains(ext($0)) || sounds.contains(ext($0))) } ?? all.first { $0.hasPrefix("http://") || $0.hasPrefix("https://") }
    }

    static func ext(_ path: String) -> String {
        let p = path.hasPrefix("http") ? (URL(string: path)?.path ?? path) : path
        return (p as NSString).pathExtension.lowercased()
    }
    static func title(_ path: String) -> String {
        guard path.hasPrefix("http"), let u = URL(string: path) else { return (path as NSString).lastPathComponent }
        return u.lastPathComponent.count > 1 ? u.lastPathComponent : u.host ?? path
    }

    /// Where it was told to begin: `-ss 12`, `-ss 00:01:02.5`, `--start=12`.
    static func offset(_ args: [String]) -> Double {
        for (i, a) in args.enumerated() {
            if a == "-ss", i + 1 < args.count { return seconds(args[i + 1]) }
            if a.hasPrefix("--start=") { return seconds(String(a.dropFirst(8))) }
        }
        return 0
    }
    static func seconds(_ t: String) -> Double { t.split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) } }

    /// The second it is at: from its start, and round again when it plays over and over.
    static func at(_ now: Date, started: Date, offset: Double, length: Double) -> Double {
        let t = max(0, now.timeIntervalSince(started)) + offset
        guard length > 0.1 else { return t }
        return t < length ? t : t.truncatingRemainder(dividingBy: length)
    }
}

/// What the system knows: a process's folder, and which processes are heard now.
enum MediaSystem {
    static func folder(_ pid: Int32) -> String? {
        var b = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &b, size) == size else { return nil }
        return withUnsafeBytes(of: b.pvi_cdir.vip_path) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// The processes that send sound to a speaker at this moment. It needs no permission: nothing is listened to.
    static func heard() -> Set<Int32> {
        guard #available(macOS 14.2, *) else { return [] }
        func at(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        }
        var list = at(kAudioHardwarePropertyProcessObjectList), size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &list, 0, nil, &size, &ids) == noErr else { return [] }
        func number(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> UInt32 {
            var a = at(s), v: UInt32 = 0, n = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(id, &a, 0, nil, &n, &v) == noErr ? v : 0
        }
        return Set(ids.filter { number($0, kAudioProcessPropertyIsRunningOutput) != 0 }.map { Int32(bitPattern: number($0, kAudioProcessPropertyPID)) }.filter { $0 > 0 })
    }

    /// Everything under these agents that plays now, the newest first.
    static func look(_ roots: [(chat: UUID, pid: Int32)]) -> [MediaItem] {
        let table = ProcStats.Table.read(), heard = heard()
        var out: [MediaItem] = [], seen: Set<Int32> = []
        for r in roots {
            for p in table.tree(r.pid) where p != r.pid && seen.insert(p).inserted {
                guard let i = table.infos[p], !i.stopped, var f = MediaCommand.read(ProcStats.args(p), name: i.name, heard: heard.contains(p)) else { continue }
                if let path = f.path, !path.hasPrefix("/"), !path.hasPrefix("http") {
                    f.path = ((folder(p) ?? "/") as NSString).appendingPathComponent((path as NSString).expandingTildeInPath)
                    if path.hasPrefix("~") { f.path = (path as NSString).expandingTildeInPath }
                }
                out.append(MediaItem(pid: p, key: i.key, chat: r.chat, kind: f.kind, path: f.path, name: f.name, started: Date(timeIntervalSince1970: Double(i.started)), offset: f.offset))
            }
        }
        return out.sorted { $0.started > $1.started }
    }
}

@MainActor
final class MediaPeek: ObservableObject {
    static let shared = MediaPeek()
    @Published private(set) var item: MediaItem?
    @Published private(set) var more = 0
    @Published private(set) var picture: NSImage?
    @Published private(set) var shape: CGFloat = 9 / 16
    private(set) var window: NSPanel?
    private var hidden: Set<String> = []
    private var timer: Timer?, looking = false, drawing = false, demo = false
    private var film: (key: String, make: AVAssetImageGenerator, length: Double)?
    private let queue = DispatchQueue(label: "coworker.media-peek", qos: .utility)

    /// Every 2 s, and only while an agent works, has something running in the background, or something plays.
    func begin() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 2, repeats: true) { _ in MainActor.assumeIsolated { MediaPeek.shared.look() } }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func look() {
        guard !looking, !demo else { return }
        let monitor = ActivityMonitor.shared
        let roots = AppModel.shared.sessions.sessions.compactMap { s -> (chat: UUID, pid: Int32)? in
            guard s.state.busy || s.background > 0 || item?.chat == s.id, let p = monitor.pid(s) else { return nil }
            return (s.id, p)
        }
        guard !roots.isEmpty else { if item != nil { show([]) }; return }
        looking = true
        queue.async {
            let now = MediaSystem.look(roots)
            DispatchQueue.main.async { MainActor.assumeIsolated { MediaPeek.shared.looking = false; MediaPeek.shared.show(now) } }
        }
    }

    func show(_ all: [MediaItem]) {
        let seen = all.filter { !hidden.contains($0.key) }
        hidden.formIntersection(all.map(\.key))
        if more != max(0, seen.count - 1) { more = max(0, seen.count - 1) }
        guard let new = seen.first else { close(); return }
        if item != new {
            if item?.key != new.key { picture = nil; film = nil }
            item = new
            place()
        }
        draw()
    }

    /// The picture of this second, again a second later.
    private func draw() {
        guard let i = item, i.kind == .video, let path = i.path, !drawing else { return }
        drawing = true
        let had = film?.key == i.key ? film : nil
        Task {
            var f = had
            if f == nil {
                let a = AVURLAsset(url: path.hasPrefix("http") ? URL(string: path) ?? URL(fileURLWithPath: path) : URL(fileURLWithPath: path))
                let make = AVAssetImageGenerator(asset: a)
                make.appliesPreferredTrackTransform = true
                make.maximumSize = CGSize(width: 560, height: 560)
                make.requestedTimeToleranceBefore = CMTime(seconds: 0.4, preferredTimescale: 600)
                make.requestedTimeToleranceAfter = CMTime(seconds: 0.4, preferredTimescale: 600)
                f = (i.key, make, ((try? await a.load(.duration))?.seconds).flatMap { $0.isFinite ? $0 : nil } ?? 0)
                film = f
            }
            if let f {
                let at = MediaCommand.at(Date(), started: i.started, offset: i.offset, length: f.length)
                if let (cg, _) = try? await f.make.image(at: CMTime(seconds: at, preferredTimescale: 600)), item?.key == i.key {
                    let first = picture == nil
                    picture = NSImage(cgImage: cg, size: .zero)
                    shape = min(1.25, max(0.4, CGFloat(cg.height) / CGFloat(max(1, cg.width))))
                    if first { place() }
                }
            }
            drawing = false
            try? await Task.sleep(for: .seconds(1))
            if item?.key == i.key { draw() }
        }
    }

    // MARK: its buttons

    func hide() { if let i = item { hidden.insert(i.key) }; close() }
    func silence() {
        guard let i = item else { return }
        // The program alone, not the agent's whole command: what comes after it goes on.
        if !demo { ActivityMonitor.shared.stopProcess(i.pid) }
        hide()
    }
    func open() {
        guard let i = item else { return }
        let m = AppModel.shared
        NSApp.activate(ignoringOtherApps: true)
        m.selection = .session(i.chat)
        if let p = i.path, FileManager.default.fileExists(atPath: p) { ArtifactWidgets.showInPanel(ArtifactRef(path: p, title: nil)) }
        hide()
    }

    // MARK: its window

    private func close() {
        item = nil; picture = nil; film = nil
        window?.orderOut(nil)
    }

    private func place() {
        let p = window ?? make()
        window = p
        guard let host = p.contentView else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        // Where the app is, else where the menu bar is.
        let home = NSApp.windows.filter { $0.canBecomeMain && $0.isVisible && !($0 is NSPanel) }.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        guard let area = (home?.screen ?? NSScreen.main)?.visibleFrame else { return }
        p.setFrame(NSRect(x: area.maxX - size.width - 16, y: area.minY + 16, width: size.width, height: size.height), display: true)
        if !p.isVisible { p.orderFrontRegardless() }
    }

    private func make() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.title = "Playing"
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .ignoresCycle]
        p.isExcludedFromWindowsMenu = true
        p.animationBehavior = .none
        p.contentView = FirstMouseHost(rootView: AnyView(MediaCard()))
        return p
    }

    /// For the pictures: a made-up player, nothing is played.
    func pretend(_ items: [MediaItem]) { demo = !items.isEmpty; show(items) }
}

/// The card.
struct MediaCard: View {
    @ObservedObject private var peek = MediaPeek.shared
    @State private var hovering = false
    static let width: CGFloat = 264

    var body: some View {
        if let i = peek.item {
            VStack(spacing: 0) {
                if i.kind == .video {
                    ZStack {
                        Color.black
                        if let p = peek.picture { Image(nsImage: p).resizable().aspectRatio(contentMode: .fit) }
                        else { Image(systemName: "film").font(.system(size: 22)).foregroundStyle(.white.opacity(0.5)) }
                    }
                    .frame(width: Self.width, height: (Self.width * (peek.picture == nil ? 9 / 16 : peek.shape)).rounded())
                }
                HStack(spacing: 8) {
                    if i.kind != .video { Image(systemName: i.kind == .speech ? "text.bubble" : "waveform").font(.system(size: 14)).foregroundStyle(Theme.text2).frame(width: 20) }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(i.name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.text1).lineLimit(1).truncationMode(.middle)
                        Text(chat(i) + (peek.more > 0 ? " · \(peek.more) more" : "")).font(.system(size: 11)).foregroundStyle(Theme.text2).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    QuietIcon(symbol: "speaker.slash", size: 13, help: "Stop playing") { peek.silence() }
                    QuietIcon(symbol: "xmark", size: 11, help: "Hide this, it plays on") { peek.hide() }
                }
                .padding(.leading, 12).padding(.trailing, 6).frame(height: 46)
            }
            .frame(width: Self.width)
            .background(Theme.solid)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            .contentShape(Rectangle())
            .onTapGesture { peek.open() }
            .help("Open the chat" + (i.path == nil ? "" : " with this file beside it"))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Playing: \(i.name)")
        }
    }

    private func chat(_ i: MediaItem) -> String { AppModel.shared.sessions.session(i.chat)?.title ?? "A chat" }
}

// MARK: - Checks

@MainActor
enum MediaTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        func read(_ a: String..., heard: Bool = false) -> MediaCommand.Found? { MediaCommand.read(a, name: a.first ?? "", heard: heard) }
        let song = read("/usr/bin/afplay", "-v", "0.5", "/tmp/My songs/it's one.wav")
        check("media: a sound player's file is found after its options, with spaces and quotes in its name", song?.path == "/tmp/My songs/it's one.wav" && song?.kind == .sound && song?.name == "it's one.wav", "\(String(describing: song))")
        let film = read("/opt/homebrew/bin/ffplay", "-ss", "00:01:02.5", "-window_title", "Preview", "out/final cut.mp4")
        check("media: a video's too, with where it was told to begin", film?.path == "out/final cut.mp4" && film?.kind == .video && film?.offset == 62.5, "\(String(describing: film))")
        check("media: mpv's way of saying it", read("mpv", "--start=12", "--volume=0", "a.mkv")?.offset == 12 && read("mpv", "a.mkv")?.kind == .video, "")
        check("media: a web address is named by its last part", read("mpv", "https://example.com/v/intro.mp4?x=1")?.name == "intro.mp4" && read("ffplay", "https://example.com/live")?.path == "https://example.com/live", "")
        check("media: spoken words are shown, written to a file they are not", read("say", "-v", "Samantha", "Hello there")?.name == "Hello there" && read("say", "-o", "a.aiff", "Hello") == nil && read("say", "Hi")?.kind == .speech, "")
        check("media: a command that only makes a file is none", read("ffmpeg", "-i", "a.mp4", "b.mp3") == nil && read("sox", "a.wav", "b.wav") == nil && read("cat", "a.mp4") == nil && read("ffplay", "-version") == nil, "")
        check("media: ffmpeg that plays to the speakers is one", read("ffmpeg", "-i", "a.mp3", "-f", "audiotoolbox", "-")?.path == "a.mp3", "")
        check("media: any program that is heard counts, with its file or its own name", read("/usr/bin/python3", "play.py", heard: true)?.name == "python3" && read("node", "x.js", "clip.mov", heard: true)?.kind == .video && read("python3", "play.py") == nil, "")
        let helper = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/160.0.8195.44/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
        check("media: a browser's page gets no card, silent, muted or not", read(helper, "--type=utility", "--utility-sub-type=audio.mojom.AudioService", "--mute-audio", heard: true) == nil
              && read(helper, "--type=utility", "--utility-sub-type=audio.mojom.AudioService", heard: true) == nil && read("/x/My App Helper", "--type=utility", "--utility-sub-type=audio.mojom.AudioService", heard: true) == nil
              && read("/x/firefox", "https://example.com/a.mp4", heard: true) == nil && MediaCommand.read([], name: "plugin-container", heard: true) == nil, "")
        check("media: a player still does, heard or not", read("/usr/bin/afplay", "a.wav", heard: true)?.path == "a.wav" && read("mpv", "a.mkv", heard: true)?.kind == .video && read("/x/render", "--type=wav", "a.wav", heard: true)?.path == "a.wav", "")
        let t0 = Date(timeIntervalSince1970: 1000)
        check("media: where it is comes from its start, and round again when it is over", MediaCommand.at(t0 + 5, started: t0, offset: 2, length: 30) == 7 && MediaCommand.at(t0 + 65, started: t0, offset: 0, length: 30) == 5
              && MediaCommand.at(t0 - 3, started: t0, offset: 0, length: 0) == 0, "")

        // The card: there while something plays, gone after, and one put away stays away while it plays on.
        let peek = MediaPeek.shared, one = MediaItem(pid: 1, key: "1:1", chat: UUID(), kind: .sound, path: "/tmp/a.wav", name: "a.wav", started: Date()), two = MediaItem(pid: 2, key: "2:2", chat: UUID(), kind: .speech, path: nil, name: "Hi", started: Date())
        peek.show([two, one])
        check("media: the newest is on the card, with how many more", peek.item == two && peek.more == 1 && peek.window?.isVisible == true && peek.window?.isKeyWindow == false, "")
        peek.hide()
        peek.show([two, one])
        check("media: one put away stays away while it plays on, the other shows", peek.item == one && peek.more == 0, "\(String(describing: peek.item?.name))")
        peek.show([])
        check("media: with nothing playing there is nothing", peek.item == nil && peek.window?.isVisible == false, "")

        // A real process of a made-up chat, looked at as the timer does; it plays nothing (it only has a player's name).
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("media-" + UUID().uuidString), p = Process()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { p.terminate(); try? FileManager.default.removeItem(at: dir) }
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", "(exec -a afplay /bin/sleep 20 'My tune.wav') 2>/dev/null & (exec -a ffplay /usr/bin/tail -f /dev/null 'the film.mp4') 2>/dev/null & wait"]
        p.currentDirectoryURL = dir
        p.standardError = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice
        try? p.run()
        var found: [MediaItem] = [], id = UUID()
        for _ in 0..<30 { found = MediaSystem.look([(chat: id, pid: p.processIdentifier)]); if !found.isEmpty { break }; usleep(50_000) }
        id = found.first?.chat ?? id
        check("media: a player under an agent's command is found, its file in the folder it runs in", found.contains { $0.path?.hasSuffix(dir.lastPathComponent + "/the film.mp4") == true && $0.kind == .video && abs($0.started.timeIntervalSinceNow) < 5 }, "\(found.map { $0.path ?? $0.name })")
    }
}
