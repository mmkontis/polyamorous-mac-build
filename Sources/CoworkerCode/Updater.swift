import SwiftUI
import Sparkle

/// Updates with Sparkle 2, without a single dialog: the app checks the feed every hour, downloads a newer build in
/// the background, and the update is put in place when the app quits (⌘Q, logout, shutdown, an install). The next
/// launch is the new version. Nothing asks, nothing relaunches, nothing quits the app; the only sign is one line in
/// Settings › Coworker Code ("Update 0.2.0 (7) ready, installs when you quit").
///
/// The feed and the public EdDSA key are in Info.plist (build.sh: SUFeedURL, SUPublicEDKey); a build without them
/// (a `swift build` binary, a developer run) never starts the updater. The feed and the signed archives are made by
/// release.sh. COWORKER_CODE_FEED_URL points a test copy at another feed.
@MainActor
final class AppUpdater: NSObject, ObservableObject {
    static let shared = AppUpdater()

    enum Status: Equatable {
        case off(String)                 // not started, and why
        case idle(Date?)                 // up to date; when it last looked
        case checking
        case downloading(String, Double?) // the version, and how far (0...1) when known
        case ready(String)               // downloaded: goes in when the app quits
        case failed(String)
    }

    @Published private(set) var status: Status = .off("Updates start with the app")
    /// The update whose card was closed with its ×: it still goes in, quietly, when the app quits.
    @Published private(set) var hiddenFor: String?
    private var updater: SPUUpdater?
    private let driver = QuietUserDriver()
    private var expected: UInt64 = 0
    private var received: UInt64 = 0
    private var pending = ""

    // One click on Restart is one restart (31 Dec 2026). The app had closed, opened again as it was, downloaded and restarted once
    // more, for two reasons: a newer build had come out while one waited, and only the waiting one went in; or the waiting one was
    // gone. It waits in ~/Library/Caches, which is emptied when the disk is full, and the installer finds that out after the quit.
    // So the app looks at both before it quits, gets the newest while it is still open, and does the same by itself every 10 minutes.

    /// The waiting update has been dropped, and the newest is got once Sparkle is done with that.
    private var fetchNext = false
    /// When a download last came on: a restart waits for one as long as it moves.
    private var moved = Date.distantPast

    override init() {
        super.init()
        // Screenshots only (developer runs): COWORKER_CODE_FAKE_UPDATE=downloading or ready shows the card.
        switch ProcessInfo.processInfo.environment["COWORKER_CODE_FAKE_UPDATE"] {
        case "downloading": status = .downloading("0.1.0 (25)", 0.42)
        case "ready": status = .ready("0.1.0 (25)")
        default: break
        }
    }

    /// Starts the hourly check (the primary app only). Safe to call twice.
    func start() {
        guard updater == nil else { return }
        if let why = Self.reasonNotToStart(info: Bundle.main.infoDictionary ?? [:], bundlePath: Bundle.main.bundlePath,
                                           developerRun: Lifecycle.developerRun) {
            status = .off(why)
            return
        }
        driver.owner = self
        let u = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
        u.automaticallyChecksForUpdates = true
        u.automaticallyDownloadsUpdates = true
        u.updateCheckInterval = 3600
        do {
            try u.start()
            updater = u
            status = .idle(u.lastUpdateCheckDate)
            Diagnostics.write("Updates on: \(u.feedURL?.absoluteString ?? "no feed")")
            checkAfterRestart()
            watchOften()
            // Tests: look at once instead of waiting for the hourly check.
            if ProcessInfo.processInfo.environment["COWORKER_CODE_CHECK_NOW"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { self.checkNow() } }
            }
        } catch {
            status = .off("Sparkle did not start: \(error.localizedDescription)")
            Diagnostics.write("Updates off: \(error.localizedDescription)")
        }
    }

    /// Looks now, in the background (the same quiet path as the hourly check).
    func checkNow() {
        guard let u = updater, !u.sessionInProgress else { return }
        lastLook = Date()
        if !ready { status = .checking }
        u.checkForUpdatesInBackground()
    }

    private var lastLook = Date.distantPast
    private var often: Timer?

    /// A new build reaches the sidebar within minutes, not an hour (Minas, 9 Dec 2026: "should automatically give me
    /// that"). Sparkle's own schedule won't look more than once an hour, so the app looks too: every 10 minutes,
    /// when you come back to the app after 5 minutes away, and 20 s after the Mac wakes (once the network is up).
    /// The feed is a 10 KB file. Nothing is looked for while an update is already downloaded or on its way.
    private func watchOften() {
        often = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { _ in
            MainActor.assumeIsolated { AppUpdater.shared.quiet(olderThan: 540) }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppUpdater.shared.quiet(olderThan: 300) }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { MainActor.assumeIsolated { AppUpdater.shared.quiet(olderThan: 0) } }
        }
    }

    /// A background look, unless one happened in the last `olderThan` seconds. While an update waits, Sparkle
    /// doesn't look at the feed again until that one is in (its installer is already waiting for the quit), so the
    /// app reads latest.json itself, and gets the newer build in place of the one that waits.
    func quiet(olderThan seconds: Double) {
        guard Date().timeIntervalSince(lastLook) > seconds else { return }
        if ready {
            lastLook = Date()
            Task {
                await lookPastWaiting()
                if !restarting, let why = stale { swap(why) }
            }
            return
        }
        checkNow()
    }

    /// The newest build on the feed while an older one waits to go in ("0.1.0 (31)" while 30 waits), else nil.
    @Published private(set) var newest: String?

    /// Reads latest.json beside the feed (a few hundred bytes); remembers its build when it is newer than the one
    /// waiting.
    func lookPastWaiting(timeout: TimeInterval = 8) async {
        guard case .ready(let waiting) = status, let feed = updater?.feedURL else { return }
        let url = feed.deletingLastPathComponent().appendingPathComponent("latest.json")
        let req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        guard let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let label = j["label"] as? String else { return }
        newest = Self.newer(label, than: waiting)
    }

    /// `label` when its build is higher than `waiting`'s, else nil.
    nonisolated static func newer(_ label: String, than waiting: String) -> String? {
        guard let b = build(of: label), let w = build(of: waiting), b > w else { return nil }
        return label
    }

    /// Why the update that waits must be got anew before a restart; nil when it is there and the newest.
    private var stale: String? {
        guard case .ready(let v) = status else { return nil }
        return Self.stale(waiting: v, newest: newest, there: Self.waiting(in: Self.waitingFolder))
    }
    nonisolated static func stale(waiting v: String, newest: String?, there: Set<Int>) -> String? {
        if let n = newest.flatMap({ newer($0, than: v) }) { return "\(n) is out" }
        if let b = build(of: v), !there.contains(b) { return "its files are gone from the cache folder" }
        return nil
    }
    /// Where Sparkle keeps a downloaded update until the app quits.
    private static var waitingFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent((Bundle.main.bundleIdentifier ?? "") + "/org.sparkle-project.Sparkle/Installation", isDirectory: true)
    }
    /// The builds that wait there: Installation/<any>/<any>/The App.app.
    nonisolated static func waiting(in folder: URL) -> Set<Int> {
        let fm = FileManager.default
        func inside(_ u: URL) -> [URL] { (try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? [] }
        let apps = inside(folder).flatMap(inside).flatMap { $0.pathExtension == "app" ? [$0] : inside($0).filter { $0.pathExtension == "app" } }
        return Set(apps.compactMap { app in
            guard let d = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
                  let i = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] else { return nil }
            return (i["CFBundleVersion"] as? String).flatMap(Int.init)
        })
    }

    /// Why this copy of the app does not update itself, or nil when it does.
    nonisolated static func reasonNotToStart(info: [String: Any], bundlePath: String, developerRun: Bool) -> String? {
        if developerRun { return "Off in developer runs" }
        if !bundlePath.hasSuffix(".app") { return "Off outside the app bundle" }
        let feed = (info["SUFeedURL"] as? String) ?? ""
        let key = (info["SUPublicEDKey"] as? String) ?? ""
        if feed.isEmpty && ProcessInfo.processInfo.environment["COWORKER_CODE_FEED_URL"] == nil { return "Off: this build has no update feed" }
        if key.isEmpty { return "Off: this build has no update key" }
        return nil
    }

    /// The Settings line.
    var line: String {
        switch status {
        case .off(let why): return why
        case .idle(let at):
            guard let at else { return "Up to date" }
            return "Up to date, checked " + Self.ago(at)
        case .checking: return "Checking for updates…"
        case .downloading(let v, let p):
            return "Downloading \(v)" + (p.map { String(format: " (%.0f%%)", $0 * 100) } ?? "") + (restarting ? ", then restarts" : ", installs when you quit")
        case .ready(let v): return "Update \(v) ready, installs when you quit"
        case .failed(let m): return "Update check failed: " + m
        }
    }

    var ready: Bool { if case .ready = status { return true } else { return false } }

    /// The version the card is about while one is coming or waiting, else nil.
    var cardVersion: String? {
        switch status {
        case .downloading(let v, _): return v
        case .ready(let v): return newest.flatMap { Self.newer($0, than: v) } ?? v
        default: return nil
        }
    }

    /// What the update button says under the pointer: the version, and how far it is.
    var buttonWords: String? {
        guard let v = cardVersion else { return nil }
        if case .downloading(_, let p) = status {
            return "Downloading " + v + (p.map { String(format: ", %.0f%%", $0 * 100) } ?? "") + (restarting ? ", then it restarts" : "")
        }
        if restarting { return "Restarting into " + v }
        return "Update to " + v
    }

    /// For the checks and the pictures: an update that isn't there. nil: none again.
    func demo(_ s: Status?, pointed on: Bool = false, restarting r: Bool = false) { (status, pointed, restarting) = (s ?? .off("Updates start with the app"), on, r) }
    /// Drawn as if the pointer were on the button (pictures).
    @Published private(set) var pointed = false

    /// The card over the account strip: while an update downloads and once it is ready, unless its × closed it.
    var cardShown: Bool { cardVersion.map { $0 != hiddenFor } ?? false }

    /// The card's ×: it goes away and the update goes in when the app quits, without asking.
    func hideCard() {
        withAnimation(.snappy(duration: 0.2)) { hiddenFor = cardVersion }
    }

    /// The rail's update button while it downloads: the card comes back.
    func showCard() {
        withAnimation(.snappy(duration: 0.2)) { hiddenFor = nil }
    }

    /// Restart was clicked: the line shows a spinner instead of Restart until the app quits (Minas, 11 Dec 2026:
    /// "many times I click restart but nothing happens ... add a loader"), or how far the newest is when that has to come first.
    @Published private(set) var restarting = false

    /// Restart to Update: Sparkle quits the app, puts the new version in place and opens it. Chats that were working
    /// go on after the restart, as after any quit.
    func restartNow() {
        guard ready, !restarting else { return }
        restarting = true
        moved = Date()
        watchRestart()
        Task {
            await lookPastWaiting(timeout: 3)
            guard ready, restarting else { return }
            if let why = stale { swap(why) } else { putIn() }
        }
    }

    /// If nothing came of it in 45 s, Restart comes back so it can be tried again. A download that comes on isn't nothing.
    private func watchRestart() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) {
            MainActor.assumeIsolated {
                guard self.restarting else { return }
                if Date().timeIntervalSince(self.moved) < 45 { self.watchRestart() } else { self.noRestart() }
            }
        }
    }
    private func noRestart() { (restarting, driver.installWhenAsked) = (false, false) }

    /// The waiting update goes in: Sparkle finds its installer waiting, is told to go on, and quits the app.
    private func putIn() {
        guard case .ready(let v) = status else { return }
        Diagnostics.write("Update \(v) installing now, asked from the sidebar")
        // Remembered across the restart: the next launch checks the update went in (checkAfterRestart).
        if let b = Self.build(of: v) { UserDefaults.standard.set(b, forKey: Self.askedKey) }
        driver.installWhenAsked = true
        ask()
        // It should quit the app within seconds. Still here after 15: quit anyway, the waiting installer puts the update in, and a
        // small helper opens the app again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
            MainActor.assumeIsolated {
                guard self.ready, self.restarting else { return }
                Diagnostics.write("Update: Sparkle hadn't quit the app 15 s after Restart; quitting so the waiting update goes in")
                self.quitForWaitingUpdate()
            }
        }
    }

    /// The newest in place of the one that waits, with the app open: Sparkle drops that one (QuietUserDriver.dropWaiting), then
    /// looks at the feed as for any other. After Restart it goes in as soon as it is here, else it waits for the quit.
    private func swap(_ why: String) {
        guard case .ready(let v) = status else { return }
        Diagnostics.write("Update \(v) can't go in, \(why): getting the newest" + (restarting ? ", then restarting once" : ""))
        moved = Date()
        pending = newest ?? v
        (status, newest) = (.downloading(pending, nil), nil)
        (driver.dropWaiting, driver.installWhenAsked) = (true, restarting)
        ask()
    }
    fileprivate func dropped() { fetchNext = true }
    fileprivate func cycleEnded() {
        guard fetchNext else { return }
        fetchNext = false
        // The installer that was told to go is gone in a moment; while it is there Sparkle would only find it again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            MainActor.assumeIsolated {
                self.driver.installWhenAsked = self.restarting
                self.ask()
            }
        }
    }

    /// Sparkle's own check, answered by the quiet driver, once no other one is running.
    private func ask(tries: Int = 40) {
        guard let u = updater else { return }
        if u.sessionInProgress {
            guard tries > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { MainActor.assumeIsolated { self.ask(tries: tries - 1) } }
            return
        }
        lastLook = Date()
        u.checkForUpdates()
    }

    /// Quits, and opens the app again once its version has changed (or after a minute).
    fileprivate func quitForWaitingUpdate() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", Self.reopenScript(app: Bundle.main.bundlePath,
                                               version: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "",
                                               pid: ProcessInfo.processInfo.processIdentifier,
                                               installer: "gui/\(getuid())/\(Bundle.main.bundleIdentifier ?? "")-sparkle-updater")]
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch {
            Diagnostics.write("Update: couldn't start the reopen helper (\(error.localizedDescription))")
            noRestart()
            return
        }
        NSApp.terminate(nil)
    }

    /// The helper: waits for the app to quit, then up to a minute for the bundle's build to change, then opens it. With the installer
    /// gone (its name for launchd) nothing changes any more: it opens the app after two seconds of that, not after the minute.
    nonisolated static func reopenScript(app: String, version: String, pid: Int32, installer: String? = nil, open: String = "/usr/bin/open") -> String {
        let q = { (s: String) in "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let gone = installer.map { "/bin/launchctl print \(q($0)) >/dev/null 2>&1 && g=0 || g=$((g+1)); [ $g -ge 4 ] && break" } ?? ":"
        return """
        while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
        i=0; g=0
        while [ $i -lt 120 ]; do
          v=$(/usr/bin/defaults read \(q(app + "/Contents/Info.plist")) CFBundleVersion 2>/dev/null)
          [ -n "$v" ] && [ "$v" != \(q(version)) ] && break
          \(gone)
          i=$((i+1)); sleep 0.5
        done
        sleep 1
        \(open) \(q(app))
        """
    }

    static let askedKey = "updateRestartAskedBuild"

    /// "0.1.0 (26)" → 26.
    nonisolated static func build(of label: String) -> Int? {
        guard let open = label.lastIndex(of: "("), let close = label.lastIndex(of: ")"), open < close else { return nil }
        return Int(label[label.index(after: open)..<close])
    }

    /// After Restart to Update: when the app came back older than the build it was asked to put in, the update didn't go in. It says so
    /// in the log and looks again at once, so the update comes back; it goes in at the next click or quit, never by itself.
    private func checkAfterRestart() {
        let d = UserDefaults.standard
        let asked = d.integer(forKey: Self.askedKey)
        guard asked > 0 else { return }
        d.removeObject(forKey: Self.askedKey)
        let now = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
        guard now < asked else { return }
        Diagnostics.write("Update to build \(asked) didn't go in at the restart (still \(now)); getting it again, for the next restart")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { self.checkNow() } }
    }

    nonisolated static func ago(_ d: Date, now: Date = Date()) -> String {
        let s = max(0, Int(now.timeIntervalSince(d)))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60) min ago" }
        if s < 86400 { return "\(s / 3600) h ago" }
        return "\(s / 86400) d ago"
    }

    nonisolated static func label(_ item: SUAppcastItem) -> String {
        "\(item.displayVersionString) (\(item.versionString))"
    }

    // MARK: what the quiet driver reports

    fileprivate func found(_ item: SUAppcastItem) {
        moved = Date()
        pending = Self.label(item)
        if !ready { status = .downloading(pending, nil) }
    }
    fileprivate func downloadStarted() { expected = 0; received = 0; if !ready { status = .downloading(pending, nil) } }
    fileprivate func downloadLength(_ n: UInt64) { expected = n }
    fileprivate func downloadData(_ n: UInt64) {
        received += n; moved = Date()
        if !ready, expected > 0 { status = .downloading(pending, min(1, Double(received) / Double(expected))) }
    }
    fileprivate func readyToInstall() {
        let v = pending.isEmpty ? "update" : pending
        if !ready { Diagnostics.write("Update \(v) downloaded; installs " + (restarting ? "now" : "when the app quits")) }
        moved = Date()
        status = .ready(v)
        // Also when this one restarts the app by itself: the next launch looks whether it went in.
        if restarting, let b = Self.build(of: v) { UserDefaults.standard.set(b, forKey: Self.askedKey) }
    }
    fileprivate func notFound() { if !ready { status = .idle(Date()); noRestart() } }
    fileprivate func failed(_ e: Error) {
        if ready { return }
        noRestart()
        lastLook = .distantPast     // the next time you come back to the app, not in ten minutes
        let ns = e as NSError
        // No network or the feed answering slowly is not worth a red line: the next hourly check tries again.
        status = .failed(ns.localizedDescription.clipped(120))
        let under = (ns.userInfo[NSUnderlyingErrorKey] as? NSError).map { " (\($0.domain) \($0.code): \($0.localizedDescription))" } ?? ""
        Diagnostics.write("Update check failed: \(ns.domain) \(ns.code) \(ns.localizedDescription)\(under)")
    }
}

extension AppUpdater: SPUUpdaterDelegate {
    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        ProcessInfo.processInfo.environment["COWORKER_CODE_FEED_URL"]
    }

    /// A downloaded update: nothing is shown, and Sparkle's installer puts it in when the app terminates.
    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                             immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        let v = Self.label(item)
        Task { @MainActor in self.pending = v; self.readyToInstall() }
        // Sparkle ends its session and leaves the installer waiting for the quit. Said true, the session stays open for as long as
        // the update waits, and Sparkle can't be asked for anything until then, neither to put it in nor to drop it.
        return false
    }

    /// A look has ended, also the one that dropped the waiting update.
    nonisolated func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        Task { @MainActor in self.cycleEnded() }
    }

    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let v = Self.label(item)
        Task { @MainActor in
            // The one that is being dropped is not what comes.
            guard !self.driver.dropWaiting, !self.fetchNext else { return }
            self.pending = v
            if !self.ready { self.status = .downloading(v, nil) }
        }
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        Task { @MainActor in self.notFound() }
    }

    nonisolated func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let ns = error as NSError
        // "No update" arrives as an abort too.
        if ns.domain == SUSparkleErrorDomain, ns.code == Int(SUError.noUpdateError.rawValue) {
            Task { @MainActor in self.notFound() }
        } else {
            Task { @MainActor in self.failed(error) }
        }
    }
}

/// Sparkle's user interface, with nothing on screen: every question gets the quiet answer (download it, install it
/// when the app quits), and what happens is passed to AppUpdater for the Settings line.
@MainActor
final class QuietUserDriver: NSObject, SPUUserDriver {
    weak var owner: AppUpdater?
    /// Restart to Update asked: the downloaded update is installed (and the app relaunched) when Sparkle asks next.
    var installWhenAsked = false
    /// The update that waits is to be dropped when Sparkle comes with it next, for a newer one or because its files are gone.
    var dropWaiting = false

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, automaticUpdateDownloading: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let answer = Self.choice(for: state.stage, restart: installWhenAsked, drop: dropWaiting)
        dropWaiting = false
        if answer == .skip { owner?.dropped(); reply(answer); return }
        owner?.found(appcastItem)
        if state.stage == .installing { installWhenAsked = false }
        reply(answer)
    }

    /// Not downloaded yet: download it (then it waits for the quit). Already downloaded or installing: leave it for the quit;
    /// "install" here would quit and relaunch the app, which only Restart to Update asks for. "Skip" ends the waiting installer.
    nonisolated static func choice(for stage: SPUUserUpdateStage, restart: Bool = false, drop: Bool = false) -> SPUUserUpdateChoice {
        if stage == .notDownloaded { return .install }
        return drop ? .skip : restart ? .install : .dismiss
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        owner?.notFound()
        acknowledgement()
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        owner?.failed(error)
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) { owner?.downloadStarted() }
    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) { owner?.downloadLength(expectedContentLength) }
    func showDownloadDidReceiveData(ofLength length: UInt64) { owner?.downloadData(length) }
    func showDownloadDidStartExtractingUpdate() {}
    func showExtractionReceivedProgress(_ progress: Double) {}

    /// Dismiss = installed when the app terminates; never "install and relaunch".
    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        owner?.readyToInstall()
        if installWhenAsked { installWhenAsked = false; reply(.install); return }
        reply(.dismiss)
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {}

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) { acknowledgement() }

    func showUpdateInFocus() {}

    func dismissUpdateInstallation() {}
}

/// The update line under the version in Settings › Coworker Code.
struct UpdateStatusRow: View {
    @ObservedObject var updater = AppUpdater.shared

    var body: some View {
        HStack(spacing: 6) {
            if updater.ready { Circle().fill(Theme.ink).frame(width: 6, height: 6) }
            Text(updater.line).font(.callout).foregroundStyle(.secondary)
            Spacer()
            if case .off = updater.status {} else {
                Button("Check Now") { updater.checkNow() }
                    .controlSize(.small)
                    .disabled(updater.status == .checking || updater.ready)
            }
        }
    }
}


/// One slim row at the sidebar's foot, just over the account strip: "Update 0.1.0 (26)", then a small Restart once
/// it is downloaded (a short bar while it downloads), and ×. No card and no border (9 Dec 2026: the card was too
/// tall and seemed to cover the list). The × hides it; the update then goes in quietly the next time the app quits.
struct UpdateCard: View {
    @ObservedObject var updater = AppUpdater.shared
    @State private var hoveringX = false
    @State private var hoveringGo = false

    var body: some View {
        if updater.cardShown, let v = updater.cardVersion {
            HStack(spacing: 6) {
                // White in dark mode, black in light, not blue (A/B vote, 12 Dec 2026: "a but white colored not blue").
                Image(systemName: "arrow.down.circle.fill").font(.system(size: 13)).foregroundStyle(Theme.text1)
                Text("Update").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.text1).fixedSize()
                // The version gives way first (10 Dec 2026: a narrow sidebar cut the button to "Rest...").
                Text(v).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.text3).lineLimit(1)
                    .truncationMode(.tail).layoutPriority(-1)
                Spacer(minLength: 4)
                if updater.restarting, updater.ready {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text("Restarting…").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.text2).fixedSize()
                    }
                    .help("Quitting, putting the new version in and opening it again")
                } else if updater.ready {
                    Button { updater.restartNow() } label: {
                        Text("Restart").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(RailUpdateButton.onSolid)
                            .fixedSize()
                            .padding(.horizontal, 9).frame(height: 20)
                            .background(Capsule().fill(Theme.text1.opacity(hoveringGo ? 0.85 : 1)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .onHover { hoveringGo = $0 }
                    .help("Restart to update: quits \(AppInfo.name), puts the new version in and opens it again. Working chats go on after the restart.")
                } else {
                    UpdateBar(fraction: progress).frame(width: 44)
                        .help(updater.buttonWords ?? "")
                }
                Button { updater.hideCard() } label: {
                    Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold))
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(hoveringX ? Theme.hover : Color.clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.text3)
                .onHover { hoveringX = $0 }
                .help(updater.ready ? "Hide: it installs by itself the next time you quit" : "Hide: it downloads and installs by itself the next time you quit")
            }
            .frame(height: 30)
            .transition(.opacity)
        }
    }

    var progress: Double? {
        if case .downloading(_, let p) = updater.status { return p }
        return nil
    }
}

/// The update on the icon rail, over its foot (Minas, 11 Dec 2026: "even if ... x to dismiss keep in icon sidebar a
/// circle solid download button"). A ring that fills while a new version downloads (a click brings the card back; the slim
/// sidebar has no card, so there it only shows how far it is), a solid circle once it is ready (a click restarts into it), and a spinner in it while it restarts. It shows whether
/// or not the card in the list was closed.
struct RailUpdateButton: View {
    /// Its place: a rail button's, or less in the line at the list's foot.
    var side = RailButton.side
    @ObservedObject var updater = AppUpdater.shared
    @State private var hovering = false
    @State private var spot = QuickLabel.Spot()
    /// The glyph on the solid circle: dark on white in dark mode, white on near black in light mode.
    static let onSolid = Theme.adaptive(light: .white, dark: NSColor(white: 0.1, alpha: 1))
    /// A click does something.
    private var takes: Bool { !updater.restarting && (updater.ready || !Look.slim) }
    private func press() {
        guard takes else { return }
        if updater.ready { updater.restartNow() } else { updater.showCard() }
    }

    var body: some View {
        if let v = updater.cardVersion {
            ZStack {
                if updater.restarting, updater.ready {
                    Circle().fill(Theme.text1)
                    SpinArc(color: Self.onSolid, width: 2).padding(6)
                } else if updater.ready {
                    Circle().fill(Theme.text1)
                    Image(systemName: "arrow.down").font(.system(size: 12, weight: .bold)).foregroundStyle(Self.onSolid)
                } else {
                    Circle().stroke(Theme.text3.opacity(0.4), lineWidth: 2.4)
                    if let p = progress, p > 0 {
                        Circle().trim(from: 0, to: p)
                            .stroke(Theme.text1, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(.linear(duration: 0.3), value: p)
                    } else {
                        SpinArc(color: Theme.text1, width: 2.4)
                    }
                    Image(systemName: "arrow.down").font(.system(size: 9.5, weight: .bold)).foregroundStyle(Theme.text2)
                }
            }
            .frame(width: 24, height: 24)
            .frame(width: side, height: side)
            .background(RoundedRectangle(cornerRadius: side < 30 ? 7 : 10, style: .continuous).fill(hovering && takes ? Theme.hover : Color.clear))
            .contentShape(Rectangle())
            .onTapGesture(perform: press)
            .background(QuickLabel.Mark(spot: spot))
            // The version, at once (Minas, 28 Dec 2026): a tooltip came late, with a line and a half around it.
            .onHover { hovering = $0; say() }
            .onChange(of: updater.buttonWords) { say() }
            .onChange(of: updater.pointed) { say() }
            .onDisappear { QuickLabel.shared.hide(spot) }
            .accessibilityElement()
            .accessibilityLabel(updater.ready ? "Restart to update to \(v)" : "Downloading update \(v)")
            .accessibilityAddTraits(takes ? .isButton : [])
            .accessibilityAction(.default, press)
            .transition(.scale(scale: 0.6).combined(with: .opacity))
        }
    }

    private func say() {
        if hovering || updater.pointed, let w = updater.buttonWords { QuickLabel.shared.show(w, spot, beside: side >= 30) } else { QuickLabel.shared.hide(spot) }
    }

    var progress: Double? {
        if case .downloading(_, let p) = updater.status { return p }
        return nil
    }
}

/// A few words over a small button the moment the pointer is on it, in the button's own white (black by day). A window of its own, so
/// neither the narrow rail nor the list's edge cuts it; clicks go through it.
@MainActor
final class QuickLabel {
    static let shared = QuickLabel()

    /// Where the button is.
    final class Spot { weak var view: NSView? }
    struct Mark: NSViewRepresentable {
        let spot: Spot
        func makeNSView(context: Context) -> NSView { let v = NSView(); spot.view = v; return v }
        func updateNSView(_ v: NSView, context: Context) { spot.view = v }
    }

    private(set) var panel: NSPanel?
    private(set) var words: String?
    private weak var owner: Spot?

    /// `beside`: at its right, for the rail; else over it.
    func show(_ text: String, _ spot: Spot, beside: Bool) {
        guard let v = spot.view, let w = v.window else { return }
        let p = panel ?? make()
        panel = p
        let host = NSHostingView(rootView: Text(text).font(.system(size: 11.5, weight: .medium).monospacedDigit()).foregroundStyle(RailUpdateButton.onSolid)
            .fixedSize().padding(.horizontal, 9).frame(height: 22).background(Capsule().fill(Theme.text1)))
        p.appearance = v.effectiveAppearance
        p.contentView = host
        let size = host.fittingSize, at = w.convertToScreen(v.convert(v.bounds, to: nil)), frame = w.frame
        let o = beside ? NSPoint(x: at.maxX + 4, y: at.midY - size.height / 2)
            : NSPoint(x: min(max(at.midX - size.width / 2, frame.minX + 8), frame.maxX - size.width - 8), y: at.maxY + 4)
        p.setFrame(NSRect(origin: o, size: size), display: true)
        if p.parent !== w { p.parent?.removeChildWindow(p); w.addChildWindow(p, ordered: .above) }
        (owner, words) = (spot, text)
    }

    func hide(_ spot: Spot) {
        guard owner === spot, let p = panel else { return }
        p.parent?.removeChildWindow(p)
        p.orderOut(nil)
        (owner, words) = (nil, nil)
    }

    private func make() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.ignoresMouseEvents = true
        p.isExcludedFromWindowsMenu = true
        p.animationBehavior = .none
        return p
    }
}

/// A quarter-free ring turning: the rail's update button while it waits.
struct SpinArc: View {
    var color: Color
    var width: CGFloat
    var body: some View {
        TimelineView(.animation) { t in
            Circle().trim(from: 0, to: 0.72)
                .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9 * 360))
        }
    }
}

/// A thin bar: how far, when Sparkle says; else a stripe sliding across while it downloads quietly.
struct UpdateBar: View {
    var fraction: Double?
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line)
                if let f = fraction {
                    Capsule().fill(Theme.accent).frame(width: max(4, g.size.width * f))
                } else {
                    TimelineView(.animation) { t in
                        let phase = t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
                        Capsule().fill(Theme.accent).frame(width: g.size.width * 0.3)
                            .offset(x: (g.size.width * 1.3) * phase - g.size.width * 0.3)
                    }
                    .clipShape(Capsule())
                }
            }
        }
        .frame(height: 4)
    }
}
