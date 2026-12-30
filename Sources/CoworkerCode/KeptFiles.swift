import Foundation

/// A file a reply shows from a folder macOS empties (/tmp, the temporary folder) is gone after a restart, and its place in
/// the chat said "The file isn't on this Mac (yet)": all 39 such files given before the restart of 26 Dec 2026 were lost.
/// A copy stays with the app, at the same path under `given`, so a page still finds the pictures and scripts beside it. On
/// the same disk a copy takes no room of its own for as long as the file it came from is there.
enum KeptFiles {
    nonisolated static var folder: URL { Paths.support.appendingPathComponent("given", isDirectory: true) }
    /// One file, what a page brings along, and all copies together.
    nonisolated static let largest = 400_000_000, beside = 200_000_000, most = 3_000_000_000

    /// The path written out when it is in a folder that is emptied; nil for all others.
    nonisolated static func passing(_ path: String) -> String? {
        guard path.hasPrefix("/tmp/") || path.hasPrefix("/var/") || path.hasPrefix("/private/") else { return nil }
        var parts: [Substring] = []
        for p in path.split(separator: "/") where p != "." { if p == ".." { _ = parts.popLast() } else { parts.append(p) } }
        if parts.first == "tmp" || parts.first == "var" { parts.insert("private", at: 0) }
        let full = "/" + parts.joined(separator: "/")
        return ["/private/tmp/", "/private/var/folders/", "/private/var/tmp/"].contains(where: full.hasPrefix) ? full : nil
    }

    nonisolated static func copy(of path: String) -> String? { passing(path).map { folder.path + $0 } }

    /// Where the file is: its own place, or the copy once that is gone.
    nonisolated static func at(_ path: String) -> String {
        guard let c = copy(of: path), !FileManager.default.fileExists(atPath: path), FileManager.default.fileExists(atPath: c) else { return path }
        return c
    }

    /// What stands in a missing file's place. One in a folder that was emptied won't come by itself.
    nonisolated static func gone(_ path: String, many: Bool = false) -> String {
        if passing(path) != nil { return many ? "These files are gone: the Mac empties their folder when it restarts." : "This file is gone: the Mac empties its folder when it restarts." }
        return many ? "These files aren't on this Mac (yet)." : "The file isn't on this Mac (yet)."
    }

    nonisolated private static let linked = try! NSRegularExpression(pattern: #"\]\(<?((?:file://)?/(?:private/|tmp/|var/)[^)>\s]+)>?\)"#)

    /// The files of a reply that would be lost: those its tags and its links name, and those in the cells of its tables.
    nonisolated static func named(_ text: String) -> [String] {
        guard text.contains("/tmp/") || text.contains("/var/") else { return [] }
        var out: [String] = []
        for r in Artifacts.split(text).refs { for p in (r.paths.isEmpty ? [r.path] : r.paths) where passing(p) != nil && !out.contains(p) { out.append(p) } }
        // A plain link to one ("[log](/private/tmp/x/run.log:12)") is as lost after a restart.
        let ns = text as NSString
        for m in linked.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let raw = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: "file://", with: "")
                .replacingOccurrences(of: #"(:\d+){1,2}$|#L.*$"#, with: "", options: .regularExpression)
            let p = raw.removingPercentEncoding ?? raw
            if passing(p) != nil, !out.contains(p) { out.append(p) }
        }
        for line in text.split(separator: "\n") where line.contains("|") && line.contains("/") {
            for c in MarkdownTable.cells(String(line)) { if let p = TableMedia.find(c)?.path, passing(p) != nil, !out.contains(p) { out.append(p) } }
        }
        return out
    }

    /// Copies what isn't kept yet, or has changed since. Away from the main thread.
    nonisolated static func keep(_ files: [String]) {
        for p in files {
            guard let full = passing(p) else { continue }
            put(full)
            if ["html", "htm"].contains((full as NSString).pathExtension.lowercased()) { neighbours(full).forEach(put) }
        }
    }

    nonisolated private static func size(_ path: String) -> Int? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path), a[.type] as? FileAttributeType == .typeRegular else { return nil }
        return (a[.size] as? NSNumber)?.intValue
    }

    nonisolated private static func put(_ full: String) {
        let fm = FileManager.default, from = URL(fileURLWithPath: full), to = URL(fileURLWithPath: folder.path + full)
        guard let n = size(full), n <= largest, let now = FileStamp.of(from) else { return }
        if let had = FileStamp.of(to), had.size == now.size, abs(had.time - now.time) < 0.01 { return }
        try? fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Beside it first: a file half copied never stands in for a whole one.
        let part = to.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString)
        guard (try? fm.copyItem(at: from, to: part)) != nil else { try? fm.removeItem(at: part); return }
        try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: now.time)], ofItemAtPath: part.path)
        try? fm.removeItem(at: to)
        if (try? fm.moveItem(at: part, to: to)) == nil { try? fm.removeItem(at: part) }
    }

    nonisolated private static let links = try! NSRegularExpression(
        pattern: #"(?:\b(?:src|href|poster|data-src)\s*=\s*|url\(\s*)(?:"([^"]+)"|'([^']+)'|([^"'()<>\s]+))|\b(?:from|import)\s*\(?\s*["']([^"'\s]+)"#, options: .caseInsensitive)

    /// The files a page draws from its own folder: named in it, or in a script or style it names. Sixty at most.
    nonisolated static func neighbours(_ page: String) -> [String] {
        var todo = [page], out: [String] = [], room = beside
        while let f = todo.popLast(), out.count < 60 {
            guard let n = size(f), n < 8_000_000, let d = FileManager.default.contents(atPath: f) else { continue }
            let text = String(decoding: d, as: UTF8.self), ns = text as NSString, home = (f as NSString).deletingLastPathComponent
            for m in links.matches(in: text, range: NSRange(location: 0, length: ns.length)) where out.count < 60 {
                guard let r = (1...4).map({ m.range(at: $0) }).first(where: { $0.location != NSNotFound }) else { continue }
                let raw = String(ns.substring(with: r).prefix { $0 != "?" && $0 != "#" })
                guard !raw.isEmpty, !raw.hasPrefix("/"), !raw.contains(":") else { continue }
                guard let p = passing(home + "/" + (raw.removingPercentEncoding ?? raw)), p != page, !out.contains(p), let n = size(p), n <= room else { continue }
                room -= n
                out.append(p)
                if ["css", "js", "mjs", "html", "htm"].contains((p as NSString).pathExtension.lowercased()) { todo.append(p) }
            }
        }
        return out
    }

    /// Copies over sixty days old go, and beyond the most they may take together the oldest.
    nonisolated static func tidy(days: Double = 60, most: Int = KeptFiles.most, now: Date = Date()) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .addedToDirectoryDateKey, .creationDateKey, .totalFileAllocatedSizeKey]
        var all: [(url: URL, day: Date, size: Int)] = []
        for case let u as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) ?? .init() {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            all.append((u, v.addedToDirectoryDate ?? v.creationDate ?? now, v.totalFileAllocatedSize ?? 0))
        }
        var sum = all.reduce(0) { $0 + $1.size }
        for f in all.sorted(by: { $0.day < $1.day }) {
            guard now.timeIntervalSince(f.day) > days * 86_400 || sum > most else { break }
            try? FileManager.default.removeItem(at: f.url)
            sum -= f.size
        }
    }
}
