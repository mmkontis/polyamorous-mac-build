import SwiftUI
import AppKit
import LocalAuthentication
import ApplicationServices

/// One saved secret. Only the description lives in vault.json; the secret itself is a Keychain item
/// (SecretStore, account "vault:<id>") and is never written to disk, logged or shown.
struct VaultItem: Identifiable, Codable, Hashable {
    var id = UUID().uuidString
    var title: String          // the site or a name, e.g. "claude.ai"
    var username: String = ""
    var kind: String = "password"
    var note: String = ""
    var added = Date()
    var importedSite: String? = nil
    var secretKey: String { "vault:" + id }
}

/// A line in the Vault list: an item of its own, or a secret another part of the app keeps (the VPS key and tokens).
struct VaultRow: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let kind: String
    let usedBy: String
    let secretKey: String
    let item: VaultItem?
}

@MainActor
final class VaultStore: ObservableObject {
    static let shared = VaultStore()

    @Published private(set) var items: [VaultItem] = []
    @Published var message = ""
    private let file = Paths.support.appendingPathComponent("vault.json")
    private var clearTask: Task<Void, Never>?

    @Published private(set) var importing = false

    private init() {
        if let d = try? Data(contentsOf: file), let list = try? JSONDecoder.iso.decode([VaultItem].self, from: d) { items = list }
    }

    /// For the checks: an empty Vault that no file is written of, and yours again afterwards.
    private var trying = false
    func tryOut(_ work: () async -> Void) async {
        let mine = items
        (trying, items) = (true, [])
        await work()
        (trying, items) = (false, mine)
    }

    private func save() {
        guard !trying else { return }
        if let d = try? JSONEncoder.iso.encode(items) { try? d.write(to: file, options: .atomic) }
    }

    /// Every row, the app's own secrets first.
    func rows(accounts: AccountStore) -> [VaultRow] {
        var out: [VaultRow] = []
        if SecretStore.has(AgentsVPS.keyName) {
            out.append(VaultRow(id: "vps-key", title: "Agents VPS key", subtitle: "HUMANLIKE_AGENTS_KEY", kind: "project key",
                                usedBy: "VPS", secretKey: AgentsVPS.keyName, item: nil))
        }
        for a in accounts.accounts where a.isVPS && a.provider == .claude && SecretStore.has(AgentsVPS.tokenName(a.id)) {
            out.append(VaultRow(id: "vps-token-" + a.id, title: "VPS Claude token", subtitle: a.label, kind: "long-lived token",
                                usedBy: "VPS · \(a.vpsMachine ?? "")", secretKey: AgentsVPS.tokenName(a.id), item: nil))
        }
        for i in items.sorted(by: { ($0.title, $0.username) < ($1.title, $1.username) }) {
            let owner = accounts.accounts.first { a in
                guard let e = a.email?.lowercased(), !i.username.isEmpty else { return false }
                return e == i.username.lowercased() && Self.provider(for: i.title) == a.provider
            }
            out.append(VaultRow(id: i.id, title: i.title, subtitle: i.username, kind: i.kind,
                                usedBy: owner.map { "\($0.name) account" } ?? "", secretKey: i.secretKey, item: i))
        }
        return out
    }

    /// Which provider's sign-in a site belongs to, for its icon and for matching accounts.
    nonisolated static func provider(for site: String) -> Provider? {
        let s = site.lowercased()
        if ["claude.ai", "claude.com", "anthropic.com"].contains(where: { s.contains($0) }) { return .claude }
        if ["chatgpt.com", "openai.com"].contains(where: { s.contains($0) }) { return .codex }
        return nil
    }

    @discardableResult
    func add(title: String, username: String, kind: String, secret: String) -> Bool {
        var item = items.first { $0.title.lowercased() == title.lowercased() && $0.username.lowercased() == username.lowercased() }
            ?? VaultItem(title: title, username: username, kind: kind)
        guard SecretStore.set(item.secretKey, secret) else { return false }
        item.kind = kind
        items.removeAll { $0.id == item.id }
        items.append(item)
        save()
        return true
    }

    func delete(_ item: VaultItem) {
        SecretStore.delete(item.secretKey)
        items.removeAll { $0.id == item.id }
        save()
    }

    /// Asks for Touch ID or the Mac password, then puts the secret on the clipboard, marked concealed, for 30 seconds.
    func copy(_ row: VaultRow) {
        let context = LAContext()
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "copy \(row.title)\(row.subtitle.isEmpty ? "" : " for \(row.subtitle)")") { ok, _ in
            Task { @MainActor in
                guard ok else { self.message = "Not copied."; return }
                guard let secret = SecretStore.get(row.secretKey) else { self.message = "That secret is no longer in the Keychain."; return }
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(secret, forType: .string)
                pb.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
                pb.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
                let count = pb.changeCount
                self.message = "Copied \(row.title). The clipboard clears in 30 seconds."
                self.clearTask?.cancel()
                self.clearTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                    if !Task.isCancelled, pb.changeCount == count { pb.clearContents(); self.message = "" }
                }
            }
        }
    }

    // MARK: Apple Passwords

    static let passwordsApp = URL(fileURLWithPath: "/System/Applications/Passwords.app")

    func openPasswords() {
        NSWorkspace.shared.openApplication(at: Self.passwordsApp, configuration: .init())
        message = "Unlock Passwords with Touch ID, then press Export."
    }

    /// Clicks File › Export All Passwords to File… in the Passwords app through the Accessibility API.
    /// Passwords then shows its own confirmation and save dialog; the export is never done silently.
    func clickExport() {
        guard AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary) else {
            message = "Allow \(AppInfo.name) under System Settings › Privacy & Security › Accessibility, then press Export again. Or choose File › Export All Passwords to File… in Passwords yourself."
            return
        }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Passwords").first else {
            openPasswords(); return
        }
        app.activate()
        let root = AXUIElementCreateApplication(app.processIdentifier)
        guard let bar: AXUIElement = Self.ax(root, kAXMenuBarAttribute),
              let item = Self.find(in: bar, depth: 0, where: { ($0.hasPrefix("Export All Passwords")) }) else {
            message = "Couldn't find the Export menu. In Passwords, choose File › Export All Passwords to File…"
            return
        }
        var enabled: CFTypeRef?
        AXUIElementCopyAttributeValue(item, kAXEnabledAttribute as CFString, &enabled)
        if (enabled as? Bool) == false { message = "Passwords is locked. Unlock it with Touch ID, then press Export again."; return }
        if AXUIElementPerformAction(item, kAXPressAction as CFString) == .success {
            message = "Confirm in Passwords and save the file, then press Choose…"
        } else {
            message = "Passwords didn't take the click. Choose File › Export All Passwords to File… there."
        }
    }

    private static func ax<T>(_ e: AXUIElement, _ attr: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success else { return nil }
        return v as? T
    }

    private static func find(in e: AXUIElement, depth: Int, where match: (String) -> Bool) -> AXUIElement? {
        if depth > 4 { return nil }
        let kids: [AXUIElement] = ax(e, kAXChildrenAttribute) ?? []
        for k in kids {
            if let t: String = ax(k, kAXTitleAttribute), match(t) { return k }
            if let hit = find(in: k, depth: depth + 1, where: match) { return hit }
        }
        return nil
    }

    /// Only add new accounts. Recheck after each batch in case another window changed the Vault.
    func bringIn(_ chosen: [LoginImport.Entry]) async -> Int {
        guard !importing, !chosen.isEmpty else { return 0 }
        importing = true
        defer { importing = false }
        var total = 0
        for start in stride(from: 0, to: chosen.count, by: 40) {
            let end = min(start + 40, chosen.count)
            message = "Saving \(end) of \(chosen.count)…"
            var known = Set(items.map(LoginImport.Key.init))
            let part = chosen[start..<end].filter { known.insert(LoginImport.Key($0.item)).inserted }
            let added = await Task.detached {
                part.filter { SecretStore.set($0.item.secretKey, $0.secret) }.map(\.item)
            }.value
            var current = Set(items.map(LoginImport.Key.init))
            let keep = added.filter { current.insert(LoginImport.Key($0)).inserted }
            let next = items + keep
            var committed = trying
            if !trying, !keep.isEmpty, let data = try? JSONEncoder.iso.encode(next) {
                do { try data.write(to: file, options: .atomic); committed = true } catch { }
            }
            if committed { items = next; total += keep.count }
            let ids = Set(committed ? keep.map(\.id) : [])
            for item in added where !ids.contains(item.id) { SecretStore.delete(item.secretKey) }
        }
        message = "Saved \(total) of \(chosen.count) to the Vault."
        return total
    }
}

// MARK: - Vault tab

struct VaultTab: View {
    @ObservedObject var vault = VaultStore.shared
    @EnvironmentObject var accounts: AccountStore
    @EnvironmentObject var vps: AgentsVPS
    @State private var query = ""
    @State private var importing = false
    @State private var adding = false
    @State private var deleting: VaultItem?

    var body: some View {
        let _ = vps.hasKey
        let all = vault.rows(accounts: accounts)
        let q = query.trimmed.lowercased()
        let rows = q.isEmpty ? all : all.filter { "\($0.title) \($0.subtitle) \($0.usedBy)".lowercased().contains(q) }
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.tertiary)
                    TextField("Search the vault", text: $query, prompt: Text("")).textFieldStyle(.plain).hint("Search the vault", query.isEmpty, .body)
                }
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.05)))
                .frame(maxWidth: 320)
                Spacer()
                Button("Import Passwords…") { importing = true }
                Button { adding = true } label: { Label("New", systemImage: "plus") }
            }
            .controlSize(.small)
            if rows.isEmpty {
                Text(all.isEmpty ? "Nothing in the vault yet. Import saved logins from a browser or password manager, or add one with New." : "Nothing matches.")
                    .font(.callout).foregroundStyle(Theme.text3).frame(maxWidth: .infinity).padding(22)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            } else {
                ListBox {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                        VaultLine(row: r, onCopy: { vault.copy(r) }, onDelete: r.item.map { item in { deleting = item } })
                        if i < rows.count - 1 { Divider().padding(.leading, 50) }
                    }
                }
            }
            Label("Kept in this Mac's Keychain. Copy asks for Touch ID; the clipboard clears after 30 seconds. The side panel's browser signs in with them; a chat only where you allow it, and it never sees one.", systemImage: "lock")
                .font(.caption).foregroundStyle(Theme.text3)
            if !vault.message.isEmpty { Text(vault.message).font(.caption).foregroundStyle(.secondary) }
        }
        .sheet(isPresented: $importing) { ImportPasswordsSheet() }
        .sheet(isPresented: $adding) { NewVaultItemSheet() }
        .confirmationDialog("Delete \(deleting?.title ?? "")\(deleting.map { $0.username.isEmpty ? "" : " (\($0.username))" } ?? "") from the vault?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) { if let d = deleting { vault.delete(d) }; deleting = nil }
        } message: { Text("The secret is removed from this Mac's Keychain. This can't be undone.") }
    }
}

struct VaultLine: View {
    let row: VaultRow
    var onCopy: () -> Void
    var onDelete: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            if let p = VaultStore.provider(for: row.title) {
                ProviderAppIcon(provider: p, size: 22)
            } else {
                Text(String(row.title.prefix(2)).uppercased()).font(.system(size: 9.5, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(row.item == nil ? Color.orange : Color.gray))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).font(.callout.weight(.semibold)).lineLimit(1)
                Text(row.subtitle.isEmpty ? " " : row.subtitle).font(row.item == nil ? .caption.monospaced() : .caption)
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.kind).font(.caption).foregroundStyle(.secondary).frame(width: 120, alignment: .leading)
            Text(row.usedBy).font(.caption).foregroundStyle(Theme.text3).frame(width: 130, alignment: .leading).lineLimit(1)
            Button("Copy", action: onCopy).controlSize(.small)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Copy", action: onCopy)
            if let onDelete { Divider(); Button("Delete…", role: .destructive, action: onDelete) }
        }
    }
}

struct NewVaultItemSheet: View {
    /// The site it is for, when that is known.
    var site = ""
    @ObservedObject var vault = VaultStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var username = ""
    @State private var kind = "password"
    @State private var secret = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Vault Item").font(.title3.weight(.semibold))
            Picker("", selection: $kind) {
                Text("Password").tag("password"); Text("API key").tag("API key"); Text("Token").tag("token")
            }
            .pickerStyle(.segmented).labelsHidden()
            TextField(kind == "password" ? "Site, for example claude.ai" : "Name, for example Cloudflare API token", text: $title).textFieldStyle(.roundedBorder)
            TextField(kind == "password" ? "Username or email" : "Note (optional)", text: $username).textFieldStyle(.roundedBorder).textContentType(kind == "password" ? .username : nil)
            SecureField(kind == "password" ? "Password" : "Key or token", text: $secret).textFieldStyle(.roundedBorder).textContentType(kind == "password" ? .password : nil)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    vault.add(title: title.trimmed, username: username.trimmed, kind: kind, secret: secret)
                    secret = ""
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(title.trimmed.isEmpty || secret.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 420)
        .onAppear { if title.isEmpty { title = site } }
    }
}

/// The rounded box the Accounts tabs put their rows in.
struct ListBox<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
