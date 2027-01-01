import SwiftUI

/// Cloud Keys (31 Dec 2026): every key a project has on this Mac, with a switch for whether its chats have it in the cloud, and a line for
/// one that only the cloud gets. They stood in a file you had to know about and write by hand (`.env.cloud`, CloudKeys.swift); this page
/// writes that file, so both ways go on. It shows names and files, never a value.
///
/// Opened from the small menu under a chat's text box (CloudPlace.swift) and from a project's menu, Advanced.
@MainActor
final class CloudKeysDesk: ObservableObject, Identifiable {
    @Published private(set) var rows: [CloudKeys.Row] = []
    @Published private(set) var tracked = false
    @Published var problem: String?
    private(set) var root = ""
    private var held: [CloudKeys.Held] = []
    private var saving: Task<Void, Never>?

    var on: Int { rows.filter(\.on).count }
    private var path: String { root + "/" + CloudKeys.file }

    /// The page opens with its list: one that grew after it stood there made SwiftUI draw in circles.
    static func open(_ w: Workspace) {
        let desk = CloudKeysDesk()
        Task { await desk.load(w.path); AppModel.shared.cloudKeys = CloudKeysOpen(workspace: w, desk: desk) }
    }

    func load(_ folder: String) async {
        root = await CloudKeys.home(folder)
        let at = root
        held = await Task.detached { CloudKeys.held(at) }.value
        tracked = await CloudKeys.isTracked(root)
        rows = CloudKeys.rows(read(), held: held)
    }

    private func read() -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }

    func turn(_ names: [String], on: Bool) { change(names.map { ($0, nil) }, on: on) }
    func add(_ keys: [(name: String, value: String)]) { change(keys.map { ($0.name, $0.value) }, on: true) }

    /// One change after the other, each on the file as it is by then: somebody may have it open in an editor.
    private func change(_ keys: [(name: String, value: String?)], on: Bool) {
        problem = nil
        let before = saving
        saving = Task {
            await before?.value
            var text = read()
            for k in keys {
                guard let next = CloudKeys.set(text, k.name, on: on, value: k.value) else { problem = "\(k.name) has a value that can't be kept in a file of keys."; return }
                text = next
            }
            do { try await CloudKeys.write(text, in: root) } catch { problem = error.localizedDescription }
            rows = CloudKeys.rows(read(), held: held)
        }
    }
    func settled() async { await saving?.value }

    /// What was typed or pasted into the two fields: one key, or the lines of a file. The names that can't go, or that are none, are told.
    static func typed(_ name: String, _ value: String) -> (keys: [(name: String, value: String)], wrong: String?) {
        let n = name.trimmed
        let all: [(name: String, value: String)] = n.contains("=") ? CloudKeys.lines(name).compactMap { l in l.value.flatMap { $0.isEmpty ? nil : (l.name, $0) } } : [(n, value.trimmingCharacters(in: .whitespacesAndNewlines))]
        if let bad = all.first(where: { !CloudKeys.isName($0.name) }) { return ([], bad.name.isEmpty ? nil : "A name has letters, digits and _ only.") }
        let free = all.filter { !CloudKeys.reserved($0.name) && !$0.value.isEmpty }
        return (free, free.count == all.count ? nil : all.first { CloudKeys.reserved($0.name) }.map { "\($0.name) is a name the agent's own sign-in uses." })
    }
}

/// The page that is open: whose keys.
struct CloudKeysOpen: Identifiable {
    var id: UUID { workspace.id }
    let workspace: Workspace
    let desk: CloudKeysDesk
}

struct CloudKeysPage: View {
    let workspace: Workspace
    @ObservedObject var desk: CloudKeysDesk
    var done: () -> Void
    @State private var find = ""
    @State private var name = ""
    @State private var value = ""

    private var shown: [CloudKeys.Row] {
        let f = find.trimmed
        return f.isEmpty ? desk.rows : desk.rows.filter { $0.name.localizedCaseInsensitiveContains(f) || $0.from.localizedCaseInsensitiveContains(f) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ProjectIconTile(workspace: workspace, side: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cloud Keys").font(.headline)
                    Text("What \(workspace.name)'s chats get in the cloud. The others stay on this Mac.").font(.caption).foregroundStyle(Theme.text2).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            if desk.tracked {
                Text("Git has this project's .env.cloud, so none of its keys go. Take the file out of git first.")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if desk.rows.count > 8 { head }
            list
            HStack {
                Text(desk.problem ?? "A change counts from a chat's next turn there.")
                    .font(.caption).foregroundStyle(desk.problem == nil ? Theme.text3 : .red).lineLimit(2)
                Spacer()
                Button("Done", action: done).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    /// Only over a long list.
    private var head: some View {
        HStack(spacing: 6) {
            SearchField(text: $find, prompt: "Find a key")
            let free = shown.filter { $0.kind != .never && $0.kind != .missing }, off = free.filter { !$0.on }
            Text("\(desk.on) on").font(.caption.monospacedDigit()).foregroundStyle(Theme.text3).padding(.leading, 4)
            // Only among those found: all of a long list is seldom what is meant.
            if !find.trimmed.isEmpty, free.count > 1 {
                WordButton(title: off.isEmpty ? "All off" : "All on") { desk.turn((off.isEmpty ? free.filter { $0.kind == .held } : off).map(\.name), on: !off.isEmpty) }
            }
        }
    }

    private var list: some View {
        ListBox {
            if desk.rows.isEmpty {
                Text("No .env file in this project. Add a key for the cloud here.").font(.caption).foregroundStyle(Theme.text3)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).frame(height: 34)
                Divider().opacity(0.5)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(shown) { r in CloudKeyRow(row: r) { on in desk.turn([r.name], on: on) } }
                    }
                }
                .frame(height: min(CGFloat(max(shown.count, 1)) * CloudKeyRow.height, 11 * CloudKeyRow.height))
                Divider().opacity(0.5)
            }
            adding
        }
    }

    private var adding: some View {
        HStack(spacing: 8) {
            Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.text3)
            TextField("", text: $name, prompt: Text("")).textFieldStyle(.plain).font(.system(size: 12, design: .monospaced))
                .hint("NAME", name.isEmpty, .system(size: 12, design: .monospaced)).frame(width: 170)
                .onChange(of: name) { _, n in pasted(n) }
                .onSubmit(add)
            SecureField("", text: $value, prompt: Text("")).textFieldStyle(.plain).font(.system(size: 12))
                .hint("A value only the cloud gets", value.isEmpty, .system(size: 12))
                .onSubmit(add)
            WordButton(title: "Add", strong: true, action: add).disabled(name.trimmed.isEmpty || value.isEmpty)
        }
        .padding(.leading, 12).padding(.trailing, 6).frame(height: 36)
    }

    /// NAME=value in the first field: the value goes where it isn't seen. Several lines are keys at once.
    private func pasted(_ n: String) {
        guard n.contains("=") else { return }
        let keys = CloudKeys.lines(n)
        if n.trimmed.contains(where: \.isNewline), keys.count > 1 {
            let t = CloudKeysDesk.typed(n, "")
            name = ""
            desk.add(t.keys)
            desk.problem = t.wrong
        } else if let k = keys.first { (name, value) = (k.name, k.value ?? "") }
    }

    private func add() {
        let t = CloudKeysDesk.typed(name, value)
        guard t.wrong == nil, !t.keys.isEmpty else { desk.problem = t.wrong; return }
        desk.add(t.keys)
        (name, value) = ("", "")
    }
}

struct CloudKeyRow: View {
    static let height: CGFloat = 30
    let row: CloudKeys.Row
    let turn: (Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(row.name).font(.system(size: 12, design: .monospaced)).foregroundStyle(row.kind == .never ? Theme.text3 : Theme.text1).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Text(Self.side(row)).font(.caption).foregroundStyle(row.kind == .missing ? .orange : Theme.text3).lineLimit(1).truncationMode(.head)
            Toggle(row.name, isOn: Binding(get: { row.on }, set: turn)).toggleStyle(.switch).controlSize(.mini).tint(Theme.ink).labelsHidden()
                .disabled(row.kind == .never)
        }
        .padding(.horizontal, 12).frame(height: Self.height)
        .help(row.kind == .never ? "The agent's own sign-in in the cloud uses this name, so it can't go" : "")
    }

    /// Where it is from, or what is special about it.
    static func side(_ r: CloudKeys.Row) -> String {
        switch r.kind {
        case .held: return r.from
        case .own: return r.from.isEmpty ? "Only for the cloud" : "Another value there"
        case .missing: return "No value on this Mac"
        case .never: return "Stays here"
        }
    }
}
