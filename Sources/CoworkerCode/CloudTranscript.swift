import CryptoKit
import Foundation

/// A chat's conversation on its way to the cloud and back (26 Dec 2026). The file only ever grows, to 3.3 GB in one chat, and Claude
/// Code reads none of it from before the last compaction. So what it still reads goes over, packed, and what was written there comes back and
/// is added here. The whole file used to go up and down through memory, and was written anew on this Mac's disk.
enum CloudTranscript {
    /// Tests make it 0, for a short conversation to be cut at all.
    nonisolated(unsafe) static var air = 4_000_000

    /// Where the part Claude Code still reads begins: the last compaction, or the first of the messages that one kept (they stand
    /// before it), and a few megabytes of air for what refers to something just before. 0: all of it.
    static func cut(_ path: String, air: Int = CloudTranscript.air) -> Int {
        guard let f = FileHandle(forReadingAtPath: path) else { return 0 }
        defer { try? f.close() }
        let end = Int((try? f.seekToEnd()) ?? 0)
        guard let at = last(#""subtype":"compact_boundary""#, in: f, before: end) else { return 0 }
        let line = lineStart(f, at)
        var from = line
        if let m = JSONText.decode(Data(read(f, line, min(end - line, 4_000_000)).prefix { $0 != 10 })), let kept = m.d("compactMetadata")?.d("preservedSegment")?.s("headUuid") {
            // Not found: something is unlike what we know, and all of it goes.
            guard let k = last("\"uuid\":\"\(kept)\"", in: f, before: line) else { return 0 }
            from = lineStart(f, k)
        }
        return from <= air ? 0 : lineStart(f, from - air)
    }

    private static func read(_ f: FileHandle, _ at: Int, _ n: Int) -> Data {
        try? f.seek(toOffset: UInt64(max(0, at)))
        return (try? f.read(upToCount: n)) ?? Data()
    }

    /// The last place of `text` before a point, read backwards in pieces that overlap.
    private static func last(_ text: String, in f: FileHandle, before end: Int) -> Int? {
        let t = Data(text.utf8), piece = 8_000_000
        var to = end
        while to > 0 {
            let from = max(0, to - piece)
            let d = read(f, from, min(end, to + t.count) - from)
            if let r = d.range(of: t, options: .backwards) { return from + r.lowerBound - d.startIndex }
            to = from
        }
        return nil
    }

    private static func lineStart(_ f: FileHandle, _ at: Int) -> Int {
        var to = at
        while to > 0 {
            let from = max(0, to - 1_000_000), d = read(f, from, to - from)
            if let i = d.lastIndex(of: 10) { return from + (i - d.startIndex) + 1 }
            to = from
        }
        return 0
    }

    static func size(_ path: String) -> Int { ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int) ?? 0 }

    /// The last 64 KB of what was sent (`sent` bytes, up to `end`), and no more than that: the machine has nothing from before it. The same
    /// on both sides when the file was only added to.
    static func mark(_ path: String, end: Int, sent: Int) -> String {
        guard let f = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? f.close() }
        let n = min(sent, 65_536)
        return SHA256.hash(data: read(f, end - n, n)).map { String(format: "%02x", $0) }.joined()
    }

    /// Hands it over from `cut` on, packed, in parts. How many there were.
    static func send(_ path: String, from cut: Int, part: Int = 32 << 20, to: @escaping @Sendable (Int, Data) async throws -> Void) async throws -> Int {
        try await GitSync.parts("/bin/bash", ["-c", "set -o pipefail; tail -c +\(cut + 1) \"$0\" | gzip -1", path], part: part, what: "the conversation", send: to)
    }

    /// The machine's half: the parts in $D become the file at `to`; it says how long that is.
    static func landing(_ to: String, parts: Int) -> String {
        "set -e; [ \"$(ls \"$D\"/talk-* | wc -l)\" -eq \(parts) ]; mkdir -p \"$(dirname \(Launcher.q(to)))\"; cat \"$D\"/talk-* | gunzip > \(Launcher.q(to)); rm -f \"$D\"/talk-*; wc -c < \(Launcher.q(to))"
    }
    static func partName(_ i: Int) -> String { "talk-" + String(format: "%05d", i) }

    /// What was written there since `sent` bytes, packed into $D/talk-back.gz, and the mark before it. A file that isn't the one we sent any
    /// more comes back whole, which the first word says.
    static func leaving(_ from: String, sent: Int, mark: String) -> String {
        let q = Launcher.q
        return "set -e; F=\(q(from)); m=$(head -c \(sent) \"$F\" | tail -c 65536 | sha256sum | cut -d' ' -f1); if [ \"$m\" = \(q(mark)) ]; then tail -c +\(sent + 1) \"$F\" | gzip -1 > \"$D/talk-back.gz\"; echo added; else gzip -1 < \"$F\" > \"$D/talk-back.gz\"; echo whole; fi"
    }

    /// Puts it behind what stands here. The file is cut to where it was first, so doing it twice does no harm.
    static func rejoin(_ path: String, keep: Int, packed: Data) async throws {
        let gz = NSTemporaryDirectory() + "coworker-talk-\(UUID().uuidString).gz"
        defer { try? FileManager.default.removeItem(atPath: gz) }
        try packed.write(to: URL(fileURLWithPath: gz))
        guard size(path) >= keep else { throw EngineError("the conversation on this Mac is shorter than it was") }
        // Unpacked once without writing: half of it would be worse than none.
        let r = await Shell.run("/bin/bash", ["-c", "gunzip -t \"$1\" && truncate_to() { /usr/bin/perl -e 'truncate($ARGV[0], $ARGV[1]) or exit 1' \"$1\" \"$2\"; } && truncate_to \"$0\" \"$2\" && gunzip -c \"$1\" >> \"$0\"", path, gz, String(keep)], timeout: 300)
        guard r.ok else { throw EngineError("the conversation couldn't be put back: " + r.err.trimmed.suffixClipped(160)) }
    }

    /// Its folder (the agents' own conversations, saved results) as a tarball: the newest files up to a size. Nil when there is none.
    static func folder(_ path: String, most: Int = 60_000_000) async -> Data? {
        let dir = (path as NSString).deletingPathExtension, up = (dir as NSString).deletingLastPathComponent, fm = FileManager.default
        guard let all = fm.enumerator(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]) else { return nil }
        var files: [(at: Date, size: Int, name: String)] = []
        let base = Git.realPath(up) + "/"
        while let u = all.nextObject() as? URL {
            guard let v = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]), v.isRegularFile == true else { continue }
            let p = Git.realPath(u.path)
            guard p.hasPrefix(base) else { continue }
            files.append((v.contentModificationDate ?? .distantPast, v.fileSize ?? 0, String(p.dropFirst(base.count))))
        }
        var sum = 0
        let take = files.sorted { $0.at > $1.at }.prefix { sum += $0.size; return sum <= most }.map(\.name)
        guard !take.isEmpty else { return nil }
        let list = NSTemporaryDirectory() + "coworker-sub-\(UUID().uuidString)"
        defer { for x in ["", ".tgz"] { try? fm.removeItem(atPath: list + x) } }
        guard (try? take.joined(separator: "\n").write(toFile: list, atomically: true, encoding: .utf8)) != nil else { return nil }
        let t = await Shell.run("/usr/bin/tar", ["czf", list + ".tgz", "-C", up, "-T", list], timeout: 60)
        return t.ok ? fm.contents(atPath: list + ".tgz") : nil
    }
}
