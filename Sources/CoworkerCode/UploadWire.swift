import Foundation
import CryptoKit
import UniformTypeIdentifiers

// How a file travels to where it is kept (Uploads.swift has the list and the queue, UploadsView.swift what is seen of it).
//
//   R2, S3   multipart upload, four parts at a time, each signed here (Signature Version 4) with the hash of its bytes
//   Drive    a resumable session: one piece after the other, and Google says up to where it has them
//   API      tus (the open protocol for resumable uploads) when the address speaks it, else one PUT or POST a file
//
// What has arrived is written down after every piece, so a quit, a crash or a lost network costs the pieces that were on
// their way and nothing else. Nothing at the destination is ever overwritten: the same file is skipped, a changed one is kept
// beside the old one under a name with its date.

// MARK: - Where things go

/// A place files are uploaded to. Its secret is in the Keychain, never in this record.
struct UploadPlace: Codable, Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case r2, s3, drive, link
        var id: String { rawValue }
        var title: String {
            switch self { case .r2: return "Cloudflare R2"; case .s3: return "Amazon S3"; case .drive: return "Google Drive"; case .link: return "API link" }
        }
        var symbol: String {
            switch self { case .r2: return "cloud"; case .s3: return "shippingbox"; case .drive: return "triangle"; case .link: return "link" }
        }
    }
    var id = UUID()
    var name = ""
    var kind = Kind.r2
    /// R2: the account ID. S3: empty for Amazon, or the address of another service that speaks S3.
    var server = ""
    var region = "auto"
    var bucket = ""
    /// The folder in the bucket everything goes into.
    var folder = "backup"
    /// The access key's ID (S3, R2) or the OAuth client's ID (Drive). Not a secret.
    var keyId = ""
    /// Drive: the folder's link. API: the address, with {name} where a file's name goes.
    var link = ""
    /// API: PUT or POST, and the header its key goes in.
    var method = "PUT"
    var header = "Authorization"

    var secretName: String { "upload:" + id.uuidString }

    /// As it is kept: without the blanks a paste brings along, and never without a name.
    var clean: UploadPlace {
        var p = self
        for k in [\UploadPlace.name, \.server, \.region, \.bucket, \.keyId, \.link, \.header] { p[keyPath: k] = p[keyPath: k].trimmed }
        p.folder = UploadNames.key([p.folder.trimmed])
        // Amazon has no region without a name, and none called "auto": that is R2's.
        if p.kind == .s3, p.region.isEmpty || (p.region == "auto" && p.server.isEmpty) { p.region = "us-east-1" }
        if p.name.isEmpty { p.name = p.kind.title }
        return p
    }

    /// The environment of a check run from a shell. The app as people run it has none: nothing outside it can change where files go.
    static let shell: [String: String] = CommandLine.arguments.contains { ["--uploads", "--look-shots"].contains($0) } ? ProcessInfo.processInfo.environment : [:]

    /// The access key, the header's value or Drive's sign-in. A check from a shell gives it in the environment instead.
    var secret: String {
        if let s = Self.shell["COWORKER_UPLOAD_SECRET"], !s.isEmpty { return s }
        return SecretStore.get(secretName) ?? ""
    }

    /// "polyamorous-backup/backup", as it is said beside the name.
    var whereTo: String {
        switch kind {
        case .r2, .s3: return folder.isEmpty ? bucket : bucket + "/" + folder
        case .drive: return "Google Drive"
        case .link: return URL(string: link.replacingOccurrences(of: "{name}", with: "name"))?.host ?? "API"
        }
    }

    /// The server's address without the bucket. nil: what was typed is no address.
    var origin: URL? {
        let typed = server.trimmed
        switch kind {
        case .r2:
            if typed.contains(".") { return Self.address(typed) }
            guard typed.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil else { return nil }
            return URL(string: "https://\(typed).r2.cloudflarestorage.com")
        case .s3:
            return typed.isEmpty ? URL(string: "https://s3.\(region).amazonaws.com") : Self.address(typed)
        case .drive, .link: return nil
        }
    }

    /// An address files may be sent to: https, or this Mac itself.
    static func address(_ typed: String) -> URL? {
        guard let u = URL(string: typed.contains("://") ? typed : "https://" + typed), let host = u.host, !host.isEmpty else { return nil }
        guard u.scheme == "https" || u.scheme == "http" && ["127.0.0.1", "localhost", "::1"].contains(host) else { return nil }
        return u
    }
}

// MARK: - What goes wrong

enum UploadTrouble: LocalizedError, Equatable {
    /// The server said no: its status, its own code ("AccessDenied") and how long it asks to wait.
    case refused(Int, String, Double?)
    /// The file is not the one the upload began with.
    case changed
    /// What is there is not what was sent.
    case broken(String)
    /// The file can't be read. The rest of a folder goes on.
    case unreadable(String)
    case plain(String)

    var errorDescription: String? {
        switch self {
        case .refused(_, "InvalidAccessKeyId", _), .refused(_, "SignatureDoesNotMatch", _): return "The access key or its secret is wrong"
        case .refused(_, "NoSuchBucket", _): return "There is no bucket of that name"
        case .refused(_, "RequestTimeTooSkewed", _): return "This Mac's clock is wrong"
        case .refused(401, _, _): return "The key or the sign-in was not accepted"
        case .refused(403, _, _): return "This key may not write there"
        case .refused(let s, let c, _): return c.isEmpty ? "The server answered \(s)" : "The server answered \(s) (\(c.clipped(80)))"
        case .changed: return "The file changed while it was being uploaded"
        case .broken(let n): return "\(n) did not arrive whole"
        case .unreadable(let n): return "\(n) can't be read"
        case .plain(let s): return s
        }
    }

    /// Whether to try once more after `e`, how long to wait first, and what to say meanwhile. nil: it would only fail again.
    static func again(_ e: Error, attempt: Int, down: Bool) -> (wait: Double, note: String)? {
        let pause = min(30, pow(2, Double(min(attempt, 6))))
        if let u = e as? URLError {
            switch u.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff, .callIsActive:
                return (pause, "Waiting for the network")
            case .timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed, .badServerResponse, .cannotParseResponse, .resourceUnavailable:
                return down || attempt < 10 ? (pause, down ? "Waiting for the network" : "No answer, trying again") : nil
            default: return nil
            }
        }
        if case UploadTrouble.refused(let status, _, let asked) = e, [408, 425, 429, 500, 502, 503, 504].contains(status), attempt < 10 {
            return (min(300, max(pause, asked ?? 0)), "The server is busy, trying again")
        }
        return nil
    }
}

// MARK: - The wire

struct UploadReply {
    let status: Int
    let http: HTTPURLResponse
    let body: Data
    func header(_ n: String) -> String? { http.value(forHTTPHeaderField: n) }
    var text: String { String(decoding: body.prefix(200_000), as: UTF8.self) }

    /// The first value of an XML tag, as in `<Code>NoSuchKey</Code>`.
    func tag(_ n: String) -> String? { Self.tags(n, in: text).first }
    static func tags(_ n: String, in s: String) -> [String] {
        guard let r = try? NSRegularExpression(pattern: "<\(n)>(.*?)</\(n)>", options: .dotMatchesLineSeparators) else { return [] }
        let ns = s as NSString
        return r.matches(in: s, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(with: $0.range(at: 1)).replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#34;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
        }
    }

    /// What the server gives as the reason: S3's code, or Google's.
    var trouble: UploadTrouble {
        var code = tag("Code") ?? ""
        if code.isEmpty, let j = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            if let e = j["error"] as? [String: Any] {
                code = (e["errors"] as? [[String: Any]])?.first?["reason"] as? String ?? e["message"] as? String ?? ""
            } else { code = j["error"] as? String ?? "" }
        }
        // Google says "slow down" with a 403.
        let slow = ["rateLimitExceeded", "userRateLimitExceeded", "backendError"].contains(code)
        return .refused(slow ? 429 : status, code, header("Retry-After").flatMap(Double.init))
    }
}

enum UploadWire {
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 120
        c.timeoutIntervalForResource = 7 * 86_400
        c.httpMaximumConnectionsPerHost = 8
        c.httpCookieStorage = nil
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    /// Counts the bytes as they leave. A redirect is not followed: files and keys go where they were sent and nowhere else.
    private final class Watch: NSObject, URLSessionTaskDelegate {
        let sent: ((Int64) -> Void)?
        init(_ sent: ((Int64) -> Void)?) { self.sent = sent }
        func urlSession(_ s: URLSession, task: URLSessionTask, didSendBodyData n: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) { sent?(totalBytesSent) }
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest) async -> URLRequest? { nil }
    }

    static func send(_ r: URLRequest, _ body: Data? = nil, file: URL? = nil, sent: ((Int64) -> Void)? = nil) async throws -> UploadReply {
        let watch = Watch(sent), got: (Data, URLResponse)
        if let file { got = try await session.upload(for: r, fromFile: file, delegate: watch) }
        else if let body { got = try await session.upload(for: r, from: body, delegate: watch) }
        else { got = try await session.data(for: r, delegate: watch) }
        guard let http = got.1 as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return UploadReply(status: http.statusCode, http: http, body: got.0)
    }

    /// `width` of them at a time. The first that fails stops the others.
    static func lanes<T>(_ all: [T], _ width: Int, _ work: @escaping (T) async throws -> Void) async throws {
        try await withThrowingTaskGroup(of: Void.self) { g in
            var rest = all.makeIterator()
            for _ in 0..<width { if let x = rest.next() { g.addTask { try await work(x) } } }
            while try await g.next() != nil { if let x = rest.next() { g.addTask { try await work(x) } } }
        }
    }
}

// MARK: - Signature Version 4

/// Signs a request to S3 or R2. The secret stays on this Mac: only what it signs is sent.
struct S3Signer {
    var keyId: String, secret: String, region: String

    static func hex<S: Sequence>(_ b: S) -> String where S.Element == UInt8 { b.map { String(format: "%02x", $0) }.joined() }
    static func sha256(_ d: Data) -> String { hex(SHA256.hash(data: d)) }

    /// RFC 3986, as Amazon counts it: everything but letters, digits and -._~ is written as %XX.
    static func encode(_ s: String, slash: Bool = false) -> String {
        var out = ""
        for b in s.utf8 {
            switch b {
            case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E: out.unicodeScalars.append(Unicode.Scalar(b))
            case 0x2F where slash: out += "/"
            default: out += String(format: "%%%02X", b)
            }
        }
        return out
    }

    private static let stamps: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f
    }()

    func request(_ method: String, _ origin: URL, path: String, query: [(String, String)] = [], headers: [String: String] = [:], hash: String, now: Date = Date()) -> URLRequest? {
        let stamp = Self.stamps.string(from: now), day = String(stamp.prefix(8))
        let where_ = Self.encode(path, slash: true)
        let asked = query.map { (Self.encode($0.0), Self.encode($0.1)) }.sorted { $0 < $1 }.map { $0.0 + "=" + $0.1 }.joined(separator: "&")
        guard let host = origin.host, let url = URL(string: "\(origin.scheme ?? "https")://\(host)\(origin.port.map { ":\($0)" } ?? "")\(where_)\(asked.isEmpty ? "" : "?" + asked)") else { return nil }
        var all: [String: String] = ["host": host + (origin.port.map { ":\($0)" } ?? ""), "x-amz-content-sha256": hash, "x-amz-date": stamp]
        for (k, v) in headers { all[k.lowercased()] = v.trimmed }
        let names = all.keys.sorted(), signed = names.joined(separator: ";")
        let canonical = [method, where_, asked, names.map { "\($0):\(all[$0]!)\n" }.joined(), signed, hash].joined(separator: "\n")
        let scope = "\(day)/\(region)/s3/aws4_request"
        let text = ["AWS4-HMAC-SHA256", stamp, scope, Self.sha256(Data(canonical.utf8))].joined(separator: "\n")
        var key = SymmetricKey(data: Data(("AWS4" + secret).utf8))
        for step in [day, region, "s3", "aws4_request"] { key = SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data(step.utf8), using: key))) }
        let signature = Self.hex(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key))
        var r = URLRequest(url: url)
        r.httpMethod = method
        for (k, v) in all where k != "host" { r.setValue(v, forHTTPHeaderField: k) }
        // Packed on the way, a file's length would be the packed one.
        r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        r.setValue("AWS4-HMAC-SHA256 Credential=\(keyId)/\(scope),SignedHeaders=\(signed),Signature=\(signature)", forHTTPHeaderField: "Authorization")
        return r
    }
}

/// What is asked of a bucket.
struct S3Bucket {
    let origin: URL, bucket: String, signer: S3Signer

    init(_ p: UploadPlace, secret: String) throws {
        guard let o = p.origin else { throw UploadTrouble.plain(p.kind == .r2 ? "The account ID is 32 letters and digits, from R2's page" : "That is no https address") }
        guard !p.bucket.isEmpty, !p.keyId.isEmpty, !secret.isEmpty else { throw UploadTrouble.plain("The bucket, the access key or its secret is missing") }
        origin = o; bucket = p.bucket
        signer = S3Signer(keyId: p.keyId, secret: secret, region: p.kind == .r2 ? "auto" : p.region)
    }

    private func ask(_ method: String, _ key: String?, _ query: [(String, String)] = [], headers: [String: String] = [:], body: Data? = nil, sent: ((Int64) -> Void)? = nil) async throws -> UploadReply {
        guard let r = signer.request(method, origin, path: "/" + bucket + (key.map { "/" + $0 } ?? ""), query: query, headers: headers, hash: S3Signer.sha256(body ?? Data())) else {
            throw UploadTrouble.plain("That address can't be used")
        }
        return try await UploadWire.send(r, body, sent: sent)
    }

    /// Is it there, and may this key look into it?
    func look() async throws {
        let r = try await ask("GET", nil, [("list-type", "2"), ("max-keys", "1")])
        guard r.status == 200 else { throw r.trouble }
    }

    func makeBucket() async throws {
        // Outside its first region Amazon wants the region said again in the body.
        let far = signer.region != "auto" && signer.region != "us-east-1"
        let body = far ? Data("<CreateBucketConfiguration xmlns=\"http://s3.amazonaws.com/doc/2006-03-01/\"><LocationConstraint>\(signer.region)</LocationConstraint></CreateBucketConfiguration>".utf8) : Data()
        let r = try await ask("PUT", nil, body: body)
        guard r.status == 200 || r.tag("Code") == "BucketAlreadyOwnedByYou" else { throw r.trouble }
    }

    /// An empty object whose name ends in a slash: the folder shows in R2's and Amazon's own pages before anything is in it.
    func makeFolder(_ name: String) async throws {
        guard !name.isEmpty, try await head(name + "/") == nil else { return }
        try await put(name + "/", Data(), type: "application/x-directory", version: nil)
    }

    /// The size and version of what is under a name, nil when nothing is.
    func head(_ key: String) async throws -> (size: Int64, version: String?)? {
        let r = try await ask("HEAD", key)
        if r.status == 404 { return nil }
        guard r.status == 200 else { throw r.trouble }
        return (r.header("Content-Length").flatMap(Int64.init) ?? -1, r.header("x-amz-meta-version"))
    }

    private func about(_ type: String, _ version: String?) -> [String: String] {
        var h = ["content-type": type]
        if let version { h["x-amz-meta-version"] = version }
        return h
    }

    func put(_ key: String, _ body: Data, type: String, version: String?, sent: ((Int64) -> Void)? = nil) async throws {
        let r = try await ask("PUT", key, headers: about(type, version), body: body, sent: sent)
        guard r.status == 200 else { throw r.trouble }
    }

    func begin(_ key: String, type: String, version: String) async throws -> String {
        let r = try await ask("POST", key, [("uploads", "")], headers: about(type, version), body: Data())
        guard r.status == 200, let id = r.tag("UploadId") else { throw r.trouble }
        return id
    }

    func part(_ key: String, _ upload: String, _ n: Int, _ body: Data, sent: ((Int64) -> Void)?) async throws -> String {
        let r = try await ask("PUT", key, [("partNumber", "\(n)"), ("uploadId", upload)], body: body, sent: sent)
        guard r.status == 200, let tag = r.header("ETag") else { throw r.trouble }
        return tag
    }

    /// The parts the server has, nil when it no longer knows the upload.
    func parts(_ key: String, _ upload: String) async throws -> [Int: String]? {
        var all: [Int: String] = [:], after = "0"
        while true {
            let r = try await ask("GET", key, [("part-number-marker", after), ("uploadId", upload)])
            if r.status == 404 { return nil }
            guard r.status == 200 else { throw r.trouble }
            for p in UploadReply.tags("Part", in: r.text) {
                if let n = UploadReply.tags("PartNumber", in: p).first.flatMap({ Int($0) }), let e = UploadReply.tags("ETag", in: p).first { all[n] = e }
            }
            guard r.tag("IsTruncated") == "true", let next = r.tag("NextPartNumberMarker"), next != after else { return all }
            after = next
        }
    }

    func finish(_ key: String, _ upload: String, _ parts: [Int: String]) async throws {
        let list = parts.sorted { $0.key < $1.key }.map { "<Part><PartNumber>\($0.key)</PartNumber><ETag>\($0.value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;"))</ETag></Part>" }
        let r = try await ask("POST", key, [("uploadId", upload)], body: Data("<CompleteMultipartUpload>\(list.joined())</CompleteMultipartUpload>".utf8))
        // S3 can answer 200 and still say in the body that it failed.
        guard r.status == 200, r.tag("Code") == nil else { throw r.trouble }
    }

    /// Parts left behind cost storage until somebody clears them.
    func drop(_ key: String, _ upload: String) async { _ = try? await ask("DELETE", key, [("uploadId", upload)]) }
}

// MARK: - A file on its way

/// A file as it is on this Mac.
struct UploadSource {
    let url: URL, size: Int64, modified: Double

    init(_ url: URL) throws {
        let a = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard let a, a[.type] as? FileAttributeType == .typeRegular, FileManager.default.isReadableFile(atPath: url.path) else { throw UploadTrouble.unreadable(url.lastPathComponent) }
        self.url = url
        size = (a[.size] as? NSNumber)?.int64Value ?? 0
        modified = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
    }

    /// Says whether what is kept is this very version: its size, and when it was last changed, to the thousandth of a second.
    var version: String { "\(size)-\(Int64((modified * 1000).rounded()))" }
    var type: String { UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream" }

    func same() throws { guard let now = try? UploadSource(url), now.version == version else { throw UploadTrouble.changed } }

    func read(_ from: Int64, _ count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        guard let h = try? FileHandle(forReadingFrom: url) else { throw UploadTrouble.unreadable(url.lastPathComponent) }
        defer { try? h.close() }
        do {
            try h.seek(toOffset: UInt64(from))
            var out = Data()
            while out.count < count, let d = try h.read(upToCount: count - out.count), !d.isEmpty { out.append(d) }
            guard out.count == count else { throw UploadTrouble.changed }
            return out
        } catch let e as UploadTrouble { throw e } catch { throw UploadTrouble.unreadable(url.lastPathComponent) }
    }

    /// The whole file's MD5, read in pieces (Drive gives its own to compare).
    func md5() throws -> String {
        var h = Insecure.MD5(), at: Int64 = 0
        while at < size { let d = try read(at, Int(min(8 << 20, size - at))); h.update(data: d); at += Int64(d.count) }
        return S3Signer.hex(h.finalize())
    }
}

/// How far one file is, as it is written down.
struct UploadFile: Codable, Equatable {
    /// Under the folder that was added; empty for a single file.
    var path = ""
    var size: Int64 = 0
    var done = false
    /// The same version was there already.
    var was = false
    /// Why it was left out.
    var problem: String?
    /// The name it has (or gets) at the destination.
    var key: String?
    /// A big one under way: which version, the server's name for the upload, the size of its parts and those that arrived.
    var version: String?
    var upload: String?
    var part: Int?
    var parts: [Int: String]?
    /// Drive and tus: how many bytes arrived.
    var offset: Int64?

    /// The bytes that need not be sent again.
    var kept: Int64 {
        if done { return size }
        if let parts, let part { return parts.keys.reduce(0) { $0 + max(0, min(Int64(part), size - Int64($1 - 1) * Int64(part))) } }
        return offset ?? 0
    }
    mutating func over() { version = nil; upload = nil; part = nil; parts = nil; offset = nil }
}

/// What a mover tells the queue.
struct UploadTold {
    /// Written down at once: a piece arrived, or the file is there.
    let keep: (UploadFile) async -> Void
    /// Bytes of one piece that left this Mac, and nil when it arrived or has to be sent again.
    let moving: (UUID, Int64?) -> Void
    let note: (String?) async -> Void
    let down: () async -> Bool

    /// Until it works, or until trying again makes no sense.
    func hard<T>(_ work: () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                let r = try await work()
                if attempt > 0 { await note(nil) }
                return r
            } catch {
                if Task.isCancelled { throw CancellationError() }
                guard let next = UploadTrouble.again(error, attempt: attempt, down: await down()) else { throw error }
                attempt += 1
                await note(next.note)
                try await Task.sleep(nanoseconds: UInt64(next.wait * 1e9))
            }
        }
    }

    /// The same for a piece, whose bytes are counted while they leave.
    func piece<T>(_ work: @escaping (@escaping (Int64) -> Void) async throws -> T) async throws -> T {
        let id = UUID()
        defer { moving(id, nil) }
        return try await hard { moving(id, 0); return try await work { moving(id, $0) } }
    }
}

/// Takes one file to its place. `f` is how far it was.
protocol UploadMover {
    func move(_ s: UploadSource, _ f: UploadFile, to key: String, _ told: UploadTold) async throws
    /// Clears what an upload that is given up left at the server.
    func forget(_ f: UploadFile) async
    /// The place takes several files.
    func check(files: Int) async throws
}
extension UploadMover {
    func forget(_ f: UploadFile) async {}
    func check(files: Int) async throws {}
}

enum UploadNames {
    /// The key of a file: the folder, what was added, and the way down to it. Composed, as other systems write "ή".
    static func key(_ parts: [String]) -> String {
        parts.flatMap { $0.split(separator: "/") }.filter { $0 != "." && $0 != ".." }.joined(separator: "/").precomposedStringWithCanonicalMapping
    }

    private static let days: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss"; return f
    }()

    /// Another version of a file goes beside it: "plan (2026-12-25 14.05.12).pdf", by when it was changed. The same version
    /// gets the same name again, so it is not uploaded twice.
    static func beside(_ key: String, _ modified: Double) -> String {
        let cut = key.lastIndex(of: "/").map { key.index(after: $0) } ?? key.startIndex
        let name = String(key[cut...]), stamp = " (\(days.string(from: Date(timeIntervalSince1970: modified))))"
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return key + stamp }
        return key[..<cut] + name[..<dot] + stamp + name[dot...]
    }

    /// The size of a part: 8 MB, and more only where 9,000 of them wouldn't hold the file (S3 takes 10,000).
    static func part(_ size: Int64) -> Int {
        let mb: Int64 = 1 << 20
        return Int(max(8 * mb, ((size + 8_999) / 9_000 + mb - 1) / mb * mb))
    }

    /// A Drive folder's ID, from its link or by itself.
    static func driveFolder(_ link: String) -> String? {
        let s = link.trimmed
        for p in [#"/folders/([A-Za-z0-9_-]{10,})"#, #"[?&]id=([A-Za-z0-9_-]{10,})"#, #"^([A-Za-z0-9_-]{10,}|root)$"#] {
            guard let r = try? NSRegularExpression(pattern: p), let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let g = Range(m.range(at: 1), in: s) else { continue }
            return String(s[g])
        }
        return s.isEmpty || s.range(of: #"^https://drive\.google\.com/drive/(u/\d+/)?my-drive"#, options: .regularExpression) != nil ? "root" : nil
    }
}

// MARK: - R2 and S3

struct S3Mover: UploadMover {
    let bucket: S3Bucket
    static let small: Int64 = 8 << 20
    static let atOnce = 4

    func move(_ s: UploadSource, _ was: UploadFile, to wanted: String, _ told: UploadTold) async throws {
        var f = was
        if f.version != s.version { await forget(f); f.over(); f.key = nil }
        f.size = s.size
        if f.key == nil {
            f.key = wanted
            for name in [wanted, UploadNames.beside(wanted, s.modified)] {
                f.key = name
                guard let there = try await told.hard({ try await bucket.head(name) }) else { break }
                if there.size == s.size, there.version == s.version { f.done = true; f.was = true; await told.keep(f); return }
                // Taken by another version, and so is the name with this one's date: one that nothing has.
                if name != wanted { f.key = UploadNames.beside(wanted, Date().timeIntervalSince1970) }
            }
        }
        let key = f.key!
        if s.size <= Self.small {
            let d = try s.read(0, Int(s.size))
            try s.same()
            try await told.piece { try await bucket.put(key, d, type: s.type, version: s.version, sent: $0) }
        } else {
            try await big(s, &f, key, told)
        }
        // It is there, whole, before it says so.
        let there = try await told.hard { try await bucket.head(key) }
        guard there?.size == s.size else { throw UploadTrouble.broken(s.url.lastPathComponent) }
        f.over(); f.done = true
        await told.keep(f)
    }

    private func big(_ s: UploadSource, _ f: inout UploadFile, _ key: String, _ told: UploadTold) async throws {
        if let u = f.upload {
            // The server's list is the one that counts: a part can have arrived without us hearing of it.
            if let there = try await told.hard({ try await bucket.parts(key, u) }) { f.parts = there }
            else if let there = try await told.hard({ try await bucket.head(key) }), there.size == s.size, there.version == s.version { return }
            else { f.over() }
        }
        if f.upload == nil {
            f.version = s.version; f.part = UploadNames.part(s.size); f.parts = [:]
            f.upload = try await told.hard { try await bucket.begin(key, type: s.type, version: s.version) }
        }
        await told.keep(f)
        let upload = f.upload!, size = Int64(f.part!), count = Int((s.size + size - 1) / size)
        let book = PartBook(f, told)
        let left = (1...count).filter { f.parts?[$0] == nil }
        try await UploadWire.lanes(left, size > 64 << 20 ? 2 : Self.atOnce) { n in
            let at = Int64(n - 1) * size
            let d = try s.read(at, Int(min(size, s.size - at)))
            try s.same()
            let tag = try await told.piece { try await bucket.part(key, upload, n, d, sent: $0) }
            await book.add(n, tag)
        }
        f = await book.file
        let parts = f.parts!
        do { try await told.hard { try await bucket.finish(key, upload, parts) } }
        catch UploadTrouble.refused(404, _, _) {
            // Put together already, and the answer was lost on the way: the check after this one tells.
        }
    }

    func forget(_ f: UploadFile) async { if let u = f.upload, let k = f.key { await bucket.drop(k, u) } }

    /// The parts that arrived, written down one after the other.
    private actor PartBook {
        var file: UploadFile
        let told: UploadTold
        init(_ f: UploadFile, _ t: UploadTold) { file = f; told = t }
        func add(_ n: Int, _ tag: String) async { file.parts?[n] = tag; await told.keep(file) }
    }
}

// MARK: - Google Drive

/// Drive's sign-in, as it is kept in the Keychain.
struct DriveKeys: Codable { var refresh: String; var secret: String }

actor DriveToken {
    let clientId: String, keys: DriveKeys
    private var now: (token: String, until: Date)?
    init(_ p: UploadPlace, secret: String) throws {
        guard let k = try? JSONDecoder().decode(DriveKeys.self, from: Data(secret.utf8)) else { throw UploadTrouble.plain("Sign in to Google Drive first") }
        clientId = p.keyId; keys = k
    }

    func get(fresh: Bool = false) async throws -> String {
        if !fresh, let now, now.until > Date() { return now.token }
        let j = try await Self.ask(["client_id": clientId, "client_secret": keys.secret, "refresh_token": keys.refresh, "grant_type": "refresh_token"])
        guard let t = j["access_token"] as? String else { throw UploadTrouble.refused(401, "", nil) }
        now = (t, Date().addingTimeInterval((j["expires_in"] as? Double ?? 3600) - 120))
        return t
    }

    static func ask(_ form: [String: String]) async throws -> [String: Any] {
        var r = URLRequest(url: DriveMover.base(oauth: true).appendingPathComponent("token"))
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let a = try await UploadWire.send(r, Data(form.map { S3Signer.encode($0.key) + "=" + S3Signer.encode($0.value) }.joined(separator: "&").utf8))
        guard a.status == 200, let j = try? JSONSerialization.jsonObject(with: a.body) as? [String: Any] else {
            if case .refused(_, "invalid_grant", _) = a.trouble { throw UploadTrouble.refused(401, "", nil) }
            throw a.trouble
        }
        return j
    }
}

struct DriveMover: UploadMover {
    let root: String, token: DriveToken, folders: Folders
    /// Drive takes multiples of 256 KB.
    static let chunk = 8 << 20

    /// Google, or in a check from a shell a stand-in on this Mac.
    static func base(oauth: Bool = false) -> URL {
        if let s = UploadPlace.shell["COWORKER_DRIVE_BASE"], let u = UploadPlace.address(s) { return u }
        return URL(string: oauth ? "https://oauth2.googleapis.com" : "https://www.googleapis.com")!
    }

    init(_ p: UploadPlace, secret: String) throws {
        guard let id = UploadNames.driveFolder(p.link) else { throw UploadTrouble.plain("That is no link to a Drive folder") }
        root = id
        let t = try DriveToken(p, secret: secret)
        token = t
        folders = Folders(token: t)
    }

    static func ask(_ token: DriveToken, _ method: String, _ path: String, _ query: [String: String] = [:], json: [String: Any]? = nil, headers: [String: String] = [:]) async throws -> UploadReply {
        let q = query.map { S3Signer.encode($0.key) + "=" + S3Signer.encode($0.value) }.joined(separator: "&")
        var a: UploadReply!
        for fresh in [false, true] {
            var r = URLRequest(url: URL(string: base().absoluteString + path + (q.isEmpty ? "" : "?" + q))!)
            r.httpMethod = method
            for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
            r.setValue("Bearer " + (try await token.get(fresh: fresh)), forHTTPHeaderField: "Authorization")
            if json != nil { r.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type") }
            a = try await UploadWire.send(r, try json.map { try JSONSerialization.data(withJSONObject: $0) })
            if a.status != 401 { break }
        }
        return a
    }

    static func find(_ token: DriveToken, _ name: String, in parent: String, folder: Bool) async throws -> [[String: Any]] {
        let n = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        let r = try await ask(token, "GET", "/drive/v3/files", ["q": "name = '\(n)' and '\(parent)' in parents and trashed = false and mimeType \(folder ? "=" : "!=") 'application/vnd.google-apps.folder'",
                                                               "fields": "files(id,size,appProperties)", "pageSize": "100", "supportsAllDrives": "true", "includeItemsFromAllDrives": "true"])
        guard r.status == 200, let j = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any] else { throw r.trouble }
        return j["files"] as? [[String: Any]] ?? []
    }

    /// The folders on the way to a file, each looked for or made once, however many files ask at the same time.
    actor Folders {
        let token: DriveToken
        private var known: [String: Task<String, Error>] = [:]
        init(token: DriveToken) { self.token = token }

        func id(_ path: [String], under root: String, _ told: UploadTold) async throws -> String {
            guard let name = path.last else { return root }
            let k = path.joined(separator: "/")
            if let t = known[k] { return try await t.value }
            let t = Task { () throws -> String in
                let parent = try await self.id(Array(path.dropLast()), under: root, told), token = self.token
                return try await told.hard {
                    if let id = try await DriveMover.find(token, name, in: parent, folder: true).first?["id"] as? String { return id }
                    let r = try await DriveMover.ask(token, "POST", "/drive/v3/files", ["supportsAllDrives": "true", "fields": "id"],
                                                     json: ["name": name, "mimeType": "application/vnd.google-apps.folder", "parents": [parent]])
                    guard r.status == 200, let j = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any], let id = j["id"] as? String else { throw r.trouble }
                    return id
                }
            }
            known[k] = t
            do { return try await t.value } catch { known[k] = nil; throw error }
        }
    }

    func move(_ s: UploadSource, _ was: UploadFile, to key: String, _ told: UploadTold) async throws {
        var f = was
        if f.version != s.version { f.over() }
        f.size = s.size; f.key = key
        let steps = key.split(separator: "/").map(String.init), name = steps.last ?? s.url.lastPathComponent
        // Drive keeps two files of one name side by side, so another version needs no other name.
        let version = s.version
        if f.upload == nil {
            let parent = try await folders.id(Array(steps.dropLast()), under: root, told), token = token
            let there = try await told.hard { try await Self.find(token, name, in: parent, folder: false) }
            if there.contains(where: { ($0["appProperties"] as? [String: Any])?["version"] as? String == version && $0["size"] as? String == "\(s.size)" }) { f.done = true; f.was = true; await told.keep(f); return }
            f.upload = try await told.hard {
                let r = try await Self.ask(token, "POST", "/upload/drive/v3/files", ["uploadType": "resumable", "supportsAllDrives": "true", "fields": "id,size,md5Checksum"],
                                           json: ["name": name, "parents": [parent], "appProperties": ["version": version]],
                                           headers: ["X-Upload-Content-Type": s.type, "X-Upload-Content-Length": "\(s.size)"])
                guard r.status == 200, let u = r.header("Location") else { throw r.trouble }
                return u
            }
            f.version = version; f.offset = 0
            await told.keep(f)
        } else {
            // Up to where Google has it.
            let u = f.upload!, size = s.size
            let r = try await told.hard { try await Self.piece(u, Data(), "bytes */\(size)", nil) }
            if r.status == 404 || r.status == 410 { f.over(); await told.keep(f); return try await move(s, f, to: key, told) }
            if r.status != 308 { return try await finish(r, s, &f, told) }
            f.offset = Self.has(r)
            await told.keep(f)
        }
        while true {
            let at = f.offset ?? 0, n = Int(min(Int64(Self.chunk), s.size - at)), u = f.upload!, size = s.size
            let d = try s.read(at, n)
            try s.same()
            var broken = false
            let r = try await told.piece { sent in
                // After a break Google may have some of it: it says up to where, and the next piece begins there.
                if broken { let now = try await Self.piece(u, Data(), "bytes */\(size)", nil); if now.status != 308 || Self.has(now) != at { return now } }
                broken = true
                return try await Self.piece(u, d, n == 0 ? "bytes */\(size)" : "bytes \(at)-\(at + Int64(n) - 1)/\(size)", sent)
            }
            if r.status != 308 { return try await finish(r, s, &f, told) }
            f.offset = Self.has(r)
            await told.keep(f)
        }
    }

    private static func piece(_ upload: String, _ d: Data, _ range: String, _ sent: ((Int64) -> Void)?) async throws -> UploadReply {
        guard let u = URL(string: upload) else { throw UploadTrouble.plain("Drive gave no address") }
        var r = URLRequest(url: u)
        r.httpMethod = "PUT"
        r.setValue(range, forHTTPHeaderField: "Content-Range")
        let a = try await UploadWire.send(r, d, sent: sent)
        if [429, 500, 502, 503, 504].contains(a.status) { throw a.trouble }
        return a
    }

    /// "bytes=0-524287": it has 524,288 of them. No such line: none.
    static func has(_ r: UploadReply) -> Int64 { r.header("Range").flatMap { $0.split(separator: "-").last }.flatMap { Int64($0) }.map { $0 + 1 } ?? 0 }

    private func finish(_ r: UploadReply, _ s: UploadSource, _ f: inout UploadFile, _ told: UploadTold) async throws {
        guard r.status == 200 || r.status == 201 else { throw r.trouble }
        let j = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any]
        if let theirs = j?["md5Checksum"] as? String, theirs != (try s.md5()) {
            // The damaged one, just made by us, would be taken for this file the next time: it goes, and the file is sent again.
            if let id = j?["id"] as? String { let token = token; _ = try await told.hard { try await Self.ask(token, "DELETE", "/drive/v3/files/" + id, ["supportsAllDrives": "true"]) } }
            f.over()
            await told.keep(f)
            throw UploadTrouble.broken(s.url.lastPathComponent)
        }
        f.over(); f.done = true
        await told.keep(f)
    }
}

// MARK: - An API

struct LinkMover: UploadMover {
    let place: UploadPlace, secret: String
    private let speaks = Speaks()

    init(_ p: UploadPlace, secret: String) throws {
        guard UploadPlace.address(p.link.replacingOccurrences(of: "{name}", with: "name").trimmed) != nil else { throw UploadTrouble.plain("That is no https address") }
        place = p; self.secret = secret
    }

    private func address(_ key: String) throws -> URL {
        guard let u = UploadPlace.address(place.link.trimmed.replacingOccurrences(of: "{name}", with: S3Signer.encode(key, slash: true))) else { throw UploadTrouble.plain("That address can't be used") }
        return u
    }

    private func request(_ method: String, _ u: URL, _ headers: [String: String] = [:]) -> URLRequest {
        var r = URLRequest(url: u)
        r.httpMethod = method
        if !secret.isEmpty, !place.header.isEmpty { r.setValue(secret, forHTTPHeaderField: place.header) }
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        return r
    }

    /// Whether the address speaks tus, asked once.
    private actor Speaks {
        var known: Bool?
        func set(_ v: Bool) { known = v }
    }
    func tus(_ told: UploadTold? = nil) async throws -> Bool {
        if let k = await speaks.known { return k }
        // An address with the file's name in it is one address per file: never tus, which makes its own.
        guard !place.link.contains("{name}") else { await speaks.set(false); return false }
        let r = request("OPTIONS", try address("name"), ["Tus-Resumable": "1.0.0"])
        let a: UploadReply
        if let told { a = try await told.hard { try await UploadWire.send(r) } } else { a = try await UploadWire.send(r) }
        let yes = a.header("Tus-Version")?.contains("1.0.0") == true && a.header("Tus-Extension")?.contains("creation") == true
        await speaks.set(yes)
        return yes
    }

    func check(files: Int) async throws {
        guard files > 1, place.method == "PUT", !place.link.contains("{name}"), try await !tus() else { return }
        // Each would take the place of the one before.
        throw UploadTrouble.plain("This address takes one file. Put {name} in it where a file's name goes")
    }

    func move(_ s: UploadSource, _ was: UploadFile, to key: String, _ told: UploadTold) async throws {
        var f = was
        f.size = s.size; f.key = key
        if try await tus(told) { return try await resumable(s, f, key, told) }
        // In one go: an address that speaks no tus can't say what it has, so a break starts the file again.
        let r = request(place.method, try address(key), ["Content-Type": s.type, "X-File-Name": S3Signer.encode(key, slash: true)])
        let a = try await told.piece { sent in
            let a = try await UploadWire.send(r, file: s.url, sent: sent)
            guard (200..<300).contains(a.status) else { throw a.trouble }
            return a
        }
        _ = a
        try s.same()
        f.over(); f.done = true
        await told.keep(f)
    }

    private func resumable(_ s: UploadSource, _ was: UploadFile, _ key: String, _ told: UploadTold) async throws {
        var f = was
        let said = ["Tus-Resumable": "1.0.0"]
        if f.version != s.version { f.over() }
        if let u = f.upload.flatMap(URL.init(string:)) {
            let r = request("HEAD", u, said)
            let a = try await told.hard { let a = try await UploadWire.send(r); if a.status >= 500 { throw a.trouble }; return a }
            if (200..<300).contains(a.status), let at = a.header("Upload-Offset").flatMap(Int64.init), at <= s.size { f.offset = at } else { f.over() }
        }
        if f.upload == nil {
            let at = try address(key), name = Data(key.utf8).base64EncodedString(), type = Data(s.type.utf8).base64EncodedString()
            let r = request("POST", at, said.merging(["Upload-Length": "\(s.size)", "Upload-Metadata": "filename \(name),filetype \(type)"]) { $1 })
            let u = try await told.hard { () throws -> URL in
                let a = try await UploadWire.send(r, Data())
                guard a.status == 201, let l = a.header("Location"), let u = URL(string: l, relativeTo: at)?.absoluteURL else { throw a.trouble }
                return u
            }
            // The key goes along with every piece, so only to the address it was given for.
            guard u.host == at.host, u.port == at.port, u.scheme == at.scheme else { throw UploadTrouble.plain("The server sent the file to another address") }
            f.upload = u.absoluteString; f.version = s.version; f.offset = 0
        }
        await told.keep(f)
        let u = URL(string: f.upload!)!
        while let at = f.offset, at < s.size {
            let d = try s.read(at, Int(min(8 << 20, s.size - at)))
            try s.same()
            let r = request("PATCH", u, said.merging(["Upload-Offset": "\(at)", "Content-Type": "application/offset+octet-stream"]) { $1 }), ask = request("HEAD", u, said)
            f.offset = try await told.piece { sent in
                let a = try await UploadWire.send(r, d, sent: sent)
                if a.status == 204, let now = a.header("Upload-Offset").flatMap(Int64.init), now > at { return now }
                // 409: it has another number of bytes than we think. It says how many.
                if a.status == 409 {
                    let h = try await UploadWire.send(ask)
                    if let now = h.header("Upload-Offset").flatMap(Int64.init), now != at, now <= s.size { return now }
                }
                throw a.trouble
            }
            await told.keep(f)
        }
        f.over(); f.done = true
        await told.keep(f)
    }
}
