import SwiftUI
import AppKit

// Uploads (Minas, 25 Dec 2026: "a progressive uploader to R2, S3, Drive link, API", with its progress above the Claude Code
// usage). Files and folders go one after the other to the place picked; how they travel is in UploadWire.swift, the row at the
// sidebar's foot and the window in UploadsView.swift.
//
// The list, with what has arrived of each file, is in uploads.json (readable by you only): after a quit or a crash the app goes
// on where it was. Secrets are in the Keychain.

/// Something you added: a file, or a folder with everything in it.
struct UploadJob: Codable, Identifiable, Equatable {
    enum State: String, Codable { case waiting, running, paused, failed, done }
    var id = UUID()
    var place: UUID
    /// Where it is on this Mac.
    var root: String
    var isFolder = false
    var name: String
    /// Its files, the bytes in them and those that arrived; the files that are there, were there before, and are left out. The
    /// files themselves are listed beside it (UploadCenter.files): here they would be copied with every piece that arrives.
    var count = 0, total: Int64 = 0, kept: Int64 = 0, there = 0, already = 0, left = 0
    /// The first file's name at the destination.
    var firstKey: String?
    var state = State.waiting
    var note: String?
    var added = Date(), ended: Date?

    var active: Bool { state == .waiting || state == .running }
    mutating func count(_ f: [UploadFile]) {
        count = f.count; total = f.reduce(0) { $0 + $1.size }; kept = f.reduce(0) { $0 + $1.kept }
        there = f.filter(\.done).count; already = f.filter(\.was).count; left = f.filter { $0.problem != nil }.count
        firstKey = f.first?.key
    }
}

// MARK: - The pace

/// How much has left this Mac, measured over the last seconds.
struct UploadPace {
    private var marks: [(at: Double, bytes: Int64)] = []
    static let span = 10.0

    mutating func add(_ bytes: Int64, at: Double) {
        // A piece that has to be sent again takes bytes back: measured anew from there.
        if let l = marks.last, bytes < l.bytes { marks = [] }
        marks.append((at, bytes))
        marks.removeAll { $0.at < at - Self.span }
    }
    mutating func reset() { marks = [] }

    /// Bytes a second, 0 until there is a second to measure.
    var speed: Double {
        guard let a = marks.first, let b = marks.last, b.at - a.at >= 1 else { return 0 }
        return Double(b.bytes - a.bytes) / (b.at - a.at)
    }
}

/// What the row at the foot shows. It changes four times a second while something is on its way, and only the views that show it are
/// drawn again: not the list, and not the app.
@MainActor
final class UploadMeter: ObservableObject {
    static let shared = UploadMeter()
    struct Shown: Equatable {
        var job: UUID
        var state: UploadJob.State
        var name: String
        var sent: Int64 = 0, total: Int64 = 0
        var speed = 0.0
        var note: String?
        /// Others waiting behind it, and its files.
        var behind = 0, files = 1, filesDone = 0
        /// Never "all of it" before it is.
        var fraction: Double { state == .done ? 1 : total == 0 ? 0 : min(0.99, Double(sent) / Double(total)) }
        var left: Double? { speed > 1 && state == .running ? Double(total - sent) / speed : nil }
    }
    @Published private(set) var shown: Shown?
    func show(_ s: Shown?) { if s != shown { shown = s } }

}

/// Bytes of the pieces on their way, written from the network's own threads and read by the clock.
final class UploadMoving: @unchecked Sendable {
    static let shared = UploadMoving()
    private var pieces: [UUID: Int64] = [:]
    private let lock = NSLock()
    func set(_ piece: UUID, _ bytes: Int64?) { lock.lock(); pieces[piece] = bytes; lock.unlock() }
    var bytes: Int64 { lock.lock(); defer { lock.unlock() }; return pieces.values.reduce(0, +) }
}

// MARK: - The queue

@MainActor
final class UploadCenter: ObservableObject {
    static let shared = UploadCenter()

    @Published private(set) var jobs: [UploadJob] = []
    @Published private(set) var places: [UploadPlace] = []
    /// Where the next ones go.
    @Published var placeId: UUID? { didSet { if placeId != oldValue { save() } } }
    var place: UploadPlace? { places.first { $0.id == placeId } ?? places.first }

    private struct Saved: Codable { var places: [UploadPlace] = [], jobs: [UploadJob] = [], place: UUID?, files: [String: [UploadFile]] = [:] }
    /// What has arrived of each job's files, until it is done.
    private var files: [UUID: [UploadFile]] = [:]
    private let file: URL
    private var work: Task<Void, Never>?
    /// The one that was stopped: its last piece is let go of before another begins.
    private var before: Task<Void, Never>?
    private var current: UUID?
    private var pace = UploadPace()
    private var clock: Timer?
    private var awake: NSObjectProtocol?
    /// The finished or failed one the row still shows, until you close it or its time is over.
    private var last: (id: UUID, until: Date)?
    /// What was there could not be read: it is left as it is, and nothing is written over it.
    private var unreadable = false

    init(file: URL = Paths.support.appendingPathComponent("uploads.json")) {
        self.file = file
        guard let d = try? Data(contentsOf: file) else { return }
        guard let s = try? JSONDecoder.iso.decode(Saved.self, from: d) else {
            // Kept aside, so that a list this build can't read is not lost.
            unreadable = (try? FileManager.default.moveItem(at: file, to: file.deletingPathExtension().appendingPathExtension("unread-\(Int(Date().timeIntervalSince1970)).json"))) == nil
            return
        }
        places = s.places; jobs = s.jobs; placeId = s.place
        for (k, v) in s.files { if let id = UUID(uuidString: k) { files[id] = v } }
    }

    /// At launch: what was on its way goes on.
    func start() {
        for i in jobs.indices where jobs[i].state == .running { jobs[i].state = .waiting }
        next()
    }

    // MARK: places

    func keep(_ p: UploadPlace, secret: String?) -> Bool {
        if let secret, !SecretStore.set(p.secretName, secret) { return false }
        if let i = places.firstIndex(where: { $0.id == p.id }) { places[i] = p } else { places.append(p); placeId = p.id }
        save()
        return true
    }

    /// Only this Mac forgets it: what was uploaded stays where it is.
    func forget(_ p: UploadPlace) {
        for j in jobs where j.place == p.id { remove(j.id) }
        SecretStore.delete(p.secretName)
        places.removeAll { $0.id == p.id }
        if placeId == p.id { placeId = places.first?.id }
        save()
    }

    static func mover(_ p: UploadPlace, secret: String) throws -> UploadMover {
        switch p.kind {
        case .r2, .s3: return S3Mover(bucket: try S3Bucket(p, secret: secret))
        case .drive: return try DriveMover(p, secret: secret)
        case .link: return try LinkMover(p, secret: secret)
        }
    }

    /// Whether files can go there. For a bucket this also makes the folder, and with `make` the bucket.
    static func connect(_ p: UploadPlace, secret: String, make: Bool = false) async throws {
        switch p.kind {
        case .r2, .s3:
            let b = try S3Bucket(p, secret: secret)
            do { try await b.look() } catch UploadTrouble.refused(_, "NoSuchBucket", _) where make { try await b.makeBucket() }
            try await b.makeFolder(UploadNames.key([p.folder]))
        case .drive:
            let d = try DriveMover(p, secret: secret)
            let r = try await DriveMover.ask(d.token, "GET", "/drive/v3/files/" + d.root, ["fields": "id,name,mimeType,capabilities/canAddChildren", "supportsAllDrives": "true"])
            guard r.status == 200, let j = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any] else {
                if r.status == 404 { throw UploadTrouble.plain("This account can't see that folder") }
                throw r.trouble
            }
            guard (j["capabilities"] as? [String: Any])?["canAddChildren"] as? Bool != false else { throw UploadTrouble.plain("This account may not add files to that folder") }
        case .link:
            _ = try await LinkMover(p, secret: secret).tus()
        }
    }

    /// For pictures only: a list that is made up, and written nowhere.
    func pretend(_ p: [UploadPlace], _ j: [UploadJob]) { unreadable = true; places = p; jobs = j; placeId = p.first?.id }

    // MARK: adding

    func add(_ urls: [URL], to p: UploadPlace? = nil) {
        guard let p = p ?? place else { return }
        for u in urls.map({ $0.resolvingSymlinksInPath() }) where u.isFileURL {
            var folder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &folder) else { continue }
            // Added twice, it is on its way once.
            guard !jobs.contains(where: { $0.root == u.path && $0.place == p.id && ($0.active || $0.state == .paused) }) else { continue }
            jobs.append(UploadJob(place: p.id, root: u.path, isFolder: folder.boolValue, name: u.lastPathComponent))
        }
        save(); next()
    }

    /// Every file in a folder, also hidden ones; not what a link points to, and not the Finder's own notes. What can't be read is said.
    nonisolated static func list(_ root: String, isFolder: Bool) -> [UploadFile] {
        let base = URL(fileURLWithPath: root)
        guard isFolder else { return [UploadFile(size: (try? UploadSource(base))?.size ?? 0)] }
        var out: [UploadFile] = []
        // One folder has several names (/var is /private/var), and the list may come back under another than it was asked by.
        let real = realpath(root, nil).map { p in defer { free(p) }; return String(cString: p) } ?? root
        let e = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) { u, _ in
            let p = u.path, start = [root, real, base.path].first { p.hasPrefix($0 + "/") }
            out.append(UploadFile(path: start.map { String(p.dropFirst($0.count + 1)) } ?? u.lastPathComponent, problem: "can't be read")); return true
        }
        while let e, let u = e.nextObject() as? URL {
            guard u.lastPathComponent != ".DS_Store", let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), v.isRegularFile == true else { continue }
            out.append(UploadFile(path: u.pathComponents.suffix(e.level).joined(separator: "/"), size: Int64(v.fileSize ?? 0)))
        }
        return out.sorted { $0.path < $1.path }
    }

    // MARK: pause, go on, take away

    func pause(_ id: UUID) {
        guard let i = at(id), jobs[i].active else { return }
        jobs[i].state = .paused; jobs[i].note = nil
        halt(id)
    }

    /// Goes on, or tries a failed one again: what arrived is not sent twice.
    func resume(_ id: UUID) {
        guard let i = at(id), jobs[i].state == .paused || jobs[i].state == .failed else { return }
        jobs[i].state = .waiting; jobs[i].note = nil; jobs[i].ended = nil
        for k in files[id]?.indices ?? 0..<0 { files[id]![k].problem = nil }
        if last?.id == id { last = nil }
        save(); next()
    }

    /// Off the list. What a half-done one left at the server is cleared; finished files stay there.
    func remove(_ id: UUID) {
        guard let i = at(id) else { return }
        let j = jobs.remove(at: i), p = places.first { $0.id == j.place }
        let open = files.removeValue(forKey: id)?.filter { $0.upload != nil && !$0.done } ?? []
        if last?.id == id { last = nil }
        halt(id)
        let stopped = before
        if let p, !open.isEmpty { Task { await stopped?.value; if let m = try? Self.mover(p, secret: p.secret) { for f in open { await m.forget(f) } } } }
    }

    func clearDone() { jobs.removeAll { $0.state == .done }; last = nil; save(); show() }
    /// The row's ×.
    func dismiss() { last = nil; show() }

    private func halt(_ id: UUID) {
        if current == id { work?.cancel(); before = work; work = nil; current = nil }
        save(); next()
    }

    private func at(_ id: UUID) -> Int? { jobs.firstIndex { $0.id == id } }

    // MARK: one after the other

    private func next() {
        guard work == nil else { return show() }
        guard let i = jobs.firstIndex(where: { $0.state == .waiting }) else { return rest() }
        let id = jobs[i].id
        jobs[i].state = .running
        current = id
        pace.reset()
        if awake == nil { awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Uploading files") }
        if clock == nil {
            let t = Timer(timeInterval: 0.25, repeats: true) { _ in MainActor.assumeIsolated { UploadCenter.shared.tick() } }
            RunLoop.main.add(t, forMode: .common); clock = t
        }
        show()
        let stopped = before
        work = Task { [weak self] in
            await stopped?.value
            var trouble: Error?
            do { try await self?.run(id) } catch { trouble = error }
            // Paused or taken away meanwhile: the next one is under way already.
            guard let self, !Task.isCancelled, self.current == id else { return }
            self.work = nil; self.current = nil
            self.ended(id, trouble)
            self.next()
        }
    }

    private func rest() {
        clock?.invalidate(); clock = nil
        if let a = awake { ProcessInfo.processInfo.endActivity(a); awake = nil }
        show()
    }

    private func ended(_ id: UUID, _ trouble: Error?) {
        guard let i = at(id) else { return }
        var j = jobs[i]
        let list = files[id] ?? []
        j.count(list); j.ended = Date()
        if let trouble { j.state = .failed; j.note = trouble.localizedDescription }
        else if j.left > 0 {
            j.state = .failed
            let first = list.first { $0.problem != nil }
            j.note = j.left == 1 ? "\((first?.path.isEmpty == false ? first!.path : j.name)) \(first?.problem ?? "")" : "\(j.left) files are missing, the first: \(first?.path ?? "") \(first?.problem ?? "")"
        } else {
            j.state = .done; j.note = nil
            files[id] = nil
        }
        jobs[i] = j
        last = (id, Date().addingTimeInterval(j.state == .done ? 300 : 86_400))
        let done = jobs.filter { $0.state == .done }
        if done.count > 50 { let old = Set(done.prefix(done.count - 50).map(\.id)); jobs.removeAll { old.contains($0.id) } }
        save()
        if j.state == .done { DispatchQueue.main.asyncAfter(deadline: .now() + 301) { [weak self] in MainActor.assumeIsolated { self?.show() } } }
    }

    private func run(_ id: UUID) async throws {
        guard let i = at(id), let p = places.first(where: { $0.id == jobs[i].place }) else { throw UploadTrouble.plain("Its destination is gone") }
        let j = jobs[i], mover = try Self.mover(p, secret: p.secret)
        guard FileManager.default.fileExists(atPath: j.root) else { throw UploadTrouble.plain("\(j.name) is no longer there") }
        if files[id] == nil {
            let found = await Task.detached { Self.list(j.root, isFolder: j.isFolder) }.value
            try Task.checkCancellation()
            guard let i = at(id) else { return }
            guard !found.isEmpty else { throw UploadTrouble.plain("There are no files in it") }
            files[id] = found; jobs[i].count(found)
            save()
        }
        let files = files[id] ?? []
        let told = { (k: Int) in UploadTold(
            keep: { [weak self] f in await self?.arrived(id, k, f) },
            moving: { UploadMoving.shared.set($0, $1) },
            note: { [weak self] n in await self?.say(id, n) },
            down: { await MainActor.run { NetWatch.shared.down } }) }
        try await told(0).hard { try await mover.check(files: files.count) }
        let one = { (k: Int) async throws -> Void in
            let f = files[k]
            let url = f.path.isEmpty ? URL(fileURLWithPath: j.root) : URL(fileURLWithPath: j.root).appendingPathComponent(f.path)
            let key = UploadNames.key([p.kind == .r2 || p.kind == .s3 ? p.folder : "", j.name, f.path])
            var tries = 0
            while true {
                do { return try await mover.move(try UploadSource(url), await self.now(id, k) ?? f, to: key, told(k)) }
                catch UploadTrouble.changed {
                    // Written to while it was read: once more from its beginning, and then it is left out, and said.
                    tries += 1
                    if tries > 2 { return await self.leftOut(id, k, "keeps changing") }
                } catch UploadTrouble.broken(_) {
                    tries += 1
                    if tries > 2 { return await self.leftOut(id, k, "did not arrive whole") }
                } catch UploadTrouble.unreadable(_) { return await self.leftOut(id, k, "can't be read") }
            }
        }
        let open = files.indices.filter { !files[$0].done && files[$0].problem == nil }
        // The small ones side by side; a big one has the line to itself, in parts.
        try await UploadWire.lanes(open.filter { files[$0].size <= S3Mover.small }, S3Mover.atOnce, one)
        try await UploadWire.lanes(open.filter { files[$0].size > S3Mover.small }, 1, one)
    }

    private func now(_ id: UUID, _ k: Int) -> UploadFile? { files[id].flatMap { $0.indices.contains(k) ? $0[k] : nil } }

    private func arrived(_ id: UUID, _ k: Int, _ f: UploadFile) {
        guard let i = at(id), let old = now(id, k) else { return }
        var f = f
        f.path = old.path
        files[id]![k] = f
        var j = jobs[i]
        j.kept += f.kept - old.kept; j.total += f.size - old.size
        j.there += (f.done ? 1 : 0) - (old.done ? 1 : 0)
        jobs[i] = j
        save()
    }

    private func leftOut(_ id: UUID, _ k: Int, _ why: String) { if now(id, k) != nil { files[id]![k].problem = why } }

    private func say(_ id: UUID, _ n: String?) { if let i = at(id), jobs[i].note != n { jobs[i].note = n; show() } }

    // MARK: what is seen

    private func tick() {
        guard let id = current, let i = at(id) else { return }
        pace.add(jobs[i].kept + UploadMoving.shared.bytes, at: ProcessInfo.processInfo.systemUptime)
        show()
    }

    func show() {
        let waiting = jobs.filter { $0.state == .waiting }.count
        func shown(_ j: UploadJob) -> UploadMeter.Shown {
            let run = j.state == .running
            return .init(job: j.id, state: j.state, name: j.name, sent: min(j.total, j.kept + (run ? UploadMoving.shared.bytes : 0)), total: j.total,
                         speed: run ? pace.speed : 0, note: j.note, behind: waiting, files: max(j.count, 1),
                         filesDone: j.there)
        }
        if let id = current, let i = at(id) { return UploadMeter.shared.show(shown(jobs[i])) }
        if let l = last, l.until > Date(), let i = at(l.id) { return UploadMeter.shared.show(shown(jobs[i])) }
        UploadMeter.shared.show(jobs.last { $0.state == .paused }.map(shown))
    }

    // MARK: on the disk

    private var queued = false
    private static let disk = DispatchQueue(label: "co.humanlike.coworker-code.uploads", qos: .utility)

    /// Half a second later and once, however many pieces arrive meanwhile, and written away from the main thread.
    private func save() {
        guard !queued, !unreadable else { return }
        queued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + (files.values.contains { $0.count > 2_000 } ? 5 : 0.5)) { [weak self] in
            MainActor.assumeIsolated { self?.write() }
        }
    }

    private func write() {
        queued = false
        let s = Saved(places: places, jobs: jobs, place: placeId, files: Dictionary(uniqueKeysWithValues: files.map { ($0.key.uuidString, $0.value) })), file = file
        Self.disk.async {
            guard let d = try? JSONEncoder.iso.encode(s), (try? d.write(to: file, options: .atomic)) != nil else { return }
            // The addresses of open uploads are in it.
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }

    /// Now, for a quit.
    func flush() { if queued { write() }; Self.disk.sync {} }
}
