import AppKit
import SwiftUI

// A command of a chat on this Mac that runs on a cloud computer (the tool `heavy`: it takes over what would keep this Mac busy). The chat
// itself stays here, unlike with Send to Cloud. In the chat both looked the same, a line like any other (31 Dec 2026): now it is called by
// its name, has a cloud, and while it runs its screen stands over the working line. A click makes that large.

enum CloudComputer {
    static let name = "Cloud computer"
    /// Where the tool keeps its runs: a folder for each, with the command, its process and what it printed.
    nonisolated(unsafe) static var folder = Paths.home + "/.cache/cf-machines/tool"

    static func tool(_ t: TItem) -> String? {
        guard let c = ToolStyle.serverTool(t.toolName), c.server == "heavy" else { return nil }
        return c.tool
    }

    /// Nothing went to a cloud computer: this Mac had room for it, or it needs this Mac.
    static func stayed(_ t: TItem) -> Bool {
        guard let tool = tool(t) else { return false }
        return tool == "mac_busy" || tool == "heavy_run" && (hadRoom(t) || needsMac(t))
    }
    private static func hadRoom(_ t: TItem) -> Bool { t.toolOutput?.prefix(600).contains("nothing was sent") == true }
    private static func needsMac(_ t: TItem) -> Bool { t.toolOutput?.prefix(600).contains("Run it on this Mac") == true }

    static func deed(_ tool: String) -> Deed {
        switch tool {
        case "heavy_run": return Deed("run a command")
        case "heavy_result": return Deed("wait for the result")
        case "heavy_stop": return Deed("stop the command")
        case "mac_busy": return Deed("look how busy this Mac is")
        default: return Deed("use it")
        }
    }

    /// Its line in the chat: "Cloud computer · ran the tests".
    static func chip(_ t: TItem) -> (lead: String, bold: String, tail: String)? {
        guard let tool = tool(t) else { return nil }
        let running = t.status == "running", d = deed(tool).said(running)
        if tool == "mac_busy" { return ("", d.prefix(1).uppercased() + d.dropFirst(), "") }
        guard tool == "heavy_run" else { return (name + " · ", d, "") }
        if hadRoom(t) { return ("", "Not sent to a cloud computer", ": this Mac had room") }
        if needsMac(t) { return ("", "Not sent to a cloud computer", ": it needs this Mac") }
        let what = t.toolInput.flatMap(JSONText.decode)?.s("command").map(Activity.readPurpose) ?? "Running a command"
        return (name + " · ", running ? small(what) : past(what), "")
    }
    static func small(_ s: String) -> String { s.prefix(1).lowercased() + s.dropFirst() }
    /// "Running the tests" as "ran the tests".
    static func past(_ s: String) -> String {
        let w = s.split(separator: " ", maxSplits: 1).map(String.init), first = small(w.first ?? "")
        let odd = ["running": "ran", "reading": "read", "building": "built", "measuring": "measured"]
        return ([odd[first] ?? (first.hasSuffix("ing") ? first.dropLast(3) + "ed" : first)] + w.dropFirst()).joined(separator: " ")
    }

    // MARK: the run

    /// A run that goes on now.
    struct Run: Equatable {
        var id = "", what = "", began = Date(), machines = 1
        /// The end of what it printed; before the command runs, how far the machine is.
        var lines: [String] = []

        var place: String { machines == 1 ? "a cloud computer" : "\(machines) cloud computers" }
    }

    /// The calls of a chat whose run may still go on, the newest first. Not those of the chat it was copied from.
    @MainActor static func calls(_ s: AgentSession) -> [TItem] {
        s.latest(120).reversed().filter { tool($0) == "heavy_run" && !stayed($0) && $0.status != "denied" && $0.meta["inherited"] != "1" }.prefix(3).map { $0 }
    }

    /// The newest of them that runs, read from the tool's own files.
    static func now(_ calls: [TItem]) -> Run? {
        for t in calls {
            guard let j = t.toolInput.flatMap(JSONText.decode), let id = id(t, j), goes(id) else { continue }
            let n = max(1, Int(j.n("machines") ?? 1))
            return Run(id: id, what: Activity.readPurpose(j.s("command") ?? ""), began: t.at, machines: n, lines: printed(id))
        }
        return nil
    }

    /// Its number: the answer says it, and before there is one the run that began with this command at that moment.
    static func id(_ t: TItem, _ j: JSON) -> String? {
        if let out = t.toolOutput, let r = out.range(of: #"Run \d{6}-[0-9a-f]{4}\b"#, options: .regularExpression) { return String(out[r].dropFirst(4)) }
        guard t.status == "running", let command = j.s("command")?.trimmed, let all = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return nil }
        // It measures this Mac for three seconds first, and longer on a busy one.
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.dateFormat = "HHmmss"
        let starts = Set((0..<60).map { clock.string(from: t.at.addingTimeInterval(Double($0))) })
        return all.filter { starts.contains(String($0.prefix(6))) }.sorted().first { id in
            (try? String(contentsOfFile: folder + "/" + id + "/meta.json", encoding: .utf8)).flatMap(JSONText.decode)?.s("cmd") == command
        }
    }

    static func goes(_ id: String) -> Bool {
        let d = folder + "/" + id
        guard !FileManager.default.fileExists(atPath: d + "/exit"), let p = (try? String(contentsOfFile: d + "/pid", encoding: .utf8)).flatMap({ Int32($0.trimmed) }), p > 1 else { return false }
        return kill(p, 0) == 0 || errno == EPERM
    }

    static func printed(_ id: String) -> [String] {
        let said = tail(folder + "/" + id + "/out.txt")
        guard let r = said.first(where: { $0.contains("logs while it runs: ") })?.components(separatedBy: "logs while it runs: ").last?.trimmed, r.hasPrefix("/") else { return said }
        for f in ["/1.log", "/1.setup.log"] { let l = tail(r + f); if !l.isEmpty { return l } }
        return said.filter { !$0.contains("logs while it runs: ") }.map { $0.replacingOccurrences(of: #"^\s*[\d.]+ s\s+"#, with: "", options: .regularExpression) }
    }

    /// The last lines of a file, without colours and empty ones.
    static func tail(_ path: String, _ most: Int = 16_000) -> [String] {
        guard let h = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? h.close() }
        let size = Int((try? h.seekToEnd()) ?? 0)
        try? h.seek(toOffset: UInt64(max(0, size - most)))
        let text = String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self).replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
        // A line that is written over again and again counts as it stands last.
        return text.split(separator: "\n").map { String($0.split(separator: "\r").last ?? "").replacingOccurrences(of: "\t", with: "  ") }.filter { !$0.trimmed.isEmpty }.suffix(40).map { String($0.prefix(400)) }
    }
}

/// Over the working line while a command of the chat runs on a cloud computer: its screen, where it is and what it printed last.
struct CloudRunLine: View {
    let session: AgentSession
    @State private var run: CloudComputer.Run?
    @State private var open = false
    @Environment(\.readingWidth) private var width
    /// Pictures of made-up runs.
    static var shown: [UUID: CloudComputer.Run] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let run {
                let layout = open ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
                layout {
                    CloudScreen(run: run, open: open, size: open ? CGSize(width: max(220, min(width, 824)), height: 260) : CGSize(width: 136, height: 85)) {
                        withAnimation(LayerAnimView.still ? nil : .snappy(duration: 0.28)) { open.toggle() }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        TimelineView(.periodic(from: .now, by: 1)) { t in
                            HStack(spacing: 6) {
                                // Waited for, the working line under it has the mark.
                                if !waits { LiveMark(page: .cloudComputer, size: LiveMark.small).frame(height: 14) }
                                Text(waits ? "On " + run.place : run.what + " on " + run.place).font(.system(size: 13.5)).foregroundStyle(Theme.text1).lineLimit(1)
                                // The working line under it counts while the agent waits for this.
                                if !waits { Text(Activity.clock(max(0, t.date.timeIntervalSince(run.began)))).font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.text3).fixedSize() }
                            }
                        }
                        if !open, let last = run.lines.last { Text(last.trimmed).font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.tail) }
                    }
                }
                .padding(.bottom, 10)
                .help("This command runs on \(run.place). The chat itself works on this Mac")
            }
        }
        .task(id: session.id) {
            while !Task.isCancelled {
                if let made = Self.shown[session.id] { run = made; return }
                let calls = CloudComputer.calls(session)
                let now = calls.isEmpty ? nil : await Task.detached(priority: .utility) { CloudComputer.now(calls) }.value
                if now != run { run = now }
                if now == nil { open = false }
                try? await Task.sleep(for: .seconds(now == nil ? 2 : 1))
            }
        }
    }

    /// The agent waits for it: the working line under it says what it does.
    private var waits: Bool { session.latest(40).last { $0.kind == .tool && $0.status == "running" }.map { CloudComputer.tool($0) != nil } ?? false }
}

/// The screen of a cloud computer: the end of what its command printed.
struct CloudScreen: View {
    let run: CloudComputer.Run
    var open = false
    let size: CGSize
    let turn: () -> Void
    @State private var hovering = false

    var body: some View {
        let bar: CGFloat = open ? 32 : 11, letter: CGFloat = open ? 11.5 : 4.6, step: CGFloat = open ? 16 : 6.6, room = size.height - bar - 0.5 - (open ? 16 : 8)
        Button(action: turn) {
            VStack(spacing: 0) {
                HStack(spacing: open ? 6 : 2.5) {
                    if open {
                        Image(systemName: "cloud").font(.system(size: 12))
                        Text(run.machines == 1 ? CloudComputer.name : "The first of \(run.machines) cloud computers").font(.system(size: 12)).lineLimit(1)
                        Spacer(minLength: 8)
                        Image(systemName: "arrow.down.right.and.arrow.up.left").font(.system(size: 11))
                    } else {
                        ForEach(0..<3, id: \.self) { _ in Circle().fill(Theme.text3.opacity(0.45)).frame(width: 3.5, height: 3.5) }
                        Spacer(minLength: 0)
                        Image(systemName: "cloud.fill").font(.system(size: 6.5)).foregroundStyle(Theme.text3)
                    }
                }
                .foregroundStyle(Theme.text2)
                .padding(.horizontal, open ? 12 : 6).frame(height: bar)
                Theme.line.frame(height: 0.5)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(run.lines.suffix(max(1, Int(room / step))).enumerated()), id: \.offset) { _, l in
                        Text(l).font(.system(size: letter, design: .monospaced)).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.tail).frame(height: step)
                    }
                    if run.lines.isEmpty { Text("Starting…").font(.system(size: open ? 11.5 : 6, design: .monospaced)).foregroundStyle(Theme.text3) }
                }
                .padding(.horizontal, open ? 12 : 6).padding(.vertical, open ? 8 : 4)
                .frame(width: size.width, height: size.height - bar - 0.5, alignment: .topLeading).clipped()
            }
            .frame(width: size.width, height: size.height)
            .background(Theme.solid)
            .clipShape(RoundedRectangle(cornerRadius: open ? 12 : 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: open ? 12 : 8, style: .continuous).strokeBorder(hovering && !open ? Theme.guide : Theme.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(open ? "Click to make it small" : "What the command prints there. Click to make it large")
        .accessibilityLabel("The screen of " + run.place).accessibilityValue(run.lines.last ?? "Starting")
    }
}
