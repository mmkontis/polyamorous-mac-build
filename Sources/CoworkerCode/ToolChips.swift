import SwiftUI

// Tool calls (docs/tool-calls, design 5, way A). A turn's calls fold into one quiet line ("Used Safari 5 times"); opened,
// each call is a line of its own: icon, words (ToolWords.swift), a faint check, joined by a thin line from icon to icon. A
// click on one opens its raw name, input and output under it. What failed is a gray word at the end of the fold line; only
// the x on the call itself is red. ToolSearch is plumbing: faint, at the end, not counted. Agents: AgentCards.swift.

/// A transcript row: one item, or a run of tool calls shown as one group.
enum TranscriptRow: Identifiable, Equatable {
    case item(TItem)
    case tools([TItem])

    var id: String {
        switch self {
        case .item(let i): return i.id
        case .tools(let list): return "tools-" + (list.first?.id ?? "")
        }
    }

    /// Runs of tool calls (with the thinking between them) become groups; a sub-session the chat started keeps its
    /// own card, and a permission request stays in view. So does the thought that answers what you wrote while it worked.
    static func rows(_ items: [TItem]) -> [TranscriptRow] {
        var out: [TranscriptRow] = [], run: [TItem] = []
        func flush() {
            guard !run.isEmpty else { return }
            // Thinking after the last call belongs to the next reply, not to the calls.
            var trail: [TItem] = []
            while let l = run.last, l.kind != .tool { trail.insert(run.removeLast(), at: 0) }
            if !run.isEmpty { out.append(.tools(run)) }
            out += trail.map { .item($0) }
            run = []
        }
        for it in items {
            if it.kind == .tool, SubSessionLink.id(it) == nil {
                // Agents started in one go stand in one card, apart from the calls around them.
                if let first = run.first, AgentRun.starts(first) != AgentRun.starts(it) { flush() }
                run.append(it); continue
            }
            if it.kind == .thinking, !it.answersYou, let first = run.first, !AgentRun.starts(first) { run.append(it); continue }
            flush()
            out.append(.item(it))
        }
        flush()
        return out
    }
}

extension TItem {
    /// Its short answer to a message of yours that it read in the middle of its work (ClaudeEngine.answers): it stands in the
    /// chat as words. Folded away with the calls it was "Thought · 1 min read", and the chat seemed silent for minutes (26 Dec 2026).
    var answersYou: Bool { kind == .thinking && meta["shown"] == "1" }
}

extension ToolStyle {
    static let verbs: Set<String> = ["list", "get", "search", "create", "update", "delete", "read", "add", "remove", "set", "send", "fetch", "query", "start", "stop", "run", "open", "find", "make", "write"]

    /// ToolSearch only loads other tools: shown faint at the end, never counted.
    static func isPlumbing(_ name: String?) -> Bool { name == "ToolSearch" || Checklist.isCall(name) }

    /// An MCP tool as (group, rest): mcp__humanlike__crm_list_tasks_due_soon is ("CRM", "tasks due soon").
    static func mcpParts(_ name: String) -> (group: String, rest: String)? {
        guard name.hasPrefix("mcp__") else { return nil }
        let parts = name.dropFirst(5).components(separatedBy: "__")
        guard parts.count >= 2 else { return nil }
        let server = parts[0], tool = parts.dropFirst().joined(separator: "_")
        var words = tool.split(separator: "_").map(String.init)
        var group = server
        if let first = words.first, words.count > 1, !verbs.contains(first.lowercased()) { group = first; words.removeFirst() }
        // Reading verbs say nothing ("list tasks due soon" is "tasks due soon"); doing verbs stay ("search records").
        if let first = words.first, words.count > 1, ["list", "get", "read", "fetch"].contains(first.lowercased()) { words.removeFirst() }
        let nice = group == "coworker-code" ? AppInfo.name : group.count <= 3 ? group.uppercased()
            : group.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ").split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        return (nice, words.joined(separator: " "))
    }

    enum Kind: Int, CaseIterable { case agent, command, search, read, edit, web, mcp, skill, plan, other }

    static func kind(_ item: TItem) -> Kind {
        let n = item.toolName ?? ""
        let l = n.lowercased()
        if n == "Task" || n == "Agent" || n == "Workflow" { return .agent }
        if serverTool(n) != nil { return .mcp }
        if l == "skill" { return .skill }
        if own(n, nil) != nil { return l.contains("todo") || l.contains("plan") || l.hasPrefix("task") ? .plan : .other }
        if l.hasPrefix("bash") || l == "shell" || l.contains("command") || l == "exec" { return .command }
        if l == "grep" || l == "glob" || l.contains("search") && !l.hasPrefix("web") { return .search }
        if l == "read" || l.contains("view") { return .read }
        if l == "edit" || l == "write" || l.contains("edit") || l.contains("patch") || l == "notebookedit" { return .edit }
        if l.hasPrefix("web") || l == "fetch" { return .web }
        if l.contains("todo") || l.contains("plan") { return .plan }
        return .other
    }

    /// A call's words: a lead in gray, the part that matters in full color, and a tail (ToolWords.swift).
    static func chipText(_ item: TItem) -> (lead: String, bold: String, tail: String) {
        let n = item.toolName ?? "Tool", running = item.status == "running"
        let j = item.toolInput.flatMap(JSONText.decode)
        func first(_ keys: [String]) -> String? { keys.lazy.compactMap { j?.s($0) }.first { !$0.isEmpty } }
        func cut(_ s: String, _ max: Int) -> String {
            let one = s.replacingOccurrences(of: "\n", with: " ").trimmed
            return one.count > max ? String(one.prefix(max)) + "…" : one
        }
        func up(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }
        if !Checklist.isCall(n), isPlumbing(n) {
            let q = first(["query"]) ?? ""
            let count = q.hasPrefix("select:") ? q.dropFirst(7).split(separator: ",").count : 0
            return ("Looked up ", count > 0 ? "\(count) tool\(count == 1 ? "" : "s")" : "tools", "")
        }
        switch kind(item) {
        case .agent:
            if let d = toAgents(item) { return ("", up(d.said(running)), "") }
            // Background work shows what it is doing now, until it ends (task_progress events).
            let now = running ? item.meta["progress"].map { " · " + cut($0, 40) } ?? "" : ""
            return (AgentRun.what(item) + " · ", cut(AgentRun.name(item), 48), now)
        case .command:
            // What the command is for, in words (the description the agent gives every command), as Claude Code
            // shows it; the command itself when there is none.
            if let w = CloudMarks.fetching(first(["command", "cmd"])) { return ("", running ? w : "Got" + w.dropFirst(7), "") }
            if let d = first(["description"]), !d.isEmpty { return ("", cut(d, 60), "") }
            return ("", cut(first(["command", "cmd"]) ?? (j == nil ? item.toolInput : nil) ?? item.text, 48), "")
        case .read, .edit:
            if let p = first(["file_path", "path", "notebook_path", "AbsolutePath", "TargetFile"]) { return ("", (p as NSString).lastPathComponent, "") }
            // Codex's changes: one a line, "update /a/b.swift".
            if j == nil, let l = item.toolInput?.split(separator: "\n"), let p = l.first { return ("", (String(p) as NSString).lastPathComponent + (l.count > 1 ? " and \(l.count - 1) more" : ""), "") }
            return ("", "a file", "")
        case .search:
            return ("", (first(["pattern", "query"]) ?? (j == nil ? item.toolInput : nil)).map { cut($0, 40) } ?? "something", "")
        case .web:
            if let u = first(["url", "Url"]) { return ("", site(u), "") }
            return ("", (first(["query"]) ?? (j == nil ? item.toolInput : nil)).map { cut($0, 40) } ?? "a page", "")
        case .mcp:
            if let c = CloudComputer.chip(item) { return c }
            if let (place, deed) = words(n, j) { return (place + " · ", deed.said(running), "") }
        default: break
        }
        if let d = own(n, j) { return ("", up(d.said(running)), "") }
        let sum = summary(item)
        return (sum.isEmpty ? "" : title(item) + " · ", sum.isEmpty ? title(item) : cut(sum, 40), "")
    }

    /// Up to three icons for the fold line, one per kind of call.
    static func groupSymbols(_ items: [TItem]) -> [String] {
        var seen: [String] = []
        for it in items where it.kind == .tool && !isPlumbing(it.toolName) {
            let s = symbol(it.toolName)
            if !seen.contains(s) { seen.append(s) }
            if seen.count == 3 { break }
        }
        return seen
    }
}

/// A run of tool calls: the fold line, and under it the column once opened. What failed is a gray word at the end of the
/// line; only when the work stands still because of it one line says why. Agents stand in a card of their own.
struct ToolGroup: View {
    let items: [TItem]
    let session: AgentSession
    var children: [String: [TItem]]
    var isLast = false
    /// The chat is working (passed to the last row only): its calls shimmer.
    var busy = false
    /// Nothing came after it and the chat isn't working.
    var halted = false
    /// The pages it had open (PageShots.swift).
    var pages: PagesOfRun? = nil
    @State private var open = false
    @Environment(\.fromOutside) private var fromOutside

    var body: some View {
        if let first = items.first, AgentRun.starts(first) {
            AgentCard(items: items, session: session, children: children)
        } else { run }
    }

    @ViewBuilder private var run: some View {
        let calls = items.filter { $0.kind == .tool }
        let running = calls.contains { $0.status == "running" } || (isLast && busy)
        let inherited = items.allSatisfy { $0.meta["inherited"] == "1" }
        let line = ToolStyle.groupSummary(items)
        VStack(alignment: .leading, spacing: open ? 4 : 7) {
            Button { withAnimation(.snappy(duration: 0.18)) { open.toggle() } } label: {
                HStack(spacing: 5) {
                    Text(line).foregroundStyle(.secondary).font(.callout).lineLimit(1)
                        .shimmer(running && isLast)
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .frame(minHeight: 24)
                .contentShape(Rectangle())
                .background(CopyMarker(text: line))
            }
            .buttonStyle(.plain)
            .help(open ? "Fold the calls" : "Show each call")
            .accessibilityLabel(line).accessibilityValue(open ? "Open" : "Folded")
            if open {
                ToolColumn(items: items, session: session, children: children)
                if !fromOutside, let p = pages?.given { GivenPage(page: p, asOf: pages?.asOf, chat: session.id) }
            } else {
                // The last picture a tool gave back: what an agent using the Mac or a browser sees now.
                // While it stands on the live screen under it, not twice.
                RunPages(calls: calls, pages: pages, session: session, glimpse: !(isLast && busy && calls.contains { ScreenAtWork.read($0) != nil }))
                if halted, let f = calls.last(where: { !ToolStyle.isPlumbing($0.toolName) }), ToolStyle.didFail(f) {
                    Text(ToolStyle.standstill(f)).font(.callout).foregroundStyle(Theme.text3).lineLimit(2).textSelection(.enabled)
                        .help((f.toolOutput ?? "").clipped(400))
                }
            }
            // What went to another chat stays in view, also when the calls are folded (SentLine.swift).
            SentLines(calls: calls, session: session)
        }
        .opacity(inherited ? 0.55 : 1)
        .onAppear { if AgentShots.opened { open = true } }
    }
}

/// The newest picture of a run of calls, small, with how many there were; a click shows it in the side panel. One an agent took
/// of a page opens that page instead, to try out (PageShots.swift).
struct ToolPicture: View {
    let path: String
    let of: Int
    /// Its file's name where the tool found it: the copy kept here is named after the time.
    var name: String? = nil
    /// All of the run's pictures with their names, this one last: "5 pictures" opens five.
    var all: [(path: String, name: String)] = []
    var page: SeenPage? = nil
    /// Not surely what is in the picture: the panel offers it beside it.
    var beside: SeenPage? = nil

    var body: some View {
        // One tidied away, after a month or to make room (ToolImages.tidy), leaves nothing behind.
        if FileManager.default.fileExists(atPath: path) {
            // Shape and edge on the picture itself: around the space it is fitted into they left an empty strip.
            FilePicture(path: path, maxPixel: 480) { EmptyView() }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.stroke))
                .overlay(alignment: .bottomTrailing) {
                    if of > 1 {
                        // On one line: beside a phone's picture there is room for the number only. A click on it opens them all,
                        // also where one on the picture opens its page.
                        ViewThatFits(in: .horizontal) { count("\(of) pictures"); count("\(of)") }
                            .contentShape(Rectangle()).onTapGesture { if !Self.again { ArtifactWidgets.showInPanel(pictures) } }
                            .accessibilityLabel("Show the \(of) pictures").accessibilityAddTraits(.isButton)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if Self.again { return }
                    if let page, page.there { page.open(picture: path) }
                    else { ArtifactWidgets.showInPanel(pictures) }
                }
                .help(page == nil ? "What the tool saw. Click to see " + (of > 1 ? "them" : "it") + " in the side panel" : "Click to try the page in the side panel" + (of > 1 ? ", or the number to see the pictures" : ""))
                .frame(maxWidth: 260, maxHeight: 150, alignment: .leading)
                .padding(.leading, 12)
        }
    }

    /// The second of two quick clicks. The panel that opens with the first makes the chat narrower, and another picture may stand
    /// under the pointer by then.
    private static var again: Bool {
        // An old one is no click of now: a press that comes by itself (VoiceOver) leaves the last event standing.
        guard let e = NSApp.currentEvent, e.type == .leftMouseDown || e.type == .leftMouseUp, ProcessInfo.processInfo.systemUptime - e.timestamp < 5 else { return false }
        return e.clickCount > 1
    }

    private func count(_ t: String) -> some View {
        Text(t).font(.caption2.weight(.medium)).foregroundStyle(.white).lineLimit(1).fixedSize()
            .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(.black.opacity(0.55))).padding(6)
    }

    private var pictures: ArtifactRef {
        let here = all.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard here.count > 1 else { return ArtifactRef(path: path, title: name, options: beside?.beside ?? [:]) }
        return ArtifactRef(path: path, title: "\(here.count) pictures", widget: .carousel, paths: here.map(\.path),
                           options: (beside?.beside ?? [:]).merging(["titles": here.map { $0.name.replacingOccurrences(of: "|", with: " ") }.joined(separator: "|"), "at": String(here.count - 1)]) { a, _ in a })
    }
}

/// Calls one per line, joined by a thin line from icon to icon; ToolSearch goes last, faint.
struct ToolColumn: View {
    let items: [TItem]
    let session: AgentSession
    var children: [String: [TItem]]

    var body: some View {
        let shown = items.filter { !ToolStyle.isPlumbing($0.toolName) } + items.filter { ToolStyle.isPlumbing($0.toolName) }
        // A whole run counts as one transcript row, even when opened to hundreds of steps.
        if shown.count > 40 {
            LazyVStack(alignment: .leading, spacing: 2) { lines(shown) }
        } else {
            VStack(alignment: .leading, spacing: 2) { lines(shown) }
        }
    }

    private func lines(_ shown: [TItem]) -> some View {
        ForEach(Array(shown.enumerated()), id: \.element.id) { i, it in
            VStack(alignment: .leading, spacing: 0) {
                if it.kind == .tool { ToolChipRow(item: it, session: session) }
                else { ThinkingRow(item: it).frame(minHeight: 24) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topLeading) {
                if i < shown.count - 1 {
                    Rectangle().fill(Theme.track).frame(width: 1).padding(.top, 21).padding(.bottom, -5).offset(x: 6.5).allowsHitTesting(false)
                }
            }
        }
    }
}

/// One call: its line, and under it, once clicked, the raw name, input and output.
struct ToolChipRow: View {
    let item: TItem
    let session: AgentSession
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ToolChip(item: item, open: open) { withAnimation(.snappy(duration: 0.18)) { open.toggle() } }
            if ToolStyle.didFail(item) && !open, case let err = ToolStyle.friendlyError(item.toolOutput), !err.isEmpty {
                Text(err.prefix(1).uppercased() + err.dropFirst()).font(.system(size: 11.5)).foregroundStyle(Theme.text3)
                    .lineLimit(2).padding(.leading, 21).padding(.bottom, 4).textSelection(.enabled)
            }
            if open {
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.toolName ?? "tool").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Theme.text3).textSelection(.enabled)
                    if let input = item.toolInput, !input.isEmpty { CodeBlock(title: "Input", text: input, maxHeight: 220) }
                    let pictures = Attachments.paths(item)
                    if !pictures.isEmpty { MessageImages(paths: pictures) }
                    if let out = item.toolOutput, !out.isEmpty {
                        CodeBlock(title: item.isError ? "Error" : "Output", text: out, maxHeight: 320, tint: item.isError ? .red : .primary)
                    }
                }
                .padding(.leading, 21).padding(.top, 2).padding(.bottom, 6)
            }
        }
    }
}

/// The line of a call: icon, words and a faint mark, with nothing behind it until the pointer is on it.
struct ToolChip: View {
    let item: TItem
    var open = false
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        let plumbing = ToolStyle.isPlumbing(item.toolName)
        let t = ToolStyle.line(item)
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: ToolStyle.symbol(item.toolName)).font(.system(size: 11)).frame(width: 14).foregroundStyle(Theme.text3)
                (Text(t.lead).foregroundColor(Theme.text2) + Text(t.bold).foregroundColor(plumbing ? Theme.text2 : Theme.text1))
                    .font(.system(size: 12.5)).lineLimit(1).truncationMode(.tail)
                if !plumbing { ChipStatus(item: item) }
            }
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering || open ? Theme.hover : .clear).padding(.horizontal, -6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(open ? "Close it" : ToolStyle.summary(item).isEmpty ? "See what went in and came out" : ToolStyle.summary(item).clipped(200))
        .accessibilityLabel(ToolStyle.sentence(item) + (ToolStyle.didFail(item) ? ", didn't work" : ""))
    }
}

/// A plain check, a spinner or an x, 10 pt.
struct ChipStatus: View {
    let item: TItem
    var body: some View {
        switch item.status ?? "" {
        case "running": ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 10, height: 10)
        case "failed": Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.red)
        case "stopped": Image(systemName: "stop.fill").font(.system(size: 7.5)).foregroundStyle(.secondary)
        case "denied": Image(systemName: "hand.raised.slash").font(.system(size: 8.5)).foregroundStyle(.secondary)
        default:
            Image(systemName: item.isError ? "xmark" : "checkmark").font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(item.isError ? Color.red : Color.secondary.opacity(0.45))
        }
    }
}
