import SwiftUI

// What a person sees of a job that something outside starts (JobTriggers.swift, MacLine.swift): the part of the job's form
// that picks the event or shows the webhook's address, the marks in the Jobs list, the row in the thread that says what
// started a run, and in its answers what the app doesn't open by itself.

// MARK: the form

/// On a schedule, when something happens, or a webhook; below it what the choice needs.
struct JobStartRows: View {
    @Binding var job: Job
    /// The job as it is saved, if it is.
    var saved: Job?
    @ObservedObject private var line = MacLine.shared

    private enum Way: Hashable { case time, event, webhook }
    private var way: Binding<Way> {
        Binding(get: { job.trigger.map { $0.kind == .webhook ? .webhook : .event } ?? .time }, set: { w in
            var t = JobTrigger(w == .webhook ? .webhook : .event)
            if let old = job.trigger { (t.may, t.apps) = (old.may, old.apps.filter { $0 != old.app }) }
            job.trigger = w == .time ? nil : t
            if w != .time, job.provider != .claude { (job.provider, job.model) = (.claude, "") }
            hold()
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            FormRow("Starts") {
                Picker("", selection: way) {
                    Text("On a schedule").tag(Way.time)
                    Text("When something happens").tag(Way.event)
                    Text("Webhook").tag(Way.webhook)
                }
                .pickerStyle(.segmented).labelsHidden().accessibilityLabel("Starts")
            }
            if job.trigger != nil {
                TriggerRows(job: job, trigger: Binding(get: { job.trigger ?? JobTrigger(.event) }, set: { job.trigger = $0 }))
            }
            if saved?.trigger?.kind == .webhook, job.trigger?.kind != .webhook {
                FormRow("") { Text("Saving this ends the webhook: its address stops working.").font(.system(size: 12)).foregroundStyle(Theme.text2) }
            }
        }
        .onAppear { hold(); line.freshen() }
        .onDisappear { line.draft = nil; line.forgetTest(job.id) }
    }

    /// A webhook has its address before the job is saved, or there would be nothing to copy.
    private func hold() { line.draft = job.trigger?.kind == .webhook ? job.id : nil }

    /// Whether the job can be saved.
    @MainActor
    static func ready(_ j: Job) -> Bool { j.trigger?.complete(Integrations.shared.event(j.trigger?.event)) ?? true }
}

/// A row of the job's form: its word on the left, as the others have it.
struct FormRow<C: View>: View {
    let label: String
    @ViewBuilder let content: () -> C
    init(_ label: String, @ViewBuilder _ content: @escaping () -> C) { (self.label, self.content) = (label, content) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(.caption.weight(.semibold)).frame(width: 60, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A form that would be taller than the screen scrolls, or Save would be out of reach. Any other is as it was.
struct FitsScreen: ViewModifier {
    @State private var tall: CGFloat = 0
    static var screen: CGFloat?        // the checks' and the pictures'
    private var most: CGFloat { (Self.screen ?? (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame.height ?? 800) - 60 }

    func body(content: Content) -> some View {
        ScrollView { content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 } }
            .scrollDisabled(tall <= most)
            .frame(height: tall == 0 ? nil : min(tall, most))
    }
}

private struct TriggerRows: View {
    let job: Job
    @Binding var trigger: JobTrigger
    @ObservedObject private var store = Integrations.shared
    @ObservedObject private var line = MacLine.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if store.there == false || store.shut {
                AppsSetup(short: true, again: store.shut).padding(.leading, 68)
            } else if store.catalog?.off == true {
                NotYet(why: "Starting a job this way isn't switched on for you yet. On a schedule it works.").padding(.leading, 68)
            } else if let why = store.catalog?.noJobs {
                NotYet(why: why).padding(.leading, 68)
            } else if trigger.kind == .webhook {
                WebhookRows(job: job)
                rights
            } else if trigger.event == nil {
                EventApps { trigger.pick($0) }.padding(.leading, 68)
            } else {
                EventRows(trigger: $trigger, has: line.account(job.id, trigger.app))
                // A job that listens already, or tried to. That its account is missing stands beside the app.
                if line.answers[job.id]?.needsAccount == nil, let why = line.trouble(job.id) {
                    FormRow("") { Text(why).font(.system(size: 12)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true) }
                }
                rights
            }
        }
        .task { await store.refresh(soon: true) }
    }

    @ViewBuilder private var rights: some View {
        FormRow("It may") {
            VStack(alignment: .leading, spacing: 5) {
                Picker("", selection: $trigger.may) { ForEach(Outside.May.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize().accessibilityLabel("It may")
                Text(trigger.may.help).font(.system(size: 12)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
            }
        }
        FormRow("Uses") { UsedApps(trigger: $trigger) }
    }
}

/// Nothing outside can start a job over this Humanlike server so far: why, and the way out.
private struct NotYet: View {
    let why: String
    @ObservedObject private var store = Integrations.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(why).font(.system(size: 13)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if store.busy.contains(Integrations.server) { ProgressView().controlSize(.small).frame(height: 28) }
                else if store.catalog?.off == true { WordButton(title: "Look again", size: 13) { Task { await store.refresh() } }.padding(.leading, -7) }
                else if store.catalog?.yours == true {
                    Button("Let only me change it") { Task { await store.onlyMine() } }.buttonStyle(InkButtonStyle(height: 28))
                    Text("They can still use it.").font(.system(size: 12)).foregroundStyle(Theme.text3)
                } else {
                    Button("Make your own") { store.openPage(Integrations.ownPage) }.buttonStyle(InkButtonStyle(height: 28))
                    WordButton(title: "Look again", size: 13) { Task { await store.refresh() } }
                }
            }
            if let p = store.problem { Text(p).font(.system(size: 12)).foregroundStyle(Theme.text2) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Every app that can start a job, by its logo: those you are signed in to first.
private struct EventApps: View {
    let pick: (CatalogEvent) -> Void
    @ObservedObject private var store = Integrations.shared

    var body: some View {
        let all = store.catalog?.eventApps ?? []
        if all.isEmpty {
            if let p = store.problem {
                HStack(spacing: 8) {
                    Text(p).font(.system(size: 12)).foregroundStyle(Theme.text2)
                    WordButton(title: "Try again") { Task { await store.refresh() } }
                }
            } else { ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 60) }
        } else {
            let shown = all.filter(\.ready) + all.filter { !$0.ready }
            // Not a lazy one: the sheet takes its height from it, and each would wait for the other.
            Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                ForEach(Array(stride(from: 0, to: shown.count, by: 6)), id: \.self) { i in
                    GridRow {
                        ForEach(i..<(i + 6), id: \.self) { k in
                            if k < shown.count { Tile(event: shown[k]) { pick(shown[k]) } } else { Color.clear.gridCellUnsizedAxes(.vertical) }
                        }
                    }
                }
            }
            .padding(.horizontal, -6)
        }
    }

    private struct Tile: View {
        let event: CatalogEvent
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                VStack(spacing: 6) {
                    AppLogo(id: event.app, name: event.appName, size: 28)
                    Text(event.appName).font(.system(size: 11)).foregroundStyle(Theme.text2).lineLimit(1).allowsTightening(true).minimumScaleFactor(0.75)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 8).padding(.horizontal, 2)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Theme.hover : .clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(event.ready ? event.appName : "\(event.appName): not signed in yet")
        }
    }
}

/// The picked app: whose account, what happens there, and what narrows it.
private struct EventRows: View {
    @Binding var trigger: JobTrigger
    /// The account it listens to already.
    var has: String?
    @ObservedObject private var store = Integrations.shared

    var body: some View {
        let e = store.event(trigger.event), app = trigger.app ?? ""
        FormRow("") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    AppLogo(id: app, name: trigger.appName ?? "", size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(trigger.appName ?? "").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text1)
                        Text(under(e)).font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    if let e, !e.ready { Button("Sign in") { store.signIn(app) }.buttonStyle(InkButtonStyle(height: 26)) }
                    WordButton(title: "Change", help: "Another app") { trigger.event = nil }
                }
                let all = store.catalog?.events(of: app) ?? []
                if all.count > 1 {
                    FlowLayout(spacing: 4, lineSpacing: 4) { ForEach(all) { one in Chip(title: one.name, on: one.id == trigger.event) { trigger.pick(one) } } }
                        .padding(.leading, -8)
                } else { Text(trigger.eventName ?? "").font(.system(size: 13)).foregroundStyle(Theme.text1) }
                if let e, !e.fields.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(e.fields) { f in
                            HStack(spacing: 8) {
                                Text(f.label).font(.system(size: 12)).foregroundStyle(Theme.text2).lineLimit(1).frame(width: 150, alignment: .leading)
                                TextField("", text: Binding(get: { trigger.fields[f.key] ?? "" }, set: { trigger.fields[f.key] = $0.isEmpty ? nil : $0 }),
                                          prompt: Text(f.required ? "Needed" : "Any")).textFieldStyle(.roundedBorder)
                                    .accessibilityLabel(f.label)
                            }
                        }
                    }
                }
            }
        }
    }

    private func under(_ e: CatalogEvent?) -> String {
        guard let e else { return store.catalog == nil ? "" : "Not offered any more" }
        if store.signingIn == e.app { return "Waiting for your sign-in in the browser" }
        let who = e.open ? "Public, needs no account" : has ?? e.account ?? "Not signed in"
        return who + (e.ready ? e.everyMinutes.map { $0 == 1 ? ", looked at every minute" : ", looked at every \($0) minutes" } ?? "" : "")
    }

    private struct Chip: View {
        let title: String
        let on: Bool
        let action: () -> Void
        @State private var hovering = false
        var body: some View {
            Button(action: action) {
                Text(title).font(.system(size: 12, weight: on ? .medium : .regular)).foregroundStyle(on ? Theme.text1 : Theme.text2)
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(on ? Theme.soft : hovering ? Theme.hover : .clear))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .accessibilityAddTraits(on ? .isSelected : [])
        }
    }
}

/// The apps a run can reach: their logos, and a menu to change them.
private struct UsedApps: View {
    @Binding var trigger: JobTrigger
    @ObservedObject private var store = Integrations.shared
    @State private var adding = false

    var body: some View {
        let picked = trigger.apps.compactMap { store.app($0) }, off = picked.first { !$0.on }
        let can = store.added.filter { !$0.waitsForSignIn || trigger.apps.contains($0.id) }
        HStack(spacing: 8) {
            ForEach(picked) { a in AppLogo(id: a.id, name: a.name, size: 20).opacity(a.on ? 1 : 0.4).help(a.on ? a.name : "\(a.name) isn't added yet") }
            if let away = store.catalog?.cantAnswer(trigger) { Text("A run can't answer in \(away) yet").font(.system(size: 12)).foregroundStyle(Theme.text2) }
            else if picked.isEmpty { Text("No app").font(.system(size: 12)).foregroundStyle(Theme.text3) }
            Menu {
                ForEach(can) { a in
                    Toggle(a.name, isOn: Binding(get: { trigger.apps.contains(a.id) }, set: { on in
                        trigger.apps.removeAll { $0 == a.id }
                        if on { trigger.apps.append(a.id) }
                    }))
                }
                if can.isEmpty { Text("Add apps under Library, Apps") }
            } label: {
                Image(systemName: "plus").font(.system(size: 12)).foregroundStyle(Theme.text2).frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("The only apps of yours a run can reach").accessibilityLabel("Apps a run can use: " + (picked.isEmpty ? "none" : picked.map(\.name).joined(separator: ", ")))
            if let off {
                Text("\(off.name) isn't added yet").font(.system(size: 12)).foregroundStyle(Theme.text3)
                if store.busy.contains(off.id) { ProgressView().controlSize(.mini) }
                else if store.catalog?.canChange == true { WordButton(title: "Add", help: "Your agents get \(off.name)", strong: true) { if store.shares(off) { adding = true } else { Task { await store.add(off) } } }.asksToAdd(off, $adding) }
            }
        }
        .frame(height: 24)
    }
}

/// The webhook's address, a test, and who may call it.
private struct WebhookRows: View {
    let job: Job
    @ObservedObject private var line = MacLine.shared
    @State private var copied = false
    @State private var asking = false
    @State private var signer: String?
    @State private var secret = ""

    static let signers = [("github", "GitHub"), ("stripe", "Stripe"), ("standard", "Standard Webhooks")]
    private static func name(_ id: String?) -> String? { signers.first { $0.0 == id }?.1 }

    var body: some View {
        FormRow("Address") {
            if let h = line.hooks[job.id] {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Text(h.address).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.text1).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Spacer(minLength: 4)
                        Button(copied ? "Copied" : "Copy") { copy(h.address) }.buttonStyle(SoftButtonStyle(height: 26))
                    }
                    HStack(spacing: 4) {
                        test(h)
                        Spacer(minLength: 4)
                        WordButton(title: "New address", help: "The one above stops working") { asking = true }
                    }
                    .frame(height: 24).padding(.horizontal, -7)
                }
                .confirmationDialog("Make a new address?", isPresented: $asking) {
                    Button("New Address", role: .destructive) { line.forgetTest(job.id); line.renew(job.id) }
                } message: { Text("The old one stops working at once.") }
            } else if let why = line.untold[.webhook] ?? line.shut {
                HStack(spacing: 8) {
                    Text(why).font(.system(size: 12)).foregroundStyle(Theme.text2)
                    if line.shut == nil { WordButton(title: "Try again") { line.poke() } }
                }
            } else {
                HStack(spacing: 8) { ProgressView().controlSize(.mini); Text("Making an address").font(.system(size: 12)).foregroundStyle(Theme.text3) }.frame(height: 26)
            }
        }
        if let h = line.hooks[job.id] {
            FormRow("Open to") {
                VStack(alignment: .leading, spacing: 8) {
                    let waits = line.ordered(job.id), why = waits ? line.untold[.webhook] : nil
                    Picker("", selection: Binding(get: { signer ?? line.signer(job.id) ?? h.signed ?? "" }, set: { v in
                        secret = ""
                        signer = v.isEmpty || v == h.signed ? nil : v
                        if v.isEmpty, h.signed != nil { line.sign(job.id, nil) }
                    })) {
                        Text("Anyone who has the address").tag("")
                        ForEach(Self.signers, id: \.0) { Text("\($0.1), by its signature").tag($0.0) }
                    }
                    .labelsHidden().fixedSize().accessibilityLabel("Open to").disabled(waits && why == nil)
                    if let s = signer {
                        HStack(spacing: 8) {
                            SecureField("", text: $secret, prompt: Text("Its signing secret")).textFieldStyle(.roundedBorder).accessibilityLabel("Its signing secret")
                            Button("Use it") { line.sign(job.id, s, secret: secret.trimmed) }
                                .buttonStyle(SoftButtonStyle(height: 26)).disabled(secret.trimmed.count < 8 || waits && why == nil)
                        }
                    }
                    // Until the server says yes, anyone who has the address can call.
                    if waits, line.signer(job.id) != nil {
                        HStack(spacing: 8) {
                            Text("Not signed yet" + (why.map { ": " + $0 } ?? "")).font(.system(size: 12)).foregroundStyle(Theme.text2)
                            if why != nil { WordButton(title: "Try again") { line.poke() } }
                        }
                    }
                }
                .onChange(of: line.ordered(job.id)) { _, waits in if !waits { (signer, secret) = (nil, "") } }
            }
        }
    }

    @ViewBuilder private func test(_ h: MacLine.Hook) -> some View {
        if let who = Self.name(h.signed) {
            Text(line.trouble(job.id) ?? "Only calls signed by \(who). Send one from there to try it.").font(.system(size: 12)).foregroundStyle(Theme.text2).padding(.horizontal, 7)
        } else {
            switch line.tests[job.id] {
            case .sent: HStack(spacing: 7) { ProgressView().controlSize(.mini); Text("On its way") }.font(.system(size: 12)).foregroundStyle(Theme.text3).padding(.horizontal, 7)
            case .arrived(let s):
                HStack(spacing: 5) { Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)); Text(String(format: "Arrived in %.1f s", max(0.1, s))) }
                    .font(.system(size: 12)).foregroundStyle(Theme.text1).padding(.horizontal, 7)
                again("Again")
            case .failed(let why):
                Text(why).font(.system(size: 12)).foregroundStyle(Theme.text2).padding(.horizontal, 7)
                again("Again")
            case nil: again("Send a test")
            }
        }
    }
    private func again(_ title: String) -> some View { WordButton(title: title, help: "Calls the address and shows whether it arrives here. It starts no run.") { Task { await line.test(job.id) } } }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        copied = true
        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
    }
}

// MARK: starters

/// Under the starters of an empty Jobs page: three that something starts. Each opens the form, for it has to know your mail
/// or your repository first.
struct TriggerStarters: View {
    var edit: (Job) -> Void
    @EnvironmentObject var jobs: JobStore
    @ObservedObject private var store = Integrations.shared

    static func all(_ c: Catalog?) -> [Job] {
        func job(_ title: String, _ t: JobTrigger, _ prompt: String) -> Job {
            var j = Job(title: title, prompt: prompt, cwd: AppModel.shared.defaultFolder)
            j.trigger = t
            return j
        }
        var out: [Job] = []
        if let e = c?.event("gmail_email_received") {
            out.append(job("Reply drafts", JobTrigger(e), "If this email needs an answer from me, write a short draft of it and tell me what I have to decide. If not, start with \"All clear\"."))
        }
        if let e = c?.event("github_ci_failed") {
            var t = JobTrigger(e)
            t.may = .edits
            out.append(job("Failed checks", t, "Find out why this check failed and fix it on a branch of its own. Tell me what was wrong."))
        }
        if c != nil { out.append(job("Calls from your site", JobTrigger(.webhook), "Say in one line what came in, and whether it needs me.")) }
        return out
    }

    var body: some View {
        let list = Self.all(store.catalog).filter { s in !jobs.jobs.contains { $0.title == s.title } }
        VStack(spacing: 0) { ForEach(list) { j in Row(job: j) { edit(j) } } }
            .frame(maxWidth: 420)
            .padding(.horizontal, -10)
            .task { await store.refresh(soon: true) }
    }

    private struct Row: View {
        let job: Job
        let action: () -> Void
        @State private var hovering = false
        private var lit: Bool { LookShots.offline ? JobStarters.under == job.title : hovering }

        var body: some View {
            Button(action: action) {
                HStack(spacing: 10) {
                    JobMark(trigger: job.trigger, size: 20)
                    Text(job.title).font(.system(size: 13)).foregroundStyle(Theme.text1)
                    Spacer(minLength: 12)
                    Text(job.trigger?.eventName ?? "Webhook").font(.system(size: 12)).foregroundStyle(Theme.text3)
                    Image(systemName: "plus").font(.system(size: 13)).foregroundStyle(lit ? Theme.text1 : Theme.text2).frame(width: 16)
                }
                .padding(.horizontal, 10).frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(lit ? Theme.hover : .clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(job.prompt)
            .accessibilityLabel("New job: \(job.title), \(job.summary)")
        }
    }
}

// MARK: a new job from the Apps page

extension JobTrigger {
    /// The next new job's form begins with this: an event picked on the Apps page.
    @MainActor static var asked: Job?

    @MainActor static func newJob(_ e: CatalogEvent) {
        let m = AppModel.shared
        var j = Job(title: "", prompt: "", cwd: m.defaultFolder)
        j.trigger = JobTrigger(e)
        asked = j
        (m.jobsFilter, m.selection, m.newJobRequested) = (nil, .jobs, true)
    }

    @MainActor static func take() -> Job? { defer { asked = nil }; return asked }
}

// MARK: the Jobs list

/// What starts a job, as a picture: the app's logo; gray for a webhook and a time.
struct JobMark: View {
    var trigger: JobTrigger?
    var size: CGFloat = 24

    var body: some View {
        if let t = trigger, t.kind == .event, let app = t.app { AppLogo(id: app, name: t.appName ?? "", size: size) }
        else { Image(systemName: trigger != nil ? "link" : "clock").font(.system(size: size * 0.62)).foregroundStyle(Theme.text3).frame(width: size, height: size).accessibilityHidden(true) }
    }
}

/// Over the jobs, while a list that couldn't be read whole lies beside theirs.
struct BrokenJobs: View {
    let file: URL
    @EnvironmentObject var jobs: JobStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Some jobs couldn't be read. The old list is kept. Nothing outside starts a job until you have looked.")
                .font(.system(size: 13)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Show the old list") { NSWorkspace.shared.activateFileViewerSelecting([file]) }.buttonStyle(SoftButtonStyle(height: 26))
                WordButton(title: "Go on without them", help: "The jobs below are all there are. Addresses of the others stop working.", size: 13) { jobs.goOn() }
            }
        }
    }
}

/// In a job's menu: what waits is thrown away.
struct ClearWaiting: View {
    let job: Job
    @ObservedObject private var mail = JobMail.shared
    var body: some View { if let n = mail.waits[job.id] { Button("Clear \(n) Waiting") { mail.clear(job.id) } } }
}

/// Where a job that waits for something is: listening, or what keeps it from that.
struct TriggerState: View {
    let job: Job
    let now: Date
    @ObservedObject private var line = MacLine.shared
    @ObservedObject private var mail = JobMail.shared
    @ObservedObject private var store = Integrations.shared

    /// A job with a waiting step or an end says that in its own words, and so does a paused one that nothing waits for.
    static func says(_ j: Job) -> Bool { (j.queue ?? []).isEmpty && (j.listens || !j.enabled && JobMail.shared.waits[j.id] != nil) }

    var body: some View {
        Group {
            if job.enabled, let app = needs {
                Button("Sign in to \(job.trigger?.appName ?? "the app")") { store.signIn(app) }.buttonStyle(QuietButton())
                    .task { await store.refresh(soon: true) }
            } else if job.enabled, job.inFlight == nil, waits > 0, AppModel.shared.jobs.stuck(job) == JobStore.signIn {
                Button("\(JobStore.signIn). \(pile)") { AppModel.shared.selection = .accounts }.buttonStyle(QuietButton()).help("No Claude account on this Mac can run it")
            } else {
                Text(words).font(.caption).foregroundStyle(quiet ? Theme.text3 : Theme.text2).lineLimit(1).help(tip)
            }
        }
        .onAppear { line.freshen() }
    }

    private var needs: String? { line.answers[job.id]?.needsAccount }
    private var waits: Int { mail.waits[job.id] ?? 0 }
    private var dropped: String? { mail.lost[job.id].map { "\($0) dropped" } }
    private var pile: String { "\(waits) waiting" + (dropped.map { ", " + $0 } ?? (waits >= mail.most ? ", no room for more" : "")) }
    private var quiet: Bool { words == "Listening" || words == "Connecting" }
    var words: String {
        if !job.enabled { return waits > 0 ? "Paused, \(pile)" : "Paused" }
        if job.inFlight != nil { return waits > 0 ? "Running, \(pile)" : "Running" }
        if waits > 0, let why = AppModel.shared.jobs.stuck(job) { return "\(why). \(pile)" }
        if waits > 0, let r = job.rests(now) { return "\(pile), goes on at \(Dates.clock(r))" }
        if waits > 0 { return pile }
        // Said before anything comes, or Run Now did nothing and the row went on listening.
        if !AppModel.shared.jobs.hasPlace(job) { return JobStore.gone }
        if let t = line.trouble(job.id) { return t }
        if let u = job.trigger.flatMap({ line.untold[$0.kind] }) { return u }
        switch line.state {
        case .open: return ["Listening", dropped].compactMap { $0 }.joined(separator: ", ")
        case .idle, .connecting: return "Connecting"
        case .trouble(let t), .off(let t): return t
        }
    }
    var tip: String {
        if let r = job.rests(now), waits > 0 { return "It ran \(Job.mostAnHour) times in an hour. It goes on at \(Dates.clock(r))." }
        // Why nothing starts comes first, then why some are gone.
        let gone = dropped.map { "\($0): more came than can wait for this Mac, or it waited for a week. The next run says so." }
        if let gone, words == pile || words.hasPrefix("Listening") { return gone }
        // The number that were dropped is in the row's words, and in the sentence about them: once is enough.
        let said = dropped.map { words.replacingOccurrences(of: ", " + $0, with: "") } ?? words
        guard quiet else { return gone.map { said + (said.hasSuffix(".") ? " " : ". ") + $0 } ?? words }
        return line.state != .open ? "" : "What happens while this Mac sleeps waits on the server and arrives when it wakes." + (line.hooks[job.id]?.last.map { " Last call: \(Dates.ago($0, now: now))." } ?? "")
    }
}

/// What started a run, in the list of a job's runs.
struct RunMark: View {
    let note: TItem

    var body: some View {
        HStack(spacing: 6) {
            StartedMark(note: note, size: 14)
            if let t = note.meta["title"] {
                Text(t + (note.meta["count"].flatMap(Int.init).map { " and \($0 - 1) more" } ?? "")).font(.caption).foregroundStyle(Theme.text1).lineLimit(1).frame(maxWidth: 200, alignment: .leading).fixedSize(horizontal: true, vertical: false)
            }
        }
        .help(note.text)
    }
}

private struct StartedMark: View {
    let note: TItem
    var size: CGFloat
    var body: some View {
        if note.meta["started"] == "event", let app = note.meta["app"] { AppLogo(id: app, name: note.meta["what"] ?? "", size: size) }
        else { Image(systemName: note.meta["started"] == "you" ? "hand.tap" : "link").font(.system(size: size * 0.75)).foregroundStyle(Theme.text3).frame(width: size, height: size) }
    }
}

// MARK: the thread

/// The line a run begins with in its thread: what started it. A click shows what the run was given.
struct StartedRow: View {
    let item: TItem
    @State private var open = StartedRow.opened
    @State private var hovering = false
    static var opened = false        // pictures

    var body: some View {
        let said = item.meta["said"]
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.snappy(duration: 0.15)) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    StartedMark(note: item, size: 16)
                    Text(item.meta["title"] ?? item.text).font(.system(size: 13)).foregroundStyle(item.meta["title"] == nil ? Theme.text3 : Theme.text1).lineLimit(1)
                    Text(line).font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1).fixedSize()
                    if said != nil {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(hovering ? Theme.text1 : Theme.text3).rotationEffect(.degrees(open ? 90 : 0))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(said == nil)
            .onHover { hovering = $0 }
            .help(item.text)
            if open, let said {
                Text(said).font(.system(size: 12)).foregroundStyle(Theme.text2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.soft))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var line: String {
        guard item.meta["title"] != nil else { return "" }
        let more = (item.meta["count"].flatMap(Int.init).map { "and \($0 - 1) more, " } ?? "") + (item.meta["lost"].map { "\($0) dropped, " } ?? "")
        return more + (item.meta["started"] == "event" ? item.meta["what"] ?? "" : "Webhook") + ", " + Dates.clock(item.at)
    }
}

// MARK: its answers

/// In a chat that something outside started, the app opens and looks up nothing an answer names: a stranger's words may have
/// put it there, and an address alone can carry away what the run has read. Links keep a letter where a site's icon would
/// be fetched, and a page is a line until you click.
private struct FromOutsideKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var fromOutside: Bool {
        get { self[FromOutsideKey.self] }
        set { self[FromOutsideKey.self] = newValue }
    }
}

extension View {
    /// What a reply shows, larger or in a window of its own, is still of the chat it came from. When that chat isn't there any
    /// more, a stranger may have written it.
    func asIn(_ chat: AgentSession?, _ ref: ArtifactRef) -> some View { environment(\.fromOutside, chat.map { $0.config.outside != nil } ?? !ref.source.isEmpty) }
}

extension ArtifactRef {
    /// An address, or a page of this Mac that loads what it likes.
    var opensPage: Bool { widget == .desktop || (FileKind.of(self) == .web && ext != "webm") }
}

/// A page in such an answer: what it is, and one word that opens it over the whole window.
struct HeldBack: View {
    let ref: ArtifactRef

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: ref.symbol).font(.system(size: 12)).foregroundStyle(Theme.text3).frame(width: 16)
            Text(name).font(.system(size: 13)).foregroundStyle(Theme.text1).lineLimit(1).truncationMode(.middle).help(whole)
            WordButton(title: "Open", help: "Something outside started this chat, so pages open only when you say so", strong: true) { ArtifactWidgets.showFull(ref) }
            Spacer(minLength: 0)
        }
        .frame(height: 26)
    }

    private var address: URL? { ref.widget == .desktop ? ref.options["url"].flatMap(URL.init(string:)) : nil }
    /// Where an address leads, whatever the answer calls it.
    private var name: String { address.map { u in (u.host ?? u.absoluteString) + (u.port.map { ":\($0)" } ?? "") } ?? ref.url.lastPathComponent }
    private var whole: String { address?.absoluteString ?? Paths.tilde(ref.path) }
}
