import SwiftUI

/// Search (⌘K, or the magnifier on New's row): pages, sessions by title, text inside chats (messages and replies, from
/// ChatSearch's background index) and projects. A chat found by its text shows the line around the match and opens
/// with find in chat on that text: every match marked, the newest one in view. Arrows move, Return opens, Esc closes.
struct SearchPalette: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var sessions: SessionStore
    @EnvironmentObject var workspaces: WorkspaceStore
    @ObservedObject private var chatIndex = ChatSearch.shared
    @State private var query = ""
    @State private var index = 0
    @State private var found: [ChatSearch.Hit] = []
    @State private var foundFor = ""
    @State private var listHeight: CGFloat = 0
    @FocusState private var focused: Bool

    struct Hit: Identifiable {
        let id: String
        let symbol: String
        let title: String
        let detail: String
        var snippet: String? = nil
        var highlight: Range<Int> = 0..<0
        let open: () -> Void
    }

    /// Sessions whose title has every word typed, newest first (titles are short: this stays on the main thread).
    func titleMatches(_ q: String) -> [AgentSession] {
        let words = q.split(separator: " ").map { ChatText.fold(String($0)) }
        return sessions.sessions
            .filter { s in !(s.side && (words.isEmpty || s.outline.ownAsks == 0)) && !s.isDraft && (words.isEmpty || words.allSatisfy { ChatText.fold(s.title).contains($0) }) }
            .sorted { $0.updated > $1.updated }
    }

    /// A side chat says which chat it was asked on.
    func place(_ s: AgentSession) -> String {
        if s.side, let p = sessions.session(s.parentId) { return "Side chat on “\(p.title.clipped(40))”" }
        return project(s)
    }

    private func project(_ s: AgentSession) -> String {
        workspaces.sidebarProject(of: s).map { $0.isAssistant ? "Assistant" : $0.name } ?? Paths.tilde(s.cwd)
    }

    var hits: [Hit] {
        let q = query.trimmed
        let lq = q.lowercased()
        var pageHits: [Hit] = [], sessionHits: [Hit] = [], projectHits: [Hit] = []
        let pages: [(String, String, () -> Void)] = [
            ("Assistant", "bubble.left", { model.openAssistant() }),
            ("Accounts", "person.2", { model.selection = .accounts }),
            ("Analytics", "chart.bar", { model.selection = .analytics }),
            ("Settings", "gearshape", { SettingsTab.open() }),
            ("Apps", "square.grid.2x2", { model.selection = .apps }),
            ("Skills", "sparkles", { model.selection = .skills }),
            ("MCPs", "puzzlepiece.extension", { model.selection = .mcps }),
            ("Plugins", "puzzlepiece.extension", { model.selection = .plugins }),
            ("Jobs", "clock.arrow.circlepath", { model.selection = .jobs }),
            ("Projects", "folder", { model.selection = .workspaces }),
        ]
        for p in pages where lq.isEmpty || p.0.lowercased().contains(lq) {
            pageHits.append(Hit(id: "page:" + p.0, symbol: p.1, title: p.0, detail: "Page", open: p.2))
        }
        for w in workspaces.workspaces where !w.isAssistant && (lq.isEmpty || w.name.lowercased().contains(lq) || w.path.lowercased().contains(lq)) {
            projectHits.append(Hit(id: "ws:" + w.id.uuidString, symbol: "folder", title: w.name, detail: Paths.tilde(w.path)) {
                model.newSession(workspace: w)
            })
        }
        // Titles first, then chats found by what was said in them (the newest of each first).
        let byTitle = Array(titleMatches(q).prefix(q.isEmpty ? 8 : 30))
        for s in byTitle {
            sessionHits.append(Hit(id: "s:" + s.id.uuidString, symbol: "bubble.left", title: s.asked, detail: "\(place(s)) · \(Dates.ago(s.updated))") {
                model.openSide(s)
            })
        }
        if !q.isEmpty && foundFor == q {
            let titled = Set(byTitle.map(\.id))
            let inText = found.compactMap { h -> (AgentSession, ChatSearch.Hit)? in
                guard !titled.contains(h.sessionId), let s = sessions.session(h.sessionId) else { return nil }
                return (s, h)
            }
            .sorted { $0.0.updated > $1.0.updated }
            .prefix(40)
            for (s, h) in inText {
                let n = h.count > 1 ? " · \(h.count) messages" : ""
                sessionHits.append(Hit(id: "c:" + s.id.uuidString, symbol: h.fromUser ? "person" : "text.bubble", title: s.asked,
                                       detail: "\(place(s))\(n) · \(Dates.ago(s.updated))", snippet: h.snippet, highlight: h.highlight) {
                    if s.side { model.openSide(s) } else { model.openFound(s.id, row: h.itemId, query: q) }
                })
            }
        }
        // Projects open a new session: after sessions when typing, as a session is usually what is meant.
        return q.isEmpty ? pageHits + projectHits + sessionHits : pageHits + sessionHits + projectHits
    }

    /// The snippet with the match marked: full strength, on a faint accent fill.
    static func marked(_ snippet: String, _ r: Range<Int>) -> AttributedString {
        var a = AttributedString(snippet)
        let chars = a.characters
        guard r.lowerBound >= 0, r.upperBound <= chars.count, !r.isEmpty else { return a }
        let lo = chars.index(chars.startIndex, offsetBy: r.lowerBound)
        let hi = chars.index(lo, offsetBy: r.count)
        a[lo..<hi].foregroundColor = .primary
        a[lo..<hi].backgroundColor = Color.accentColor.opacity(0.22)
        a[lo..<hi].font = .caption.weight(.semibold)
        return a
    }

    var body: some View {
        let list = hits
        ZStack(alignment: .top) {
            Color.black.opacity(0.18).ignoresSafeArea()
                .onTapGesture { close() }
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search chats, projects and pages", text: $query, prompt: Text(""))
                        .textFieldStyle(.plain).font(.title3).hint("Search chats, projects and pages", query.isEmpty, .title3)
                        .focused($focused)
                        .onSubmit { pick(list) }
                        .onKeyPress(.downArrow) { index = min(index + 1, max(0, list.count - 1)); return .handled }
                        .onKeyPress(.upArrow) { index = max(index - 1, 0); return .handled }
                        .onKeyPress(.escape) { close(); return .handled }
                }
                .padding(.horizontal, 16).padding(.vertical, 13)
                Divider().opacity(0.5)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if list.isEmpty {
                                Text(searching ? "Searching chats…" : "Nothing matches.").font(.callout).foregroundStyle(.secondary).padding(16)
                            }
                            ForEach(Array(list.enumerated()), id: \.element.id) { i, h in
                                Button { index = i; pick(list) } label: {
                                    HStack(alignment: h.snippet == nil ? .center : .firstTextBaseline, spacing: 10) {
                                        Image(systemName: h.symbol).font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 18)
                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 8) {
                                                Text(h.title).lineLimit(1)
                                                Spacer(minLength: 8)
                                                Text(h.detail).font(.caption).foregroundStyle(Theme.text3).lineLimit(1)
                                            }
                                            if let snip = h.snippet {
                                                Text(Self.marked(snip, h.highlight)).font(.caption).foregroundStyle(.secondary)
                                                    .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                                            }
                                        }
                                    }
                                    .padding(.horizontal, 12).padding(.vertical, 7)
                                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(i == index ? 0.08 : 0)))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                // Its own id, not its place: a lazy stack kept drawing the old rows 0 and 1 when the
                                // list changed under them.
                                .id(h.id)
                                .onHover { if $0 { index = i } }
                            }
                            if searching && !list.isEmpty {
                                Text("Searching chats…").font(.caption).foregroundStyle(Theme.text3).padding(.horizontal, 12).padding(.vertical, 6)
                            }
                        }
                        .padding(6)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                    }
                    // As tall as its rows, up to 440 pt (a scroll view alone takes all of it).
                    .frame(height: min(max(listHeight, 44), 440))
                    .onChange(of: index) { if list.indices.contains(index) { proxy.scrollTo(list[index].id) } }
                }
            }
            .frame(width: 560)
            .background(Theme.canvas)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
            .padding(.top, 90)
        }
        .onAppear {
            query = ""; index = 0; focused = true
            ChatSearch.shared.open(sessions.sessions)
        }
        .onDisappear { ChatSearch.shared.close() }
        .onChange(of: query) { index = 0 }
        // The chats' text is searched off the main thread, a moment after typing stops and again when the index
        // changes; an answer for an older query is dropped.
        .task(id: SearchKey(query: query.trimmed, version: chatIndex.version)) {
            let q = query.trimmed
            guard q.count >= 2 else { found = []; foundFor = q; return }
            try? await Task.sleep(nanoseconds: 70_000_000)
            guard !Task.isCancelled else { return }
            let hits = await ChatSearch.shared.search(q)
            guard !Task.isCancelled, q == query.trimmed else { return }
            found = hits
            foundFor = q
        }
    }

    struct SearchKey: Equatable { var query: String; var version: Int }

    /// Still waiting for the chats' text (the index being built, or the query's answer not back yet).
    var searching: Bool {
        let q = query.trimmed
        return q.count >= 2 && (foundFor != q || !chatIndex.ready)
    }

    func pick(_ list: [Hit]) {
        guard list.indices.contains(index) else { return }
        let h = list[index]
        close()
        h.open()
    }

    func close() { model.showSearch = false }
}

extension AppModel {
    /// Opens a chat found by its text at the message: the chat starts there (TranscriptView reads ScrollMemory when it
    /// is made), then find in chat opens on the same text, which marks every match and brings the newest into view
    /// (opening a folded turn of a compact chat). A chat already open gets only the find.
    func openFound(_ id: UUID, row: String, query: String) {
        let opening = selection != .session(id)
        if opening {
            ScrollMemory.top[id] = row
            ScrollMemory.reading.insert(id)
            selection = .session(id)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (opening ? 0.35 : 0.05)) {
            FindBus.shared.open(query)
        }
    }
}
