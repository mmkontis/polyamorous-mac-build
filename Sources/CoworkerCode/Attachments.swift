import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

// Pictures in the chat. Paste one (⌘V), drop one on the composer or pick one with the +: it is saved under the
// app's data folder (at most 2000 px a side, small enough for the API's 5 MB limit), shows as a thumbnail above the
// text until it is sent, and then on the message in the transcript. Claude gets it as an image block, Codex as a
// local image, Antigravity as an ACP image block. Runs on a VPS cannot see files on this Mac: the message says so.

enum Attachments {
    static let folder: URL = {
        let u = Paths.support.appendingPathComponent("Attachments", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static let exts: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "tif", "bmp"]
    static let maxSide = 2000
    /// Base64 of this many bytes stays under the API's 5 MB per image.
    static let maxBytes = 3_700_000

    static func isImage(_ url: URL) -> Bool { exts.contains(url.pathExtension.lowercased()) }

    /// Whether a paste should become a picture: image files, or image data without text. Text that comes with a
    /// picture of itself (Word, Pages) stays text; a browser's "Copy Image" (image plus its address) is a picture.
    static func hasImage(_ pb: NSPasteboard) -> Bool {
        if !imageFiles(pb).isEmpty { return true }
        let types = pb.types ?? []
        guard types.contains(.png) || types.contains(.tiff) || types.contains(NSPasteboard.PasteboardType("public.jpeg")) else { return false }
        guard let s = pb.string(forType: .string)?.trimmed, !s.isEmpty else { return true }
        // A picture with its own file name or path (screenshot and chat apps): the picture, not the name.
        if !s.contains("\n"), isImage(URL(fileURLWithPath: s)) { return true }
        return !s.contains("\n") && !s.contains(" ") && (s.hasPrefix("http://") || s.hasPrefix("https://") || s.hasPrefix("data:image"))
    }

    /// ⌘V on any keyboard layout. With Greek (or Russian) chosen, the V key reads "ω" without Command, so matching
    /// `charactersIgnoringModifiers == "v"` alone let the paste through to the text box, which then got a path or nothing.
    /// Caps Lock is ignored; ⌘⇧V and ⌘⌥V are other commands.
    static func isPasteKey(_ e: NSEvent) -> Bool {
        guard e.type == .keyDown, e.modifierFlags.intersection([.command, .shift, .option, .control]) == .command else { return false }
        return SideKeys.letter(e) == "v"
    }

    static func imageFiles(_ pb: NSPasteboard) -> [URL] {
        let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter(isImage)
    }

    /// The pictures on a pasteboard, saved; empty when it holds none.
    static func take(_ pb: NSPasteboard) -> [String] {
        let files = imageFiles(pb)
        if !files.isEmpty { return files.compactMap { save(file: $0) } }
        for t in [NSPasteboard.PasteboardType.png, NSPasteboard.PasteboardType("public.jpeg"), .tiff] {
            if let d = pb.data(forType: t), let p = save(d) { return [p] }
        }
        return []
    }

    static func save(file url: URL) -> String? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return save(d)
    }

    /// Decodes any image data, shrinks it to `maxSide`, writes PNG (JPEG when the PNG is too big) and returns the path.
    static func save(_ data: Data) -> String? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0 else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxSide, max(w, h, 1)),
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        var out = rep.representation(using: .png, properties: [:])
        var ext = "png"
        if (out?.count ?? .max) > maxBytes {
            out = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
            ext = "jpg"
        }
        if (out?.count ?? .max) > maxBytes { out = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.6]) }
        guard let out else { return nil }
        let f = folder.appendingPathComponent("\(Self.stamp())-\(UUID().uuidString.prefix(6)).\(ext)")
        do { try out.write(to: f) } catch { return nil }
        return f.path
    }

    /// A copy the app keeps, named after the time and nothing a person would know it by: "20261225-131116-ED67EA.jpg".
    static func stamped(_ path: String) -> Bool {
        (path.hasPrefix(folder.path + "/") || path.hasPrefix(ToolImages.folder.path + "/")) && (path as NSString).lastPathComponent.range(of: #"^\d{8}-\d{6}-[0-9A-F]{6}\."#, options: .regularExpression) != nil
    }

    static func stamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }

    static func media(_ path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        default: return "image/png"
        }
    }

    static func base64(_ path: String) -> (media: String, data: String)? {
        guard let d = FileManager.default.contents(atPath: path) else { return nil }
        return (media(path), d.base64EncodedString())
    }

    /// The pictures sent with a user message.
    static func paths(_ item: TItem) -> [String] {
        (item.meta["images"] ?? "").split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    /// For a run that cannot see this Mac's files.
    static func remoteNote(_ images: [String]) -> String {
        images.isEmpty ? "" : "\n\n(\(images.count == 1 ? "An image was" : "\(images.count) images were") attached on the Mac, but this run is on a VPS and cannot see it.)"
    }

    /// For prompts that go on as text (spin-off, fan-out): the agents read the files by path.
    static func pathNote(_ images: [String]) -> String {
        images.isEmpty ? "" : "\n\nAttached image\(images.count == 1 ? "" : "s") (read with your file tools): " + images.joined(separator: ", ")
    }

    static func pick() -> [String] {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = false
        p.allowedContentTypes = [.image]
        p.prompt = "Attach"
        guard p.runModal() == .OK else { return [] }
        return p.urls.compactMap { save(file: $0) }
    }

    /// A picture at most `maxPixel` on its longer side, decoded once and kept in a cache with a size cap (a full
    /// phone screenshot decodes to about 12 MB; drawing it smaller still decoded all of it, on every redraw).
    nonisolated(unsafe) static let sized: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.totalCostLimit = 96 * 1024 * 1024
        return c
    }()

    /// What a picture is kept under: the file as it is now, so one an agent draws again shows its new self.
    static func key(_ path: String, _ maxPixel: Int) -> String {
        let s = FileStamp.of(URL(fileURLWithPath: path))
        return "\(maxPixel)|\(s.map { "\($0.size)|\($0.time)" } ?? "-")|\(path)"
    }

    static func ready(_ key: String) -> NSImage? { sized.object(forKey: key as NSString) }

    /// Reads and scales a picture away from the main thread: a screenshot takes 10 to 50 ms, and a page with ten of
    /// them held up the window for as long as they took together.
    static func load(_ path: String, maxPixel: Int, key: String) async -> NSImage? {
        if let i = ready(key) { return i }
        nonisolated(unsafe) let got = await Task.detached(priority: .userInitiated) { () -> Decoded in Decoded(decode(path, maxPixel: maxPixel)) }.value.image
        if let (img, cost) = got { sized.setObject(img, forKey: key as NSString, cost: cost) }
        return got?.0
    }

    private struct Decoded: @unchecked Sendable { let image: (NSImage, Int)?; init(_ i: (NSImage, Int)?) { image = i } }

    nonisolated private static func decode(_ path: String, maxPixel: Int) -> (NSImage, Int)? {
        let url = URL(fileURLWithPath: path)
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0 {
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxPixel]
            if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                return (NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)), cg.width * cg.height * 4)
            }
        }
        // SVG and other kinds ImageIO doesn't read: AppKit's own drawing.
        return NSImage(contentsOf: url).map { ($0, 2 * 1024 * 1024) }
    }

    /// Width over height, from the head of the file: the picture's place is right before the picture is there.
    static func shape(_ path: String, key: String) -> CGFloat? {
        if let s = shapes[key] { return s > 0 ? s : nil }
        var out: CGFloat = 0
        if let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = p[kCGImagePropertyPixelWidth] as? CGFloat, let h = p[kCGImagePropertyPixelHeight] as? CGFloat, w > 0, h > 0 {
            // Photos taken upright are stored on their side.
            out = ((p[kCGImagePropertyOrientation] as? Int) ?? 1) >= 5 ? h / w : w / h
        }
        shapes[key] = out
        return out > 0 ? out : nil
    }
    private static var shapes = RecentCache<String, CGFloat>(600)
}

/// A picture from a file, in its place from the start and drawn as soon as it has been read (Attachments.load).
struct FilePicture<Missing: View>: View {
    let path: String
    let maxPixel: Int
    var mode = ContentMode.fit
    @ViewBuilder var missing: () -> Missing
    @State private var read: (key: String, image: NSImage?)?

    var body: some View {
        let key = Attachments.key(path, maxPixel), done = read?.key == key
        if let image = Attachments.ready(key) ?? (done ? read?.image : nil) {
            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: mode)
        } else if done {
            missing()
        } else {
            Color.primary.opacity(0.04).aspectRatio(Attachments.shape(path, key: key) ?? 1.6, contentMode: mode)
                .task(id: key) { read = (key, await Attachments.load(path, maxPixel: maxPixel, key: key)) }
        }
    }
}

/// The pictures waiting in a composer, and ⌘V while it has focus: a paste that holds a picture adds it here instead
/// of reaching the text field.
@MainActor
final class ImageTray: ObservableObject {
    @Published var paths: [String] = []
    var active = false
    /// An empty view behind this composer's box (TrayAnchor): ⌘V counts only when the text box holding the cursor
    /// is inside it. `active` alone went stale: with a side chat open, its tray stayed active after a click in the
    /// main chat's box and took every pasted picture (11 Dec 2026).
    weak var anchor: NSView?
    private var monitor: Any?
    /// Trays with a composer on screen, for Paste from the Edit menu or a right-click (`menuPaste`).
    private static var installed: [() -> ImageTray?] = []
    /// Where pastes are read from; the unit tests use a private pasteboard so the user's clipboard is never touched.
    static var pasteboard: NSPasteboard = .general

    func install() {
        guard monitor == nil else { return }
        _ = Self.pasteHook
        Self.installed.append { [weak self] in self }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            MainActor.assumeIsolated {
                guard let self else { return e }
                return self.intercept(e)
            }
        }
    }

    func uninstall() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        Self.installed.removeAll { $0() == nil || $0() === self }
    }

    /// ⌘V while this composer has focus: a picture on the pasteboard goes into the tray (nil: the key is used up);
    /// anything else goes on to the text box.
    func intercept(_ e: NSEvent) -> NSEvent? {
        guard active, Attachments.isPasteKey(e), FocusOnClick.page(containing: e.window?.firstResponder) == nil,
              holds(e.window?.firstResponder as? NSView) else { return e }
        return takePicture() ? nil : e
    }

    /// The view with the cursor is inside this composer's box (no anchor yet: as before, `active` decides).
    func holds(_ v: NSView?) -> Bool {
        guard let a = anchor, a.window != nil else { return true }
        guard let v, v.window === a.window else { return false }
        // A corner of the text box (or of its scroll view, when its text scrolls): always inside its own composer,
        // while a text view's visible area can stretch past it.
        let target = v.enclosingScrollView ?? v
        let corner = target.convert(NSPoint(x: min(2, target.bounds.width / 2), y: min(2, target.bounds.height / 2)), to: nil)
        return a.convert(a.bounds, to: nil).contains(corner)
    }

    /// Adds the pasteboard's pictures; false when it holds none (or none could be read), so the paste stays text.
    func takePicture() -> Bool {
        let pb = Self.pasteboard
        guard Attachments.hasImage(pb) else { return false }
        let new = Attachments.take(pb)
        guard !new.isEmpty else { return false }
        paths += new
        return true
    }

    /// Paste from the Edit menu or a right-click in a composer's box: the same as ⌘V. True when a picture was taken.
    static func menuPaste(into tv: NSTextView) -> Bool {
        guard tv.isEditable, !tv.isFieldEditor,
              let tray = installed.lazy.compactMap({ $0() }).first(where: { $0.active && $0.holds(tv) }) else { return false }
        return tray.takePicture()
    }

    /// Routes NSTextView's paste: through `menuPaste` first, once per launch.
    private static let pasteHook: Void = {
        let cls: AnyClass = NSTextView.self
        let original = #selector(NSTextView.paste(_:)), hooked = #selector(NSTextView.ccTrayPaste(_:))
        guard let a = class_getInstanceMethod(cls, original), let b = class_getInstanceMethod(cls, hooked) else { return }
        if class_addMethod(cls, original, method_getImplementation(b), method_getTypeEncoding(b)) {
            class_replaceMethod(cls, hooked, method_getImplementation(a), method_getTypeEncoding(a))
        } else {
            method_exchangeImplementations(a, b)
        }
    }()

    func pick() { paths += Attachments.pick() }

    func drop(_ providers: [NSItemProvider]) -> Bool {
        var took = false
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                took = true
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, Attachments.isImage(url), let s = Attachments.save(file: url) else { return }
                    DispatchQueue.main.async { self.paths.append(s) }
                }
            } else if p.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                took = true
                p.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data, let s = Attachments.save(data) else { return }
                    DispatchQueue.main.async { self.paths.append(s) }
                }
            }
        }
        return took
    }

    /// Takes the pictures out for sending.
    func drain() -> [String] {
        guard !paths.isEmpty else { return [] }
        let p = paths
        paths = []
        return p
    }
}

extension NSTextView {
    /// Swapped with paste: by `ImageTray.pasteHook`, so calling it here runs AppKit's own paste.
    @objc func ccTrayPaste(_ sender: Any?) {
        if ImageTray.menuPaste(into: self) { return }
        ccTrayPaste(sender)
    }
}

/// One picture: a rounded thumbnail; a click opens the picture beside the chat. With `remove`, a close button on hover.
struct Thumb: View {
    let path: String
    var size: CGFloat = 56
    var fit = false
    var remove: (() -> Void)?
    @State private var hovering = false

    /// In a line of text (the queue).
    private var small: Bool { size < 40 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: small ? 5 : 8, style: .continuous)
        ZStack(alignment: .topTrailing) {
            Group {
                let gone = { Image(systemName: "photo").foregroundStyle(.tertiary).frame(width: size, height: size) }
                if fit {
                    FilePicture(path: path, maxPixel: 480, missing: gone).frame(maxWidth: size * 1.8, maxHeight: size)
                } else {
                    FilePicture(path: path, maxPixel: 480, mode: .fill, missing: gone).frame(width: size, height: size)
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.12)))
            .contentShape(Rectangle())
            .onTapGesture { ArtifactWidgets.showInPanel(ArtifactRef(path: path)) }   // beside the chat, never over it
            if let remove, hovering {
                Button(action: remove) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: small ? 12 : 15))
                        .symbolRenderingMode(.palette).foregroundStyle(.white, Color.black.opacity(0.65))
                }
                .buttonStyle(.plain).offset(x: 5, y: -5).help("Remove")
            }
        }
        .onHover { hovering = $0 }
        .help((path as NSString).lastPathComponent)
    }
}

/// The pictures waiting to be sent, above the composer's text.
struct TrayStrip: View {
    @ObservedObject var tray: ImageTray
    var size: CGFloat = 56

    var body: some View {
        if !tray.paths.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(tray.paths, id: \.self) { p in
                        Thumb(path: p, size: size) { tray.paths.removeAll { $0 == p } }
                    }
                }
                .padding(.top, 6).padding(.trailing, 6)
            }
        }
    }
}

/// The pictures on a sent message.
struct MessageImages: View {
    let paths: [String]

    var body: some View {
        HStack(spacing: 6) {
            // A click opens the picture in the side panel, beside the chat; right-click for its full page or Finder.
            ForEach(paths, id: \.self) { p in
                Thumb(path: p, size: paths.count == 1 ? 150 : 96, fit: paths.count == 1)
                    .contentShape(Rectangle())
                    .onTapGesture { ArtifactWidgets.showInPanel(ArtifactRef(path: p)) }
                    .help((p as NSString).lastPathComponent + ": click to open")
                    .contextMenu { TableMediaMenu(path: p) }
            }
        }
    }
}

/// Marks where a composer's box is in its window, for its picture tray (ImageTray.holds).
struct TrayAnchor: NSViewRepresentable {
    let tray: ImageTray
    func makeNSView(context: Context) -> NSView { let v = NSView(); tray.anchor = v; return v }
    func updateNSView(_ v: NSView, context: Context) { tray.anchor = v }
}
