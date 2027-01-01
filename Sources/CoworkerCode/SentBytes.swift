import Foundation

// How much an upload has sent, for one that doesn't say so itself: most print nothing until they are through (rsync, scp, wrangler). macOS
// counts what every program sends, and nettop tells it without asking for a permission. So the program that uploads is looked for among those
// the chat's agent started, with the ones it started in turn (rsync sends through ssh), and what left them is added up. How much there is to
// send is known where it is one thing and all of it goes; rsync sends only what is new, so of it nobody knows.

enum SentBytes {
    struct Sent: Equatable {
        var done: Double, all: Double?, rate: Double?
        /// What it sends, by name.
        var files: [String]
        /// It sends now, and isn't between two files or through.
        var on: Bool
        var progress: RunProgress? { RunProgress.sent(done, all, rate) }
    }

    // MARK: which program it is

    private static let tools: Set<String> = ["aws", "hf", "huggingface-cli", "gsutil", "gsutil.py", "gcloud", "gcloud.py", "rclone"]
    private static let words: Set<String> = ["cp", "sync", "mv", "put", "upload", "copy", "copyto", "move", "rsync"]
    private static func name(_ a: String) -> String { (a as NSString).lastPathComponent }
    /// "me@there:/data", "s3://files": not on this Mac.
    private static func far(_ place: String) -> Bool { place.prefix { $0 != "/" }.contains(":") }

    /// Whether a program uploads, from the arguments it was started with. A shell that has such a command in its text doesn't, its child does.
    static func sends(_ argv: [String]) -> Bool { start(argv) != nil }

    /// Where what it sends begins among its arguments; nil: it uploads nothing.
    private static func start(_ argv: [String]) -> Int? {
        guard let first = argv.first.map(name) else { return nil }
        if ["rsync", "openrsync", "scp"].contains(first) { return argv.count > 2 && argv.last { !$0.hasPrefix("-") }.map(far) == true ? 1 : nil }
        if first == "curl" { return argv.contains { $0 == "-T" || $0 == "--upload-file" } ? 1 : nil }
        // A tool in Python or Node comes after the name of that.
        guard let tool = argv.prefix(5).firstIndex(where: { tools.contains(name($0)) || $0.contains("wrangler") && !$0.contains(" ") }),
              let word = argv.indices.dropFirst(tool + 1).prefix(6).first(where: { words.contains(argv[$0]) }) else { return nil }
        let rest = Array(argv[(word + 1)...])
        switch name(argv[tool]) {
        case "aws", "gsutil", "gsutil.py", "gcloud", "gcloud.py":
            // From here to there, not from there: before the first address stands what goes there.
            guard let to = rest.firstIndex(where: { $0.hasPrefix("s3://") || $0.hasPrefix("gs://") }), to > 0, !rest[to - 1].hasPrefix("-"), !rest[to - 1].contains("://") else { return nil }
        case "rclone":
            let places = rest.filter { !$0.hasPrefix("-") }
            guard places.count > 1, !far(places[0]), places.contains(where: far) else { return nil }
        case "hf", "huggingface-cli": guard argv[word] == "upload" else { return nil }
        default: guard argv[word] == "put" else { return nil }
        }
        return word + 1
    }

    /// What it sends, and how many bytes that is: nil where only some of it may go.
    static func load(_ argv: [String], in folder: String) -> (files: [String], bytes: Double?) {
        guard var i = start(argv), let first = argv.first.map(name) else { return ([], nil) }
        let scp = first == "scp", rsync = first.hasSuffix("rsync"), option: Set<String> = first == "curl" ? ["-T", "--upload-file"] : scp || rsync ? [] : ["--file", "-f"]
        // rsync, sync and the like leave out what is there already.
        var whole = !rsync && !argv[..<i].contains { ["sync", "upload", "rsync"].contains($0) || name($0) == "rclone" }, places: [String] = [], named: [String] = []
        while i < argv.count {
            let a = argv[i]
            i += 1
            if option.contains(a), i < argv.count { named.append(argv[i]); i += 1 } else if a.hasPrefix("--file=") { named.append(String(a.dropFirst(7))) } else if a.hasPrefix("-") {
                // The key and the port of scp are no files to send; packed, fewer bytes go than the file has.
                if scp, a.count == 2, "cDFiJloPSX".contains(a.dropFirst()) { i += 1 } else if scp, a.contains("C") { whole = false }
            } else { places.append(a) }
        }
        var all = 0.0, out: [String] = []
        for p in named.isEmpty ? places : named where !far(p) {
            let path = p.hasPrefix("/") ? p : folder + "/" + p
            var dir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &dir) else { continue }
            let said = (path as NSString).standardizingPath.split(separator: "/").last.map(String.init) ?? p
            if dir.boolValue { whole = false; out.append(said + "/"); continue }
            let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.doubleValue ?? 0
            all += size
            out.append(said + "  " + RunProgress.size(size))
        }
        return (out, whole && all > 0 ? all : nil)
    }

    // MARK: how much it sent

    /// What left each of these programs since it began.
    static func counted(_ pids: [Int32]) -> [Int32: Double] {
        guard !pids.isEmpty else { return [:] }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        // -n: no names for the addresses, which it would wait seconds for.
        p.arguments = ["-n", "-P", "-x", "-L", "1", "-J", "bytes_out"] + pids.prefix(40).flatMap { ["-p", "\($0)"] }
        (p.standardOutput, p.standardError, p.standardInput) = (out, FileHandle.nullDevice, FileHandle.nullDevice)
        guard (try? p.run()) != nil else { return [:] }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) { if p.isRunning { p.terminate() } }
        let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return read(said)
    }
    /// "ssh.5241,930426,": a name may have points and commas of its own.
    static func read(_ said: String) -> [Int32: Double] {
        var out: [Int32: Double] = [:]
        for l in said.split(whereSeparator: \.isNewline) {
            let w = l.split(separator: ",", omittingEmptySubsequences: true)
            guard w.count > 1, let n = Double(w[w.count - 1]), let pid = w[w.count - 2].split(separator: ".").last.flatMap({ Int32($0) }) else { continue }
            out[pid] = n
        }
        return out
    }

    /// What is known of one upload so far: a command may send one file after the other, each with a program of its own.
    struct Tally {
        var each: [String: Double] = [:], tops: Set<String> = [], marks: [(at: Date, done: Double)] = []
        var files: [String] = [], all: Double?, last: Sent?, at = Date.distantPast

        mutating func add(_ now: [String: Double], tops new: [String], at t: Date) -> Sent? {
            for (k, n) in now { each[k] = max(each[k] ?? 0, n) }
            tops.formUnion(new)
            let done = each.values.reduce(0, +)
            marks.append((t, done))
            // As fast as it went in the last seconds.
            while marks.count > 2, t.timeIntervalSince(marks[1].at) >= 5 { marks.removeFirst() }
            let long = t.timeIntervalSince(marks[0].at), rate = long >= 1.5 ? (done - marks[0].done) / long : nil
            (at, last) = (t, done < 2000 ? nil : Sent(done: done, all: tops.count == 1 ? all : nil, rate: rate, files: files, on: !new.isEmpty))
            return last
        }
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var tallies: [String: Tally] = [:]

    /// The upload of one command: `root` is the agent's program, `began` when the command did. Not on the main thread.
    static func look(_ id: String, root: Int32, began: Date, every: TimeInterval = 0.9, now: Date = Date()) -> Sent? {
        var mine = lock.withLock { tallies[id] } ?? Tally()
        if now.timeIntervalSince(mine.at) < every { return mine.last }
        let table = ProcStats.Table.read(), since = UInt64(max(0, began.timeIntervalSince1970 - 2))
        var tops: [Int32] = [], all: [Int32] = []
        for p in table.tree(root) where p != root && !all.contains(p) && (table.infos[p]?.started ?? 0) >= since && sends(ProcStats.args(p)) {
            tops.append(p)
            all += table.tree(p)
        }
        if let first = tops.first, mine.tops.isEmpty { (mine.files, mine.all) = load(ProcStats.args(first), in: MediaSystem.folder(first) ?? "/") }
        let n = counted(all)
        func key(_ p: Int32) -> String { table.infos[p]?.key ?? "\(p)" }
        let said = mine.add(Dictionary(n.map { (key($0.key), $0.value) }, uniquingKeysWith: max), tops: tops.map(key), at: now)
        lock.withLock {
            tallies[id] = mine
            if tallies.count > 40 { tallies = tallies.filter { now.timeIntervalSince($0.value.at) < 600 } }
        }
        return said
    }
}
