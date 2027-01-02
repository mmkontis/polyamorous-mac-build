import AppKit
import SwiftUI

/// A web address goes to the installed browser. It opens the tab in its own session.
/// Only the profile labels are needed, never the contents of the profile.
enum BrowserProfiles {
    struct Choice: Identifiable, Equatable {
        var id: String
        var name: String
    }
    static let roots = ["com.google.Chrome": "Google/Chrome", "com.microsoft.edgemac": "Microsoft Edge",
                        "com.brave.Browser": "BraveSoftware/Brave-Browser", "org.chromium.Chromium": "Chromium"]

    static func valid(_ name: String) -> Bool {
        name == "Default" || (name.count <= 18 && name.hasPrefix("Profile ") && name.count > 8 &&
            name.dropFirst(8).allSatisfy { $0.isASCII && $0.isNumber })
    }

    private struct Index: Decodable {
        struct Profile: Decodable {
            struct Info: Decodable { let name: String?; let is_omitted: Bool? }
            let info_cache: [String: Info]
        }
        let profile: Profile
    }

    static func choices(_ root: URL) -> [Choice] {
        let file = root.appendingPathComponent("Local State")
        guard let meta = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]),
              meta.isRegularFile == true, meta.isSymbolicLink == false, let size = meta.fileSize, size < 8_388_608,
              let data = try? Data(contentsOf: file), let index = try? JSONDecoder().decode(Index.self, from: data) else { return [] }
        var result: [Choice] = []
        for (dir, info) in index.profile.info_cache where valid(dir) && info.is_omitted != true {
            guard let attrs = try? root.appendingPathComponent(dir).resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  attrs.isDirectory == true, attrs.isSymbolicLink == false else { continue }
            let name = String((info.name ?? "").filter { !$0.isNewline }.prefix(64)).trimmed
            result.append(Choice(id: dir, name: name.isEmpty ? dir : name))
        }
        let counts = Dictionary(grouping: result, by: \.name)
        return result.map { p in
            (counts[p.name]?.count ?? 0) > 1 ? Choice(id: p.id, name: "\(p.name) (\(p.id))") : p
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func installed(_ bundle: String) -> [Choice] {
        guard let path = roots[bundle], let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return [] }
        return choices(base.appendingPathComponent(path))
    }

    static func page(_ text: String) -> URL? {
        guard let u = URL(string: text), ["https", "http"].contains(u.scheme?.lowercased() ?? ""),
              u.host?.isEmpty == false, u.user == nil, u.password == nil else { return nil }
        return u
    }

    static func arguments(_ url: URL, profile: String) -> [String]? {
        guard page(url.absoluteString) != nil, valid(profile) else { return nil }
        return ["--profile-directory=" + profile, url.absoluteString]
    }

    @MainActor static func open(_ url: URL, app: Browsers.App, profile: String) async throws {
        guard page(url.absoluteString) != nil else { throw LoginImport.Problem("Choose a web page.") }
        if profile.isEmpty {
            Browsers.open(url, in: app)
            return
        }
        guard let args = arguments(url, profile: profile), installed(app.id).contains(where: { $0.id == profile }) else {
            throw LoginImport.Problem("This profile is no longer available. Choose another profile.")
        }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.arguments = args
        _ = try await NSWorkspace.shared.openApplication(at: app.url, configuration: config)
    }
}

struct BrowserProfileSheet: View {
    @Environment(\.dismiss) private var dismiss
    let url: URL
    @State private var apps: [Browsers.App] = []
    @State private var bundle = ""
    @State private var choices: [BrowserProfiles.Choice] = []
    @State private var selection = ""
    @State private var error = ""
    @State private var busy = false
    var sample = false

    private var browser: Browsers.App? { apps.first { $0.id == bundle } }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Open in Profile", systemImage: "person.crop.circle").font(.title3.weight(.semibold))
            Text(url.absoluteString).font(.callout).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text("Browser").foregroundStyle(.secondary)
                    Picker("Browser", selection: $bundle) {
                        ForEach(apps) { app in Text(app.name).tag(app.id) }
                    }.labelsHidden()
                }
                if BrowserProfiles.roots[bundle] != nil {
                    GridRow {
                        Text("Profile").foregroundStyle(.secondary)
                        Picker("Profile", selection: $selection) {
                            Text("Browser default").tag("")
                            ForEach(choices) { p in Text(p.name).tag(p.id) }
                        }.labelsHidden()
                    }
                }
            }.disabled(busy)
            Text("The page opens in your browser with its existing sign-ins. Cookies stay there. The side panel keeps its own sign-ins.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !error.isEmpty { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Open Page") {
                    guard let app = browser else { return }
                    busy = true
                    Task {
                        defer { busy = false }
                        do { try await BrowserProfiles.open(url, app: app, profile: selection); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                }.keyboardShortcut(.defaultAction).disabled(browser == nil)
            }.disabled(busy)
        }
        .padding(22).frame(width: 440)
        .onAppear {
            if sample {
                apps = [Browsers.App(url: URL(fileURLWithPath: "/Applications/Google Chrome.app"), id: "com.google.Chrome")]
            } else { apps = Browsers.all }
            bundle = apps.first(where: { $0.id == "com.apple.Safari" })?.id ?? apps.first?.id ?? ""
            if apps.isEmpty { error = "No web browser found." }
        }
        .task(id: bundle) {
            selection = ""; choices = []; error = apps.isEmpty ? "No web browser found." : ""
            if sample {
                choices = [.init(id: "Default", name: "Personal"), .init(id: "Profile 1", name: "Studio")]
                selection = "Profile 1"
            } else {
                let id = bundle
                let list = await Task.detached { BrowserProfiles.installed(id) }.value
                if !Task.isCancelled, bundle == id { choices = list }
            }
        }
    }
}
