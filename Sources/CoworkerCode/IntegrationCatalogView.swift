import SwiftUI

/// The Apps tab of the Library: the apps your agents have, then those they could have, each with one button.
struct AppsList: View {
    @ObservedObject private var store = Integrations.shared
    @Environment(\.narrowPage) private var narrow
    @State private var query = AppsList.typed
    static var typed = ""        // the search of the pictures

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if store.there == false || store.shut {
                AppsSetup(again: store.shut)
            } else if let c = store.catalog, !c.apps.isEmpty {
                SearchField(text: $query, prompt: "Search apps")
                if let only = c.onlyToUse { Text(only).font(.system(size: 12)).foregroundStyle(Theme.text2).padding(.horizontal, 10) }
                if store.old, !store.why.isEmpty { offline(c.at) }
                if let p = store.problem { PluginProblem(text: p) { store.problem = nil } }
                let (on, off) = c.split(query)
                if !on.isEmpty { section("Added", c.shared && c.canChange ? "Others can use these too, with your accounts" : "In every new chat", on, who: c.shared && c.canChange ? c.own(c.page) : nil) }
                if !off.isEmpty { section(c.apps.contains(where: \.on) ? "More" : "Add an app and your agents can use it", "", off) }
                if on.isEmpty && off.isEmpty {
                    Text("Nothing called “\(query)” yet.").font(.system(size: 13)).foregroundStyle(Theme.text3).padding(.horizontal, 10)
                }
            } else if let p = store.problem {
                VStack(alignment: .leading, spacing: 12) {
                    Text(p).font(.system(size: 13)).foregroundStyle(Theme.text2)
                    Button("Try again") { Task { await store.refresh() } }.buttonStyle(SoftButtonStyle(height: 28))
                }
                .padding(.top, 24)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.top, 60)
            }
        }
        .task { await store.refresh(soon: true) }
    }

    /// `who`: where to say who can use them.
    private func section(_ title: String, _ note: String, _ apps: [CatalogApp], who: URL? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text1)
                Text(note).font(.system(size: 12)).foregroundStyle(Theme.text3)
                if let who { WordButton(title: "Change", help: "Who can use your server, on humanlike.co") { store.openPage(who) }.padding(.leading, -7) }
            }
            .padding(.horizontal, 10)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: narrow ? 1 : 2), spacing: 2) {
                ForEach(apps) { AppRow(app: $0) }
            }
        }
    }

    private func offline(_ at: Date) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.slash").font(.system(size: 12))
            Text("The list from \(Dates.ago(at)). \(store.why)").font(.system(size: 12))
            Button("Try again") { Task { await store.refresh() } }.buttonStyle(QuietButton()).disabled(store.loading)
        }
        .foregroundStyle(Theme.text3)
        .padding(.horizontal, 10)
    }
}

/// One app: its logo, its name, whose account it is, and the button.
struct AppRow: View {
    let app: CatalogApp
    @ObservedObject private var store = Integrations.shared
    @State private var hovering = false
    @State private var asking = false
    @State private var adding = false
    static var under = ""        // the row drawn as under the pointer (pictures)
    private var lit: Bool { LookShots.offline ? Self.under == app.id : hovering }

    var body: some View {
        let events = store.catalog?.events(of: app.id) ?? []
        HStack(spacing: 14) {
            AppLogo(id: app.id, name: app.name, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text1).lineLimit(1)
                Text(line).font(.system(size: 12)).foregroundStyle(app.waitsForSignIn ? Theme.text2 : Theme.text3).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if !events.isEmpty, lit { JobFromApp(name: app.name, events: events) }
            button
        }
        .padding(.horizontal, 10).frame(height: 56)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(lit ? Theme.hover : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            ForEach(events) { e in Button("New Job: \(e.name)") { JobTrigger.newJob(e) } }
            if app.on, store.catalog?.canChange == true { Divider(); Button("Remove…", role: .destructive) { asking = true } }
        }
        .confirmationDialog("Remove \(app.name) from your agents?", isPresented: $asking) {
            Button("Remove", role: .destructive) { Task { await store.remove(app) } }
        } message: {
            Text(app.needsAccount ? "New chats no longer have it. The sign-in stays on Humanlike." : "New chats no longer have it.")
        }
        .asksToAdd(app, $adding)
    }

    private var line: String {
        if store.signingIn == app.id { return "Waiting for your sign-in in the browser" }
        if app.waitsForSignIn { return "Not signed in" }
        if app.unseen == true { return "With a teammate's account" }
        if let first = app.accounts.first { return first + (app.accounts.count > 1 ? " and \(app.accounts.count - 1) more" : "") }
        // "Other" says nothing about it.
        return app.on || app.category.isEmpty || app.category == "Other" ? "\(app.tools) tool\(app.tools == 1 ? "" : "s")" : app.category
    }

    @ViewBuilder private var button: some View {
        if store.busy.contains(app.id) {
            ProgressView().controlSize(.small).frame(width: 60)
        } else {
            switch store.catalog?.step(app) {
            case .signIn: Button("Sign in") { store.signIn(app.id) }.buttonStyle(InkButtonStyle(height: 26))
            case .remove: WordButton(title: "Remove", size: 13) { asking = true }.accessibilityLabel("Remove \(app.name)")
            case .add: Button("Add") { if store.shares(app) { adding = true } else { Task { await store.add(app) } } }.buttonStyle(SoftButtonStyle(height: 26)).accessibilityLabel("Add \(app.name)")
            case nil: if app.on, !app.waitsForSignIn { Image(systemName: "checkmark").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text3).accessibilityLabel("Added") }
            }
        }
    }
}

extension View {
    /// On a server others use too, an app you add is theirs with your account: it asks first.
    func asksToAdd(_ app: CatalogApp, _ asking: Binding<Bool>) -> some View {
        confirmationDialog("Add \(app.name) for others too?", isPresented: asking) {
            Button("Add") { Task { await Integrations.shared.add(app) } }
        } message: {
            Text("Others use this server. They could use \(app.name) \(app.accounts.first.map { "as \($0)" } ?? "with the account you sign in with").")
        }
    }
}

/// The bolt of an app that can start jobs: what can happen there, each a new job.
private struct JobFromApp: View {
    let name: String
    let events: [CatalogEvent]

    var body: some View {
        Menu {
            Section("Start a job at") { ForEach(events) { e in Button(e.name) { JobTrigger.newJob(e) } } }
        } label: {
            Image(systemName: "bolt").font(.system(size: 13)).foregroundStyle(Theme.text2).frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Start a job when something happens in \(name)")
        .accessibilityLabel("Start a job from \(name)")
    }
}

/// An app's logo as large as it is given, on nothing; its first letter while there is none.
struct AppLogo: View {
    let id: String
    var name = ""
    var size: CGFloat = 36
    @ObservedObject private var store = Integrations.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if let m = store.marks[id] {
                Image(nsImage: m.image).renderingMode(m.dark && scheme == .dark ? .template : .original).resizable().interpolation(.high).scaledToFit()
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: m.square ? size * 0.22 : 0, style: .continuous))
            } else {
                Text((name.isEmpty ? id : name).prefix(1).uppercased()).font(.system(size: size * 0.46, weight: .semibold)).foregroundStyle(Theme.text2)
                    .frame(width: size, height: size)
                    .background(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous).fill(Theme.soft))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// No Humanlike server on this Mac yet: what the page is, and how to set one up. `again`: there is one, and its link was
/// refused. `short`: in a job's form.
struct AppsSetup: View {
    var short = false, again = false
    @ObservedObject private var store = Integrations.shared
    @State private var link = AppsSetup.typed
    @State private var copied = false
    @State private var going = false
    static var typed = ""        // pictures

    var body: some View {
        VStack(alignment: .leading, spacing: short ? 8 : 14) {
            if !short, !again {
                Grid(horizontalSpacing: 20, verticalSpacing: 24) {
                    ForEach([0, 6], id: \.self) { i in
                        GridRow { ForEach(Integrations.some.apps[i..<(i + 6)]) { a in AppLogo(id: a.id, name: a.name, size: 48).frame(width: 64, height: 52).help(a.name) } }
                    }
                }
                .padding(.leading, -8).padding(.bottom, 16)
                .task { await store.showSome() }
            }
            if !short { Text(again ? "Your Humanlike link stopped working" : "Gmail, Notion, Linear and 60 more for your agents").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text1) }
            Text(words).font(.system(size: 13)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Get your link") { store.openPage(Integrations.ownPage) }.buttonStyle(InkButtonStyle(height: 28))
                // It holds a key.
                SecureField("", text: $link, prompt: Text("Then paste it here")).textFieldStyle(.roundedBorder).frame(maxWidth: 240).accessibilityLabel("Your Humanlike link")
            }
            .padding(.top, 2)
            if let line = Integrations.installer(link) {
                HStack(spacing: 10) {
                    Text(line.components(separatedBy: "?")[0] + "…").font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.text1).lineLimit(1).truncationMode(.middle)
                    Button(copied ? "Copied" : "Copy") { copy(line) }.buttonStyle(SoftButtonStyle(height: 26))
                }
                Text("Paste this line into Terminal and press Return. Your apps show here when it is done.").font(.system(size: 12)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
            } else if !link.trimmed.isEmpty {
                Text(Integrations.wrong(link)).font(.system(size: 12)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
            } else {
                // Its first tab has a link without the key.
                Text("Open your server there. Under Use MCP choose Other, then Copy.").font(.system(size: 12)).foregroundStyle(Theme.text2)
                WordButton(title: "Look again", size: 13) { Task { await store.refresh() } }.padding(.leading, -7)
            }
        }
        .padding(.top, short ? 0 : 20)
        .frame(maxWidth: 500, alignment: .leading)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await store.refresh() } }
        // In the app's own terminal there is no coming back that could be noticed.
        .task(id: going) {
            for _ in 0..<100 where going && !Task.isCancelled { try? await Task.sleep(for: .seconds(4)); await store.refresh() }
        }
    }

    private var words: String {
        if again { return short ? "Your Humanlike link stopped working. Get a new one and set it up on this Mac." : "Get a new one and set it up on this Mac. Your apps and accounts are still there." }
        return short ? "This needs your own Humanlike server. Set it up on this Mac once." : "Your apps live on your own Humanlike server. Set it up on this Mac once, then add them here."
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        (copied, going) = (true, true)
        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
    }
}
