import SwiftUI
import AppKit
import AVFoundation
import PDFKit

// A file in a reply, drawn as part of it (Look.files == .page, docs/quiet/SPEC.md): no frame, no title bar, the width of
// the text, as tall as what is in it. Under it its name, and under the pointer at that line's end two signs, over the whole
// window and beside the chat, and ⋯.
// Web pages are in PageInReply.swift, the small windows files float in in FloatingFile.swift, and the cards from before
// (Look.files == .card) in Artifacts.swift.

/// What a file is drawn as.
enum FileKind: Equatable {
    case web, picture, video, sound, pdf, words, table, code, widget, other

    static let codes: Set<String> = ["txt", "text", "json", "jsonl", "log", "yaml", "yml", "xml", "swift", "py", "js", "mjs", "cjs", "jsx", "ts", "tsx", "css", "scss", "sh", "zsh",
                                     "bash", "rb", "go", "rs", "kt", "kts", "java", "c", "h", "cc", "cpp", "hpp", "m", "mm", "cs", "php", "sql", "toml", "ini", "conf", "cfg",
                                     "env", "diff", "patch", "vue", "svelte", "lua", "r", "dart", "gradle", "plist", "tf", "graphql", "proto", "srt", "vtt", "tex"]

    static func of(_ ref: ArtifactRef) -> FileKind {
        if ref.widget != nil { return .widget }
        switch ref.ext {
        case "html", "htm", "webm": return .web
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tif", "tiff", "ico", "svg", "avif": return .picture
        case let e where ArtifactRef.videos.contains(e): return .video
        case let e where ArtifactRef.sounds.contains(e): return .sound
        case "pdf": return .pdf
        case "md", "markdown": return .words
        case "csv", "tsv": return .table
        case let e where codes.contains(e): return .code
        default: return .other
        }
    }
}

extension ArtifactRef {
    /// Nothing but pictures in it.
    var pictures: Bool { !paths.isEmpty && paths.allSatisfy { FileKind.of(ArtifactRef(path: $0)) == .picture } }

    /// The line under it on the chat's page: its name, or what it is where the name is already in what is shown.
    var caption: String {
        let given = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch widget {
        case .email?:
            let status = (options["status"] ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            return given.isEmpty || given == options["subject"]?.trimmingCharacters(in: .whitespaces) ? (status.isEmpty || status == "draft" ? "Email" : "Email, " + status) : given
        case .choose?: return given.isEmpty || given == question ? "\(paths.count) pictures" : given
        case .linear?: return given.isEmpty ? "\(issueIds.count) issue\(issueIds.count == 1 ? "" : "s")" : given
        default: return name
        }
    }
}

/// How much of something long is shown before Show all.
enum FileFold {
    /// Points of a page; one that is only a little taller is shown whole.
    nonisolated static let at: CGFloat = 1400, spare: CGFloat = 120
    /// A page's own: it is what was asked for, so nearly all are shown whole (12 of 42 were cut at 1,400, some for a few lines).
    nonisolated static let page: CGFloat = 4000
    /// Lines of code, rows of a table, and lines of a text as they are drawn.
    nonisolated static let lines = 24, rows = 24, drawn = 60
    /// The most Show all opens in the chat; longer files open in the side panel.
    nonisolated static let mostLines = 1500, mostRows = 400

    nonisolated static func folds(_ tall: CGFloat, whole: Bool, at: CGFloat = FileFold.at) -> Bool { !whole && tall > at + spare }

    /// A few lines more than the fold are shown rather than hidden behind a button.
    nonisolated static func cut(_ count: Int, at most: Int) -> Int? { count > most + max(2, most / 8) ? most : nil }

    /// The beginning of a text that draws about `drawn` lines at the text's width, up to a paragraph's end; nil when all
    /// of it is no longer than that.
    nonisolated static func words(_ text: String, most drawn: Int = FileFold.drawn, perLine: Int = 95) -> String? {
        var n = 0, end = 0, code = false
        let lines = text.components(separatedBy: "\n")
        for (i, l) in lines.enumerated() {
            if l.hasPrefix("```") { code.toggle() }
            n += l.isEmpty ? 1 : 1 + l.count / perLine
            // Only where a paragraph ends, never inside code or a table.
            if l.isEmpty, !code, n <= drawn { end = i }
            if n > drawn + drawn / 5 { return end > 0 ? lines[..<end].joined(separator: "\n") : String(text.prefix(drawn * perLine)) }
        }
        return nil
    }

    /// What is drawn of a text at most, whole or not.
    nonisolated static func most(_ r: FileText.Read) -> String {
        r.lines > mostLines ? r.text.split(separator: "\n", maxSplits: mostLines, omittingEmptySubsequences: false).prefix(mostLines).joined(separator: "\n") : r.text
    }
    /// What is said under a text that ends before the file does.
    nonisolated static func short(lines: Int, more: Bool) -> String? {
        lines > mostLines ? "\(mostLines.formatted()) of \(more ? "more than " : "")\(lines.formatted()) lines." : more ? "Only its beginning." : nil
    }
}

// MARK: - What can be done with it

/// Everything a file in a reply can do, once: the line under it, its right-click, VoiceOver and its small window use it.
@MainActor
struct FileActions {
    let ref: ArtifactRef
    let place: FilePlace
    let spot: ScreenSpot
    /// It is in a window of its own.
    var floats = false
    /// The text's width where it stands in a reply; 0 elsewhere, where its window says how large it is.
    var width: CGFloat = 0
    let reload: () -> Void

    struct Act { let title: String; let symbol: String; let run: () -> Void }

    /// A program's own file, an archive: nothing to draw, so nowhere to show it.
    var drawn: Bool { FileKind.of(ref) != .other || FileText.known(ref.path) }
    private var files: [URL] { ref.urls.filter { FileManager.default.fileExists(atPath: $0.path) } }

    func float(grabbed: NSPoint? = nil) { FloatingFiles.shared.lift(ref, place, spot: spot, grabbed: grabbed) }
    func panel() { ArtifactWidgets.showInPanel(ref.asShown(place)) }
    func full() { ArtifactWidgets.showFull(ref.asShown(place)) }
    /// The two signs, the same wherever a file has them (Minas, 26 Dec 2026: the words "Float" and "Side panel" said nothing).
    static let fullSign = "arrow.up.left.and.arrow.down.right", besideSign = "arrow.up.right.square"

    /// The one menu: what is rarely used.
    var more: [Act] {
        var out: [Act] = ref.widget == .screens ? PhoneFrames.shared.others(ref, place) : ref.widget == .simulator ? PhonesWidget.acts(ref) : []
        if !floats { out += FileFits.shared.acts(ref, place, width: width, spot: spot) }
        if ref.widget == nil || ref.widget == .desktop { out.append(Act(title: "Reload", symbol: "arrow.clockwise", run: reload)) }
        if !files.isEmpty {
            out.append(Act(title: "Show in Finder", symbol: "folder") { NSWorkspace.shared.activateFileViewerSelecting(files) })
            out.append(Act(title: files.count == 1 ? "Open" : "Open all", symbol: "arrow.up.forward.app") { files.forEach { NSWorkspace.shared.open($0) } })
            out.append(Act(title: files.count == 1 ? "Copy path" : "Copy paths", symbol: "doc.on.doc") { copy(files.map(\.path).joined(separator: "\n")) })
        }
        if ref.widget == .desktop, let u = ref.options["url"].flatMap(URL.init(string:)) {
            out.append(Act(title: "Open in the browser", symbol: "safari") { Browsers.open(u) })
            out.append(Act(title: "Copy address", symbol: "link") { copy(u.absoluteString) })
        }
        if drawn, !floats { out.append(Act(title: "In a small window", symbol: "pip.enter") { float() }) }
        return out
    }

    /// All of it, in the order of the line: for the right-click and VoiceOver.
    var all: [Act] {
        if floats { return [Act(title: "Back into the chat", symbol: "pip.exit") { FloatingFiles.shared.back(place) }] + more }
        return (drawn ? [Act(title: "Full page", symbol: Self.fullSign, run: full), Act(title: "Beside the chat", symbol: Self.besideSign, run: panel)] : []) + more
    }

    var entries: [MenuEntry] { more.map { a in .item(a.title, a.symbol, action: a.run) } }
    var allEntries: [MenuEntry] { all.map { a in .item(a.title, a.symbol, action: a.run) } }

    var menuItems: [NSMenuItem] {
        all.map { a in
            let i = NSMenuItem(title: a.title, action: #selector(MenuAction.run), keyEquivalent: "")
            let target = MenuAction(a.run)
            i.target = target
            i.representedObject = target
            return i
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

// MARK: - The file and the line under it

struct FileOnPage: View {
    let ref: ArtifactRef
    let place: FilePlace
    @ObservedObject private var floats = FloatingFiles.shared
    @ObservedObject private var fits = FileFits.shared
    @Environment(\.readingWidth) private var width
    @State private var hovering = false
    @State private var turn = 0                 // Reload: drawn again from the file
    /// A name that says nothing turned out to be text: its name and buttons come with the text, not when the pointer does.
    @State private var isText = false
    @State private var spot = ScreenSpot()
    /// Pictures of the look (--look-shots): the buttons shown without a pointer.
    static var allShown = false

    var body: some View {
        let kind = FileKind.of(ref), acts = FileActions(ref: ref, place: place, spot: spot, width: width, reload: reload)
        let away = floats.has(place)
        let text = isText || FileText.known(ref.path)
        VStack(alignment: .leading, spacing: 3) {
            Group {
                if away { FloatingPlace(height: floats.height(place)) { floats.back(place) } }
                else if kind != .widget && !FileManager.default.fileExists(atPath: ref.path) { missing }
                else { fitted(kind, acts, text) }
            }
            .background(ScreenSpotMark(spot: spot, place: place))
            .id(turn)
            // Sound and files with nothing to draw are one line, with their name in it.
            // Deploys say everything in their rows, and an email in its letter, which has these buttons at its foot.
            if away || (kind != .sound && kind != .other && ref.widget != .deploy && ref.widget != .email) || text { FileCaption(acts: acts, shown: !away && (hovering || Self.allShown || ref.widget == .simulator)) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        .contextMenu {
            ForEach(Array(acts.all.enumerated()), id: \.offset) { _, a in Button(a.title, action: a.run) }
        }
        .padding(.vertical, 2)
        .task(id: ref.path) { if kind == .other, !text { isText = await FileText.isText(ref.path) } }
        // Shown from a folder the Mac empties: a copy stays with the app.
        .task(id: ref.id) {
            let files = (ref.paths.isEmpty ? [ref.path] : ref.paths).filter { KeptFiles.passing($0) != nil }
            if !files.isEmpty { Task.detached(priority: .utility) { KeptFiles.keep(files) } }
        }
    }

    private var missing: some View {
        Text(KeptFiles.gone(ref.path)).font(.system(size: 12)).foregroundStyle(Theme.text3)
    }

    private func reload() {
        if let p = LivePages.shared.known(place), p.web != nil { p.reload() } else { turn += 1 }
    }

    /// As large as you, the agent or its kind say (FileFit), and scrolling inside when it is to be only so high.
    @ViewBuilder private func fitted(_ kind: FileKind, _ acts: FileActions, _ text: Bool) -> some View {
        let fit = fits.of(ref, place), wide = FileFits.sized(ref) ? fit.points(width) : width
        if let t = fit.tall, t > 0, FileFits.scrolling(ref) {
            ScrollsInside(most: t, framed: kind == .words || kind == .table) { content(kind, acts, text, wide, fit) }
                .frame(maxWidth: wide).environment(\.readingWidth, wide)
        } else {
            content(kind, acts, text, wide, fit).frame(maxWidth: wide, alignment: .leading).environment(\.readingWidth, wide)
        }
    }

    @ViewBuilder private func content(_ kind: FileKind, _ acts: FileActions, _ text: Bool, _ width: CGFloat, _ fit: FileFit) -> some View {
        let show = hovering || Self.allShown
        switch kind {
        case .web: WebInReply(page: LivePages.shared.page(place, ref, ref.pageURL, ref.ext == "webm" ? .fixed : .page), width: width, all: fit.tall != nil)
        case .picture: PictureInReply(ref: ref, width: width, fills: fit.wide != nil, all: fit.tall != nil)
        case .video: VideoInReply(ref: ref, player: FilePlayers.player(place, ref.url), width: width, pointer: show)
        case .sound: SoundInReply(ref: ref, player: FilePlayers.player(place, ref.url)) { FileLineEnd(acts: acts, shown: show) }
        case .pdf: PDFInReply(ref: ref, width: width, pointer: show)
        case .words, .table, .code: TextInReply(ref: ref, kind: kind, width: width, whole: fit.tall != nil)
        case .widget: WidgetInReply(ref: ref, place: place, pointer: show).environment(\.fileActions, acts)
        case .other: OtherInReply(ref: ref, width: width, text: text) { FileLineEnd(acts: acts, shown: show) }
        }
    }
}

/// The name in faint text, and at the line's end what you can do with the file. Dragged out, it takes the file with it.
struct FileCaption: View {
    let acts: FileActions
    let shown: Bool
    @State private var lifting = false

    var body: some View {
        HStack(spacing: 2) {
            Text(acts.ref.caption).font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.middle)
                .help(acts.ref.widget == nil ? Paths.tilde(acts.ref.path) : acts.ref.place)
                .accessibilityActions { ForEach(Array(acts.all.enumerated()), id: \.offset) { _, a in Button(a.title, action: a.run) } }
            Spacer(minLength: 8)
            FileLineEnd(acts: acts, shown: shown)
        }
        .frame(height: 26)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { _ in
                guard !lifting, acts.drawn else { return }
                lifting = true
                acts.float(grabbed: NSEvent.mouseLocation)
            }
            .onEnded { _ in lifting = false })
    }
}

/// Over the whole window, beside the chat, and the one menu.
struct FileLineEnd: View {
    let acts: FileActions
    let shown: Bool
    @Environment(\.readingWidth) private var width

    var body: some View {
        // A narrow chat keeps the line for the name: both are in the menu there. A phone is put beside the chat all the time.
        let signs = width >= 340 || acts.ref.widget == .simulator
        HStack(spacing: 2) {
            if acts.drawn, signs {
                QuietIcon(symbol: FileActions.fullSign, size: 12, help: "Full page (Esc closes it)") { acts.full() }
                QuietIcon(symbol: FileActions.besideSign, size: 13, help: "Open beside the chat") { acts.panel() }
            }
            QuietIcon(symbol: "ellipsis", size: 12, help: "More") { FloatingMenu.shared.showAtPointer(signs ? acts.entries : acts.allEntries) }
        }
        .fixedSize()
        .padding(.trailing, -6)            // the dots end where the text ends
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown)
        .accessibilityHidden(!shown)       // the name has them all as actions, always
    }
}

/// A button that is a word: gray, in ink on a soft fill under the pointer.
struct WordButton: View {
    let title: String
    var help = ""
    var size: CGFloat = 12
    var strong = false
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: size, weight: strong ? .medium : .regular)).lineLimit(1).fixedSize()
                .padding(.horizontal, 7).frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering && enabled ? Theme.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(!enabled ? Theme.text3.opacity(0.5) : hovering || strong ? Theme.text1 : Theme.text2)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// "Show all": the end of something long, in place.
struct ShowAll: View {
    var title = "Show all"
    let action: () -> Void
    var body: some View {
        WordButton(title: title, size: 12, strong: true, action: action).padding(.leading, -7)
    }
}

/// Where a view is on the screen, asked when it is needed.
final class ScreenSpot {
    weak var view: NSView?
    init(_ v: NSView? = nil) { view = v }
    /// The part of it that is in view.
    @MainActor var onScreen: NSRect? {
        guard let v = view, let w = v.window else { return nil }
        var r = v.convert(v.bounds, to: nil)
        if let clip = v.enclosingScrollView?.contentView {
            let seen = r.intersection(clip.convert(clip.bounds, to: nil))
            if !seen.isEmpty { r = seen }
        }
        return w.convertToScreen(r)
    }
}

struct ScreenSpotMark: NSViewRepresentable {
    let spot: ScreenSpot
    var place: FilePlace? = nil
    final class V: NSView {
        var place: FilePlace?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.place = place; spot.view = v; return v }
    func updateNSView(_ v: V, context: Context) { v.place = place; spot.view = v }
}

/// Runs a change below the top of a file (Show all) and leaves that top where it is on the screen. A chat at its end would
/// follow it, and one that is being read holds the nearest text still, which is the text after the file.
@MainActor
enum HoldTop {
    static func run(_ spot: ScreenSpot, _ change: () -> Void) {
        guard let v = spot.view, let sv = v.enclosingScrollView, let doc = sv.documentView else { change(); return }
        let clip = sv.contentView
        if ScrollFollow.current?.transcriptScrollView() === sv { ScrollFollow.current?.userScrolledUp() }
        let was = v.convert(NSPoint.zero, to: doc).y - clip.bounds.minY
        change()
        func put() {
            guard v.window != nil else { return }
            let y = v.convert(NSPoint.zero, to: doc).y - was
            guard abs(y - clip.bounds.minY) > 0.5 else { return }
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: y), size: clip.bounds.size)).origin)
            sv.reflectScrolledClipView(clip)
        }
        // In the same pass, then after the chat has held its own place.
        DispatchQueue.main.async { sv.window?.contentView?.layoutSubtreeIfNeeded(); put(); DispatchQueue.main.async { put() } }
    }
}

extension View {
    /// The end of something cut short, fading out: a mask, so it is right on any ground.
    @ViewBuilder func fadesOut(_ on: Bool, over points: CGFloat = 96) -> some View {
        if on {
            mask(VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: points)
            })
        } else { self }
    }

    /// A control on top of a picture: on the page's own color, with a hairline.
    func overPicture<S: InsettableShape>(_ s: S) -> some View {
        background(Theme.canvas.opacity(0.94), in: s).overlay(s.strokeBorder(Theme.line, lineWidth: 1).allowsHitTesting(false))
    }

    /// A picture's edge: round corners and a hairline, so a white picture ends somewhere.
    func pictureEdge(_ radius: CGFloat = 10) -> some View {
        clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.line, lineWidth: 0.5).allowsHitTesting(false))
    }
}

// MARK: - Web pages

struct WebInReply: View {
    @ObservedObject var page: LivePage
    let width: CGFloat
    /// However long it is: somebody asked for all of it.
    var all = false
    @State private var whole = false
    @State private var spot = ScreenSpot()

    var body: some View {
        if page.kind == .fixed {
            PageBox(page: page, width: width).frame(height: min(560, (width * 9 / 16).rounded())).pictureEdge()
        } else {
            let tall = page.tall(width), short = FileFold.folds(tall, whole: whole || all, at: FileFold.page)
            VStack(alignment: .leading, spacing: 2) {
                PageBox(page: page, width: width)
                    .frame(maxWidth: .infinity).frame(height: short ? FileFold.page : tall)
                    .fadesOut(short, over: 160)
                    .background(ScreenSpotMark(spot: spot))
                    .accessibilityLabel(page.ref.name)
                if short { ShowAll { HoldTop.run(spot) { whole = true } } }
            }
        }
    }
}

// MARK: - Pictures

enum FilePictures {
    /// As high as a window shows at once: a film, and two under one slider, are watched whole.
    nonisolated static let most: CGFloat = 900
    /// A picture may be higher, so that an upright one has the text's whole width too; only a very tall one (a phone's
    /// whole screen) stops here.
    nonisolated static func tallest(_ width: CGFloat) -> CGFloat { max(most, (width * 1.35).rounded()) }
    /// One a little smaller than the text's width is drawn that wide; a small one (an icon) stays as it is.
    nonisolated static let grows: CGFloat = 1.7

    /// The size a picture or a film is drawn at: the text's whole width in its own shape, never in a box of another one
    /// (Minas, 26 Dec 2026: "in line and full"; it stopped at 560 high, so a square one was narrower than the text).
    /// `fills`: this width was asked for, so a small one grows to it too.
    nonisolated static func shown(_ own: CGSize, width: CGFloat, most: CGFloat = FilePictures.most, fills: Bool = false) -> CGSize {
        guard own.width > 0, own.height > 0 else { return CGSize(width: width, height: min(most, (width / 1.6).rounded())) }
        let fits = min(width / own.width, most / own.height), k = !fills && fits > 1 && width / own.width > grows ? 1 : fits
        return CGSize(width: max(1, (own.width * k).rounded()), height: max(1, (own.height * k).rounded()))
    }

    @MainActor private static var unreadable: Set<String> = []

    /// A picture's own size in points, from the head of its file, kept after that: its place is right before it is read.
    @MainActor static func own(_ path: String, width: CGFloat) -> CGSize {
        let stamp = FileStamp.of(URL(fileURLWithPath: path))
        if let s = FileSizes.shared.shape(path, stamp) { return s }
        // One that can't be read was opened again each time the chat was drawn.
        let file = "\(path)|\(stamp?.size ?? 0)|\(stamp?.time ?? 0)"
        if unreadable.contains(file) { return .zero }
        guard let s = read(path) else { if stamp != nil { unreadable.insert(file) }; return .zero }
        FileSizes.shared.note(path, stamp, shape: s)
        return s
    }

    nonisolated static func read(_ path: String) -> CGSize? {
        let url = URL(fileURLWithPath: path)
        if url.pathExtension.lowercased() == "svg" { return svg(url) }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? CGFloat, let h = p[kCGImagePropertyPixelHeight] as? CGFloat, w > 0, h > 0 else { return nil }
        // A screenshot of a Retina screen says so (144 dots an inch): half as many points as it has pixels.
        let dpi = (p[kCGImagePropertyDPIWidth] as? CGFloat) ?? 72, k = dpi > 72 ? 72 / dpi : 1
        let turned = ((p[kCGImagePropertyOrientation] as? Int) ?? 1) >= 5
        return CGSize(width: (turned ? h : w) * k, height: (turned ? w : h) * k)
    }

    /// An SVG's size, from its first lines. One with only a view box, or a very small one, is drawn large enough to see.
    nonisolated static func svg(_ url: URL) -> CGSize? {
        guard let f = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? f.close() }
        return svg(String(decoding: (try? f.read(upToCount: 4096)) ?? Data(), as: UTF8.self))
    }

    nonisolated static func svg(_ head: String) -> CGSize? {
        guard let a = head.range(of: "<svg"), let b = head.range(of: ">", range: a.upperBound..<head.endIndex) else { return nil }
        let tag = String(head[a.lowerBound..<b.lowerBound])
        func value(_ name: String) -> String? {
            guard let r = tag.range(of: "\\b\(name)\\s*=\\s*[\"']([^\"']*)[\"']", options: .regularExpression) else { return nil }
            return tag[r].split(whereSeparator: { $0 == "\"" || $0 == "'" }).last.map(String.init)
        }
        func points(_ s: String?) -> CGFloat? {
            guard let s, !s.contains("%"), let n = Double(s.prefix { $0.isNumber || $0 == "." }), n > 0 else { return nil }
            return CGFloat(n)
        }
        let box = value("viewBox")?.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) } ?? []
        var size: CGSize
        if let w = points(value("width")), let h = points(value("height")) { size = CGSize(width: w, height: h) }
        else if box.count == 4, box[2] > 0, box[3] > 0 { size = CGSize(width: 1600, height: 1600 * box[3] / box[2]) }
        else { return nil }
        let k = max(1, 160 / max(size.width, size.height))
        size.width *= k; size.height *= k
        return size
    }

    /// Read at the size it is drawn, in three steps, so another width of the window doesn't read it again.
    nonisolated static func pixels(_ s: CGSize) -> Int { [480, 960, 1700, 2600].first { CGFloat($0) >= max(s.width, s.height) * 2 } ?? 2600 }
}

struct PictureInReply: View {
    let ref: ArtifactRef
    let width: CGFloat
    /// This width was asked for (FileFit).
    var fills = false
    /// However high it gets.
    var all = false

    var body: some View {
        let s = FilePictures.shown(FilePictures.own(ref.path, width: width), width: width, most: all ? 20_000 : FilePictures.tallest(width), fills: fills)
        FilePicture(path: ref.path, maxPixel: FilePictures.pixels(s)) {
            Text("This picture can't be read.").font(.system(size: 12)).foregroundStyle(Theme.text3)
        }
        .frame(width: s.width, height: s.height)
        .pictureEdge(min(10, min(s.width, s.height) / 5))
        .contentShape(Rectangle())
        .onTapGesture { ArtifactWidgets.showInPanel(ref) }
        .help("Click to see it large, in the side panel")
        .accessibilityElement()
        .accessibilityLabel(ref.name)
        .accessibilityAddTraits([.isImage, .isButton])
    }
}

// MARK: - Video and sound

/// One player for each video and sound in the chat, kept while something shows it: a file that floats goes on playing.
@MainActor
enum FilePlayers {
    private static let all = NSMapTable<NSString, MiniPlayer>.strongToWeakObjects()
    static func player(_ place: FilePlace, _ url: URL) -> MiniPlayer {
        let key = "\(place.chat?.uuidString ?? "")|\(place.item)|\(url.path)" as NSString
        if let p = all.object(forKey: key) { return p }
        let p = MiniPlayer(url: url)
        all.setObject(p, forKey: key)
        return p
    }
}

struct VideoInReply: View {
    let ref: ArtifactRef
    @ObservedObject var player: MiniPlayer
    let width: CGFloat
    let pointer: Bool
    @State private var own: CGSize?

    var body: some View {
        let stamp = FileStamp.of(ref.url)
        let s = FilePictures.shown(own ?? FileSizes.shared.shape(ref.path, stamp) ?? CGSize(width: 1600, height: 900), width: width)
        InlineVideo(url: ref.url, player: player, quiet: true, pointer: pointer)
            .frame(width: s.width, height: s.height)
            .pictureEdge()
            .accessibilityLabel(ref.name)
            .task(id: ref.path) {
                guard FileSizes.shared.shape(ref.path, stamp) == nil else { return }
                let f = await MediaFacts.read(ref.path)
                guard f.width > 0, f.height > 0 else { return }
                let size = CGSize(width: f.width, height: f.height)
                FileSizes.shared.note(ref.path, stamp, shape: size)
                own = size
            }
    }
}

/// Play, the name, a thin line to move along, the time.
struct SoundInReply<End: View>: View {
    let ref: ArtifactRef
    @ObservedObject var player: MiniPlayer
    @ViewBuilder let end: () -> End

    var body: some View {
        HStack(spacing: 10) {
            Button { player.toggle() } label: {
                Image(systemName: player.playing ? "pause.fill" : "play.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.text1)
                    .frame(width: 26, height: 26).background(Circle().fill(Theme.soft)).contentShape(Circle())
            }
            .buttonStyle(.plain).help(player.playing ? "Pause" : "Play")
            Text(ref.name).font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                .help(Paths.tilde(ref.path))
            SoundLine(player: player).frame(maxWidth: 260)
            Text(WidgetFormat.length(player.playing || player.progress > 0 ? player.progress * player.duration : player.duration))
                .font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.text3).fixedSize()
            Spacer(minLength: 0)
            end()
        }
        .frame(height: 30)
        .onDisappear { if !FloatingFiles.shared.plays(player) { player.pause() } }
    }
}

/// How far it is; a click or a drag moves it.
struct SoundLine: View {
    @ObservedObject var player: MiniPlayer
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.text1.opacity(0.12))
                Capsule().fill(Theme.text1.opacity(0.7)).frame(width: max(2, g.size.width * player.progress)).opacity(player.progress > 0 ? 1 : 0)
            }
            .frame(height: 3).frame(maxHeight: .infinity).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in player.seek(min(1, max(0, v.location.x / max(1, g.size.width)))) })
        }
        .frame(height: 22)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(Int(player.progress * 100)) percent")
    }
}

// MARK: - PDF

/// A PDF's pages as pictures, drawn away from the main thread. The whole document, with its text to mark, is a click away.
enum PDFSheets {
    struct Sheet: @unchecked Sendable { let image: CGImage?; let count: Int; let size: CGSize }
    nonisolated(unsafe) private static let kept: NSCache<NSString, CGImage> = { let c = NSCache<NSString, CGImage>(); c.totalCostLimit = 48 * 1024 * 1024; return c }()
    @MainActor static var counts = RecentCache<String, Int>(200)

    static func key(_ path: String, _ stamp: FileStamp?, _ page: Int, _ pixels: Int) -> String { "\(pixels)|\(page)|\(stamp?.size ?? 0)|\(stamp?.time ?? 0)|\(path)" }
    static func ready(_ key: String) -> CGImage? { kept.object(forKey: key as NSString) }

    static func draw(_ path: String, page: Int, pixels: Int, key: String) async -> Sheet {
        await Task.detached(priority: .userInitiated) { () -> Sheet in
            guard let doc = CGPDFDocument(URL(fileURLWithPath: path) as CFURL), let p = doc.page(at: page + 1) else { return Sheet(image: nil, count: 0, size: .zero) }
            let box = p.getBoxRect(.cropBox), turned = abs(p.rotationAngle) % 180 == 90
            let size = turned ? CGSize(width: box.height, height: box.width) : box.size
            guard size.width > 0, size.height > 0 else { return Sheet(image: nil, count: doc.numberOfPages, size: .zero) }
            let w = pixels, h = max(1, Int((CGFloat(pixels) * size.height / size.width).rounded()))
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                return Sheet(image: nil, count: doc.numberOfPages, size: size)
            }
            c.setFillColor(CGColor(gray: 1, alpha: 1))
            c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            c.interpolationQuality = .high
            c.scaleBy(x: CGFloat(w) / size.width, y: CGFloat(h) / size.height)
            c.concatenate(p.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
            c.drawPDFPage(p)
            let img = c.makeImage()
            if let img { kept.setObject(img, forKey: key as NSString, cost: w * h * 4) }
            return Sheet(image: img, count: doc.numberOfPages, size: size)
        }.value
    }
}

struct PDFInReply: View {
    let ref: ArtifactRef
    let width: CGFloat
    let pointer: Bool
    @State private var page = 0
    @State private var sheet: (key: String, image: CGImage)?
    @State private var count = 0
    @State private var own: CGSize?
    @State private var bad = false

    var body: some View {
        let stamp = FileStamp.of(ref.url)
        let shape = own ?? FileSizes.shared.shape(ref.path, stamp) ?? CGSize(width: 595, height: 842)
        let height = (width * shape.height / max(1, shape.width)).rounded(), pixels = width > 500 ? 1640 : 900
        let key = PDFSheets.key(ref.path, stamp, page, pixels)
        ZStack {
            Color.white
            if bad { Text("This PDF can't be read.").font(.system(size: 12)).foregroundStyle(Color.gray) }
            else if let img = PDFSheets.ready(key) ?? sheet?.image { Image(decorative: img, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit) }
        }
        .frame(width: width, height: bad ? 60 : height)
        .pictureEdge()
        .contentShape(Rectangle())
        .onTapGesture { ArtifactWidgets.showInPanel(ref) }
        .help("Click to read it in the side panel")
        .overlay(alignment: .bottom) { if count > 1 { turner.opacity(pointer ? 1 : 0).allowsHitTesting(pointer).padding(.bottom, 12) } }
        .task(id: key) {
            if PDFSheets.ready(key) != nil, let n = PDFSheets.counts[ref.path] { count = n; return }
            let s = await PDFSheets.draw(ref.path, page: page, pixels: pixels, key: key)
            guard !Task.isCancelled else { return }
            count = s.count
            PDFSheets.counts[ref.path] = s.count
            bad = s.image == nil
            if let i = s.image { sheet = (key, i) }
            // The first page's shape is the place's: turning the pages moves nothing.
            if page == 0, s.size.width > 0 { FileSizes.shared.note(ref.path, stamp, shape: s.size); own = s.size }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ref.name + (count > 1 ? ", page \(page + 1) of \(count)" : ""))
    }

    private var turner: some View { PageTurner(page: $page, count: count) }
}

/// ‹ 1 of 5 ›
struct PageTurner: View {
    @Binding var page: Int
    let count: Int
    var body: some View {
        HStack(spacing: 0) {
            QuietIcon(symbol: "chevron.left", size: 11, help: "Page before") { page = max(0, page - 1) }.disabled(page == 0)
            Text("\(page + 1) of \(count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.text1).padding(.horizontal, 3)
            QuietIcon(symbol: "chevron.right", size: 11, help: "Next page") { page = min(count - 1, page + 1) }.disabled(page >= count - 1)
        }
        .padding(.horizontal, 3).padding(.vertical, 1)
        .overPicture(Capsule())
    }
}

// MARK: - Text, tables and code

/// A text file read away from the main thread, kept as it was read until the file changes.
@MainActor
enum FileText {
    struct Read: Sendable {
        var text = ""
        var lines = 0
        /// More than the first 600 KB: only the side panel has all of it.
        var more = false
        var table: MarkdownTable?
        var readable = true
    }
    private static var kept = RecentCache<String, Read>(40)
    private static var texts = RecentCache<String, Bool>(200)

    static func key(_ path: String) -> String { let s = FileStamp.of(URL(fileURLWithPath: path)); return "\(s?.size ?? 0)|\(s?.time ?? 0)|\(path)" }
    static func ready(_ key: String) -> Read? { kept[key] }
    /// A file with a name that says nothing turned out to be text.
    static func known(_ path: String) -> Bool { texts[path] == true }
    static func isText(_ path: String) async -> Bool {
        if let t = texts[path] { return t }
        let t = await Task.detached { FileLinks.isText(path) }.value
        texts[path] = t
        return t
    }

    static func load(_ path: String, _ key: String) async -> Read {
        if let r = kept[key] { return r }
        let r = await Task.detached(priority: .userInitiated) { read(path) }.value
        kept[key] = r
        return r
    }

    nonisolated static func read(_ path: String) -> Read {
        guard let f = FileHandle(forReadingAtPath: path) else { return Read(readable: false) }
        defer { try? f.close() }
        let most = 600_000, d = (try? f.read(upToCount: most + 1)) ?? Data()
        var t = String(data: d, encoding: .utf8) ?? String(decoding: d.prefix(most), as: UTF8.self)
        t = t.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        while t.hasSuffix("\n") { t.removeLast() }
        let ext = (path as NSString).pathExtension.lowercased()
        // JSON on one line is laid out to be read.
        if ext == "json", d.count <= most, t.count > 160, !t.contains("\n"),
           let o = try? JSONSerialization.jsonObject(with: d), let nice = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .withoutEscapingSlashes]) {
            t = String(decoding: nice, as: UTF8.self)
        }
        // The front matter of a note is for programs.
        if ext == "md" || ext == "markdown", t.hasPrefix("---\n"), let end = t.dropFirst(4).range(of: "\n---") {
            t = String(t[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var out = Read(text: t, lines: t.isEmpty ? 0 : t.utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 }, more: d.count > most)
        if ext == "csv" || ext == "tsv" { out.table = FileTable.parse(t, tab: ext == "tsv") }
        return out
    }
}

/// Rows and columns from a .csv or .tsv.
enum FileTable {
    static func parse(_ text: String, tab: Bool) -> MarkdownTable? {
        // The first line says what stands between two cells: spreadsheets here write semicolons too.
        let head = text.prefix { $0 != "\n" }
        let sep: Character = tab ? "\t" : head.filter { $0 == ";" }.count > head.filter { $0 == "," }.count ? ";" : head.contains(",") ? "," : head.contains("\t") ? "\t" : ","
        var rows: [[String]] = [], row: [String] = [], cell = "", quoted = false
        var i = text.startIndex
        func endCell() { row.append(cell.trimmingCharacters(in: .whitespaces)); cell = "" }
        func endRow() { endCell(); if row.contains(where: { !$0.isEmpty }) { rows.append(row) }; row = [] }
        while i < text.endIndex {
            let c = text[i]
            let next = text.index(after: i)
            if quoted {
                if c == "\"" {
                    if next < text.endIndex, text[next] == "\"" { cell.append("\""); i = text.index(after: next); continue }
                    quoted = false
                } else { cell.append(c) }
            } else if c == "\"", cell.allSatisfy({ $0 == " " }) { quoted = true; cell = "" }
            else if c == sep { endCell() }
            else if c == "\n" { endRow() }
            else { cell.append(c) }
            i = next
        }
        if !cell.isEmpty || !row.isEmpty { endRow() }
        guard let head = rows.first, !head.isEmpty else { return nil }
        let n = min(40, rows.reduce(0) { max($0, $1.count) })
        func fit(_ r: [String]) -> [String] { (Array(r.prefix(n)) + Array(repeating: "", count: max(0, n - r.count))).map(plain) }
        return MarkdownTable(header: fit(head), rows: rows.dropFirst().map(fit), align: Array(repeating: .leading, count: n))
    }

    /// What is in a cell is shown as it is written there: the table reads markdown.
    static func plain(_ s: String) -> String {
        guard s.contains(where: { "\\`*_[]<>~=".contains($0) }) else { return s.replacingOccurrences(of: "\n", with: " ") }
        var out = ""
        for c in s {
            if "\\`*_[]<>~".contains(c) { out.append("\\") }
            out.append(c == "\n" ? " " : c)
        }
        return out.replacingOccurrences(of: "==", with: "= =")
    }
}

/// A note, a table or code from a file: as the reply draws its own, the beginning of a long one, and Show all.
struct TextInReply: View {
    let ref: ArtifactRef
    let kind: FileKind
    let width: CGFloat
    /// In a window of its own: all of it, up to what opens in the chat.
    var whole = false
    @State private var read: (key: String, text: FileText.Read)?
    @State private var opened = false
    @State private var spot = ScreenSpot()

    var body: some View {
        let key = FileText.key(ref.path), stamp = FileStamp.of(ref.url)
        Group {
            if let r = FileText.ready(key) ?? (read?.key == key ? read?.text : nil) {
                drawn(r).background(ScreenSpotMark(spot: spot))
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                        if !whole, !opened { FileSizes.shared.note(ref.path, stamp, width: width, height: h) }
                    }
            } else {
                // As tall as it was the last time, until it is read.
                Color.clear.frame(height: FileSizes.shared.height(ref.path, stamp, width: width) ?? 120)
            }
        }
        .task(id: key) { if FileText.ready(key) == nil { let t = await FileText.load(ref.path, key); read = (key, t) } }
    }

    @ViewBuilder private func drawn(_ r: FileText.Read) -> some View {
        if !r.readable {
            Text("This file can't be read.").font(.system(size: 12)).foregroundStyle(Theme.text3)
        } else if r.text.isEmpty {
            Text("The file is empty.").font(.system(size: 12)).foregroundStyle(Theme.text3)
        } else if kind == .table, let t = r.table, !t.rows.isEmpty {
            table(t, r)
        } else if kind == .words {
            words(r)
        } else {
            code(r)
        }
    }

    private func words(_ r: FileText.Read) -> some View {
        let part = whole || opened ? nil : FileFold.words(r.text)
        return VStack(alignment: .leading, spacing: 4) {
            MarkdownText(text: MarkdownText.unwrapped(part ?? FileFold.most(r)), scrollsInside: whole).fadesOut(part != nil)
            if part != nil { ShowAll(title: "Show all \(r.lines.formatted()) lines") { open(r) } } else { rest(r) }
        }
    }

    private func table(_ t: MarkdownTable, _ r: FileText.Read) -> some View {
        let n = t.rows.count, cut = whole || opened ? nil : FileFold.cut(n, at: FileFold.rows)
        var part = t
        part.rows = Array(t.rows.prefix(cut ?? FileFold.mostRows))
        return VStack(alignment: .leading, spacing: 4) {
            TableCard(table: part)
            if cut != nil { ShowAll(title: "Show all \(n.formatted()) rows") { open(r) } }
            else if n > FileFold.mostRows { ShowAll(title: "\(FileFold.mostRows) of \(n.formatted()) rows. Open the file") { NSWorkspace.shared.open(ref.url) } }
        }
    }

    private func code(_ r: FileText.Read) -> some View {
        let cut = whole || opened ? nil : FileFold.cut(r.lines, at: FileFold.lines)
        let text = cut.map { n in r.text.split(separator: "\n", maxSplits: n, omittingEmptySubsequences: false).prefix(n).joined(separator: "\n") }
            ?? FileFold.most(r)
        return VStack(alignment: .leading, spacing: 4) {
            CodeLines(text: text)
            if cut != nil { ShowAll(title: "Show all \(r.lines.formatted())\(r.more ? " and more" : "") lines") { open(r) } } else { rest(r) }
        }
    }

    /// Not all of it is here: says so, as a long table does.
    @ViewBuilder private func rest(_ r: FileText.Read) -> some View {
        if let t = FileFold.short(lines: r.lines, more: r.more) { ShowAll(title: t + " Open the file") { NSWorkspace.shared.open(ref.url) } }
    }

    /// In place; a very long file in the side panel, which draws only what is in view.
    private func open(_ r: FileText.Read) {
        if r.more || r.lines > FileFold.mostLines, kind != .table { ArtifactWidgets.showInPanel(ref); return }
        HoldTop.run(spot) { opened = true }
    }
}

/// Code as the reply's own blocks have it, but as tall as its lines: only a long line scrolls, sideways.
struct CodeLines: View {
    let text: String
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(text).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Color.primary.opacity(0.9))
                .textSelection(.enabled).fixedSize().padding(.horizontal, 10).padding(.vertical, 9)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.045)))
        .background(CopyMarker(text: text))
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A file with nothing to draw: its icon and name on one line. A name that says nothing can still be text.
struct OtherInReply<End: View>: View {
    let ref: ArtifactRef
    let width: CGFloat
    let text: Bool
    @ViewBuilder let end: () -> End

    var body: some View {
        Group {
            if text { TextInReply(ref: ref, kind: .code, width: width) }
            else {
                HStack(spacing: 8) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: ref.path)).resizable().frame(width: 20, height: 20)
                    Text(ref.name).font(.system(size: 13)).foregroundStyle(Theme.text1).lineLimit(1).truncationMode(.middle).help(Paths.tilde(ref.path))
                    if let s = FileStamp.of(ref.url) { Text(WidgetFormat.bytes(Int64(s.size))).font(.system(size: 12)).foregroundStyle(Theme.text3).fixedSize() }
                    Spacer(minLength: 8)
                    end()
                }
                .frame(height: 30)
            }
        }
    }
}

// MARK: - How tall a reply will be

/// About how much a reply's files add to its height, from what they were the last time: only to know how many rows of a
/// chat to draw (TranscriptWindow), never where to put them.
enum FileGuess {
    static func height(_ text: String) -> CGFloat {
        guard Thread.isMainThread else { return 340 }
        return MainActor.assumeIsolated {
            guard Look.shared.files == .page else { return 340 }
            let width = TranscriptView.Column.last(false)
            return Artifacts.pieces(text).reduce(0) { sum, p in
                if case .file(_, let ref) = p { return sum + of(ref, width) + 40 }
                return sum
            }
        }
    }

    @MainActor static func of(_ ref: ArtifactRef, _ text: CGFloat) -> CGFloat {
        let fit = FileFits.shared.of(ref, nil), tall = whole(ref, FileFits.sized(ref) ? fit.points(text) : text)
        return FileFits.scrolling(ref) ? fit.tall.map { $0 > 0 ? min(tall, $0) : tall } ?? tall : tall
    }

    @MainActor private static func whole(_ ref: ArtifactRef, _ width: CGFloat) -> CGFloat {
        let kind = FileKind.of(ref), sizes = FileSizes.shared
        switch kind {
        case .web, .words, .table, .code:
            return min(kind == .web ? FileFold.page : FileFold.at, sizes.height(ref.path, FileStamp.of(ref.url), width: width) ?? 300)
        case .picture, .video: return FilePictures.shown(sizes.shape(ref.path, FileStamp.of(ref.url)) ?? .zero, width: width, most: kind == .picture ? FilePictures.tallest(width) : FilePictures.most).height
        case .pdf: return width * (sizes.shape(ref.path, FileStamp.of(ref.url)).map { $0.height / max(1, $0.width) } ?? 1.41)
        case .sound, .other: return 30
        case .widget:
            switch ref.widget {
            case .email?: return 260
            case .linear?: return CGFloat(ref.issueIds.count) * 33
            case .deploy?: return CGFloat(DeployRow.rows(ref).count) * 35
            case .carousel?, .compare?: return ref.paths.first.map { FilePictures.shown(sizes.shape($0, FileStamp.of(URL(fileURLWithPath: $0))) ?? .zero, width: width, most: ref.widget == .carousel ? FilePictures.tallest(width) : FilePictures.most).height + 40 } ?? 480
            case .desktop?: return 480
            case .simulator?: return PhoneFit.tall(ref.phones.map { PhoneLives.shared.phone($0).look.shape }, in: width)
            default: return 320
            }
        }
    }
}
