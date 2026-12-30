import Foundation
import AppKit
import Network
import CryptoKit
import Security

/// Google's sign-in for an app on a computer: its page opens in the browser, and the answer comes back to an address on this Mac
/// that is there only for it (RFC 8252, with PKCE). What is kept is the refresh token, in the Keychain with the place it is for.
@MainActor
enum DriveSignIn {
    /// Files go into a folder you made yourself, which the narrower drive.file doesn't let an app see.
    static let scope = "https://www.googleapis.com/auth/drive"

    static func run(client: String, secret: String) async throws -> String {
        guard client.hasSuffix(".apps.googleusercontent.com"), !secret.isEmpty else { throw UploadTrouble.plain("The OAuth client's ID or secret is missing") }
        let verifier = random(), state = random()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let door = try Door(state: state)
        defer { door.close() }
        let back = "http://127.0.0.1:\(try await door.open())"
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [("client_id", client), ("redirect_uri", back), ("response_type", "code"), ("scope", scope), ("code_challenge", challenge),
                        ("code_challenge_method", "S256"), ("state", state), ("access_type", "offline"), ("prompt", "consent")].map { URLQueryItem(name: $0.0, value: $0.1) }
        Browsers.open(c.url!)
        let code = try await door.answer()
        let j = try await DriveToken.ask(["client_id": client, "client_secret": secret, "code": code, "code_verifier": verifier, "grant_type": "authorization_code", "redirect_uri": back])
        guard let refresh = j["refresh_token"] as? String else { throw UploadTrouble.plain("Google gave no lasting sign-in. Try again") }
        return String(decoding: try JSONEncoder().encode(DriveKeys(refresh: refresh, secret: secret)), as: UTF8.self)
    }

    private static func random() -> String {
        var b = [UInt8](repeating: 0, count: 32)
        precondition(SecRandomCopyBytes(kSecRandomDefault, b.count, &b) == errSecSuccess)
        return Data(b).base64URL
    }

    /// The code in the first line of what the browser asks for, "GET /?state=…&code=… HTTP/1.1". nil: not Google's answer to us.
    nonisolated static func code(_ request: String, state: String) -> Result<String, UploadTrouble>? {
        let line = request.split(whereSeparator: \.isNewline).first?.split(separator: " ") ?? []
        guard line.count >= 2, line[0] == "GET", let q = URLComponents(string: "http://127.0.0.1" + line[1])?.queryItems, q.first(where: { $0.name == "state" })?.value == state else { return nil }
        if let c = q.first(where: { $0.name == "code" })?.value, !c.isEmpty { return .success(c) }
        return .failure(.plain(q.first { $0.name == "error" }?.value == "access_denied" ? "You didn't allow it" : "Google said no"))
    }

    /// Listens on this Mac only, for one answer, for five minutes.
    private final class Door {
        private let listener: NWListener, state: String, queue = DispatchQueue(label: "co.humanlike.coworker-code.drive")
        private var waiting: CheckedContinuation<String, Error>?, early: Result<String, Error>?
        private var opened = false

        init(state: String) throws {
            self.state = state
            let p = NWParameters.tcp
            p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: p)
        }

        func open() async throws -> UInt16 {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<UInt16, Error>) in
                listener.stateUpdateHandler = { [self] s in
                    guard !opened else { return }
                    switch s {
                    case .ready: opened = true; c.resume(returning: listener.port?.rawValue ?? 0)
                    case .failed(let e): opened = true; c.resume(throwing: e)
                    default: break
                    }
                }
                listener.newConnectionHandler = { [weak self] in self?.take($0) }
                listener.start(queue: queue)
            }
        }

        func answer() async throws -> String {
            queue.asyncAfter(deadline: .now() + 300) { [weak self] in self?.end(.failure(UploadTrouble.plain("Nobody signed in for five minutes"))) }
            return try await withCheckedThrowingContinuation { c in queue.async { if let e = self.early { c.resume(with: e) } else { self.waiting = c } } }
        }

        func close() { listener.cancel(); listener.stateUpdateHandler = nil; listener.newConnectionHandler = nil }

        private func end(_ r: Result<String, Error>) {
            guard early == nil else { return }
            early = r
            waiting?.resume(with: r); waiting = nil
        }

        private func take(_ c: NWConnection) {
            c.start(queue: queue)
            c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] d, _, _, _ in
                guard let self, let d, let r = DriveSignIn.code(String(decoding: d, as: UTF8.self), state: self.state) else {
                    c.send(content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), completion: .contentProcessed { _ in c.cancel() })
                    return
                }
                var words = "Signed in. You can close this page.", result: Result<String, Error>
                switch r { case .success(let code): result = .success(code); case .failure(let e): result = .failure(e); words = "Not signed in. You can close this page." }
                let page = "<!doctype html><meta charset=utf-8><title>\(AppInfo.name)</title><body style=\"font:17px system-ui;margin:20vh auto;text-align:center;color-scheme:light dark\">\(words)"
                c.send(content: Data("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n\(page)".utf8), completion: .contentProcessed { _ in c.cancel() })
                self.end(result)
            }
        }
    }
}

private extension Data {
    var base64URL: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
}
