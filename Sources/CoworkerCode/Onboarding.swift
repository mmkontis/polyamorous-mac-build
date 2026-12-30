import SwiftUI
import AppKit
import Combine

/// The first run, in a window of its own (docs/quiet/SPEC.md, First run): a kitten looks over the window's edge while
/// one thing at a time is asked: your name, your kitten, who works with you, and Open. FirstRunView.swift draws it over the scene
/// in FirstRunScene.swift. At launch the main window stays hidden until Open is pressed and then comes up at its saved
/// size and place. It shows on a fresh data folder until then, also when the app quit midway (where you were); Coworker
/// Code › Set Up Coworker Code… opens it again over the running app. Open is also the yes to crash and freeze reports,
/// which go to the developer (the line under it says so; there is no Don't Send). An install that has data but hasn't
/// said yes gets the same scene with just that, once. Starter jobs are offered on the Jobs page (JobStarters.swift).
enum Onboarding {
    static let doneKey = "onboardingDone"
    static let begunKey = "onboardingBegun"      // it was open at launch and Open wasn't pressed yet
    static let momentKey = "onboardingMoment"    // where it was then
    static let windowId = "onboarding"
    static let windowTitle = "Set Up \(AppInfo.name)"
    static let mainWindowId = "main"
    static let windowSize = CGSize(width: 880, height: 560)      // the hidden title bar included
    static let titleBar = NSWindow.frameRect(forContentRect: .zero, styleMask: [.titled, .closable]).height

    /// What decides whether a launch shows the onboarding. Read from the data folder (and the two flags).
    struct Facts: Equatable {
        var done = false
        var begun = false         // an account connected here before the app quit midway isn't "an install from before"
        var sessions = 0          // saved sessions
        var savedAccounts = 0     // accounts Coworker Code has added or named (accounts.json)
        var jobs = 0
    }

    /// Only a fresh data folder: anyone who already has sessions, accounts or jobs here never sees it by itself.
    static func shouldShow(_ f: Facts) -> Bool {
        !f.done && (f.begun || (f.sessions == 0 && f.savedAccounts == 0 && f.jobs == 0))
    }

    /// What a launch shows: the whole page (its Open agrees), only the Agree window (an install from before, or one
    /// whose onboarding ended before agreeing was part of it), or nothing.
    enum Plan: Equatable { case full, agree, none }
    static func launchPlan(_ f: Facts, agreed: Bool) -> Plan {
        if shouldShow(f) { return .full }
        return agreed ? .none : .agree
    }

    /// Whether a launch keeps the main window hidden until the window is done: the whole page, or the Agree window in
    /// the app people run (a second copy on the same data shows nothing). Developer runs never do.
    static func holdsMain(_ plan: Plan, developerRun: Bool, primary: Bool) -> Bool {
        guard !developerRun else { return false }
        switch plan {
        case .full: return true
        case .agree: return primary
        case .none: return false
        }
    }

    /// The one line about reports, under Open and over Agree, and what its tooltip adds.
    static let reportsLine = "Sends crash reports, never your chats."
    static let reportsHelp = "Crash and freeze reports go to the developer. Never your chats, files or keys."

    static func facts(in folder: URL, done: Bool, begun: Bool = false) -> Facts {
        let fm = FileManager.default
        func count(_ name: String) -> Int {
            guard let d = try? Data(contentsOf: folder.appendingPathComponent(name)),
                  let a = try? JSONSerialization.jsonObject(with: d) as? [Any] else { return 0 }
            return a.count
        }
        let perSession = ((try? fm.contentsOfDirectory(atPath: folder.appendingPathComponent("sessions").path)) ?? [])
            .filter { $0.hasSuffix(".json") }.count
        return Facts(done: done, begun: begun, sessions: max(perSession, count("sessions.json")), savedAccounts: count("accounts.json"), jobs: count("jobs.json"))
    }

    static var currentFacts: Facts {
        let d = UserDefaults.standard
        return facts(in: Paths.support, done: d.bool(forKey: doneKey), begun: d.bool(forKey: begunKey))
    }

    /// The name the user gave, if any.
    static var userName: String { (UserDefaults.standard.string(forKey: Prefs.userName) ?? "").trimmed }

    /// The first name macOS knows, as a starting value for the name field.
    static var suggestedName: String {
        let first = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        return first.prefix(1).uppercased() + first.dropFirst()
    }

    /// The CLIs that aren't on this Mac: there is nothing to sign in to, so their logos are dimmed.
    static func missing() -> Set<Provider> {
        var out: Set<Provider> = []
        if Shell.which("claude") == nil { out.insert(.claude) }
        if Shell.which("codex") == nil { out.insert(.codex) }
        if !AccountStore.discoverLocal().contains(where: { $0.provider == .antigravity }) { out.insert(.antigravity) }
        return out
    }

    // MARK: checks (--units)

    @MainActor
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        check("onboarding: a fresh data folder shows it", shouldShow(Facts()), "")
        check("onboarding: shown on this run's empty data folder", shouldShow(facts(in: Paths.support, done: false)), "\(facts(in: Paths.support, done: false))")
        check("onboarding: saved accounts hide it", !shouldShow(Facts(savedAccounts: 2)), "")
        check("onboarding: existing sessions hide it", !shouldShow(Facts(sessions: 5)), "")
        check("onboarding: existing jobs hide it", !shouldShow(Facts(jobs: 1)), "")
        check("onboarding: done once, never again", !shouldShow(Facts(done: true)) && !shouldShow(Facts(done: true, begun: true)), "")
        check("onboarding: quit midway with an account connected, it comes back whole", launchPlan(Facts(begun: true, savedAccounts: 1), agreed: false) == .full, "")
        // A folder with accounts.json and sessions, as an existing user has.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cc-onboard-check-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp.appendingPathComponent("sessions"), withIntermediateDirectories: true)
        let acc = [Account(id: "claude:/tmp/x", provider: .claude, home: "/tmp/x", host: nil, name: "Main")]
        try? JSONEncoder().encode(acc).write(to: tmp.appendingPathComponent("accounts.json"))
        let withAccounts = facts(in: tmp, done: false)
        check("onboarding: not shown when accounts exist", withAccounts.savedAccounts == 1 && !shouldShow(withAccounts), "\(withAccounts)")
        try? Data("{}".utf8).write(to: tmp.appendingPathComponent("sessions/A.json"))
        try? FileManager.default.removeItem(at: tmp.appendingPathComponent("accounts.json"))
        let withSession = facts(in: tmp, done: false)
        check("onboarding: not shown when sessions exist", withSession.sessions == 1 && !shouldShow(withSession), "\(withSession)")
        try? FileManager.default.removeItem(at: tmp)
        // Agreeing to the reports: the only way in, asked once.
        check("agree: a fresh install gets the whole page, whose Open agrees", launchPlan(Facts(), agreed: false) == .full, "")
        check("agree: an existing install that hasn't agreed gets only the Agree window", launchPlan(Facts(sessions: 4), agreed: false) == .agree
              && launchPlan(Facts(done: true), agreed: false) == .agree, "")
        check("agree: once agreed, nothing shows", launchPlan(Facts(sessions: 4), agreed: true) == .none && launchPlan(Facts(done: true), agreed: true) == .none, "")
        check("agree: a Send Reports answer counts, Don't Send or no answer doesn't",
              !ReportPrefs.needsAgreement(crashes: "on", agreedAt: nil) && ReportPrefs.needsAgreement(crashes: "off", agreedAt: nil)
              && ReportPrefs.needsAgreement(crashes: nil, agreedAt: nil), "")
        check("agree: turning crash reports off in Settings later doesn't ask again", !ReportPrefs.needsAgreement(crashes: "off", agreedAt: 1_765_000_000), "")
        let kittens = FirstRunKitten.all
        check("kittens: twelve, each with its own name and picture", kittens.count == 12 && Set(kittens.map(\.id)).count == 12 && Set(kittens.map(\.title)).count == 12 && kittens.allSatisfy { $0.image != nil }, "")
        check("agree: the line about reports stays one short line", reportsLine.split(separator: " ").count <= 7 && ![reportsLine, reportsHelp].contains { $0.contains("\u{2014}") || $0.contains("\u{2013}") }, reportsLine)
        // Its own window: the main one waits for it at launch.
        check("window: a fresh launch keeps the main window back until done", holdsMain(.full, developerRun: false, primary: true), "")
        check("window: the Agree launch does too, in the app people run", holdsMain(.agree, developerRun: false, primary: true) && !holdsMain(.agree, developerRun: false, primary: false), "")
        check("window: nothing to show, nothing held", !holdsMain(.none, developerRun: false, primary: true), "")
        check("window: developer runs never hold it", !holdsMain(.full, developerRun: true, primary: true) && !holdsMain(.agree, developerRun: true, primary: true), "")
        // A real window as the main one, off screen and never key, so the checks don't take the focus.
        func mainWindow() -> NSWindow {
            let w = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 1100, height: 720), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            return w
        }
        do {
            let t = OnboardingState(), w = mainWindow()
            let frame = w.frame
            t.attachMain(w, check: false)
            t.begin(.full, primary: true, developerRun: false)
            check("window: a fresh launch opens the page with the main window hidden",
                  t.shown && !t.agreeOnly && t.windowRequests == 1 && t.holdsMain && !w.isVisible && w.alphaValue == 0, "visible \(w.isVisible) alpha \(w.alphaValue)")
            w.orderFront(nil)   // as SwiftUI does with a new window
            check("window: ordered front anyway, it stays invisible and takes no clicks", w.alphaValue == 0 && w.ignoresMouseEvents, "")
            w.orderOut(nil)
            t.preview = OnboardingState.Preview()   // nothing saved
            t.finish()
            check("window: Open shows the main window at its own size and place",
                  !t.shown && !t.holdsMain && w.isVisible && w.alphaValue == 1 && !w.ignoresMouseEvents && w.frame == frame, "\(w.frame) vs \(frame)")
            w.orderOut(nil)
        }
        do {
            let t = OnboardingState(), w = mainWindow()
            t.attachMain(w, check: false)
            t.begin(.agree, primary: true, developerRun: false)
            check("window: the Agree launch opens only that, main window hidden", t.shown && t.agreeOnly && t.holdsMain && !w.isVisible, "")
            t.preview = OnboardingState.Preview()
            t.finish()
            check("window: Agree shows the main window", w.isVisible && w.alphaValue == 1 && !t.holdsMain, "")
            w.orderOut(nil)
        }
        do {
            let t = OnboardingState(), w = mainWindow()
            t.attachMain(w, check: false)
            t.begin(.none, primary: true, developerRun: false)
            check("window: a launch with nothing to show opens nothing", !t.shown && t.windowRequests == 0 && !t.holdsMain, "")
            w.orderFront(nil)
            t.open(fromMenu: true)
            check("window: Set Up Coworker Code… opens it over the running app", t.shown && t.fromMenu && t.windowRequests == 1 && !t.holdsMain && w.isVisible && w.alphaValue == 1, "")
            t.name = "Sam"
            t.open(fromMenu: true)
            check("window: asking again while it is open brings it back as it was", t.shown && t.name == "Sam", "")
            t.close()
            check("window: closing the menu's leaves the app as it was", !t.shown && w.isVisible && w.alphaValue == 1, "")
            w.orderOut(nil)
        }
        do {
            let t = OnboardingState(), w = mainWindow()
            t.attachMain(w, check: false)
            t.begin(.full, primary: true, developerRun: true)
            check("window: a developer run shows the main window and nothing else", !t.shown && !t.holdsMain && w.alphaValue == 1, "")
        }
        do {
            // Quit before Open: the name typed so far is there again. The menu's window keeps nothing until Open.
            let d = UserDefaults.standard, was = d.string(forKey: Prefs.userName)
            let t = OnboardingState()
            t.begin(.full, primary: true, developerRun: false)
            t.name = " Sam "
            let next = OnboardingState()
            next.open(fromMenu: true)
            check("name: kept as it is typed at a first launch", next.name == "Sam", next.name)
            next.name = "Kim"
            check("name: the menu's window keeps it only with Open", Onboarding.userName == "Sam", Onboarding.userName)
            // Where you were and the kitten you picked come back too.
            let icon = d.string(forKey: FirstRunKitten.key)
            check("kitten: the first one until you pick", t.kitten == icon.map { FirstRunKitten.named($0)?.id } ?? FirstRunKitten.all[0].id, t.kitten ?? "none")
            t.goOn()
            let asleep = t.hello && t.moment == .name
            t.wakeUp(calm: true); t.wakeUp(calm: true)
            let woke = t.hello && t.woken
            RunLoop.main.run(until: Date().addingTimeInterval(0.7))
            check("hello: the kittens sleep until the button is pressed, look up, and then the first question comes", asleep && woke && !t.hello && t.moment == .name, "\(asleep) \(woke) \(t.hello)")
            t.goOn()
            t.kitten = "kitten-02"
            t.moveKitten(.right); t.moveKitten(.down); t.moveKitten(.up); t.moveKitten(.up)
            check("kitten: the arrow keys walk over the grid and stay on it", t.kitten == "kitten-03", t.kitten ?? "none")
            t.goOn()
            let again = OnboardingState()
            again.begin(.full, primary: true, developerRun: false)
            check("moments: it comes back where it was, with the kitten and without the opening", !again.hello && again.moment == .agents && again.kitten == "kitten-03", "\(again.moment) \(again.kitten ?? "none")")
            again.accounts = AccountStore()
            again.escape()
            check("moments: Esc goes a step back", again.moment == .kitten && again.backward && again.canGoBack, "\(again.moment)")
            for _ in 0..<5 { again.goOn() }
            check("moments: on to the last and no further", again.moment == .ready && !again.agreeOnly, "\(again.moment)")
            again.goBack(); again.goBack(); again.goBack(); again.goBack()
            check("moments: and back to the first", again.moment == .name && !again.canGoBack && !again.canEscape, "\(again.moment)")
            for k in [FirstRunKitten.key: icon, Prefs.userName: was, Onboarding.momentKey: nil] { d.set(k.value, forKey: k.key) }
        }
        FirstRunCat.unitChecks(check)
        do {
            // The logos, with made-up accounts: no CLI runs and nothing is signed in.
            let t = OnboardingState(), store = AccountStore()
            func account(_ p: Provider, _ n: String) -> Account { Account(id: "\(p.rawValue):/tmp/cc-\(n)", provider: p, home: "/tmp/cc-\(n)", host: nil, name: "New account") }
            let a = account(.claude, "a"), b = account(.codex, "b")
            store.setForTests([a, b])
            store.auth[a.id]?.signedIn = false
            t.accounts = store
            check("logos: signed in already, ticked from the start", t.link(.codex) == .connected && t.link(.claude) == .open, "\(t.link(.codex)) \(t.link(.claude))")
            check("logos: at launch Esc has nothing to do", !t.canEscape, "")
            store.signIn[a.id] = SignInState(text: "", running: true, ok: nil)
            t.follow(a, made: true)
            check("logos: waiting while the browser is open, and Esc is its Cancel", t.link(.claude) == .waiting && t.canEscape, "\(t.link(.claude))")
            store.signIn[a.id]?.ok = false
            check("logos: a sign-in that didn't finish can be tried again", t.link(.claude) == .failed && !t.canEscape, "\(t.link(.claude))")
            t.cancelSignIn()
            check("logos: cancelled, the empty profile made for it goes", t.link(.claude) == .open && store.account(a.id) == nil && store.signIn[a.id] == nil, "")
            store.setForTests([a, b])
            store.auth[a.id]?.signedIn = false
            store.signIn[a.id] = SignInState(text: "", running: false, ok: true)
            t.follow(a, made: true)
            check("logos: a tick as soon as it ends well", t.link(.claude) == .connected, "\(t.link(.claude))")
            t.cancelSignIn()      // as connecting the next one does
            store.applyMeta(a.id, email: "sam@harbor.example", plan: nil)
            t.nameSignedIn()
            check("logos: it stays, and takes its name from its email", store.account(a.id)?.name == "Sam", store.account(a.id)?.name ?? "gone")
            try? FileManager.default.removeItem(at: Paths.support.appendingPathComponent("accounts.json"))
        }
    }
}

/// Keeps the main window off screen while the onboarding is open at launch, then shows it where it was. The window is
/// SwiftUI's own (its saved frame untouched): it is caught as it is made, before it is ever drawn, made clear and
/// ordered out, and ordered out again if SwiftUI brings it up.
@MainActor
final class MainWindowHold {
    private(set) weak var window: NSWindow?
    private(set) var held = false
    private var observers: [NSObjectProtocol] = []

    func attach(_ w: NSWindow) {
        guard window !== w else { return }
        window = w
        if held { hide(w) }
    }

    func hold() {
        held = true
        if let w = window { hide(w) }
    }

    private func hide(_ w: NSWindow) {
        w.alphaValue = 0
        w.ignoresMouseEvents = true
        w.isExcludedFromWindowsMenu = true
        w.orderOut(nil)
        guard observers.isEmpty else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.didChangeOcclusionStateNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: w, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, self.held, let w = note.object as? NSWindow, w.isVisible else { return }
                    w.orderOut(nil)
                    OnboardingState.shared.window?.makeKeyAndOrderFront(nil)
                }
            })
        }
        // SwiftUI orders a new window front after making its content.
        DispatchQueue.main.async { [weak self, weak w] in if self?.held == true { w?.orderOut(nil) } }
    }

    /// Shows the main window again. False when there is none to show (SwiftUI is then asked for a new one).
    @discardableResult
    func release(activate: Bool = true) -> Bool {
        guard held else { return true }
        held = false
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let w = window else { return false }
        w.ignoresMouseEvents = false
        w.isExcludedFromWindowsMenu = false
        w.alphaValue = 1
        if activate {
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
        } else {
            w.orderFront(nil)
        }
        return true
    }
}

/// What the first-run window shows and does. The sign-ins live here and not in the view, so that one still going on
/// when Open is pressed ends well and its account gets its name.
@MainActor
final class OnboardingState: ObservableObject {
    static let shared = OnboardingState()

    /// How far a logo's account is: its mark, and the word under it. An open or failed one connects with a click.
    enum Link: Equatable { case open, missing, waiting, failed, connected }

    /// Fixed values for the pictures and checks: nothing is saved and no sign-in starts.
    struct Preview { var links: [Provider: Link] = [:]; var agreed = false; var under: Provider?; var hello = false }
    typealias Moment = FirstRunCat.Moment

    @Published var shown = false
    /// Kept as it is typed at a first launch: the window comes back as it was when the app quits before Open.
    @Published var name = "" { didSet { if shown, !fromMenu, preview == nil { UserDefaults.standard.set(name.trimmed, forKey: Prefs.userName) } } }
    @Published var preview: Preview?
    @Published private(set) var fromMenu = false
    /// What is asked now. Kept like the name, so the window comes back there.
    @Published private(set) var moment: Moment = .name { didSet { if shown, !fromMenu, preview == nil { UserDefaults.standard.set(moment.rawValue, forKey: Onboarding.momentKey) } } }
    /// Your icon, one of FirstRunKitten's ids; nil while it is something else (initials, a picture of yours).
    @Published var kitten: String? { didSet { if shown, !fromMenu, preview == nil { keepKitten() } } }
    /// Before anything is asked: the three kittens in a heap, and the button that wakes them. Not when the app quit midway.
    @Published private(set) var hello = false
    /// The button was pressed: all of them look up, then the black one climbs to the window's edge.
    @Published private(set) var woken = false
    /// Open was pressed: the kitten slips away, then the app comes.
    @Published private(set) var leaving = false
    /// The last step was a step back, so what is asked comes from the other side.
    private(set) var backward = false
    weak var scene: FirstRunSceneView?
    /// Only the yes to the reports: an existing install that hasn't said it.
    var agreeOnly: Bool { moment == .agree }
    private var checked = false

    /// The main window, kept back while the launch's window is open.
    let hold = MainWindowHold()
    var holdsMain: Bool { hold.held }
    /// The onboarding's own window while it is open (OnboardingView adopts it).
    private(set) weak var window: NSWindow?
    /// Opens the onboarding's Window scene: SwiftUI's action, kept from the main window's view.
    var openWindow: OpenWindowAction?
    /// How many times the window was asked for (checks).
    private(set) var windowRequests = 0
    private var closeObserver: NSObjectProtocol?

    /// The main window as SwiftUI makes it, before it is drawn: this is when a launch decides what it shows.
    func attachMain(_ w: NSWindow, check: Bool = true) {
        hold.attach(w)
        if check { launchCheck() }
    }

    /// At launch: the whole page on a fresh data folder; an existing user is marked done, so it never comes up by
    /// itself later, and sees the Agree window once if they haven't agreed to the reports.
    func launchCheck() {
        guard !checked, !Lifecycle.developerRun else { return }
        checked = true
        if Lifecycle.isPrimary { ReportPrefs.keepEarlierYes() }
        let plan = Onboarding.launchPlan(Onboarding.currentFacts, agreed: ReportPrefs.agreed)
        if Lifecycle.isPrimary { UserDefaults.standard.set(true, forKey: plan == .full ? Onboarding.begunKey : Onboarding.doneKey) }
        begin(plan, primary: Lifecycle.isPrimary, developerRun: false)
    }

    /// Opens what the plan asks for, with the main window kept back until it is done.
    func begin(_ plan: Onboarding.Plan, primary: Bool, developerRun: Bool) {
        if Onboarding.holdsMain(plan, developerRun: developerRun, primary: primary) { hold.hold() }
        guard !developerRun else { return }
        switch plan {
        case .full: open(fromMenu: false)
        case .agree: if primary { openAgree() }
        case .none: break
        }
    }

    /// Open is also the yes to the reports until it was given.
    var needsAgree: Bool { preview.map { !$0.agreed } ?? !ReportPrefs.agreed }

    func open(fromMenu: Bool = true) {
        if shown, fromMenu { present(); return }      // already open (the launch's, or the menu's): bring it up
        self.fromMenu = fromMenu
        preview = nil
        (leaving, backward) = (false, false)
        name = Onboarding.userName.isEmpty ? Onboarding.suggestedName : Onboarding.userName
        // The first one until you pick, unless your icon is something else already.
        let d = UserDefaults.standard, icon = d.string(forKey: FirstRunKitten.key)
        kitten = icon == nil ? FirstRunKitten.all[0].id : icon.flatMap(FirstRunKitten.named)?.id
        moment = fromMenu ? .name : Moment(rawValue: d.integer(forKey: Onboarding.momentKey)).flatMap { $0 == .agree ? nil : $0 } ?? .name
        (hello, woken) = (moment == .name, false)
        dropFailed()
        present()
        Task { missing = await Task.detached { Onboarding.missing() }.value }
    }

    func openAgree() {
        fromMenu = false
        preview = nil
        leaving = false
        moment = .agree
        (hello, woken) = (false, false)
        present()
    }

    /// The window with made-up values, for the pictures.
    func show(_ p: Preview, _ moment: Moment, name: String = "", kitten: String? = nil, fromMenu: Bool = false) {
        preview = p
        (self.name, self.kitten, self.fromMenu, leaving) = (name, kitten, fromMenu, false)
        (hello, woken) = (p.hello, false)
        self.moment = moment
        present()
    }

    // MARK: from one thing to the next

    /// They look at you for a moment, then the first question comes.
    func wakeUp(calm: Bool) {
        guard hello, !woken, !leaving else { return }
        woken = true
        let of = windowRequests
        DispatchQueue.main.asyncAfter(deadline: .now() + (calm ? 0.5 : 0.95)) { [weak self] in
            // Closed and opened again in the meantime: that one sleeps.
            guard let self, self.woken, self.windowRequests == of else { return }
            self.hello = false
        }
    }

    var canGoBack: Bool { moment != .name && moment != .agree }

    func goOn() {
        guard !leaving, !hello, let next = Moment(rawValue: moment.rawValue + 1), next != .agree, moment != .agree else { return }
        backward = false
        moment = next
    }
    func goBack() {
        guard !leaving, canGoBack, let was = Moment(rawValue: moment.rawValue - 1) else { return }
        backward = true
        moment = was
    }

    /// Which of the twelve it is.
    var kittenPlace: Int? { FirstRunKitten.all.firstIndex { $0.id == kitten } }
    /// The arrow keys over the kittens.
    func moveKitten(_ way: MoveCommandDirection) {
        let to = (kittenPlace ?? 0) + (way == .left ? -1 : way == .right ? 1 : way == .up ? -FirstRunKitten.across : FirstRunKitten.across)
        if FirstRunKitten.all.indices.contains(to) { kitten = FirstRunKitten.all[to].id }
    }
    private func keepKitten() { if let kitten { UserDefaults.standard.set(kitten, forKey: FirstRunKitten.key) } }

    /// Open: the kitten slips away first, then the app comes forward.
    func leave(calm: Bool) {
        guard shown, !leaving else { return }
        leaving = true
        DispatchQueue.main.asyncAfter(deadline: .now() + (calm ? 0.12 : 0.43)) { self.finish() }
    }

    /// Shows the window: brings it up if it is open, else asks SwiftUI for it.
    func present() {
        shown = true
        if let window, window.isVisible { window.makeKeyAndOrderFront(nil); return }
        windowRequests += 1
        openWindow?(id: Onboarding.windowId)
        // SwiftUI brings back the same window when it is opened again, without moving its views: find it by title.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.shown, self.window == nil,
                  let w = NSApp.windows.first(where: { $0.title == Onboarding.windowTitle && $0.isVisible }) else { return }
            self.adopt(w)
        }
    }

    /// Done (or the menu's window put away): the main window comes up where it was, then this one goes.
    func close() {
        shown = false
        dropFailed()
        if hold.held, !hold.release(activate: window != nil) { openWindow?(id: Onboarding.mainWindowId) }
        let w = window
        window = nil
        w?.close()
    }

    /// The window SwiftUI made for it: no restoring it at the next launch, and its own size and place.
    func adopt(_ w: NSWindow) {
        guard window !== w else { return }
        window = w
        w.isRestorable = false
        w.hidesOnDeactivate = false
        w.styleMask.remove(.resizable)
        w.backgroundColor = NSColor(Theme.adaptive(light: Theme.hex(0xE4E4E6), dark: Theme.hex(0x1D1D1F)))
        w.isMovableByWindowBackground = true
        w.standardWindowButton(.zoomButton)?.isHidden = true
        w.standardWindowButton(.miniaturizeButton)?.isHidden = true
        closeObserver.map(NotificationCenter.default.removeObserver)
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self, weak w] _ in
            MainActor.assumeIsolated { if let w { self?.windowClosed(w) } }
        }
        // SwiftUI gives a new window its scene's size and place right after this, so ours come then, before it is seen.
        if !w.isVisible { w.alphaValue = 0 }
        DispatchQueue.main.async {
            if self.shown { self.place(w); w.alphaValue = 1 } else { w.close() }    // brought back by the system with nothing to show
        }
    }

    /// The whole window's size, title bar area included (it is hidden); in the middle of the screen, or of the app
    /// when the menu opened it.
    private func place(_ w: NSWindow) {
        w.setContentSize(Onboarding.windowSize)
        guard fromMenu, let main = hold.window, main.isVisible else { w.center(); return }
        let f = main.frame, size = w.frame.size
        w.setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.midY - size.height / 2 + f.height * 0.06))
    }

    /// The window's close button. At launch there is no way into the app without it, so closing it quits; from the
    /// menu it just closes.
    private func windowClosed(_ w: NSWindow) {
        closeObserver.map(NotificationCenter.default.removeObserver)
        closeObserver = nil
        guard window === w else { return }
        window = nil
        guard shown else { return }
        shown = false
        dropFailed()
        if hold.held, !Lifecycle.developerRun { NSApp.terminate(nil) }
    }

    /// Open, and the Agree window's button: keeps the name and the yes to the reports, and lets the app in. With no
    /// account yet it opens on Accounts. The pictures (preview) save nothing.
    func finish() {
        guard shown else { return }      // Return reaches the name field and the button
        defer { close() }
        guard preview == nil else { return }
        if !ReportPrefs.agreed { ReportPrefs.agree(); ReportUploader.shared.scheduleFlush(after: 5) }
        guard !agreeOnly else { return }
        let d = UserDefaults.standard
        d.set(name.trimmed, forKey: Prefs.userName)
        keepKitten()
        d.set(true, forKey: Onboarding.doneKey)
        for k in [Onboarding.begunKey, Onboarding.momentKey] { d.removeObject(forKey: k) }
        if Provider.allCases.allSatisfy({ connected($0).isEmpty }) { AppModel.shared.selection = .accounts }
    }

    // MARK: connecting

    lazy var accounts = AppModel.shared.accounts
    @Published private var missing: Set<Provider> = []
    @Published private var starting: Provider?       // its empty profile is being made
    @Published private var signing: String?          // the account being signed in
    private var made = false                         // its empty profile was made here (Cancel removes it)
    private var unnamed: Set<String> = []            // new accounts whose email isn't known yet
    private var naming: AnyCancellable?

    /// Accounts on this Mac that are signed in, for one provider; one whose sign-in just ended well counts at once.
    func connected(_ p: Provider) -> [Account] {
        accounts.accounts(for: p).filter { $0.host == nil && (accounts.isSignedIn($0.id) || accounts.signIn[$0.id]?.ok == true) }
    }

    func link(_ p: Provider) -> Link {
        if let preview { return preview.links[p] ?? .open }
        if !connected(p).isEmpty { return .connected }
        if starting == p { return .waiting }
        if let a = accounts.account(signing), a.provider == p { return accounts.signIn[a.id]?.ok == false ? .failed : .waiting }
        return missing.contains(p) ? .missing : .open
    }

    /// The same sign-in as Add Account: a new profile in Coworker Code's folder, the official page in the browser.
    /// Antigravity has one sign-in per Mac, opened in Terminal.
    func connect(_ p: Provider) {
        guard preview == nil, starting == nil, [.open, .failed].contains(link(p)) else { return }
        cancelSignIn()
        // One left empty by a sign-in that never ended (the app quit midway) is used before another is made.
        let mine = accounts.accounts(for: p), left = mine.first { AccountStore.isOwn($0) && $0.name == "New account" && accounts.auth[$0.id]?.signedIn == false }
        if let a = p == .antigravity ? mine.first : left {
            accounts.startSignIn(a)
            follow(a, made: false)
        } else if p != .antigravity {
            starting = p
            Task {
                let a = await accounts.create(provider: p, name: "", email: nil, host: nil)
                accounts.startSignIn(a)
                follow(a, made: true)
                starting = nil
            }
        }
    }

    func follow(_ a: Account, made: Bool) {
        signing = a.id
        self.made = made
        unnamed.insert(a.id)
        naming = accounts.$accounts.receive(on: DispatchQueue.main).sink { [weak self] _ in MainActor.assumeIsolated { self?.nameSignedIn() } }
    }

    /// Esc: stops the sign-in that waits, else goes a step back, and from the first puts the menu's window away. At launch
    /// there is nothing before the first.
    var canEscape: Bool { waitsForBrowser || canGoBack || fromMenu }
    func escape() { if waitsForBrowser { cancelSignIn() } else if canGoBack { goBack() } else if fromMenu { close() } }
    var waitsForBrowser: Bool { Provider.allCases.contains { link($0) == .waiting } }

    /// Stops the sign-in under way, and takes the empty profile made for it away again. One that ended well stays.
    func cancelSignIn() {
        guard let id = signing else { return }
        signing = nil
        guard accounts.signIn[id]?.ok != true else { return }
        accounts.cancelSignIn(id)
        accounts.signIn[id] = nil
        if made, let a = accounts.account(id), !accounts.isSignedIn(id) { accounts.remove(a) }
    }

    /// A sign-in that failed leaves nothing behind when the window goes; one still waiting goes on (Accounts shows it).
    private func dropFailed() { if accounts.signIn[signing ?? ""]?.ok == false { cancelSignIn() } }

    /// Once signed in, a new account takes the part of its email before @ as its name (as Add Account does).
    func nameSignedIn() {
        for id in unnamed {
            guard var a = accounts.account(id) else { unnamed.remove(id); continue }     // cancelled
            guard accounts.signIn[id]?.ok == true || accounts.isSignedIn(id), let local = a.email?.split(separator: "@").first, !local.isEmpty else { continue }
            unnamed.remove(id)
            guard a.name == "New account" || a.name.isEmpty else { continue }
            a.name = local.prefix(1).uppercased() + local.dropFirst()
            accounts.update(a)
        }
        if unnamed.isEmpty { naming = nil }
    }

    /// Back in the app while Antigravity waits: its sign-in ended in Terminal, or not yet. Nothing else tells.
    func cameBack() {
        guard shown, preview == nil, let a = accounts.account(signing), a.provider == .antigravity, link(.antigravity) == .waiting else { return }
        Task { await accounts.refresh() }
    }
}

/// Calls back with the window a view is put in, as soon as it is (before the window is first drawn).
struct WindowHook: NSViewRepresentable {
    var attach: (NSWindow) -> Void

    final class HookView: NSView {
        var attach: ((NSWindow) -> Void)?
        override func viewWillMove(toWindow w: NSWindow?) {
            super.viewWillMove(toWindow: w)
            if let w { attach?(w) }
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let w = window { attach?(w) }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> HookView {
        let v = HookView()
        v.attach = attach
        return v
    }

    func updateNSView(_ v: HookView, context: Context) { v.attach = attach }
}

/// In the main window (RootView): catches the window as it is made, so a launch with the onboarding keeps it hidden,
/// and hands SwiftUI's openWindow to the onboarding. Draws nothing.
struct OnboardingGate: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        WindowHook { OnboardingState.shared.attachMain($0) }
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .onAppear {
                let s = OnboardingState.shared
                s.openWindow = openWindow
                if s.shown { s.present() }
            }
    }
}
