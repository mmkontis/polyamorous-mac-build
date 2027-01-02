import SwiftUI
import AppKit

/// How large something stands in a reply, and whether it is as tall as it is or scrolls inside a fixed height. You choose it in
/// its ⋯ menu; else the agent says it in the tag (size="small" height="420"); else the app goes by what it is: an app's icon, 1,024
/// points in its file, filled the whole chat (30 Dec 2026).
struct FileFit: Codable, Equatable {
    /// How wide, in points; 0: as wide as the text. nil: nobody said.
    var wide: Double?
    /// How high, in points, and the rest scrolls inside; 0: as tall as it is, however long. nil: nobody said.
    var tall: Double?

    nonisolated static let icon = 128.0, small = 320.0, medium = 560.0, scrolls = 420.0

    /// What the tag says. Words it doesn't know say nothing.
    nonisolated static func said(_ options: [String: String]) -> FileFit {
        func value(_ name: String) -> String { (options[name] ?? "").trimmingCharacters(in: .whitespaces).lowercased() }
        func points(_ s: String) -> Double? { Double(s.hasSuffix("px") || s.hasSuffix("pt") ? String(s.dropLast(2)) : s) }
        var f = FileFit()
        let size = value("size"), height = value("height")
        switch size {
        case "icon", "tiny", "xs": f.wide = icon
        case "small", "s": f.wide = small
        case "medium", "m", "half": f.wide = medium
        case "full", "large", "l", "wide", "whole", "100%": f.wide = 0
        default: if let n = points(size), n > 0 { f.wide = min(2000, max(24, n)) }
        }
        switch height {
        case "all", "whole", "full", "auto", "unlimited", "none", "100%": f.tall = 0
        case "fixed", "scroll", "scrolls": f.tall = scrolls
        default: if let n = points(height), n > 0 { f.tall = min(2000, max(100, n)) }
        }
        return f
    }

    /// The options of a tag that are about its size.
    nonisolated static func options(_ attrs: [String: String]) -> [String: String] { attrs.filter { $0.key == "size" || $0.key == "height" } }

    /// A picture of one icon or logo, by its name and its shape, and how wide it is right. A sheet of several is something to look at,
    /// and so is a picture that only shows an icon: "Cloud icon and All / Project" is one of a sidebar.
    nonisolated static func mark(_ name: String, _ own: CGSize) -> Double? {
        guard own.width > 0, own.height > 0 else { return nil }
        let words = Set(name.lowercased().split { !$0.isLetter }.map(String.init)), shape = own.width / own.height
        let logo = !words.isDisjoint(with: ["logo", "logomark", "wordmark", "logotype", "λογότυπο"])
        guard logo || !words.isDisjoint(with: ["icon", "appicon", "favicon", "εικονίδιο"]), words.isDisjoint(with: Self.shows) else { return nil }
        // An icon is square; a logo has any shape.
        if logo ? shape > 0.8 && shape < 1.25 : shape > 0.97 && shape < 1.03 { return icon }
        return logo && shape >= 1.25 && shape < 9 ? min(360, (96 * shape).rounded()) : nil
    }
    /// Words of a picture that shows more than the mark itself.
    private nonisolated static let shows: Set<String> = [
        "icons", "logos", "preview", "previews", "sheet", "options", "before", "after", "vs", "compare", "comparison", "grid", "overview", "variants", "versions", "lockups",
        "and", "with", "on", "in", "at", "beside", "next", "between", "screenshot", "sidebar", "mockup",
        "και", "με", "σε", "στο", "στη", "στην", "δίπλα", "πριν", "μετά"]

    /// The width it is drawn at, where the text is this wide.
    func points(_ width: CGFloat) -> CGFloat { wide.map { $0 > 0 ? min(width, $0) : width } ?? width }
}

/// The sizes you chose, kept over a restart.
@MainActor
final class FileFits: ObservableObject {
    static let shared = FileFits()
    @Published private var turn = 0
    private let kept = KeptBits<FileFit>("file-fits.json", most: 400)

    private func key(_ p: FilePlace) -> String { "\(p.chat?.uuidString ?? "")|\(p.item)|\(p.file)" }

    /// Yours, else the tag's, else what the app makes of it.
    func of(_ ref: ArtifactRef, _ place: FilePlace?) -> FileFit {
        let mine = place.flatMap { kept[key($0)] }, said = FileFit.said(ref.options)
        var f = FileFit(wide: mine?.wide ?? said.wide, tall: mine?.tall ?? said.tall)
        if f.wide == nil, FileKind.of(ref) == .picture, let name = Self.name(ref) { f.wide = FileFit.mark(name, FilePictures.own(ref.path, width: 0)) }
        return f
    }

    /// Its words, when they could be those of an icon: only then its file is looked into.
    private static func name(_ ref: ArtifactRef) -> String? {
        let n = (ref.title ?? "") + " " + (ref.url.deletingPathExtension().lastPathComponent)
        return n.range(of: "icon|logo|wordmark|εικονίδιο|λογότυπο", options: [.regularExpression, .caseInsensitive]) == nil ? nil : n
    }

    func set(_ place: FilePlace, _ change: (inout FileFit) -> Void) {
        var f = kept[key(place)] ?? FileFit()
        change(&f)
        kept[key(place)] = f
        turn += 1
    }

    // MARK: what the menu offers

    /// Kinds that can stand smaller, and those that can scroll inside.
    static func sized(_ ref: ArtifactRef) -> Bool {
        switch FileKind.of(ref) {
        case .picture, .video, .web, .pdf: return true
        case .widget: return ref.isPage || [.compare, .carousel, .screens, .shorts, .choose, .simulator].contains(ref.widget)
        default: return false
        }
    }
    static func scrolling(_ ref: ArtifactRef) -> Bool { [.web, .words, .table, .code, .picture].contains(FileKind.of(ref)) }

    /// The next narrower and the next wider step, from how wide it is now.
    nonisolated static func steps(_ now: CGFloat, _ width: CGFloat) -> (smaller: Double?, larger: Double?) {
        let all = [FileFit.icon, FileFit.small, FileFit.medium].filter { $0 < width - 40 }
        return (all.last { $0 < now - 12 }, all.first { $0 > now + 12 } ?? (now < width - 12 ? 0 : nil))
    }

    func acts(_ ref: ArtifactRef, _ place: FilePlace, width: CGFloat, spot: ScreenSpot) -> [FileActions.Act] {
        guard width > 0 else { return [] }
        let f = of(ref, place)
        var now = CGSize(width: f.points(width), height: 0), out: [FileActions.Act] = []
        if FileKind.of(ref) == .picture { now = FilePictures.shown(FilePictures.own(ref.path, width: width), width: now.width, most: FilePictures.tallest(width), fills: f.wide != nil) }
        func act(_ title: String, _ symbol: String, _ change: @escaping (inout FileFit) -> Void) {
            out.append(.init(title: title, symbol: symbol) { HoldTop.run(spot) { self.set(place, change) } })
        }
        if Self.sized(ref) {
            let s = Self.steps(now.width, width)
            if let n = s.smaller { act("Smaller", "minus.magnifyingglass") { $0.wide = n } }
            if let n = s.larger { act("Larger", "plus.magnifyingglass") { $0.wide = n } }
        }
        if Self.scrolling(ref) {
            if (f.tall ?? 0) > 0 { act("Show it whole", "arrow.up.and.down") { $0.tall = 0 } }
            else if FileKind.of(ref) != .picture || now.height > FileFit.medium { act("Scroll inside", "scroll") { $0.tall = FileFit.scrolls } }
        }
        return out
    }
}

/// As high as was asked for at most, and what is longer scrolls inside. What is shorter stands as tall as it is.
struct ScrollsInside<C: View>: View {
    let most: CGFloat
    /// Text stands in a thin frame of its own, or nobody sees where it ends; a page and a picture have their edge.
    var framed = false
    @ViewBuilder let content: C
    @Environment(\.readingWidth) private var width
    @State private var tall: CGFloat?

    var body: some View {
        let pad: CGFloat = framed ? 12 : 0
        ScrollView(.vertical) {
            // An estimate changing far below the fold must not resize or invalidate the chat as we scroll.
            content.environment(\.readingWidth, max(1, width - 2 * pad)).padding(pad)
                .onGeometryChange(for: CGFloat.self) { min(most, $0.size.height) } action: { tall = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(most, tall ?? most))
        .pictureEdge()
    }
}

/// Small things you chose or typed, by a key, kept in one file over a restart: the newest `most` of them.
@MainActor
final class KeptBits<T: Codable & Equatable> {
    private struct Row: Codable { var value: T; var at: Double }
    private let file: URL, most: Int
    private lazy var rows: [String: Row] = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Row].self, from: $0) } ?? [:]
    private var writing = false

    init(_ name: String, most: Int, in folder: URL = Paths.support) { (file, self.most) = (folder.appendingPathComponent(name), most) }

    subscript(_ key: String) -> T? {
        get { rows[key]?.value }
        set {
            guard newValue != rows[key]?.value else { return }
            rows[key] = newValue.map { Row(value: $0, at: Date().timeIntervalSince1970) }
            guard !writing else { return }
            writing = true
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                self?.save()
            }
        }
    }

    func save() {
        writing = false
        if rows.count > most { rows = Dictionary(uniqueKeysWithValues: rows.sorted { $0.value.at > $1.value.at }.prefix(most).map { ($0.key, $0.value) }) }
        try? JSONEncoder().encode(rows).write(to: file, options: .atomic)
    }
}
