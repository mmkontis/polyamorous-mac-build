import SwiftUI
import AppKit

/// Links in replies. Web links open in the browser; a file link ("[index.html](docs/android/index.html)",
/// "MainActivity.java:37", a full path) is found in the chat's folder and opens in the side panel: a page live, a
/// picture, PDF, video or sound as itself, code with line numbers at its line and its git changes. Before this, a
/// relative path or a ":37" went straight to Finder, which answered "The application can't be opened. -50".
@MainActor
enum FileLinks {
    static let web: Set<String> = ["http", "https", "mailto", "tel", "sms", "facetime", "x-apple-reminderkit"]

    /// True when it was opened here, a file, a chat or a web page; false leaves it to the system.
    @discardableResult
    static func open(_ url: URL, from source: NSView? = nil, at rect: NSRect? = nil) -> Bool {
        // A web page in your browser, never in one without a window (Browsers.swift); mail and calls are the system's.
        if Browsers.isWeb(url) { LinkPicker.open(url, from: source, at: rect); return true }
        if let s = url.scheme?.lowercased(), web.contains(s) { return false }
        // A chat named in an answer or in your own message (ChatTags.swift).
        if ChatTags.names(url) {
            if let c = ChatTags.chat(url) { ChatTags.open(c) } else { SoundService.beep() }
            return true
        }
        let raw = url.isFileURL ? url.path : (url.absoluteString.removingPercentEncoding ?? url.absoluteString)
        let s = chat
        guard let (path, line) = resolve(raw, cwd: s?.cwd, worked: raw.hasPrefix("/") ? [] : worked(in: s?.items ?? [], before: raw)) else {
            let a = NSAlert()
            a.messageText = "Can't find \(raw)"
            a.informativeText = "It isn't in this chat's folder (\(Paths.tilde(s?.cwd ?? Paths.home)))."
            a.runModal()
            return true
        }
        show(path, line: line)
        return true
    }

    /// The chat a link was clicked in: the one whose own window has the keyboard (the click gave it that), else the one the main
    /// window shows. It was always the main window's, so a link in another project's chat was looked for in the wrong folder.
    static var chat: AgentSession? {
        let m = AppModel.shared
        return ChatWindows.shared.chat(of: NSApp.keyWindow).flatMap { m.sessions.session($0) } ?? m.selectedSession
    }

    /// The files and folders a chat's own calls name, up to the answer that has the link, newest first and each once: a chat
    /// that works in a worktree or a folder further down writes its links from there.
    nonisolated static func worked(in items: [TItem], before link: String) -> [String] {
        let end = items.lastIndex { $0.kind == .assistant && $0.text.contains(link) } ?? items.count
        var out: [String] = [], seen: Set<String> = []
        for it in items[..<end].reversed() where it.kind == .tool {
            guard out.count < 300 else { break }
            guard let input = it.toolInput, input.contains("/") else { continue }
            let ns = input as NSString
            for m in MarkdownText.pathPattern.matches(in: input, range: NSRange(location: 0, length: ns.length)) {
                // A new line in a command is a "\n" here, and part of no path.
                var p = String(ns.substring(with: m.range).prefix { $0 != "\\" && $0 != "&" })
                while let l = p.last, "/.:".contains(l) { p.removeLast() }
                guard p.contains("/") else { continue }
                p = (p as NSString).expandingTildeInPath
                if seen.insert(p).inserted { out.append(p) }
            }
        }
        return out
    }

    static func show(_ path: String, line: Int?) {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        if isDir.boolValue { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path); return }
        var ref = ArtifactRef(path: path, title: (path as NSString).lastPathComponent)
        if let line { ref.options["line"] = String(line) }
        ArtifactWidgets.showInPanel(ref)
    }

    /// The file a link means and its line: ":37" or ":37:5" taken off, ~ expanded, a relative path tried against the
    /// chat's folder and its repo's root, and as a last try a file of that name found a few folders down. `worked`: what the
    /// chat's calls name. Its links from a worktree weren't found, or opened the project's own file of that name (26 Dec 2026).
    nonisolated static func resolve(_ link: String, cwd: String?, worked: [String] = []) -> (String, Int?)? {
        var s = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("file://") { s = String(s.dropFirst(7)) }
        var line: Int?
        if let r = s.range(of: #":(\d+)(:\d+)?$"#, options: .regularExpression) {
            line = Int(s[r].dropFirst().split(separator: ":").first ?? "")
            s.removeSubrange(r)
        }
        if let h = s.range(of: "#L") { line = line ?? Int(s[h.upperBound...].prefix { $0.isNumber }); s = String(s[..<h.lowerBound]) }
        s = (s as NSString).expandingTildeInPath
        let fm = FileManager.default
        // One from /tmp, which a restart empties: the copy the app kept.
        if s.hasPrefix("/") { s = KeptFiles.at(s); return fm.fileExists(atPath: s) ? (s, line) : nil }
        func file(_ p: String) -> Bool { var dir: ObjCBool = false; return fm.fileExists(atPath: p, isDirectory: &dir) && !dir.boolValue }
        // A file one of its calls names.
        let tail = "/" + (s.hasPrefix("./") ? String(s.dropFirst(2)) : s)
        if let p = worked.first(where: { $0.hasSuffix(tail) && file($0) }) { return (p, line) }
        /// From the folder it worked in last that has such a file, or one over that.
        func near() -> String? {
            var seen: Set<String> = []
            for w in worked {
                var d = w
                while d.utf8.reduce(0, { $0 + ($1 == 47 ? 1 : 0) }) > 3, seen.insert(d).inserted {
                    let p = ((d as NSString).appendingPathComponent(s) as NSString).standardizingPath
                    if file(p) { return p }
                    d = (d as NSString).deletingLastPathComponent
                }
            }
            return nil
        }
        // A path from a worktree is often in the project too. A bare name (README.md) is the chat's own folder's first.
        if s.contains("/"), let p = near() { return (p, line) }
        var bases: [String] = []
        if let cwd {
            bases.append(cwd)
            var d = cwd
            while d != "/" && d.count > 1 {
                if fm.fileExists(atPath: d + "/.git") { if d != cwd { bases.append(d) }; break }
                d = (d as NSString).deletingLastPathComponent
            }
        }
        for b in bases {
            let p = ((b as NSString).appendingPathComponent(s) as NSString).standardizingPath
            if fm.fileExists(atPath: p) { return (p, line) }
        }
        if !s.contains("/"), let p = near() { return (p, line) }
        // A bare name ("MainActivity.java"): the first file with that name under the folder.
        guard let root = bases.first else { return nil }
        let name = (s as NSString).lastPathComponent
        let skip: Set<String> = ["node_modules", ".git", ".build", ".next", "dist", "build", "Pods", ".venv", "venv", "DerivedData"]
        var queue = [(root, 0)]
        var seen = 0
        while !queue.isEmpty, seen < 4000 {
            let (dir, depth) = queue.removeFirst()
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for it in items {
                seen += 1
                let p = dir + "/" + it
                if it == name, !s.contains("/") || p.hasSuffix("/" + s) { return (p, line) }
                if depth < 7, !skip.contains(it), !it.hasPrefix("."), (try? fm.attributesOfItem(atPath: p)[.type] as? FileAttributeType) == .typeDirectory {
                    queue.append((p, depth + 1))
                }
            }
        }
        return nil
    }

    /// Readable as text (code, config, notes): what the code view shows; anything else opens as itself.
    nonisolated static func isText(_ path: String) -> Bool {
        guard let h = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? h.close() }
        let d = (try? h.read(upToCount: 8192)) ?? Data()
        if d.isEmpty { return true }
        if d.contains(0) { return false }
        return String(data: d, encoding: .utf8) != nil
    }
}

/// A code or text file in the side panel: line numbers, the linked line in view and marked, and Changes (its git diff
/// against the last commit) when it has any.
struct CodeFileView: View {
    let path: String
    var line: Int?
    /// The header's changes button (ArtifactFullView): on shows the git diff; it shows only when there is one.
    @Binding var showDiff: Bool
    @Binding var hasDiff: Bool
    @State private var lines: [String] = []
    @State private var diff = ""
    @State private var loaded = false

    var body: some View {
        Group {
            if showDiff && !diff.isEmpty { DiffText(diff: diff) } else { file }
        }
        .task(id: path) { await load() }
    }

    var file: some View {
        ScrollViewReader { proxy in
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lines.indices, id: \.self) { i in
                        HStack(alignment: .top, spacing: 12) {
                            Text("\(i + 1)").foregroundStyle(Theme.text3).frame(width: 40, alignment: .trailing)
                            Text(lines[i].isEmpty ? " " : lines[i]).textSelection(.enabled).fixedSize()
                        }
                        .font(.system(size: 12, design: .monospaced))
                        .padding(.vertical, 1)
                        .background(i + 1 == line ? Color.accentColor.opacity(0.16) : Color.clear)
                        .id(i + 1)
                    }
                }
                .padding(10)
            }
            .onChange(of: loaded) { _, ok in
                guard ok, let line else { return }
                DispatchQueue.main.async { proxy.scrollTo(line, anchor: .center) }
            }
        }
    }

    func load() async {
        let p = path
        let text = await Task.detached { (try? String(contentsOfFile: p, encoding: .utf8)) ?? (try? String(contentsOfFile: p, encoding: .isoLatin1)) ?? "" }.value
        lines = Array(text.components(separatedBy: "\n").prefix(30000))
        loaded = true
        let dir = (p as NSString).deletingLastPathComponent
        let r = await Shell.run("/usr/bin/git", ["-C", dir, "diff", "--no-color", "HEAD", "--", (p as NSString).lastPathComponent], timeout: 10)
        diff = r.ok ? r.out : ""
        hasDiff = !diff.isEmpty
    }
}

/// A git diff, added lines green, removed lines red, hunk lines blue.
struct DiffText: View {
    let diff: String
    var body: some View {
        let lines = diff.components(separatedBy: "\n").filter { !$0.hasPrefix("diff --git") && !$0.hasPrefix("index ") }
        ScrollView([.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(lines.indices, id: \.self) { i in
                    let l = lines[i]
                    let tint: Color = l.hasPrefix("+") && !l.hasPrefix("+++") ? .green : (l.hasPrefix("-") && !l.hasPrefix("---") ? .red : (l.hasPrefix("@@") ? .blue : .clear))
                    Text(l.isEmpty ? " " : l).font(.system(size: 12, design: .monospaced)).fixedSize()
                        .foregroundStyle(l.hasPrefix("@@") ? Color.blue : Color.primary)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(tint.opacity(tint == .blue ? 0 : 0.14))
                        .textSelection(.enabled)
                }
            }
            .padding(10)
        }
    }
}
