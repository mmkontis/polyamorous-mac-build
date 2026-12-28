import Foundation

/// How tall each file came out in a reply, by the file as it was then and by the text's width, and the shape of its
/// pictures, videos and PDFs. A chat opened again has the right heights from its first frame, so nothing moves under
/// you once its pages have loaded. One small file in the app's folder; the newest 500 are kept.
@MainActor
final class FileSizes {
    static let shared = FileSizes(Paths.support.appendingPathComponent("file-sizes.json"))
    nonisolated static let most = 500
    /// Widths kept for one file: the window's, with the side panel open, a side chat's, and some on the way.
    nonisolated static let widths = 8

    struct Entry: Codable, Equatable {
        var path: String
        var size: Int
        var time: Double
        /// The text's width in points; 0 for the file's own shape (`own` wide, `height` high).
        var width: Int
        var own = 0.0
        var height: Double
        /// Counts up: the newest are kept.
        var used = 0

        func of(_ s: FileStamp?) -> Bool { s.map { size == $0.size && abs(time - $0.time) < 0.001 } ?? false }
    }

    private let file: URL
    private var known: [String: [Entry]] = [:]
    private var clock = 0
    private var writing = false

    init(_ file: URL) {
        self.file = file
        let read = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        for e in read { known[e.path, default: []].append(e); clock = max(clock, e.used) }
    }

    /// Its height at this width. Not known: at the nearest width, or as the file was before, which is closer than a guess.
    func height(_ path: String, _ stamp: FileStamp?, width: CGFloat) -> CGFloat? {
        guard let all = known[path]?.filter({ $0.width > 0 }), !all.isEmpty else { return nil }
        let w = Int(width.rounded()), now = all.filter { $0.of(stamp) }
        return (now.isEmpty ? all : now).min { abs($0.width - w) < abs($1.width - w) }.map { CGFloat($0.height) }
    }

    /// Its height at exactly this width, for the file exactly as it is.
    func exact(_ path: String, _ stamp: FileStamp?, width: CGFloat) -> CGFloat? {
        known[path]?.first { $0.width == Int(width.rounded()) && $0.width > 0 && $0.of(stamp) }.map { CGFloat($0.height) }
    }

    func note(_ path: String, _ stamp: FileStamp?, width: CGFloat, height: CGFloat) {
        guard let stamp, width > 0, height > 0 else { return }
        keep(Entry(path: path, size: stamp.size, time: stamp.time, width: Int(width.rounded()), height: Double(height)))
    }

    /// A picture's, video's or PDF page's own size, in points.
    func shape(_ path: String, _ stamp: FileStamp?) -> CGSize? {
        known[path]?.first { $0.width == 0 && $0.of(stamp) }.map { CGSize(width: $0.own, height: $0.height) }
    }

    func note(_ path: String, _ stamp: FileStamp?, shape: CGSize) {
        guard let stamp, shape.width > 0, shape.height > 0 else { return }
        keep(Entry(path: path, size: stamp.size, time: stamp.time, width: 0, own: Double(shape.width), height: Double(shape.height)))
    }

    private func keep(_ new: Entry) {
        var e = new
        var list = known[e.path] ?? []
        if let i = list.firstIndex(where: { $0.width == e.width }) {
            let old = list[i]
            guard old.size != e.size || abs(old.time - e.time) >= 0.001 || abs(old.height - e.height) >= 1 || abs(old.own - e.own) >= 1 else { return }
            list.remove(at: i)
        }
        clock += 1
        e.used = clock
        list.append(e)
        if list.count > Self.widths, let i = list.indices.filter({ list[$0].width > 0 }).min(by: { list[$0].used < list[$1].used }) { list.remove(at: i) }
        known[e.path] = list
        writeSoon()
    }

    /// Written a moment later, once, away from the main thread.
    private func writeSoon() {
        guard !writing else { return }
        writing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in MainActor.assumeIsolated { self?.write() } }
    }

    func write(now: Bool = false) {
        writing = false
        let keep = newest(), to = file
        known = Dictionary(grouping: keep, by: \.path)
        let put = { @Sendable in if let d = try? JSONEncoder().encode(keep) { try? d.write(to: to, options: .atomic) } }
        if now { put() } else { DispatchQueue.global(qos: .utility).async(execute: put) }
    }

    private func newest() -> [Entry] {
        let all = known.values.flatMap { $0 }
        return all.count <= Self.most ? all : Array(all.sorted { $0.used > $1.used }.prefix(Self.most))
    }

    var count: Int { known.values.reduce(0) { $0 + $1.count } }
}
