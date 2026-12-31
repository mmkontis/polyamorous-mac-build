import SwiftUI
import AVFoundation

/// The microphone and the camera for a page in the side panel's browser. A Chrome without a window has nowhere to put its question and says no
/// to every page at once, so the page's call waits here until it is answered. A page of this Mac you pressed something in gets them at once
/// (as in a reply: PageCamera.swift), a site you allowed once too; about any other a line over the page asks.
struct BrowserAsk: Equatable {
    /// One call of the page that waits.
    struct Call: Equatable { var session: String; var context: Int; var id: Int }
    var origin: String
    var site: String
    var microphone: Bool
    var camera: Bool
    var calls: [Call]
    /// macOS keeps it from the whole app: the page has had its no, and what is left is the way to the settings.
    var blocked = false

    var kinds: [String] { (microphone ? ["microphone"] : []) + (camera ? ["camera"] : []) }
    var things: String { microphone && camera ? "microphone and camera" : camera ? "camera" : "microphone" }
    var line: String { blocked ? "macOS blocks the \(things)" : "\(site) wants the \(things)" }
    /// Where the panel is too narrow for the line; the picture before it says the rest.
    var short: String { microphone && camera ? "mic and camera" : camera ? "camera" : "mic" }
    var symbol: String { microphone ? "mic.fill" : "video.fill" }
}

enum BrowserMedia {
    static let key = "browserMedia"

    /// In every page shown: its call for the microphone or the camera asks here first. When nobody hears it (a tab out of sight) it is a no.
    static let script = """
    (() => {
      const P = window.MediaDevices && MediaDevices.prototype;
      if (!P || !P.getUserMedia || window.ccMedia) return;
      const real = P.getUserMedia, waiting = new Map();
      let n = 0;
      const end = (id, yes) => { const w = waiting.get(id); if (!w) return; clearTimeout(w.late); waiting.delete(id); w.done(yes); };
      Object.defineProperty(window, 'ccMedia', { value: Object.freeze({
        heard: id => { const w = waiting.get(id); if (w) clearTimeout(w.late); }, go: id => end(id, true), no: id => end(id, false) }) });
      P.getUserMedia = function getUserMedia(wants) {
        const audio = !!(wants && wants.audio), video = !!(wants && wants.video);
        if (!audio && !video) return real.call(this, wants);
        const id = ++n;
        return new Promise(done => {
          waiting.set(id, { done, late: setTimeout(() => end(id, false), 3000) });
          try { window.ccAsks(JSON.stringify({ id, audio, video })); } catch (e) { end(id, false); }
        }).then(yes => { if (yes) return real.call(this, wants); throw new DOMException('Permission denied', 'NotAllowedError'); });
      };
    })()
    """

    /// The part of an address a permission is for. nil: a page that can have none.
    static func origin(_ address: String) -> String? {
        guard var c = URLComponents(string: address), let scheme = c.scheme?.lowercased() else { return nil }
        if scheme == "file" { return "file://" }
        guard ["http", "https"].contains(scheme), c.host?.isEmpty == false else { return nil }
        (c.path, c.query, c.fragment, c.user, c.password) = ("", nil, nil, nil, nil)
        return c.string
    }

    /// Whether you allowed a site all of this before.
    static func allowed(_ origin: String, _ kinds: [String]) -> Bool {
        let had = (UserDefaults.standard.dictionary(forKey: key)?[origin] as? [String]) ?? []
        return !kinds.isEmpty && kinds.allSatisfy(had.contains)
    }

    /// Not for files: they all have the same origin.
    static func remember(_ origin: String, _ kinds: [String]) {
        guard origin != "file://" else { return }
        var all = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        all[origin] = Array(Set(((all[origin] as? [String]) ?? []) + kinds)).sorted()
        UserDefaults.standard.set(all, forKey: key)
    }

    static func forget(_ origin: String) {
        var all = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        all[origin] = nil
        UserDefaults.standard.set(all, forKey: key)
    }

    /// macOS asks once for the whole app, Chrome in it included.
    static func macOS(_ kind: String) async -> Bool {
        let type: AVMediaType = kind == "camera" ? .video : .audio
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: type)
        default: return false
        }
    }

    static func settings(_ ask: BrowserAsk) -> URL {
        URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_" + (ask.microphone ? "Microphone" : "Camera"))!
    }
}

extension BrowserController {
    /// Listens for a page's call, in what it shows now and in what comes.
    func listenForMedia(_ session: String) async {
        guard backend == .own, let s = socket else { return }
        // Without this the way back to here is gone with the first reload.
        _ = try? await s.send("Runtime.enable", session: session, timeout: 5)
        _ = try? await s.send("Runtime.addBinding", ["name": "ccAsks"], session: session, timeout: 5)
        _ = try? await s.send("Page.addScriptToEvaluateOnNewDocument", ["source": BrowserMedia.script, "runImmediately": true], session: session, timeout: 5)
        // A page of another site inside it runs apart, and is told of by itself.
        _ = try? await s.send("Target.setAutoAttach", ["autoAttach": true, "waitForDebuggerOnStart": false, "flatten": true, "filter": [["type": "iframe"]] as [JSON]],
                              session: session, timeout: 5)
    }

    func mediaAsked(_ p: JSON, session: String, whole: Bool) {
        guard p.s("name") == "ccAsks", let context = p.n("executionContextId"), let d = p.s("payload").flatMap({ JSONText.decode($0) }),
              let id = d.n("id") else { return }
        let call = BrowserAsk.Call(session: session, context: Int(context), id: Int(id))
        let at = tabs.first { $0.id == active }?.url ?? address
        guard let origin = BrowserMedia.origin(at) else { return answer([call], "no") }
        answer([call], "heard")
        var new = BrowserAsk(origin: origin, site: ToolStyle.site(at), microphone: d["audio"] as? Bool ?? false, camera: d["video"] as? Bool ?? false, calls: [call])
        // Asked again before you answered: one line for all of it.
        if let old = ask, !old.blocked, old.origin == origin {
            new.microphone = new.microphone || old.microphone
            new.camera = new.camera || old.camera
            new.calls = old.calls + new.calls
        }
        let u = URL(string: at)
        if PageCamera.given(scheme: u?.scheme ?? "", host: u?.host ?? "", whole: whole, touched: touched) || BrowserMedia.allowed(origin, new.kinds) {
            ask = nil
            Task { await give(new) }
        } else { ask = new }
    }

    /// Your answer on the line over the page.
    func answerMedia(_ yes: Bool) {
        guard let a = ask else { return }
        ask = nil
        guard !a.blocked else { return }
        guard yes else { return answer(a.calls, "no") }
        BrowserMedia.remember(a.origin, a.kinds)
        Task { await give(a) }
    }

    private func give(_ a: BrowserAsk) async {
        for kind in a.kinds where !PageCamera.madeUp {
            if await BrowserMedia.macOS(kind) { continue }
            answer(a.calls, "no")
            var b = a
            (b.microphone, b.camera, b.calls, b.blocked) = (kind == "microphone", kind == "camera", [], true)
            ask = b
            return
        }
        for kind in a.kinds { await setMedia(kind, "granted", a.origin) }
        answer(a.calls, "go")
    }

    private func setMedia(_ kind: String, _ to: String, _ origin: String) async {
        _ = try? await socket?.send("Browser.setPermission", ["permission": ["name": kind], "setting": to, "origin": origin], timeout: 5)
    }

    private func answer(_ calls: [BrowserAsk.Call], _ word: String) {
        guard let s = socket else { return }
        for c in calls {
            Task { _ = try? await s.send("Runtime.evaluate", ["expression": "ccMedia.\(word)(\(c.id))", "contextId": c.context], session: c.session, timeout: 5) }
        }
    }

    /// The page goes, or another tab comes: what it asked is a no.
    func dropMedia() {
        if let a = ask { answer(a.calls, "no") }
        ask = nil
        touched = false
    }

    /// The site in view, when you allowed it something: the menu takes it back.
    var mediaAllowedHere: String? {
        guard backend == .own, let o = BrowserMedia.origin(address), BrowserMedia.allowed(o, ["microphone"]) || BrowserMedia.allowed(o, ["camera"]) else { return nil }
        return o
    }

    func takeMediaBack(_ origin: String) {
        BrowserMedia.forget(origin)
        Task { for kind in ["microphone", "camera"] { await setMedia(kind, "prompt", origin) }; await reload() }
    }
}

/// The question over the page, in one line.
struct BrowserAskLine: View {
    @EnvironmentObject var browser: BrowserController
    let ask: BrowserAsk

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: ask.symbol).font(.system(size: 11)).foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                Text(ask.line).fixedSize()
                if ask.blocked { Text("macOS blocks the \(ask.short)") } else {
                    // Of a long name the end stays: that is whose site it is.
                    HStack(spacing: 0) { Text(ask.site).truncationMode(.head); Text(" wants the \(ask.short)").fixedSize() }
                }
            }
            .font(.system(size: 12)).foregroundStyle(Theme.text1).lineLimit(1).help(ask.line)
            Spacer(minLength: 6)
            WayPill(name: ask.blocked ? "Not Now" : "No", about: "") { browser.answerMedia(false) }
            if ask.blocked {
                WayPill(name: "Settings", about: "Turn \(AppInfo.name) on there, then try the page again", main: true) {
                    NSWorkspace.shared.open(BrowserMedia.settings(ask))
                    browser.answerMedia(false)
                }
            } else {
                WayPill(name: "Allow", about: "\(ask.site) isn’t asked about again", main: true) { browser.answerMedia(true) }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
    }
}
