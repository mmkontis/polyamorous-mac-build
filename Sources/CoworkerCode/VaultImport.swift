import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The only input here is a file chosen in the open panel. Keep secrets out of the
/// observable Vault metadata, the review rows, error text and browser tools.
struct LoginImport {
    struct Entry: Identifiable {
        let item: VaultItem
        let secret: String
        var id: String { item.id }
    }
    struct Problem: LocalizedError {
        let text: String
        init(_ text: String) { self.text = text }
        var errorDescription: String? { text }
    }
    struct Key: Hashable {
        let site, user: String
        init(_ item: VaultItem) {
            site = item.title.lowercased()
            user = item.username.lowercased()
        }
    }

    var entries: [Entry] = []
    var skipped = 0, duplicates = 0

    func matches(_ search: String) -> [Entry] {
        let q = search.trimmed
        return entries.filter { q.isEmpty || $0.item.title.localizedCaseInsensitiveContains(q) || $0.item.username.localizedCaseInsensitiveContains(q) }
    }

    func forSite(_ site: String) -> Set<String> {
        Set(entries.filter { $0.item.title == site.lowercased() }.map(\.id))
    }

    static let maxBytes = 16 * 1024 * 1024
    static let aiDomains = ["claude.ai", "claude.com", "anthropic.com", "chatgpt.com", "openai.com", "cloudflare.com"]

    static func ai(_ site: String) -> Bool {
        let h = VaultSites.host(site) ?? ""
        return aiDomains.contains { h == $0 || h.hasSuffix("." + $0) }
    }

    /// Keep a login on its original host and port. Never infer a site from an arbitrary display name.
    static func site(_ page: URL) -> String? {
        guard let scheme = page.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let h = page.host?.lowercased(), !h.isEmpty, VaultSites.host(h) != nil,
              page.user == nil, page.password == nil, !h.contains("%"), !h.contains(".."),
              !h.contains(":"), !h.contains("\\") else { return nil }
        guard let p = page.port, p != (scheme == "https" ? 443 : 80) else { return h }
        return (1...65535).contains(p) ? "\(h):\(p)" : nil
    }

    /// Quoted commas, line breaks, escaped quotes, CRLF and a leading byte order mark.
    /// Stop on broken quoting rather than moving a password into another column.
    static func rows(_ text: String) throws -> [[String]] {
        var result: [[String]] = [], row: [String] = [], field = ""
        var quoted = false, closed = false, cr = false, first = true, count = 0
        let malformed = Problem("Check the quotation marks in the CSV or export a new copy.")
        for c in text.unicodeScalars {
            if first { first = false; if c == "\u{FEFF}" { continue } }
            if cr { cr = false; if c == "\n" { continue } }
            if quoted {
                if c == "\"" { quoted = false; closed = true }
                else { field.unicodeScalars.append(c) }
                continue
            }
            if c == "\"" {
                if closed { field.append("\""); closed = false }
                else if !field.isEmpty { throw malformed }
                quoted = true
            } else if c == "," || c == "\n" || c == "\r" {
                count += 1
                guard count <= 600_000, row.count < 256 else { throw Problem("Export a smaller group of logins.") }
                row.append(field); field = ""; closed = false
                if c != "," {
                    if row.count > 1 || !row[0].isEmpty { result.append(row) }
                    row = []; cr = c == "\r"
                }
            } else {
                if closed { throw malformed }
                field.unicodeScalars.append(c)
            }
        }
        if quoted { throw malformed }
        if !field.isEmpty || !row.isEmpty || closed { row.append(field); result.append(row) }
        return result
    }

    static func parse(_ text: String, existing: [VaultItem]) throws -> LoginImport {
        let table = try rows(text)
        let header = table.first?.map { $0.trimmed.lowercased() } ?? []
        func column(_ names: [String]) -> Int? {
            let hits = header.indices.filter { names.contains(header[$0]) }
            return hits.count == 1 ? hits[0] : nil
        }
        guard let link = column(["url", "website", "origin", "login_uri", "login url"]),
              let name = column(["username", "user name", "login_username", "email"]),
              let pass = column(["password", "login_password"]) else {
            throw Problem("Choose a CSV with a URL, username and password column.")
        }
        var result = LoginImport(), known = Set(existing.map(Key.init))
        for row in table.dropFirst() {
            guard row.count == header.count, !row[pass].isEmpty, !row[pass].contains("\0"),
                  row[name].rangeOfCharacter(from: .controlCharacters) == nil,
                  row[name].count <= 1024, let url = URL(string: row[link].trimmed),
                  let host = site(url) else { result.skipped += 1; continue }
            let item = VaultItem(title: host, username: row[name], importedSite: host)
            guard known.insert(Key(item)).inserted else { result.duplicates += 1; continue }
            result.entries.append(Entry(item: item, secret: row[pass]))
        }
        result.entries.sort { ($0.item.title, $0.item.username) < ($1.item.title, $1.item.username) }
        return result
    }

    static func read(_ file: URL, existing: [VaultItem]) throws -> LoginImport {
        guard file.isFileURL, let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              info.isRegularFile == true, let size = info.fileSize, size > 0 else {
            throw Problem("Choose a readable password export.")
        }
        let data: Data
        if file.pathExtension.lowercased() == "zip" {
            data = try safari(file)
        } else {
            guard size <= maxBytes else { throw Problem("Choose a CSV under 16 MB.") }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        }
        let encoding: String.Encoding = (data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])) ? .utf16 : .utf8
        guard data.count <= maxBytes, let text = String(data: data, encoding: encoding) else {
            throw Problem("Choose a UTF-8 or UTF-16 CSV under 16 MB.")
        }
        return try parse(text, existing: existing)
    }

    /// Read just the password CSV in Safari's export. No unpacked files or shell.
    private static func safari(_ file: URL) throws -> Data {
        let errorMessage = Problem("Choose a Safari ZIP with one Passwords.csv file, or select the CSV directly.")
        func stream(_ args: [String], limit: Int) throws -> Data {
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            p.arguments = args
            p.environment = ["LANG": "en_US.UTF-8"]
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            try p.run()
            let reader = pipe.fileHandleForReading
            defer { try? reader.close(); if p.isRunning { p.terminate() } }
            var out = Data()
            while let chunk = try reader.read(upToCount: 65536), !chunk.isEmpty {
                guard out.count + chunk.count <= limit else { throw errorMessage }
                out.append(chunk)
            }
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw errorMessage }
            return out
        }
        let names = try stream(["-Z1", file.path], limit: 1_048_576)
        let files = String(decoding: names, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init).filter {
            $0.split(separator: "/").last?.lowercased() == "passwords.csv" && !$0.hasPrefix("__MACOSX/")
        }
        guard files.count == 1, let path = files.first, !path.hasPrefix("-"), !path.hasPrefix("/"),
              !path.contains(".."), !path.contains(where: { "*?[]\\".contains($0) }) else { throw errorMessage }
        return try stream(["-p", file.path, path], limit: maxBytes)
    }
}

extension VaultItem {
    func matches(_ page: URL) -> Bool {
        guard kind == "password", VaultSites.fits(title, page) else { return false }
        if let importedSite { return LoginImport.site(page) == importedSite }
        return true
    }
}

private enum PasswordSource: String, CaseIterable {
    case apple = "Apple Passwords", safari = "Safari", chrome = "Google Chrome", edge = "Microsoft Edge"
    case firefox = "Firefox", brave = "Brave", other = "Other CSV"
    var instructions: String {
        switch self {
        case .apple: return "Unlock Passwords and choose File › Export All Passwords to File. Confirm and save the CSV."
        case .safari: return "In Safari, choose File › Export Browsing Data to File. Select Passwords and save the ZIP."
        case .chrome: return "In Google Password Manager, choose Settings › Export passwords › Download file."
        case .edge: return "In Edge, open Passwords. Choose Export passwords from the menu and save the CSV."
        case .firefox: return "In Firefox, open Passwords. Choose Export Logins from the menu and save the CSV."
        case .brave: return "Open Brave Password Manager. Choose Settings › Export passwords and save the CSV."
        case .other: return "Choose a CSV with URL, username and password columns. Bitwarden CSV exports work too."
        }
    }
    var bundle: String? {
        switch self {
        case .chrome: return "com.google.Chrome"
        case .brave: return "com.brave.Browser"
        case .edge: return "com.microsoft.edgemac"
        default: return nil
        }
    }
}

struct ImportPasswordsSheet: View {
    @ObservedObject private var vault = VaultStore.shared
    @Environment(\.dismiss) private var dismiss
    var site: String?
    var sample = false
    @State private var source = PasswordSource.apple
    @State private var file: URL?
    @State private var review: LoginImport?
    @State private var selected = Set<String>()
    @State private var query = ""
    @State private var working = false
    @State private var problem = ""
    @State private var completed: Int?
    @State private var requested = 0
    @State private var profiles: [BrowserProfiles.Choice] = []
    @State private var profile = ""

    init(site: String? = nil, sample: Bool = false) {
        self.site = site
        self.sample = sample
        // Size the review at its own height on the first layout pass.
        if sample {
            let entries = ["accounts.harbor.example", "booking.example", "coffee.example", "news.example"].map {
                LoginImport.Entry(item: VaultItem(title: $0, username: "alex@harbor.example"), secret: "")
            }
            _review = State(initialValue: LoginImport(entries: entries, skipped: 0, duplicates: 2))
            _selected = State(initialValue: Set(entries.prefix(3).map(\.id)))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label("Import Passwords", systemImage: "key").font(.title3.weight(.semibold))
            if let completed { receipt(completed) }
            else if let review { chooseRows(review) }
            else { start }
            if !problem.isEmpty {
                Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if working {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(vault.importing ? vault.message : "Reading the export…").font(.callout)
                }
            } else { actions }
        }
        .padding(22).frame(width: 504)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(working)
        .onAppear { if !sample && !vault.importing { vault.message = "" } }
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: 13) {
            Picker("Import from", selection: $source) {
                ForEach(PasswordSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if !profiles.isEmpty {
                Picker("Profile", selection: $profile) {
                    Text("Browser default").tag("")
                    ForEach(profiles) { Text($0.name).tag($0.id) }
                }
            }
            Text(source.instructions).font(.callout).fixedSize(horizontal: false, vertical: true)
            if source == .apple, FileManager.default.fileExists(atPath: VaultStore.passwordsApp.path) {
                HStack {
                    Button("Open Passwords") { vault.openPasswords() }
                    Button("Export…") { vault.clickExport() }
                }.controlSize(.small)
                if !vault.message.isEmpty { Text(vault.message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            } else if let bundle = source.bundle, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
                Button("Open \(source.rawValue)") { launch(app, bundle) }.controlSize(.small)
            }
            Divider()
            Label("Review logins before saving them in this Mac’s Keychain. Existing entries stay unchanged.", systemImage: "lock")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Exports contain readable passwords. Delete the file after you verify the import.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .disabled(working)
        .task(id: source) {
            profiles = []; profile = ""; problem = ""
            guard let bundle = source.bundle, !sample else { return }
            let list = await Task.detached { BrowserProfiles.installed(bundle) }.value
            if !Task.isCancelled, source.bundle == bundle { profiles = list }
        }
    }

    private func launch(_ app: URL, _ bundle: String) {
        let config = NSWorkspace.OpenConfiguration()
        if !profile.isEmpty {
            guard BrowserProfiles.installed(bundle).contains(where: { $0.id == profile }) else {
                problem = "This profile is no longer available."
                return
            }
            config.arguments = ["--profile-directory=" + profile]
        }
        if source == .chrome { config.arguments += ["chrome://password-manager/settings"] }
        if source == .brave { config.arguments += ["brave://password-manager/settings"] }
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: app, configuration: config) { _, e in
            if e != nil { Task { @MainActor in problem = "Open the browser and export passwords from its settings." } }
        }
    }

    private func chooseRows(_ batch: LoginImport) -> some View {
        let q = query.trimmed
        let rows = batch.matches(q)
        return VStack(alignment: .leading, spacing: 10) {
            Text("\(selected.count) of \(batch.entries.count) new logins selected").font(.headline)
            if batch.duplicates + batch.skipped > 0 {
                Text("Skipped \(batch.duplicates) duplicates and \(batch.skipped) unusable rows.").font(.caption).foregroundStyle(.secondary)
            }
            if !batch.entries.isEmpty {
                if let site, selected.isEmpty {
                    Text("No logins selected for \(site). Choose the logins to import.").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack(spacing: 8) {
                    TextField("Search sites or accounts", text: $query).textFieldStyle(.roundedBorder)
                    Button(q.isEmpty ? "All" : "Only shown") { selected = Set(rows.map(\.id)) }
                    Button("None") { selected.removeAll() }
                    Menu("Select") {
                        if let site {
                            Button("Only \(site)") { select(batch, site: site); query = "" }
                        }
                        Button("Only AI accounts") {
                            selected = Set(batch.entries.filter { LoginImport.ai($0.item.title) }.map(\.id))
                            query = ""
                        }
                    }.fixedSize()
                }.controlSize(.small)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if rows.isEmpty { Text("No matching logins").foregroundStyle(.secondary).padding() }
                        ForEach(rows) { row in
                            Toggle(isOn: Binding(get: { selected.contains(row.id) }, set: { on in
                                if on { selected.insert(row.id) } else { selected.remove(row.id) }
                            })) {
                                HStack {
                                    Text(row.item.title).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 10)
                                    Text(row.item.username).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                            }.toggleStyle(.checkbox).padding(.vertical, 7).padding(.horizontal, 10)
                            Divider()
                        }
                    }
                }
                .frame(minHeight: 112, idealHeight: 202, maxHeight: 202).background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
                Text("Only selected logins go to this Mac’s Keychain. Chats need permission to sign in.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Nothing new to save. Choose another export or close this window.").font(.callout)
            }
        }.disabled(working)
    }

    private func receipt(_ total: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Saved \(total) of \(requested) to the Vault.", systemImage: total == requested ? "checkmark.circle.fill" : "exclamationmark.triangle")
                .font(.headline)
            if total < requested { Text("Some accounts already exist or couldn’t be saved. Keep the export until you check them.") }
            else { Text("Check your saved logins, then delete the unencrypted export.") }
            if let file {
                Button("Show Export in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }.controlSize(.small)
            }
        }.font(.callout).fixedSize(horizontal: false, vertical: true)
    }

    private var actions: some View {
        HStack {
            if review != nil || completed != nil {
                Button("Choose Another…") { chooseFile() }
            }
            Spacer()
            if completed != nil {
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if let review {
                    Button("Import \(selected.count)") { save(review) }
                        .keyboardShortcut(.defaultAction).disabled(selected.isEmpty || vault.importing)
                } else {
                    Button("Choose File…") { chooseFile() }.keyboardShortcut(.defaultAction).disabled(vault.importing)
                }
            }
        }
    }

    private func reset() {
        review = nil; selected = []; completed = nil; query = ""; file = nil; problem = ""
        vault.message = ""
    }

    private func select(_ batch: LoginImport, site: String) {
        selected = batch.forSite(site)
    }

    private func chooseFile() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.commaSeparatedText, .zip]
        p.message = "Choose a password CSV or a Safari ZIP to review on this Mac."
        p.prompt = "Review"
        guard p.runModal() == .OK, let url = p.url else { return }
        reset()
        let existing = vault.items
        working = true
        Task {
            defer { working = false }
            do {
                let batch = try await Task.detached { try LoginImport.read(url, existing: existing) }.value
                file = url; review = batch
                if let site { select(batch, site: site) } else { selected = Set(batch.entries.map(\.id)) }
            } catch let e as LoginImport.Problem { problem = e.text }
            catch { problem = "Couldn’t open this export. Check the file and try again." }
        }
    }

    private func save(_ batch: LoginImport) {
        let chosen = batch.entries.filter { selected.contains($0.id) }
        guard !chosen.isEmpty, !vault.importing, !sample else { return }
        working = true; problem = ""; requested = chosen.count
        Task {
            completed = await vault.bringIn(chosen)
            review = nil; selected = []; working = false
        }
    }
}
