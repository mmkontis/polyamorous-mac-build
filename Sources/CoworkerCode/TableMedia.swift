import SwiftUI
import AVKit

/// A local audio, video or image file named in a table cell (its absolute or ~ path, bare or as a markdown link):
/// the cell shows a small player or thumbnail for it, and the rest of the cell's text under it.
struct TableMedia: Hashable {
    enum Kind { case audio, video, image }
    var kind: Kind
    var path: String
    var rest: String

    var url: URL { URL(fileURLWithPath: path) }

    nonisolated static let audio: Set<String> = ["mp3", "wav", "m4a", "aac", "flac", "ogg", "opus", "aiff", "aif", "caf"]
    nonisolated static let video: Set<String> = ["mp4", "mov", "m4v", "webm", "mkv"]
    nonisolated static let image: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp"]

    /// `[label](/abs/x.wav)` or a bare `/abs/x.wav`, `~/x.mp4`, `file:///abs/x.png`, in or out of backticks.
    nonisolated private static let pattern = try? NSRegularExpression(
        pattern: #"\[([^\]]*)\]\(((?:file://)?~?/[^)]+)\)|`?((?:file://)?~?/[^\s`|()<>\[\]]+\.[A-Za-z0-9]{2,5})`?"#)

    nonisolated static func find(_ cell: String) -> TableMedia? {
        guard cell.contains("/"), let re = pattern else { return nil }
        let ns = cell as NSString
        for m in re.matches(in: cell, range: NSRange(location: 0, length: ns.length)) {
            let g = m.range(at: 2).location != NSNotFound ? 2 : 3
            var p = ns.substring(with: m.range(at: g))
            if p.hasPrefix("file://") { p = String(p.dropFirst(7)) }
            p = p.removingPercentEncoding ?? p
            if p.hasPrefix("~/") { p = NSHomeDirectory() + p.dropFirst(1) }
            let ext = (p as NSString).pathExtension.lowercased()
            let kind: Kind? = audio.contains(ext) ? .audio : video.contains(ext) ? .video : image.contains(ext) ? .image : nil
            guard let kind else { continue }
            var rest = ns.replacingCharacters(in: m.range, with: "")
            // A link's label stays as the cell's words when it says more than the file name.
            if g == 2 {
                let label = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
                if !label.isEmpty, label != (p as NSString).lastPathComponent { rest = label + " " + rest }
            }
            rest = rest.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "·-,;:")))
            return TableMedia(kind: kind, path: KeptFiles.at(p), rest: rest)
        }
        return nil
    }

    /// The width the player takes, in characters of the table's text (for the column widths).
    nonisolated var chars: CGFloat {
        switch kind {
        case .audio: return 16
        case .video: return 22
        case .image: return 14
        }
    }
}

extension TableMedia {
    /// The most a picture or a film in a table takes of its width, and how high it stands at most.
    nonisolated static let widest: CGFloat = 520, tallest: CGFloat = 420

    /// The size it is drawn at in a cell with this much room: the cell's whole width in its own shape. A film was in a
    /// black box of 150 by 84 and a picture in one of 120 by 64, whatever their shape and the room beside them (26 Dec 2026).
    @MainActor func size(_ room: CGFloat) -> CGSize {
        let own = kind == .image ? FilePictures.own(path, width: room) : FileSizes.shared.shape(path, FileStamp.of(url)) ?? CGSize(width: 1600, height: 900)
        return FilePictures.shown(own, width: room, most: Self.tallest)
    }

    /// How wide each column with pictures or films in it would like to be, by its number: as wide as the widest of them.
    @MainActor static func wishes(_ t: MarkdownTable) -> [Int: CGFloat] {
        var out: [Int: CGFloat] = [:]
        for r in t.rows {
            for (c, cell) in r.enumerated() {
                guard let m = find(cell), m.kind != .audio, FileManager.default.fileExists(atPath: m.path) else { continue }
                out[c] = max(out[c] ?? 0, m.size(widest).width)
            }
        }
        return out
    }

    /// Reads the shapes of the films in a table that aren't known yet, and says whether there were any: a column was made for a
    /// wide film before an upright one had been looked at, and stayed so until the chat was opened again.
    @MainActor static func learn(_ t: MarkdownTable) async -> Bool {
        // Its cell reads a film as well: whichever is first, the columns are shared again.
        let films = t.rows.joined().compactMap { cell -> (path: String, stamp: FileStamp)? in
            guard let m = find(cell), m.kind == .video, let stamp = FileStamp.of(m.url), FileSizes.shared.shape(m.path, stamp) == nil else { return nil }
            return (m.path, stamp)
        }
        var new = false
        for (path, stamp) in films {
            if FileSizes.shared.shape(path, stamp) == nil {
                let f = await MediaFacts.read(path)
                if f.width > 0, f.height > 0 { FileSizes.shared.note(path, stamp, shape: CGSize(width: f.width, height: f.height)) }
            }
            if FileSizes.shared.shape(path, stamp) != nil { new = true }
        }
        return new
    }
}

/// One player at a time across every table: starting one pauses the one before.
@MainActor
final class MiniPlayer: ObservableObject {
    private static weak var current: MiniPlayer?
    let url: URL
    /// Made when it first plays or its picture is drawn: a chat with ten sounds in it holds none.
    var player: AVPlayer {
        if let made { return made }
        let p = AVPlayer(url: url)
        made = p
        watch(p)
        return p
    }
    private var made: AVPlayer?
    /// It has been played: from here on the player draws its picture, not a still.
    @Published private(set) var started = false
    @Published private(set) var playing = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var duration: Double = 0
    private var token: Any?
    private var endNote: NSObjectProtocol?

    init(url: URL) {
        self.url = url
        // The length shows before anything plays.
        Task { [weak self] in
            if let d = try? await AVURLAsset(url: url).load(.duration).seconds, d.isFinite, d > 0 { self?.duration = d }
        }
    }

    private func watch(_ player: AVPlayer) {
        player.actionAtItemEnd = .pause
        token = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.2, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                let d = self.player.currentItem?.duration.seconds ?? 0
                if d.isFinite, d > 0 { self.duration = d; self.progress = min(1, t.seconds / d) }
            }
        }
        endNote = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.playing = false; self?.player.seek(to: .zero); self?.progress = 0 }
        }
    }

    deinit {
        if let token { made?.removeTimeObserver(token) }
        if let endNote { NotificationCenter.default.removeObserver(endNote) }
    }

    func toggle() {
        if playing { pause(); return }
        if let c = Self.current, c !== self { c.pause() }
        Self.current = self
        started = true
        player.play()
        playing = true
    }

    func pause() {
        made?.pause()
        if playing { playing = false }
    }

    func seek(_ f: Double) {
        guard duration > 0 else { return }
        started = true
        player.seek(to: CMTime(seconds: f * duration, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        progress = f
    }
}

struct TableMediaView: View {
    let media: TableMedia
    /// The room its cell has.
    var room: CGFloat = 150
    var body: some View {
        if !FileManager.default.fileExists(atPath: media.path) {
            Label((media.path as NSString).lastPathComponent, systemImage: "questionmark.square.dashed")
                .font(.caption).foregroundStyle(Theme.text3).help("Not on this Mac: \(Paths.tilde(media.path))")
        } else {
            switch media.kind {
            case .audio: TableAudio(url: media.url)
            case .video: TableVideo(media: media, room: room)
            case .image: TableImage(path: media.path, size: media.size(room))
            }
        }
    }
}

/// Play, a thin bar to scrub, the time: about 130 points.
struct TableAudio: View {
    let url: URL
    @StateObject private var p: MiniPlayer

    init(url: URL) {
        self.url = url
        _p = StateObject(wrappedValue: MiniPlayer(url: url))
    }

    var body: some View {
        HStack(spacing: 7) {
            Button { p.toggle() } label: {
                Image(systemName: p.playing ? "pause.fill" : "play.fill").font(.system(size: 9, weight: .bold))
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(p.playing ? Theme.ink : Theme.ink.opacity(0.1)))
                    .foregroundStyle(p.playing ? Theme.onInk : Theme.text1)
            }
            .buttonStyle(.plain)
            .help(url.lastPathComponent)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule().fill(Theme.ink).frame(width: max(2, g.size.width * p.progress))
                }
                .frame(height: 3)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onEnded { v in p.seek(min(1, max(0, v.location.x / max(1, g.size.width)))) })
            }
            .frame(width: 56, height: 22)
            Text(WidgetFormat.seconds(p.playing || p.progress > 0 ? p.progress * p.duration : p.duration))
                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        }
        .contextMenu { TableMediaMenu(path: url.path) }
    }
}

/// A still from the video with a play mark; a click plays it right there, a double click opens it in the side panel.
struct TableVideo: View {
    let media: TableMedia
    let room: CGFloat
    private var url: URL { media.url }
    @StateObject private var p: MiniPlayer
    @State private var still: NSImage?
    @State private var started = false
    /// Its shape was read just now: drawn again in it.
    @State private var read = false

    init(media: TableMedia, room: CGFloat) {
        self.media = media
        self.room = room
        _p = StateObject(wrappedValue: MiniPlayer(url: media.url))
    }

    var body: some View {
        let s = media.size(room), _ = read
        ZStack {
            if started {
                VideoPlayer(player: p.player)
            } else {
                Color.black
                if let still { Image(nsImage: still).resizable().aspectRatio(contentMode: .fit) }
                Image(systemName: "play.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 30, height: 30).background(Circle().fill(Color.black.opacity(0.45)))
            }
        }
        .frame(width: s.width, height: s.height)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { ArtifactWidgets.showInPanel(ArtifactRef(path: url.path)) }
        .onTapGesture { if !started { started = true; p.toggle() } }
        .help(url.lastPathComponent + ": click to play, double click for the side panel")
        .task {
            let stamp = FileStamp.of(url)
            if FileSizes.shared.shape(url.path, stamp) == nil {
                let f = await MediaFacts.read(url.path)
                if f.width > 0, f.height > 0 { FileSizes.shared.note(url.path, stamp, shape: CGSize(width: f.width, height: f.height)); read = true }
            }
            still = await Self.frame(url, most: 960)
        }
        .onDisappear { p.pause() }
        .contextMenu { TableMediaMenu(path: url.path) }
    }

    static func frame(_ url: URL, most: CGFloat = 400, at seconds: Double = 0.5) async -> NSImage? {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: most, height: most)
        guard let (cg, _) = try? await g.image(at: CMTime(seconds: seconds, preferredTimescale: 600)) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

struct TableImage: View {
    let path: String
    let size: CGSize
    var body: some View {
        FilePicture(path: path, maxPixel: FilePictures.pixels(size)) { Image(systemName: "photo").foregroundStyle(.tertiary) }
        .frame(width: size.width, height: size.height, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { ArtifactWidgets.showInPanel(ArtifactRef(path: path)) }
        .help((path as NSString).lastPathComponent)
        .contextMenu { TableMediaMenu(path: path) }
    }
}

struct TableMediaMenu: View {
    let path: String
    var body: some View {
        Button("Show in Side Panel") { ArtifactWidgets.showInPanel(ArtifactRef(path: path)) }
        Button("Full Page") { ArtifactWidgets.showFull(ArtifactRef(path: path)) }
        Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(path, forType: .string) }
    }
}

/// A video in a card or full page, drawn by us (the system player's hover chrome flashed the picture black):
/// a click plays or pauses, pinch or double-click zooms (drag to move around while zoomed), and a slim bar under the
/// pointer has play, the scrubber, the time and the sound.
struct InlineVideo: View {
    let url: URL
    /// On the chat's page: a still until it plays, and its controls only while the pointer is over the file.
    var quiet = false
    var pointer = false
    @StateObject private var p: MiniPlayer
    @State private var still: NSImage?
    @State private var hovering = false
    @State private var zoom: CGFloat = 1
    @State private var baseZoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var basePan: CGSize = .zero
    @State private var muted = false

    init(url: URL, player: MiniPlayer? = nil, quiet: Bool = false, pointer: Bool = false) {
        self.url = url
        self.quiet = quiet
        self.pointer = pointer
        _p = StateObject(wrappedValue: player ?? MiniPlayer(url: url))
    }

    private static let stills: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 24; return c }()
    private var stillKey: NSString { let s = FileStamp.of(url); return "\(s?.size ?? 0)|\(s?.time ?? 0)|\(url.path)" as NSString }

    @ViewBuilder private var picture: some View {
        if quiet && !p.started {
            ZStack {
                Color.black.opacity(still == nil && Self.stills.object(forKey: stillKey) == nil ? 0.06 : 1)
                if let i = still ?? Self.stills.object(forKey: stillKey) { Image(nsImage: i).resizable().interpolation(.high).aspectRatio(contentMode: .fit) }
            }
            .task {
                guard Self.stills.object(forKey: stillKey) == nil, let i = await TableVideo.frame(url, most: 1600, at: 0.1) else { return }
                Self.stills.setObject(i, forKey: stillKey)
                still = i
            }
        } else { VideoSurface(player: p.player) }
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if !quiet { Color.black }
                picture
                    .scaleEffect(zoom)
                    .offset(pan)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { location in
                        withAnimation(.snappy(duration: 0.2)) {
                            if zoom > 1.05 { zoom = 1; pan = .zero } else {
                                zoom = 2.5
                                pan = CGSize(width: (geo.size.width / 2 - location.x) * 1.5, height: (geo.size.height / 2 - location.y) * 1.5)
                            }
                            baseZoom = zoom; basePan = pan
                        }
                    }
                    .onTapGesture { p.toggle() }
                    .gesture(MagnifyGesture()
                        .onChanged { v in zoom = min(8, max(1, baseZoom * v.magnification)); if zoom <= 1.01 { pan = .zero } }
                        .onEnded { _ in baseZoom = zoom; basePan = pan })
                    .simultaneousGesture(DragGesture(minimumDistance: 4)
                        .onChanged { v in guard zoom > 1.01 else { return }
                            pan = CGSize(width: basePan.width + v.translation.width, height: basePan.height + v.translation.height) }
                        .onEnded { _ in basePan = pan })
                if !p.playing && p.progress == 0 {
                    Image(systemName: "play.fill").font(.system(size: 20, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 52, height: 52).background(Circle().fill(Color.black.opacity(0.45)))
                        .allowsHitTesting(false)
                }
            }
            .clipped()
            .overlay(alignment: .bottom) {
                bar.opacity((quiet ? pointer : hovering || !p.playing) ? 1 : 0).animation(.easeOut(duration: 0.15), value: hovering).animation(.easeOut(duration: 0.15), value: pointer)
            }
        }
        .onHover { hovering = $0 }
        // Out of sight it stops, unless it has only moved into a window of its own.
        .onDisappear { if !quiet || !FloatingFiles.shared.plays(p) { p.pause() } }
        .accessibilityAction { p.toggle() }
    }

    var bar: some View {
        HStack(spacing: 10) {
            Button { p.toggle() } label: { Image(systemName: p.playing ? "pause.fill" : "play.fill").frame(width: 18) }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.25))
                    Capsule().fill(Color.white).frame(width: max(2, g.size.width * p.progress))
                }
                .frame(height: 3).frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in p.seek(min(1, max(0, v.location.x / max(1, g.size.width)))) })
            }
            .frame(height: 18)
            Text("\(WidgetFormat.seconds(p.progress * p.duration)) / \(WidgetFormat.seconds(p.duration))")
                .font(.caption.monospacedDigit())
            Button { muted.toggle(); p.player.isMuted = muted } label: { Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 18) }
            if zoom > 1.01 {
                Button { withAnimation(.snappy(duration: 0.2)) { zoom = 1; pan = .zero; baseZoom = 1; basePan = .zero } } label: {
                    Text("\(Int(zoom * 100))%").font(.caption.monospacedDigit())
                }
                .help("Back to 100%")
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom))
    }
}

/// The video's picture: one AVPlayerLayer, nothing else on it.
struct VideoSurface: NSViewRepresentable {
    let player: AVPlayer
    final class V: NSView {
        let layerPlayer = AVPlayerLayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.addSublayer(layerPlayer)
            layerPlayer.videoGravity = .resizeAspect
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            layerPlayer.frame = bounds
            CATransaction.commit()
        }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.layerPlayer.player = player; return v }
    func updateNSView(_ v: V, context: Context) { if v.layerPlayer.player !== player { v.layerPlayer.player = player } }
}
