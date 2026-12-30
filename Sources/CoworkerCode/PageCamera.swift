import WebKit

/// The camera and the microphone for a page in a chat. macOS asks once for each, for the whole app (the words are in build.sh, the right to ask in
/// Resources/CoworkerCode.entitlements); this says when the page itself needs a question of its own as well.
enum PageCamera {
    /// A page of this Mac you have clicked in gets them at once: the click on its button was the answer. One that turns them on by itself, one
    /// from the web and a frame inside a page are asked about first.
    nonisolated static func given(scheme: String, host: String, whole: Bool, touched: Bool) -> Bool {
        guard whole, touched else { return false }
        if scheme.lowercased() == "file" { return true }
        return ["http", "https"].contains(scheme.lowercased()) && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased())
    }

    @MainActor
    static func answer(_ origin: WKSecurityOrigin, _ frame: WKFrameInfo, touched: Bool) -> WKPermissionDecision {
        given(scheme: origin.`protocol`, host: origin.host, whole: frame.isMainFrame, touched: touched) ? .grant : .prompt
    }

    /// WebKit's made-up camera and microphone in place of the real ones, for the checks: no question from macOS, no light.
    @MainActor static var madeUp = false
    @MainActor
    static func prepare(_ c: WKWebViewConfiguration) {
        guard madeUp, Lifecycle.developerRun else { return }
        for (set, key) in [("_setMockCaptureDevicesEnabled:", "mockCaptureDevicesEnabled"), ("_setMediaDevicesEnabled:", "mediaDevicesEnabled")]
        where c.preferences.responds(to: NSSelectorFromString(set)) { c.preferences.setValue(true, forKey: key) }
    }
}
