import SwiftUI
import AppKit

// A guest's way in: the invite's page opens the app (polyamorous://join?ticket=…), or you paste the link here, or type the address you
// were invited with. A code by mail proves the address. Nothing is added before you said yes: any page can open such a link.

@MainActor
final class GuestJoin: ObservableObject {
    static let shared = GuestJoin()

    struct Offer: Equatable { var ticket: String, host: String, gift: String, seat: Bool, email: String }
    enum Step: Equatable {
        case ask
        case address(link: String, host: String, gift: String, hint: String?)
        case code(id: String, email: String)
        case offer(Offer)
        case done(host: String, gift: String, seat: Bool)
    }
    @Published var shown = false
    @Published var step: Step = .ask { didSet { problem = nil } }
    @Published private(set) var busy = false
    @Published var problem: String?
    /// Claude Code isn't on this Mac: a guest can't ask anything without it.
    @Published private(set) var needsClaude = false

    enum Typed: Equatable { case link(String), email(String) }
    /// What somebody pasted or typed: the invite's link, wherever it stands in the text, or an address.
    nonisolated static func read(_ text: String, site: URL = Guests.site) -> Typed? {
        let t = text.trimmed
        if let r = t.range(of: NSRegularExpression.escapedPattern(for: site.absoluteString) + #"/?#[\w-]{16,64}"#, options: .regularExpression) { return .link(String(t[r].split(separator: "#").last ?? "")) }
        return t.range(of: #"^[^\s@<>"',;]{1,64}@[^\s@<>"',;]+\.[^\s@<>"',;]{2,}$"#, options: .regularExpression) != nil ? .email(t.lowercased()) : nil
    }
    nonisolated static func ticket(in url: URL) -> String? {
        guard url.scheme?.lowercased() == "polyamorous", url.host?.lowercased() == "join",
              let t = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "ticket" })?.value,
              t.range(of: #"^[\w-]{20,64}$"#, options: .regularExpression) != nil else { return nil }
        return t
    }

    /// From a button: paste the link, or type the address.
    func start() { step = .ask; shown = true }

    /// A link of the app's own was opened.
    func open(_ url: URL) {
        guard let t = Self.ticket(in: url) else { return }
        NSApp.activate(ignoringOtherApps: true)
        if !OnboardingState.shared.shown {
            if let w = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix(Onboarding.mainWindowId) == true }) { if w.isMiniaturized { w.deminiaturize(nil) }; w.makeKeyAndOrderFront(nil) }
            else { OnboardingState.shared.openWindow?(id: Onboarding.mainWindowId) }
        }
        AppModel.shared.showAddAccount = false
        step = .ask
        shown = true
        work { let j = try await Guests.call("join/look", ["ticket": t]); self.step = .offer(Self.offer(j, t)) }
    }

    private static func offer(_ j: JSON, _ ticket: String) -> Offer {
        Offer(ticket: ticket, host: j.s("host") ?? "A friend", gift: j.s("gift") ?? "credit", seat: j.s("pays") == "seat", email: j.s("email") ?? "")
    }

    func typed(_ text: String) {
        switch Self.read(text) {
        case .link(let l): work { let j = try await Guests.call("join/look", ["link": l]); self.step = .address(link: l, host: j.s("host") ?? "A friend", gift: j.s("gift") ?? "credit", hint: j.s("hint")) }
        case .email(let e): send(e, link: nil)
        case nil: problem = "Paste the whole link from your invite, or type your mail address."
        }
    }
    func send(_ email: String, link: String?) {
        guard case .email(let e) = Self.read(email) else { problem = "That isn't a mail address."; return }
        var b: JSON = ["email": e]
        b["link"] = link
        work { let j = try await Guests.call("join/code", b); self.step = .code(id: j.s("id") ?? "", email: e) }
    }
    /// The six digits are the yes: they were typed in this app.
    func verify(_ id: String, _ digits: String) {
        work { let j = try await Guests.call("join/verify", ["id": id, "code": digits]); try await self.enter(Self.offer(j, j.s("ticket") ?? "")) }
    }
    func accept(_ o: Offer) { work { try await self.enter(o) } }

    private func enter(_ o: Offer) async throws {
        let j = try await Guests.call("join/key", ["ticket": o.ticket]), accounts = AppModel.shared.accounts
        if j.s("pays") == "seat" {
            // A seat is Anthropic's to open: they sign in there, as themselves.
            let a = await accounts.create(provider: .claude, name: "", email: o.email, host: nil)
            accounts.startSignIn(a, email: o.email)
        } else { _ = try await Guests.settle(id: j.s("id") ?? "", key: j.s("key") ?? "", host: o.host) }
        needsClaude = Shell.which("claude") == nil
        step = .done(host: o.host, gift: o.gift, seat: o.seat)
    }

    /// Anthropic's own installer, as its page says to run it.
    func installClaude() {
        work {
            let r = await Shell.run("/bin/bash", ["-c", "set -o pipefail; curl -fsSL https://claude.ai/install.sh | bash"], timeout: 600)
            guard r.ok, Shell.which("claude") != nil else { throw Guests.Trouble(text: "Claude Code couldn't be installed. Get it at claude.com/claude-code.") }
            self.needsClaude = false
            await AppModel.shared.accounts.refresh()
            await AppModel.shared.usage.refreshAll()
        }
    }

    private func work(_ f: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        problem = nil
        Task {
            do { try await f() } catch { problem = (error as? Guests.Trouble)?.text ?? "The guest server can't be reached. Try again." }
            busy = false
        }
    }

    func close() { shown = false }
    func setForTests(_ s: Step, needsClaude: Bool = false) { step = s; self.needsClaude = needsClaude }
}

/// The way in on whichever window is there: the first run's or the main one.
struct GuestJoinHost: ViewModifier {
    let firstRun: Bool
    @ObservedObject private var join = GuestJoin.shared
    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { join.shown && OnboardingState.shared.shown == firstRun }, set: { if !$0 { join.close() } })) { GuestJoinView { join.close() }.padding(24).frame(width: 380) }
    }
}

struct GuestJoinView: View {
    let close: () -> Void
    @ObservedObject private var join = GuestJoin.shared
    @State private var text = ""
    @FocusState private var here: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch join.step {
            case .ask: page("Come in as a guest", "Paste the link from your invite, or type the mail address you were invited with.", hint: "Link or mail address", go: "Go On") { join.typed(text) }
            case .address(let link, let host, let gift, let hint):
                page("\(host) gives you \(gift)", hint.map { "Type the address the invite was sent to, \($0). A code goes there." } ?? "Type your mail address. A code goes there.", hint: hint ?? "you@example.com", go: "Send the Code") { join.send(text, link: link) }
            case .code(let id, let email): page("Look in your mail", "If \(email) was invited, six digits are on their way to it.", hint: "Six digits", go: "Go On") { join.verify(id, text) }
            case .offer(let o):
                head("\(o.host) gives you \(o.gift)", o.seat ? "You sign in at claude.ai with \(o.email)." : "Your chats use it until it is used up. \(o.host) sees what you spend, not what you write.")
                foot { Button("Not Now", action: close).keyboardShortcut(.cancelAction); Button(o.seat ? "Sign In" : "Use It") { join.accept(o) }.keyboardShortcut(.defaultAction).disabled(join.busy) }
            case .done(let host, let gift, let seat):
                head(seat ? "Finish in your browser" : "You're in", join.needsClaude ? "Claude Code does the work, and it isn't on this Mac yet." : seat ? "Accept Claude's mail first, then sign in with the same address." : "You have \(gift) from \(host).")
                foot {
                    if join.needsClaude { Button("Later", action: close).keyboardShortcut(.cancelAction); Button(join.busy ? "Installing…" : "Install Claude Code") { join.installClaude() }.keyboardShortcut(.defaultAction).disabled(join.busy) }
                    else { Button("Done", action: close).keyboardShortcut(.defaultAction) }
                }
            }
        }
        .onChange(of: join.step) { _, _ in text = ""; here = true }
        .onAppear { here = true }
    }

    private func head(_ title: String, _ words: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            Text(words).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let p = join.problem { Text(p).font(.callout).foregroundStyle(Theme.failed).fixedSize(horizontal: false, vertical: true) }
        }
    }

    @ViewBuilder private func page(_ title: String, _ words: String, hint: String, go: String, _ then: @escaping () -> Void) -> some View {
        head(title, words)
        TextField(hint, text: $text).textFieldStyle(.roundedBorder).focused($here).padding(.top, 14)
            .onChange(of: text) { _, t in if case .code = join.step, t.filter(\.isNumber).count == 6 { then() } }
        foot {
            if join.step != .ask { Button("Back") { join.step = .ask } }
            Button("Cancel", action: close).keyboardShortcut(.cancelAction)
            Button(go, action: then).keyboardShortcut(.defaultAction).disabled(join.busy || text.trimmed.isEmpty)
        }
    }

    private func foot<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 10) { if join.busy { ProgressView().controlSize(.small) }; Spacer(); content() }.font(.callout).padding(.top, 20)
    }
}
