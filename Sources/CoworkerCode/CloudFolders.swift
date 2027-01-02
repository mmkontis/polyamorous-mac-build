import CryptoKit
import Foundation

/// The folders a chat works in beside its project go to the cloud with it (30 Dec 2026). A chat opened in one project often does its
/// work in another folder next to it; over there it found its project and none of its files.
///
/// - Which ones: the paths in its last commands (`used`), each as the folder that belongs together: a repository, or the highest folder
///   under the one the projects lie in that isn't too big to copy.
/// - There: all of it the first time, after that what changed here since. Plain files, without git's history, and without what
///   can be made again (`skip`) or is nobody's business there (`secret`).
/// - Back: what changed there since. A file that was changed here meanwhile stays, and the cloud's lies beside it, "name (cloud)".
/// - Big files stay here (`big`): two downloaded models made a chat with 60 MB of work wait for 834 (31 Dec 2026). Nobody picks them. The
///   agent hears which ones, gets them again there, which is quicker, and what can't be had there it asks this Mac for (CloudBring.swift).
/// - Both sides know what they had when they were last the same (Held here, base.json there), by each file's size and time.
enum CloudFolders {
    static let skip: Set<String> = [".git", "node_modules", ".venv", "venv", "__pycache__", ".build", ".next", ".turbo", ".cache", "DerivedData", ".DS_Store"]
    /// Keys and passwords, by name: GitSync.excludes, and more than that, for no .gitignore keeps them back here.
    static let secretStarts = [".env", "id_rsa", "id_ed25519", "client_secret", "service-account", "service_account"]
    static let secretEnds = [".pem", ".key", ".p12", ".p8", ".pfx", ".jks", ".keystore", ".mobileprovision", ".keychain-db"]
    static let secretNames: Set<String> = [".npmrc", ".netrc", ".pypirc", ".dev.vars", "credentials", "credentials.json", "secrets", "secrets.json", ".secrets", "secret", ".ssh", ".aws", ".gnupg", "private_keys"]
    static func secret(_ name: String) -> Bool {
        let n = name.lowercased()
        return secretNames.contains(n) || secretStarts.contains { n.hasPrefix($0) } || secretEnds.contains { n.hasSuffix($0) }
    }
    /// One folder goes with at most this much. A bigger one, up to twice as big, leaves the parts at home that the chat doesn't use;
    /// of one that is bigger still the folder inside it goes that is worked in.
    static let limit = 5_000_000_000
    static let mostFiles = 200_000
    /// A file from this size on doesn't go along by itself.
    nonisolated(unsafe) static var big = 50_000_000
    /// Folders in the home folder that are never looked into: macOS asks before an app may, and no project lies there.
    static let closed: Set<String> = ["Library", "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Applications", "Public"]
    /// Tests have a home of their own.
    nonisolated(unsafe) static var home = Git.realPath(NSHomeDirectory())

    /// A file's size and when it was last written, by its path in the folder.
    typealias Look = [String: [Int]]

    /// A folder that goes along, and what stays at home of the things right in it.
    struct Folder: Codable, Equatable { var path: String; var without: [String] = [] }

    // MARK: what is in a folder

    /// Every file and link in it that goes along.
    static func look(_ root: String, without: [String] = []) -> Look? { whole(root, without: without)?.small }

    /// Every file and link in it, the big ones by themselves.
    static func whole(_ root: String, without: [String] = []) -> (small: Look, big: Look)? {
        var small: Look = [:], large: Look = [:]
        let off = Set(without)
        return walk(root) { name in !off.contains(name) } file: { p, _, e, heavy in if heavy { large[p] = e } else { small[p] = e }; return true } ? (small, large) : nil
    }

    /// Goes through a folder: `enter` for each thing right in it, `file` for each file with its path, that thing's name, its look and whether it is a big one.
    private static func walk(_ root: String, enter: (String) -> Bool, file: (String, String, [Int], Bool) -> Bool) -> Bool {
        guard let top = strdup(root) else { return false }
        defer { free(top) }
        var argv: [UnsafeMutablePointer<CChar>?] = [top, nil]
        guard let f = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return false }
        defer { fts_close(f) }
        var part = ""
        while let e = fts_read(f) {
            let level = e.pointee.fts_level, info = Int32(e.pointee.fts_info)
            guard level > 0, [FTS_D, FTS_F, FTS_SL, FTS_SLNONE].contains(info) else { continue }
            let path = String(cString: e.pointee.fts_path), name = (path as NSString).lastPathComponent
            var goes = !skip.contains(name) && !secret(name)
            if level == 1 { part = name; goes = goes && enter(name) }
            if info == FTS_D { if !goes { fts_set(f, e, FTS_SKIP) }; continue }
            guard goes, let st = e.pointee.fts_statp?.pointee else { continue }
            if !file(String(path.dropFirst(root.count + 1)), part, info == FTS_F ? [Int(st.st_size), st.st_mtimespec.tv_sec] : link(path), info == FTS_F && Int(st.st_size) >= big) { return false }
        }
        return true
    }

    struct Fit: Equatable { var size = 0, without: [String] = [], big = 0 }
    /// Whether it can go, how much of it, without what, and how many big files stay (they don't count). `used`: the things right in it that the chat works with.
    static func fit(_ root: String, used: Set<String>, limit: Int = CloudFolders.limit) -> Fit? {
        var parts: [String: Int] = [:], sum = 0, n = 0, heavies = 0
        guard walk(root, enter: { _ in true }, file: { _, part, e, heavy in
            if heavy { heavies += 1; return true }
            parts[part, default: 0] += e[0]; sum += e[0]; n += 1
            return sum <= 2 * limit && n < mostFiles
        }) else { return nil }
        var out = Fit(size: sum, big: heavies)
        for (name, size) in parts.sorted(by: { ($0.value, $1.key) > ($1.value, $0.key) }) where out.size > limit && !used.contains(name) {
            out.without.append(name)
            out.size -= size
        }
        return out.size <= limit ? out : nil
    }

    static func entry(_ path: String) -> [Int]? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return st.st_mode & S_IFMT == S_IFLNK ? link(path) : [Int(st.st_size), st.st_mtimespec.tv_sec]
    }
    /// A link has no time that survives the trip: where it points stands in its place. As in the script.
    private static func link(_ path: String) -> [Int] {
        let to = (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) ?? ""
        return [to.utf8.count, to.utf8.reduce(7) { ($0 * 31 + Int($1)) % 2_147_483_647 }]
    }

    // MARK: which folders a chat works in

    /// How often each path of this Mac's home stands in the chat's last commands, and where its shell was.
    static func paths(_ transcript: String, tail: Int = 6_000_000) -> [String: Int] {
        guard let h = FileHandle(forReadingAtPath: transcript) else { return [:] }
        defer { try? h.close() }
        let size = Int((try? h.seekToEnd()) ?? 0)
        try? h.seek(toOffset: UInt64(max(0, size - tail)))
        guard let d = try? h.readToEnd() else { return [:] }
        var out: [String: Int] = [:]
        let mark = Data("\"tool_use\"".utf8)
        for line in d.split(separator: 10) where line.range(of: mark) != nil {
            guard let m = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            var here = Set<String>()
            if let c = m["cwd"] as? String { here.insert(c) }
            for p in (m["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? [] where p["type"] as? String == "tool_use" {
                words(p["input"]) { here.formUnion(named($0)) }
            }
            for p in here { out[p, default: 0] += 1 }
        }
        return out
    }
    private static func words(_ v: Any?, _ take: (String) -> Void) {
        if let s = v as? String { take(s) }
        else if let a = v as? [Any] { for x in a { words(x, take) } }
        else if let o = v as? [String: Any] { for x in o.values { words(x, take) } }
    }
    /// The paths in the home folder that a text names, "~" and "$HOME" written out.
    static func named(_ text: String) -> Set<String> {
        guard text.contains("/"), let re = try? NSRegularExpression(pattern: "(?:(?<![\\w/.])~|\\$HOME|\\$\\{HOME\\}|" + NSRegularExpression.escapedPattern(for: home) + ")((?:/[\\p{L}\\p{N}._@+\\-]+)+)") else { return [] }
        let ns = text as NSString
        return Set(re.matches(in: text, range: NSRange(location: 0, length: ns.length)).prefix(400).map { home + ns.substring(with: $0.range(at: 1)) })
    }

    /// The repository a path lies in: the nearest folder with a .git in it.
    static func repo(_ path: String) -> String? {
        var p = path
        while p.hasPrefix(home + "/") {
            if FileManager.default.fileExists(atPath: p + "/.git") { return p }
            p = (p as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// What a chat works in outside its project.
    struct Use: Equatable {
        var take: [Folder] = []     // the most used first
        var must: String?           // of those the one it works in more than in its project: it doesn't go without
        var big: [String] = []      // too big to go
        var main: String?           // and it works mainly in this one
    }

    /// `p` goes along when `root` does.
    static func covers(_ root: String, _ p: String) -> Bool {
        p == root || p.hasPrefix(root + "/") && !p.dropFirst(root.count + 1).split(separator: "/").contains { skip.contains(String($0)) }
    }
    /// The things right in `root` that the paths are in.
    static func used(in root: String, _ paths: some Sequence<String>) -> Set<String> {
        Set(paths.compactMap { $0.hasPrefix(root + "/") ? $0.dropFirst(root.count + 1).split(separator: "/").first.map(String.init) : nil })
    }

    /// `fits`: whether a folder can go (fit).
    static func choose(_ paths: [String: Int], project: String, fits: (String, Set<String>) -> Fit?) -> Use {
        let fm = FileManager.default
        // Where projects lie side by side: the folders over this one.
        var shelves: Set<String> = [home], up = (project as NSString).deletingLastPathComponent
        while up.hasPrefix(home + "/") { shelves.insert(up); up = (up as NSString).deletingLastPathComponent }
        var uses: [String: Int] = [:], big: [String: Int] = [:], known: [String: Fit?] = [:], inside = 0, all = 0
        func room(_ p: String) -> Bool {
            if let k = known[p] { return k != nil }
            let k = fits(p, used(in: p, paths.keys))
            known[p] = .some(k)
            return k != nil
        }
        for (path, n) in paths {
            var p = path, isDir: ObjCBool = false
            while p.hasPrefix(home + "/"), !(fm.fileExists(atPath: p, isDirectory: &isDir) && isDir.boolValue) { p = (p as NSString).deletingLastPathComponent }
            guard p.hasPrefix(home + "/"), !shelves.contains(p) else { continue }
            let names = p.dropFirst(home.count + 1).split(separator: "/").map(String.init)
            guard let first = names.first, !first.hasPrefix("."), !closed.contains(first), !names.contains(where: secret) else { continue }
            all += n
            let own = repo(p)
            // Of the project itself: its repository goes as git has it, a plain folder goes whole.
            if own == project || own == nil && (p == project || p.hasPrefix(project + "/")) { inside += n; continue }
            // From the highest one that may go down to where the work is.
            var line = [p], q = p
            while q != own { q = (q as NSString).deletingLastPathComponent; if shelves.contains(q) || !q.hasPrefix(home + "/") { break }; line.append(q) }
            line.reverse()
            // A copy of a project that lies in .build goes by itself; what is in node_modules and the like can be made again.
            if let i = line.lastIndex(where: { skip.contains(($0 as NSString).lastPathComponent) }) {
                guard (line[i] as NSString).lastPathComponent == ".build" else { continue }
                line.removeFirst(i + 1)
            }
            guard !line.isEmpty else { continue }
            if let i = line.firstIndex(where: { !project.hasPrefix($0 + "/") && room($0) }) { uses[line[i], default: 0] += n } else { big[line[0], default: 0] += n }
        }
        var out = Use()
        for (p, n) in uses.sorted(by: { ($0.value, $1.key) > ($1.value, $0.key) }) where n >= 3 && out.take.count < 5 {
            // Hundreds of megabytes don't go for a file or two that were read.
            guard let k = known[p] ?? nil, k.size > 0 || k.big > 0, k.size < 300_000_000 || n * 20 >= all else { continue }
            if out.take.contains(where: { covers($0.path, p) }) { continue }
            out.take.removeAll { covers(p, $0.path) }
            out.take.append(Folder(path: p, without: k.without))
        }
        if let f = out.take.first?.path, uses[f] ?? 0 > inside { out.must = f }
        out.big = big.filter { $0.value >= 3 }.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
        if let f = out.big.first, let n = big[f], n > inside, n > uses.values.max() ?? 0 { out.main = f }
        return out
    }

    /// For a chat, by its transcript. `whole`: a project without git, which goes as such a folder itself.
    static func used(_ transcript: String?, project: String, whole: Bool) async -> (own: Fit?, use: Use) {
        await Task.detached(priority: .userInitiated) {
            let p = transcript.map { paths($0) } ?? [:]
            return (whole ? fit(project, used: used(in: project, p.keys)) : nil, choose(p, project: project) { fit($0, used: $1) })
        }.value
    }

    /// What the agent is told about them once it is there.
    /// `away`: the big files that stayed, by their whole path; `bring`: the command that gets one; `git`: some of them lie in the repository.
    static func words(_ folders: [Folder], missing: [String], project: String, away: [String: Int] = [:], bring: String = "", git: Bool = false) -> String {
        func list(_ l: [String]) -> String { ListFormatter.localizedString(byJoining: l) }
        let beside = folders.filter { $0.path != project }, own = folders.first { $0.path == project }
        var out: [String] = []
        if own != nil { out.append("The project came along as plain files: it is no git repository.") }
        if !beside.isEmpty { out.append("The other folders you work in came along too, at the same paths: \(list(beside.map(\.path))). They are plain files without git's history, so don't commit there; what you change in them goes back to the Mac with you.") }
        let less = folders.filter { !$0.without.isEmpty }.map { f in list(f.without.map { f.path + "/" + $0 }) }
        if !less.isEmpty { out.append("Too big to come, and unused by you so far: \(list(less)).") }
        if !missing.isEmpty { out.append("Not here, or older than on the Mac: \(list(missing)).") }
        if !folders.isEmpty { out.append("What can be made again (node_modules, virtual environments, build folders) didn't come: install or build it here.") }
        if !away.isEmpty {
            let all = away.sorted { ($0.value, $1.key) > ($1.value, $0.key) }, shown = all.prefix(40).map { "\($0.key) (\($0.value / 1_000_000) MB)" }
            out.append("Big files stayed on the Mac: \(list(shown))" + (all.count > 40 ? " and \(all.count - 40) more" : "") + ". Most work needs none of them, so don't fetch them ahead. When you need one, download it or make it again here, which is quickest. Only what can't be had that way get from the Mac, to the same path, with a timeout of 600000 ms: \(bring) 'the whole path' (one or several)."
                       + (git ? " In the repository git passes over them here, so save what you make from one under another name, or it stays here." : ""))
        }
        out.append("Nothing else of the Mac's files is here, not its /tmp either, nor any .env files.")
        // A chat kept its test programs in the home folder there, and on the Mac it had to write them again from its own conversation.
        out.append("Only the project" + (beside.isEmpty ? " goes" : " and the other folders named here go") + " back to the Mac with you" + (own == nil ? ", without what git ignores" : "")
                   + ". So write in there what you will still need, also test programs, notes and results (in a folder of their own when they are no part of it). Only what can be had again, such as downloads and environments, belongs anywhere else here: the home folder and /tmp don't go along.")
        return out.joined(separator: " ")
    }

    // MARK: what the machine has

    /// `away`: the big files that stayed here. `left`: what was made there and didn't come back for want of room here.
    struct Held: Codable { var stamp = "", files: Look = [:], path = "", without: [String] = [], away: [String: Away]?, left: [String]? }
    struct Away: Codable, Equatable { var look: [Int], mark: String }
    /// Told from another file of the same size without reading all of it: its size, and a piece from its beginning, its middle and its end. As in the script.
    static func mark(_ path: String, _ size: Int) -> String {
        guard let h = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? h.close() }
        let piece = 1 << 20
        var sum = SHA256()
        sum.update(data: Data(String(size).utf8))
        for at in [0, max(0, size / 2 - piece / 2), max(0, size - piece)] {
            try? h.seek(toOffset: UInt64(at))
            sum.update(data: (try? h.read(upToCount: piece)) ?? Data())
        }
        return sum.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    }
    /// The big files of a folder that aren't there, by their whole path.
    static func stayed(_ path: String, _ machine: String) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: (held(path, machine).away ?? [:]).map { (path + "/" + $0.key, $0.value.look.first ?? 0) })
    }

    static func key(_ path: String) -> String { SHA256.hash(data: Data(path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined() }
    private static func file(_ path: String, _ machine: String) -> URL {
        let d = SleepGuard.folder.appendingPathComponent("folders", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent(machine + "-" + key(path) + ".json")
    }
    static func held(_ path: String, _ machine: String) -> Held { (try? Data(contentsOf: file(path, machine))).flatMap { try? JSONDecoder().decode(Held.self, from: $0) } ?? Held() }
    static func keep(_ h: Held, _ path: String, _ machine: String) { if let d = try? JSONEncoder().encode(h) { try? d.write(to: file(path, machine), options: .atomic) } }

    static func forget(_ path: String, _ machine: String) { try? FileManager.default.removeItem(at: file(path, machine)) }

    static func dir(_ path: String) -> String { CloudHandoff.runsDir + "/folders/" + key(path) }
    static func short(_ path: String) -> String { "“" + (path as NSString).lastPathComponent.clipped(60) + "”" }

    private struct There: Decodable { var stamp: String, free: Int }

    // MARK: there

    /// Brings a folder there: all of it the first time, after that what changed here since. `most`: it may weigh no more than this.
    /// `keep`: folders that stay there when room has to be made.
    @MainActor
    static func push(_ f: Folder, _ remote: CloudRemote, most: Int = .max, keep keeps: [String] = [], progress: ((_ sent: Int, _ of: Int) throws -> Void)? = nil) async throws {
        let path = f.path, gate = Turnstile.of("cloud files " + CloudHandoff.key(remote.machine, path))
        await gate.enter()
        defer { gate.leave() }
        let k = dir(path)
        try await remote.put(CloudHandoff.runsDir + "/bin/folders.py", Data(script.utf8))
        func look() async throws -> There {
            let told = try await remote.exec(call("look", k, path), timeout: 60)
            guard told.ok, let there = try? JSONDecoder().decode(There.self, from: Data(told.stdout.utf8)) else { throw EngineError("the machine couldn't look at \(short(path)): " + told.stderr.trimmed.suffixClipped(160)) }
            return there
        }
        var there = try await look(), had = held(path, remote.machine)
        // Another machine, or one that was started afresh.
        let fresh = there.stamp.isEmpty || there.stamp != had.stamp
        // What one chat left at home another may need: from then on it is there.
        let without = fresh ? f.without : had.without.filter(f.without.contains)
        if fresh { had = Held() }
        let was = had.files, stayed = had.away ?? [:]
        // A big one that is there already stays there, as long as it is the same.
        guard let (now, away) = await Task.detached(operation: { () -> (Look, [String: Away])? in
            guard let all = CloudFolders.whole(path, without: without) else { return nil }
            var now = all.small, away: [String: Away] = [:]
            for (p, e) in all.big {
                if was[p] == e { now[p] = e } else { away[p] = stayed[p]?.look == e ? stayed[p] : Away(look: e, mark: CloudFolders.mark(path + "/" + p, e[0])) }
            }
            return (now, away)
        }).value else { throw EngineError("\(short(path)) couldn't be read") }
        let new = now.filter { was[$0.key] != $0.value }, gone = was.keys.filter { now[$0] == nil }
        if new.isEmpty, gone.isEmpty, away == stayed, !fresh { return }
        let size = new.values.reduce(0) { $0 + $1[0] }
        guard size <= most else { throw EngineError("\(short(path)) has too much new in it to send before sleep (\(size / 1_000_000) MB)") }
        if size + spare > there.free, try await makeRoom(remote, keep: keeps + [path]) { there = try await look() }
        guard size + spare <= there.free else { throw EngineError("the cloud machine has \(there.free / 1_000_000) MB free and \(short(path)) needs \(size / 1_000_000)") }
        (had.path, had.without, had.away) = (path, without, away.isEmpty ? nil : away)
        var parts = 0
        if !new.isEmpty {
            let list = NSTemporaryDirectory() + "coworker-files-" + UUID().uuidString
            defer { try? FileManager.default.removeItem(atPath: list) }
            try Data(new.keys.sorted().joined(separator: "\0").utf8).write(to: URL(fileURLWithPath: list))
            let tally = Tally()
            // A file that goes while it is read makes tar complain at its end. What did arrive is counted there, and the rest goes the next time.
            let tar = #"/usr/bin/tar -c -z --options gzip:compression-level=1 --no-mac-metadata --no-xattrs --no-recursion --null -T - -f - 2>/dev/null; exit 0"#
            parts = try await GitSync.parts("/usr/bin/env", ["LC_ALL=en_US.UTF-8", "COPYFILE_DISABLE=1", "/bin/sh", "-c", "cd \"$0\" && " + tar, path], input: list, part: 32 << 20, what: short(path)) { i, d in
                try await remote.putPart(k + "/" + GitSync.partName(i), d)
                let sent = await tally.add(d.count)
                try await MainActor.run { try progress?(min(sent, size), size) }
            }
        }
        had.stamp = UUID().uuidString
        // A chat there may have this folder open as its project: what it has there is newer than what comes.
        let open = CloudHandoff.shared.records.values.contains { r in r.machine == remote.machine && (r.git.map { covers($0.root, path) || covers(path, $0.root) } ?? false) }
        let order: [String: Any] = ["stamp": had.stamp, "gone": Array(gone), "parts": parts, "fresh": fresh, "open": open, "away": away.mapValues { [$0.look[0], $0.mark] as [Any] }]
        try await remote.put(k + "/land.json", JSONSerialization.data(withJSONObject: order))
        _ = try await run("land", path, remote)
        guard let d = try await remote.get(k + "/base.json"), let base = try? JSONDecoder().decode(Look.self, from: d) else { throw EngineError("\(short(path)) didn't arrive there") }
        had.files = base
        keep(had, path, remote.machine)
    }
    /// Left free on the machine.
    static let spare = 500_000_000

    /// Whether this Mac gives a file to a chat that asks for it from there: it lies in one of the chat's folders, by its own name and where
    /// links lead, and is nobody's key. The folder it is in, or why not.
    static func gives(_ path: String, _ roots: [String]) throws -> (root: String, rel: String) {
        let p = path
        guard path.hasPrefix("/"), !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }), let root = roots.filter({ p.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) else { throw EngineError("it lies outside this chat's folders") }
        let rel = String(p.dropFirst(root.count + 1))
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir) else { throw EngineError("the Mac has no such file") }
        guard !isDir.boolValue else { throw EngineError("it is a folder: name the files in it") }
        let real = Git.realPath(p), home = Git.realPath(root)
        guard real.hasPrefix(home + "/") else { throw EngineError("it is a link that leads out of this chat's folders") }
        let names = (rel + "/" + real.dropFirst(home.count + 1)).split(separator: "/").map(String.init)
        guard !names.contains(where: { secret($0) || $0 == ".git" }) else { throw EngineError("keys and passwords stay on the Mac") }
        return (root, rel)
    }

    /// One file a chat there asked for, to its place. Its size.
    @MainActor
    static func bring(_ path: String, roots: [String], _ remote: CloudRemote, progress: @escaping (_ sent: Int, _ of: Int) throws -> Void) async throws -> Int {
        let (root, rel) = try gives(path, roots), full = root + "/" + rel, k = dir(root)
        guard let look = entry(Git.realPath(full)), look.count == 2 else { throw EngineError("it couldn't be read") }
        let gate = Turnstile.of("cloud files " + CloudHandoff.key(remote.machine, root))
        await gate.enter()
        defer { gate.leave() }
        try await remote.put(CloudHandoff.runsDir + "/bin/folders.py", Data(script.utf8))
        let told = try await remote.exec(call("look", k, root), timeout: 60)
        guard let free = (try? JSONDecoder().decode(There.self, from: Data(told.stdout.utf8)))?.free else { throw EngineError("the machine couldn't look at \(short(root))") }
        guard look[0] + spare <= free else { throw EngineError("the cloud machine has only \(free / 1_000_000) MB free") }
        let tally = Tally()
        try progress(0, look[0])
        let parts = look[0] == 0 ? 0 : try await GitSync.parts("/bin/cat", [full], part: 32 << 20, what: short(full)) { i, d in
            try await remote.putPart(k + "/took-" + String(format: "%05d", i), d)
            let sent = await tally.add(d.count)
            try await MainActor.run { try progress(sent, look[0]) }
        }
        try await remote.put(k + "/took.json", JSONSerialization.data(withJSONObject: ["path": rel, "parts": parts, "look": look]))
        _ = try await run("took", root, remote)
        var had = held(root, remote.machine)
        if !had.stamp.isEmpty {
            had.files[rel] = look
            had.away?[rel] = nil
            keep(had, root, remote.machine)
        }
        return look[0]
    }

    /// Folders of chats that are back are only copies there: what was done in them came back. With no chat at work there they make room.
    @MainActor
    private static func makeRoom(_ remote: CloudRemote, keep: [String]) async throws -> Bool {
        guard !CloudHandoff.shared.records.values.contains(where: { $0.machine == remote.machine }) else { return false }
        let all = (try? FileManager.default.contentsOfDirectory(at: SleepGuard.folder.appendingPathComponent("folders"), includingPropertiesForKeys: nil)) ?? []
        var went = false
        for f in all where f.lastPathComponent.hasPrefix(remote.machine + "-") {
            guard let h = (try? Data(contentsOf: f)).flatMap({ try? JSONDecoder().decode(Held.self, from: $0) }), h.path.hasPrefix(home + "/"), h.left?.isEmpty != false, !keep.contains(where: { covers($0, h.path) || covers(h.path, $0) }) else { continue }
            _ = try await remote.exec("rm -rf \(Launcher.q(h.path)) \(Launcher.q(dir(h.path)))", timeout: 120)
            try? FileManager.default.removeItem(at: f)
            went = true
        }
        return went
    }

    private actor Tally { var sum = 0; func add(_ n: Int) -> Int { sum += n; return sum } }

    // MARK: and back

    struct Came: Equatable {
        var files = 0               // changed here now
        var beside: [String] = []   // changed on both sides: the cloud's lies beside this Mac's
        var left: [String] = []     // too big to come, or no place for it here
        var kept = 0                // deleted there, and still here
        var words: String? {
            guard files > 0 || !beside.isEmpty || !left.isEmpty || kept > 0 else { return nil }
            func n(_ i: Int, _ rest: String) -> String { "\(i) file\(i == 1 ? "" : "s") " + rest }
            return [files > 0 ? n(files, "changed") : nil,
                    beside.isEmpty ? nil : n(beside.count, "changed here too, so the cloud's \(beside.count == 1 ? "lies" : "lie") beside, named (cloud)"),
                    left.isEmpty ? nil : n(left.count, "stayed there, too big to come back: " + left.prefix(3).joined(separator: ", ")),
                    kept == 0 ? nil : n(kept, "deleted there, so many that \(kept == 1 ? "it is" : "they are") still here")].compactMap { $0 }.joined(separator: ", ")
        }
    }
    private struct Back: Decodable { var now: Look, gone: [String], parts: Int, left: [String] }

    /// What changed there since both were the same comes back.
    @MainActor
    static func pull(_ path: String, _ remote: CloudRemote, progress: ((_ come: Int, _ of: Int) -> Void)? = nil) async throws -> Came {
        let gate = Turnstile.of("cloud files " + CloudHandoff.key(remote.machine, path))
        await gate.enter()
        defer { gate.leave() }
        let k = dir(path), fm = FileManager.default
        let free = ((try? fm.attributesOfFileSystem(forPath: path))?[.systemFreeSize] as? Int) ?? 0
        try await remote.put(k + "/pack.json", JSONSerialization.data(withJSONObject: ["most": room(free)]))
        _ = try await run("pack", path, remote)
        guard let d = try await remote.get(k + "/back.json"), let back = try? JSONDecoder().decode(Back.self, from: d) else { throw EngineError("\(short(path)) couldn't be read there") }
        var came = Came(left: back.left)
        // What stays there is only there: that folder makes no room for another (makeRoom).
        var kept = held(path, remote.machine)
        if (kept.left ?? []) != back.left, !kept.stamp.isEmpty { kept.left = back.left.isEmpty ? nil : back.left; keep(kept, path, remote.machine) }
        guard !back.now.isEmpty || !back.gone.isEmpty else { return came }
        let tmp = NSTemporaryDirectory() + "coworker-back-" + UUID().uuidString
        try fm.createDirectory(atPath: tmp + "/files", withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: tmp) }
        if back.parts > 0 {
            fm.createFile(atPath: tmp + "/tgz", contents: nil)
            let out = try FileHandle(forWritingTo: URL(fileURLWithPath: tmp + "/tgz"))
            let all = Int((try? await remote.exec("ls -ln \(Launcher.q(k)) | awk '/back-part-/{s+=$5} END{print s+0}'", timeout: 30))?.stdout.trimmed ?? "") ?? 0
            var come = 0
            progress?(0, all)
            try await gather(back.parts) { i in
                guard let d = try await remote.getPart(k + "/back-" + GitSync.partName(i)) else { throw EngineError("a part of \(short(path)) didn't come") }
                return d
            } write: { d in
                try out.write(contentsOf: d)
                come += d.count
                progress?(come, max(all, come))
            }
            try out.close()
            let r = await Shell.run("/usr/bin/env", ["LC_ALL=en_US.UTF-8", "/usr/bin/tar", "-xzf", tmp + "/tgz", "-C", tmp + "/files"], timeout: 600)
            try? fm.removeItem(atPath: tmp + "/tgz")
            guard r.ok else { throw EngineError("\(short(path)) couldn't be unpacked: " + r.err.trimmed.suffixClipped(160)) }
        }
        var had = held(path, remote.machine)
        let was = had.files
        let put = await Task.detached { lay(back.now, gone: back.gone, was: was, from: tmp + "/files", into: path) }.value
        (came.files, came.beside, came.kept) = (put.files, put.beside, put.kept)
        came.left += put.lost
        had.stamp = UUID().uuidString
        try await remote.put(k + "/settle.json", JSONSerialization.data(withJSONObject: ["stamp": had.stamp]))
        _ = try await run("settle", path, remote)
        for (p, e) in back.now { had.files[p] = e }
        for p in back.gone { had.files[p] = nil }
        keep(had, path, remote.machine)
        return came
    }

    /// How much may come back at once. With less than a gigabyte free it was nothing: text files of a few bytes stayed there as "too big".
    static func room(_ free: Int) -> Int { free < 1_000_000_000 ? free / 4 : max(200_000_000, min(2_000_000_000, free / 2 - 1_000_000_000)) }

    /// The parts of something, three on their way at once, written in their order. One after the other, 470 MB took twenty minutes (1 Jan 2027).
    @MainActor
    static func gather(_ parts: Int, get: @escaping @Sendable (Int) async throws -> Data, write: (Data) throws -> Void) async throws {
        try await withThrowingTaskGroup(of: (Int, Data).self) { g in
            var asked = 0, at = 0, early: [Int: Data] = [:]
            while at < parts {
                // Never more than three in memory.
                while asked < parts, asked < at + 3 { let i = asked; asked += 1; g.addTask { (i, try await get(i)) } }
                guard let (i, d) = try await g.next() else { break }
                early[i] = d
                while let e = early.removeValue(forKey: at) { try write(e); at += 1 }
            }
        }
    }

    private static func move(_ a: String, _ b: String) -> Bool {
        if rename(a, b) == 0 { return true }
        // Another disk: next to its place first, so that it is never half there.
        let near = b + ".coming"
        try? FileManager.default.removeItem(atPath: near)
        return (try? FileManager.default.copyItem(atPath: a, toPath: near)) != nil && rename(near, b) == 0
    }

    /// Puts what came from the machine into the folder here. What isn't as it was when it left here is left alone.
    static func lay(_ now: Look, gone: [String], was: Look, from: String, into: String) -> (files: Int, beside: [String], lost: [String], kept: Int) {
        let fm = FileManager.default
        var n = 0, beside: [String] = [], lost: [String] = []
        func inside(_ p: String) -> Bool { !p.isEmpty && !p.hasPrefix("/") && !p.split(separator: "/").contains("..") }
        for (p, e) in now.sorted(by: { $0.key < $1.key }) where inside(p) {
            let src = from + "/" + p, dst = into + "/" + p
            guard entry(src) != nil else { continue }
            let mine = entry(dst)
            if mine == e { continue }
            try? fm.createDirectory(atPath: (dst as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            if mine == was[p] {
                if move(src, dst) { n += 1 } else { lost.append(p) }
            } else if !fm.contentsEqual(atPath: src, andPath: dst) {
                let ext = (p as NSString).pathExtension, stem = ext.isEmpty ? dst : (dst as NSString).deletingPathExtension
                var name = "", i = 1
                repeat { name = stem + (i == 1 ? " (cloud)" : " (cloud \(i))") + (ext.isEmpty ? "" : "." + ext); i += 1 } while entry(name) != nil
                if move(src, name) { beside.append(p) } else { lost.append(p) }
            }
        }
        // Deleted there: into the Trash here. Not when half of it is gone: then the folder itself went, and that was no work on the files.
        if gone.count > 3, gone.count * 2 > was.count { return (n, beside, lost, gone.filter { entry(into + "/" + $0) != nil }.count) }
        for p in gone where inside(p) {
            guard let mine = entry(into + "/" + p), mine == was[p] else { continue }
            if (try? fm.trashItem(at: URL(fileURLWithPath: into + "/" + p), resultingItemURL: nil)) != nil { n += 1 }
        }
        return (n, beside, lost, 0)
    }

    // MARK: the machine's half

    static func call(_ what: String, _ k: String, _ path: String) -> String {
        let q = Launcher.q
        return "mkdir -p \(q(k)); sudo mkdir -p \(q(path)); sudo chown \"$(id -u):$(id -g)\" \(q(path)); python3 -I \(q(CloudHandoff.runsDir + "/bin/folders.py")) \(what) \(q(k)) \(q(path))"
    }

    /// Started, then asked after: gigabytes take longer than a request may.
    @MainActor
    private static func run(_ what: String, _ path: String, _ remote: CloudRemote) async throws -> String {
        // Each with a name of its own: what an earlier one that nobody waited for left behind isn't taken for its answer.
        let q = Launcher.q, k = dir(path), out = q(k + "/said-" + String(UUID().uuidString.prefix(8)))
        _ = try await remote.startDetached("(\(call(what, k, path))) > \(out) 2>&1; c=$?; for i in $(seq 200); do echo $c > \(out).new && [ -s \(out).new ] && break; sleep 3; done; mv \(out).new \(out).exit")
        let t0 = Date()
        var wait = 0.15
        while Date().timeIntervalSince(t0) < 1200 {
            try await Task.sleep(nanoseconds: UInt64(wait * 1e9))
            wait = min(wait * 1.5, 3)
            let r = try await remote.exec("cat \(out).exit 2>/dev/null && tail -c 400 \(out) && rm -f \(out) \(out).exit", timeout: 30).stdout.trimmed
            guard !r.isEmpty else { continue }
            guard r.hasPrefix("0") else { throw EngineError("the machine couldn't take care of \(short(path)): " + r.suffixClipped(200)) }
            return String(r.dropFirst().trimmed)
        }
        throw EngineError("the machine took too long with \(short(path))")
    }

    static let script = #"""
    #!/usr/bin/env python3
    # Coworker Code: a folder that chats work in beside their project.
    #   look    says which state it is in, and how much room there is
    #   land    what came from the Mac goes in; a file that was changed here since is left alone
    #   pack    what changed here since both were the same, for the Mac
    #   settle  the Mac has it: both are the same again
    #   took    a file that was asked for came from the Mac
    import gzip, hashlib, io, json, os, shutil, stat, sys, tarfile
    SKIP = set(json.loads('__SKIP__'))
    PART = 32 << 20

    NAMES, STARTS, ENDS = (json.loads(x) for x in ('__NAMES__', '__STARTS__', '__ENDS__'))

    def secret(n):
        n = n.lower()
        return n in NAMES or n.startswith(tuple(STARTS)) or n.endswith(tuple(ENDS))

    def entry(p):
        try: s = os.lstat(p)
        except OSError: return None
        if stat.S_ISREG(s.st_mode): return [s.st_size, int(s.st_mtime)]
        if not stat.S_ISLNK(s.st_mode): return None
        h, to = 7, os.fsencode(os.readlink(p))
        for b in to: h = (h * 31 + b) % 2147483647
        return [len(to), h]

    def look(root):
        out = {}
        for at, dirs, files in os.walk(root):
            links = [d for d in dirs if os.path.islink(os.path.join(at, d))]
            dirs[:] = [d for d in dirs if d not in SKIP and d not in links and not secret(d)]
            for n in files + links:
                if n in SKIP or secret(n): continue
                p = os.path.join(at, n); e = entry(p)
                if e: out[os.path.relpath(p, root)] = e
        return out

    def load(p, other):
        try:
            with open(p) as f: return json.load(f)
        except (OSError, ValueError): return other

    def save(p, v):
        with open(p + ".new", "w") as f: json.dump(v, f)
        os.replace(p + ".new", p)

    def inside(p):
        return p and not p.startswith("/") and ".." not in p.split("/")

    class Parts(io.RawIOBase):
        """The parts one after the other, each gone once it is read: the disk never holds the folder twice."""
        def __init__(self, k, n, name="part"): self.left = ["%s/%s-%05d" % (k, name, i) for i in range(n)]; self.f = None
        def readable(self): return True
        def read(self, n=-1):
            while True:
                if self.f is None:
                    if not self.left: return b""
                    self.f = open(self.left[0], "rb")
                d = self.f.read(n)
                if d: return d
                self.f.close(); self.f = None; os.unlink(self.left.pop(0))

    class Out:
        def __init__(self, k): self.k = k; self.n = 0; self.f = None; self.size = 0
        def write(self, d):
            if self.f is None or self.size >= PART:
                if self.f: self.f.close()
                self.f = open("%s/back-part-%05d" % (self.k, self.n), "wb"); self.n += 1; self.size = 0
            self.f.write(d); self.size += len(d)
            return len(d)
        def flush(self): pass
        def close(self):
            if self.f: self.f.close()

    class Steady:
        """As many bytes as were promised, also when somebody writes the file meanwhile."""
        def __init__(self, f, n): self.f = f; self.n = n
        def read(self, k=-1):
            k = self.n if k < 0 else min(k, self.n)
            d = self.f.read(k); d += b"\0" * (k - len(d)); self.n -= len(d)
            return d

    def drop(k, start):
        for n in os.listdir(k):
            if n.startswith(start): os.unlink(k + "/" + n)

    def place(root, p):
        """Room for a file: a file where its folder belongs goes, and an empty folder in its own place."""
        at = root
        for n in p.split("/")[:-1]:
            at = os.path.join(at, n)
            if os.path.islink(at) or os.path.lexists(at) and not os.path.isdir(at): os.unlink(at)
        d = os.path.join(root, p)
        try:
            if os.path.isdir(d) and not os.path.islink(d): os.rmdir(d)
            elif os.path.lexists(d): os.unlink(d)
        except OSError: return None
        return d

    def land(k, root):
        # What changed here since both were the same is somebody's work: it stays, also when the Mac has lost count.
        # With nothing written down yet what lies there is an old copy, or, `open`, a chat works in it.
        o = load(k + "/land.json", {}); base = load(k + "/base.json", None)
        now = look(root) if base is not None or o.get("open") else {}
        base = base or {}
        mine, came = {p for p in set(now) | set(base) if now.get(p) != base.get(p)}, set()
        def away(paths):
            for p in paths:
                if p in mine or not inside(p): continue
                try: os.unlink(os.path.join(root, p))
                except OSError: pass
                base.pop(p, None)
        # First, so that a file can take the place of its folder.
        if not o.get("fresh"): away(o.get("gone", []))
        if o.get("parts"):
            with tarfile.open(fileobj=Parts(k, o["parts"]), mode="r|gz") as t:
                for m in t:
                    p = os.path.normpath(m.name); came.add(p)
                    if not inside(p) or p in mine or not (m.isreg() or m.issym() or m.islnk()): continue
                    d = place(root, p)
                    if d is None: continue
                    m.name = p
                    t.extract(m, root, **({"filter": "fully_trusted"} if hasattr(tarfile, "fully_trusted_filter") else {}))
                    base[p] = entry(d)
        if o.get("fresh"): away([p for p in base if p not in came])
        drop(k, "part-")
        save(k + "/away.json", o.get("away", {}))
        save(k + "/base.json", {p: e for p, e in base.items() if e}); save(k + "/stamp", o["stamp"])

    def mark(p, n):
        h = hashlib.sha256(str(n).encode())
        with open(p, "rb") as f:
            for at in (0, max(0, n // 2 - (1 << 19)), max(0, n - (1 << 20))): f.seek(at); h.update(f.read(1 << 20))
        return h.hexdigest()[:32]

    def macs(root, p, e, away):
        """A big file that stayed on the Mac and was fetched again here: the Mac has it."""
        if p not in away or away[p][0] != e[0]: return False
        try: return mark(os.path.join(root, p), e[0]) == away[p][1]
        except OSError: return False

    def took(k, root):
        o = load(k + "/took.json", {}); p, new = o["path"], k + "/took.new"
        if not inside(p): sys.exit("not a path in this folder")
        with open(new, "wb") as f: shutil.copyfileobj(Parts(k, o["parts"], "took"), f, 1 << 20)
        if os.path.getsize(new) != o["look"][0]: sys.exit("it didn't arrive whole")
        d = place(root, p)
        if d is None: sys.exit("a folder is in its place")
        os.makedirs(os.path.dirname(d), exist_ok=True); shutil.move(new, d); os.utime(d, (o["look"][1], o["look"][1]))
        base = load(k + "/base.json", None)
        if base is not None: base[p] = entry(d); save(k + "/base.json", base)

    def pack(k, root):
        base = load(k + "/base.json", None)
        if base is None: save(k + "/back.json", {"now": {}, "gone": [], "parts": 0, "left": []}); return
        now = look(root)
        # Packed, it lies here twice: on a full disk the big ones stay, or nothing would come back at all.
        drop(k, "back-part-")
        most = min(load(k + "/pack.json", {}).get("most", 0), shutil.disk_usage(root).free // 2)
        away = load(k + "/away.json", {})
        new = sorted((p for p in now if now[p] != base.get(p) and not macs(root, p, now[p], away)), key=lambda p: now[p][0])
        sent, left, total, out = {}, [], 0, Out(k)
        with gzip.GzipFile(fileobj=out, mode="wb", compresslevel=1) as z, tarfile.open(fileobj=z, mode="w|", format=tarfile.PAX_FORMAT) as t:
            for p in new:
                if total + now[p][0] > most: left.append(p); continue
                f = os.path.join(root, p)
                try:
                    m = t.gettarinfo(f, p)
                    if m is None: continue
                    m.type = tarfile.REGTYPE if not m.issym() else m.type
                    if m.issym(): e = entry(f); t.addfile(m)
                    else:
                        with open(f, "rb") as h:
                            s = os.fstat(h.fileno()); e = [s.st_size, int(s.st_mtime)]; m.size = s.st_size; m.mtime = int(s.st_mtime)
                            t.addfile(m, Steady(h, s.st_size))
                except OSError: continue
                sent[p] = e; total += now[p][0]
        out.close()
        save(k + "/back.json", {"now": sent, "gone": [p for p in base if p not in now], "parts": out.n if sent else 0, "left": left})

    def settle(k):
        base, back = load(k + "/base.json", {}), load(k + "/back.json", {"now": {}, "gone": []})
        base.update(back["now"])
        for p in back["gone"]: base.pop(p, None)
        save(k + "/base.json", base); save(k + "/stamp", load(k + "/settle.json", {})["stamp"])
        drop(k, "back-part-")

    what, k, root = sys.argv[1:4]
    if what == "look":
        # The folder went and what is written down about it stayed (room was made): nothing of that holds any more.
        b = load(k + "/base.json", None)
        if b and not any(os.path.lexists(os.path.join(root, p)) for p in list(b)[:500]): os.unlink(k + "/base.json"); b = None
        s = load(k + "/stamp", "") if b is not None else ""
        print(json.dumps({"stamp": s, "free": shutil.disk_usage(root).free}))
    elif what == "land": land(k, root)
    elif what == "pack": pack(k, root)
    elif what == "settle": settle(k)
    elif what == "took": took(k, root)
    """#.replacingOccurrences(of: "__SKIP__", with: text(skip.sorted())).replacingOccurrences(of: "__NAMES__", with: text(secretNames.sorted()))
        .replacingOccurrences(of: "__STARTS__", with: text(secretStarts)).replacingOccurrences(of: "__ENDS__", with: text(secretEnds))
    private static func text(_ list: [String]) -> String { String(decoding: (try? JSONEncoder().encode(list)) ?? Data("[]".utf8), as: UTF8.self) }
}
