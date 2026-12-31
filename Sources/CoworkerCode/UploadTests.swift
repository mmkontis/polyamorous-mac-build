import Foundation
import AppKit

/// Self-test checks (--units) of the uploads: what is signed, named, cut and said. The real way to a server is `--uploads`.
@MainActor
enum UploadTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        // Amazon's own worked example ("Example: GET Object", Signature Version 4 for S3).
        let signer = S3Signer(keyId: "AKIAIOSFODNN7EXAMPLE", secret: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", region: "us-east-1")
        let r = signer.request("GET", URL(string: "https://examplebucket.s3.amazonaws.com")!, path: "/test.txt", headers: ["Range": "bytes=0-9"], hash: S3Signer.sha256(Data()), now: Date(timeIntervalSince1970: 1_369_353_600))
        let said = r?.value(forHTTPHeaderField: "Authorization") ?? ""
        check("upload: a request is signed as in Amazon's example", said.hasSuffix("Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41") && said.contains("SignedHeaders=host;range;x-amz-content-sha256;x-amz-date"), said)
        let q = signer.request("PUT", URL(string: "https://h.example")!, path: "/b/φωτό +1.png", query: [("uploadId", "a/b=="), ("partNumber", "2")], hash: "x")
        check("upload: names in any script and the marks in an upload's ID are written as the signature counts them",
              q?.url?.absoluteString == "https://h.example/b/%CF%86%CF%89%CF%84%CF%8C%20%2B1.png?partNumber=2&uploadId=a%2Fb%3D%3D", q?.url?.absoluteString ?? "nil")

        var amazon = UploadPlace(); amazon.kind = .s3; amazon.bucket = "b"; amazon.region = " "
        let cleared = amazon.clean.region; amazon.region = "auto"
        let r2s = amazon.clean.region; amazon.server = "https://s3.example.com"
        check("upload: Amazon always has a region it knows, another service keeps its own", cleared == "us-east-1" && r2s == "us-east-1" && amazon.clean.region == "auto", "\(cleared) \(r2s) \(amazon.clean.region)")

        // Names.
        check("upload: a key is the folder, what was added and the way down, and never climbs out",
              UploadNames.key(["backup", "Site", "img/../a.png"]) == "backup/Site/img/a.png" && UploadNames.key(["", "/x/", ""]) == "x", UploadNames.key(["backup", "Site", "img/../a.png"]))
        check("upload: a name is composed, as other systems write it", UploadNames.key(["e\u{301}"]).unicodeScalars.count == 1, "")
        let b = UploadNames.beside("backup/v1.2/plan.pdf", 0), n = UploadNames.beside("backup/v1.2/README", 0), h = UploadNames.beside("a/.env", 0)
        check("upload: another version goes beside the first, under its date",
              b.hasPrefix("backup/v1.2/plan (") && b.hasSuffix(").pdf") && n.hasPrefix("backup/v1.2/README (") && h.hasPrefix("a/.env (") && UploadNames.beside("a/.env", 0) == h, "\(b) \(n) \(h)")

        // Parts.
        let gb: Int64 = 1 << 30
        let fits = [9 << 20, gb, 70 * gb, 500 * gb, 5_000 * gb].allSatisfy { s in let p = Int64(UploadNames.part(s)); return p >= 8 << 20 && p % (1 << 20) == 0 && (s + p - 1) / p <= 10_000 }
        check("upload: every size fits in 10,000 parts of whole megabytes", fits && UploadNames.part(gb) == 8 << 20, "\(UploadNames.part(500 * gb))")
        var f = UploadFile(path: "a", size: 20 << 20); f.part = 8 << 20; f.parts = [1: "x", 3: "y"]
        check("upload: what arrived is counted, the last part by its own size", f.kept == 12 << 20, "\(f.kept)")
        f.done = true
        check("upload: a finished file counts whole", f.kept == 20 << 20, "\(f.kept)")
        f.done = false; f.over()
        check("upload: and one begun again from nothing", f.kept == 0 && f.upload == nil, "\(f.kept)")

        // Drive's links.
        let id = "1AbC_dEf-GhIjKlMnOp"
        check("upload: a Drive folder is read from any of its links",
              ["https://drive.google.com/drive/folders/\(id)?usp=sharing", "https://drive.google.com/drive/u/1/folders/\(id)", "https://drive.google.com/open?id=\(id)", id].allSatisfy { UploadNames.driveFolder($0) == id }
              && UploadNames.driveFolder("") == "root" && UploadNames.driveFolder("https://drive.google.com/drive/my-drive") == "root" && UploadNames.driveFolder("https://example.com/x") == nil, "")
        check("upload: Google's answer is taken only with our own mark in it",
              DriveSignIn.code("GET /?state=s1&code=4%2FabC HTTP/1.1\r\nHost: x", state: "s1") == .success("4/abC") && DriveSignIn.code("GET /?state=other&code=4 HTTP/1.1", state: "s1") == nil
              && DriveSignIn.code("GET /favicon.ico HTTP/1.1", state: "s1") == nil && DriveSignIn.code("GET /?state=s1&error=access_denied HTTP/1.1", state: "s1") == .failure(.plain("You didn't allow it")), "")

        // Where files may go.
        check("upload: only to https, or to this Mac", UploadPlace.address("http://example.com") == nil && UploadPlace.address("ftp://example.com") == nil && UploadPlace.address("https://example.com/a")?.host == "example.com"
              && UploadPlace.address("example.com")?.scheme == "https" && UploadPlace.address("http://127.0.0.1:9")?.port == 9, "")
        var p = UploadPlace(); p.server = String(repeating: "0a", count: 16); p.bucket = "b"
        let r2 = p.origin?.absoluteString
        p.server = "x.eu.r2.cloudflarestorage.com"
        let eu = p.origin?.absoluteString
        p.server = "my account"
        check("upload: R2 by its account ID or its address", r2 == "https://0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a.r2.cloudflarestorage.com" && eu == "https://x.eu.r2.cloudflarestorage.com" && p.origin == nil && p.whereTo == "b/backup", "\(r2 ?? "nil")")
        check("upload: the saved record holds no secret", !String(decoding: (try? JSONEncoder().encode(p)) ?? Data(), as: UTF8.self).lowercased().contains("secret"), "")

        // Again, or not.
        func again(_ e: Error, _ n: Int = 0, down: Bool = false) -> Bool { UploadTrouble.again(e, attempt: n, down: down) != nil }
        check("upload: a lost network is waited for, a busy server asked again, a no is a no",
              again(URLError(.notConnectedToInternet), 500) && again(UploadTrouble.refused(503, "SlowDown", nil)) && !again(UploadTrouble.refused(503, "", nil), 10) && !again(UploadTrouble.refused(403, "AccessDenied", nil))
              && !again(URLError(.serverCertificateUntrusted)) && again(URLError(.cannotFindHost)) && !again(URLError(.cannotFindHost), 10) && again(URLError(.cannotFindHost), 10, down: true), "")
        check("upload: the server's own wait is kept", UploadTrouble.again(UploadTrouble.refused(429, "", 42), attempt: 0, down: false)?.wait == 42, "")

        // The pace, and the words.
        var pace = UploadPace()
        let none = pace.speed
        for s in 0...20 { pace.add(Int64(s) * 1_000_000, at: Double(s)) }
        check("upload: the pace is that of the last seconds", none == 0 && pace.speed == 1_000_000, "\(pace.speed)")
        pace.add(5_000_000, at: 21)
        check("upload: a piece sent again never makes it negative", pace.speed == 0, "\(pace.speed)")
        var s = UploadMeter.Shown(job: UUID(), state: .running, name: "film.mov", sent: 50_000_000, total: 200_000_000, speed: 2_000_000)
        let w = UploadWords.pace(s) ?? ""
        check("upload: in words, with what is left", w == "2 MB/s · 1m left" && UploadWords.percent(s) == "25%" && UploadWords.pace(s, short: true) == "2 MB/s", w)
        let least = UploadWords.left(s) ?? ""
        s.speed = 0
        check("upload: the narrowest row says what is left, and never that it starts midway", least == "1m left" && UploadWords.left(s) == nil && UploadWords.state(s) == "Uploading", "\(least), \(UploadWords.state(s))")
        s.speed = 2_000_000
        s.sent = 199_999_999
        check("upload: never 100% before it is there", UploadWords.percent(s) == "99%", UploadWords.percent(s))
        s.state = .done
        check("upload: and then it is", UploadWords.percent(s) == "100%" && UploadWords.state(s).hasPrefix("Uploaded"), "")

        // The list on the disk, and what a folder holds.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cc-uploads-\(UUID().uuidString.prefix(6))")
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("in/deep"), withIntermediateDirectories: true)
        for (n, c) in [("a.txt", 3), ("in/deep/β.bin", 5), (".hidden", 1), (".DS_Store", 9)] { try? Data(count: c).write(to: dir.appendingPathComponent(n)) }
        try? FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("link"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        let list = UploadCenter.list(dir.path, isFolder: true)
        check("upload: a folder is all its files, hidden ones too, without links and the Finder's notes",
              list.map { $0.path.precomposedStringWithCanonicalMapping } == [".hidden", "a.txt", "in/deep/β.bin"] && list.map(\.size) == [1, 3, 5], "\(list.map(\.path))")
        let other = dir.path.hasPrefix("/var/") ? "/private" + dir.path : dir.path
        check("upload: and the same by the folder's other name", UploadCenter.list(other, isFolder: true) == list, other)
        let file = dir.appendingPathComponent("uploads.json")
        let one = UploadCenter(file: file)
        _ = one.keep(p, secret: nil)
        one.flush()
        let two = UploadCenter(file: file), mode = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.posixPermissions] as? Int
        check("upload: the places are read back, from a file only you can read", two.places == [p] && two.place?.id == p.id && mode == 0o600, "\(two.places.count) \(mode ?? 0)")
        try? Data("{broken".utf8).write(to: file)
        let three = UploadCenter(file: file)
        check("upload: a list that can't be read is kept aside, not written over",
              three.places.isEmpty && (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.contains { $0.hasPrefix("uploads.unread-") } == true, "")
    }
}

/// `--uploads …`, from a shell: connects a place, sends files and says how it goes. The key's ID and its secret come in the
/// environment (COWORKER_UPLOAD_KEY, COWORKER_UPLOAD_SECRET), never on the command line, where every program can read them.
///
///     --uploads connect kind=r2 server=<account ID> bucket=… folder=backup name=R2 [make]
///     --uploads send <file or folder>… [stop=<percent>]      (stop: ends there, as a crash would, to go on with `resume`)
///     --uploads resume | list
@MainActor
enum UploadCheck {
    static let flag = "--uploads"

    /// Before there is an app: no window, no Dock icon, and no chat is read.
    static func serve() -> Never {
        let all = CommandLine.arguments
        run(Array(all[(all.firstIndex(of: flag)! + 1)...]))
        while true { RunLoop.main.run(mode: .default, before: .distantFuture) }
    }

    private static func run(_ args: [String]) {
        setvbuf(stdout, nil, _IOLBF, 0)
        // Two programs with the same list would write over each other's. An app from before uploads knows nothing of it.
        if !Lifecycle.ownsData, ProcessInfo.processInfo.environment["COWORKER_UPLOADS_ANYWAY"] != "1" { print("Quit \(AppInfo.name) first, or use its window."); exit(2) }
        let said = Dictionary(args.dropFirst().compactMap { a in a.firstIndex(of: "=").map { (String(a[..<$0]), String(a[a.index(after: $0)...])) } }, uniquingKeysWith: { $1 })
        let c = UploadCenter.shared, env = ProcessInfo.processInfo.environment
        Task {
            switch args.first {
            case "connect":
                var p = c.places.first { $0.name == said["name"] } ?? UploadPlace()
                p.kind = said["kind"].flatMap(UploadPlace.Kind.init(rawValue:)) ?? p.kind
                p.name = said["name"] ?? p.kind.title; p.server = said["server"] ?? p.server; p.bucket = said["bucket"] ?? p.bucket
                p.region = said["region"] ?? (p.kind == .s3 ? "us-east-1" : "auto"); p.folder = said["folder"] ?? p.folder
                p.link = said["link"] ?? p.link; p.method = said["method"] ?? p.method; p.header = said["header"] ?? p.header
                p.keyId = env["COWORKER_UPLOAD_KEY"] ?? p.keyId
                do {
                    let s = env["COWORKER_UPLOAD_SECRET"] ?? ""
                    try await UploadCenter.connect(p, secret: s, make: args.contains("make"))
                    guard c.keep(p, secret: args.contains("unsaved") ? nil : s) else { throw UploadTrouble.plain("The Keychain didn't take the secret") }
                    c.flush(); print("connected: \(p.name), \(p.whereTo)"); exit(0)
                } catch { print("not connected: \(error.localizedDescription)"); exit(1) }
            case "send", "resume":
                if args.first == "send" { c.add(args.dropFirst().filter { !$0.hasPrefix("stop=") }.map { URL(fileURLWithPath: $0) }) } else { c.start(); c.jobs.filter { $0.state == .failed || $0.state == .paused }.forEach { c.resume($0.id) } }
                let stop = said["stop"].flatMap(Double.init), began = Date()
                var last = ""
                while c.jobs.contains(where: \.active) {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    if let s = UploadMeter.shared.shown, s.state == .running {
                        let line = "\(UploadWords.percent(s))  \(UploadWords.bytes(s.sent)) of \(UploadWords.bytes(s.total))  \(UploadWords.pace(s) ?? UploadWords.state(s))" + (s.files > 1 ? "  \(s.filesDone)/\(s.files) files" : "") + "  \(s.name)"
                        if line != last { print(line); last = line }
                        if let stop, s.fraction * 100 >= stop { c.flush(); print("ended at \(UploadWords.percent(s)), as in a crash"); kill(getpid(), SIGKILL) }
                    }
                }
                c.flush()
                for j in c.jobs { print("\(j.state.rawValue): \(j.name), \(UploadWords.about(j)), as \(j.firstKey ?? "")") }
                print(String(format: "%.1f s", Date().timeIntervalSince(began)))
                exit(c.jobs.allSatisfy { $0.state == .done } ? 0 : 1)
            default:
                for p in c.places { print("place: \(p.name), \(p.kind.title), \(p.whereTo), secret \(p.secret.isEmpty ? "missing" : "kept")") }
                for j in c.jobs { print("\(j.state.rawValue): \(j.name), \(UploadWords.about(j))") }
                exit(0)
            }
        }
    }
}
