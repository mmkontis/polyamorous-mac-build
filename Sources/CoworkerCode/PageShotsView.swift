import SwiftUI

// What a run of calls shows of the pages it had open (PageShots.swift): its newest picture, which opens the page itself when it is
// known to be of that page, and one line with the page to try, there from the first time the agent has it open.

extension SeenPage {
    /// The page itself, live. `picture`: the picture that led to it, still in the panel's ⋮.
    func ref(picture: String? = nil) -> ArtifactRef {
        var r = ArtifactRef(path: file, title: name)
        if file.isEmpty { r.widget = .desktop; r.options = ["url": address, "page": "1"] }
        else {
            if !state.isEmpty { r.options["state"] = state }
            // As it is now: opened again after the agent changed it, the panel loads it anew (ArtifactFullView).
            if let d = (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date { r.options["as of"] = String(d.timeIntervalSince1970) }
        }
        r.options["picture"] = picture
        return r
    }

    /// A page that goes along with a picture it may not be of: the panel has a word for it beside the picture.
    var beside: [String: String] { ["besideFile": file, "besideAddress": address, "besideState": state] }
    init?(beside o: [String: String]) {
        guard let f = o["besideFile"], let a = o["besideAddress"], !(f.isEmpty && a.isEmpty) else { return nil }
        self.init(file: f, address: a, state: o["besideState"] ?? "")
    }

    /// The same page, whatever state of it was asked for.
    var key: String { file.isEmpty ? String(address.prefix { $0 != "?" && $0 != "#" }).trimmingCharacters(in: CharacterSet(charactersIn: "/")).replacingOccurrences(of: "127.0.0.1", with: "localhost") : file }

    @MainActor func open(picture: String? = nil) { ArtifactWidgets.showInPanel(ref(picture: picture)) }
}

extension ArtifactRef {
    /// The file's address as its page wants it, with what stood after its name.
    var pageURL: URL { options["state"].flatMap { URL(string: url.absoluteString + $0) } ?? url }
    /// A page a server on this Mac gives, not a remote desktop.
    var isPage: Bool { widget == .desktop && options["page"] != nil }
    /// In front of its name on a tab: code has a sign of its own, any other file its kind's.
    var tabSign: String { widget == nil && FileKind.of(self) == .code ? "curlybraces" : symbol }
}

extension PageBook {
    /// A server's page counts this long after it was open: later something else may answer at that port.
    static let served: TimeInterval = 12 * 3600

    /// For each run of calls among the rows drawn, by its first call's id.
    func runs(_ rows: [TranscriptRow], in items: [TItem], _ cwd: String, now: Date = Date(), used: (SeenPage) -> Bool = { _ in false }) -> [String: PagesOfRun] {
        var out: [String: PagesOfRun] = [:], had: Set<String> = []
        func fresh(_ p: SeenPage, _ it: TItem) -> Bool { !p.file.isEmpty || now.timeIntervalSince(it.at) < Self.served }
        for row in rows.reversed() {
            guard case .tools(let calls) = row else {
                if case .item(let i) = row, i.kind == .user { had = [] }
                continue
            }
            guard let first = calls.first, !AgentRun.starts(first) else { continue }
            var r = PagesOfRun()
            if let it = calls.last(where: { $0.meta["images"]?.isEmpty == false }), let p = page(ofPicture: it, in: items, cwd), fresh(p, it) { r.ofPicture = p }
            r.offer = r.ofPicture
            if r.offer == nil { for it in calls.reversed() { if let p = opened(it, in: items, cwd).last, fresh(p, it) { r.offer = p; break } } }
            guard let o = r.offer else { continue }
            r.line = had.insert(o.key).inserted
            out[row.id] = r
        }
        gift(&out, rows, in: items, cwd, now: now, used: used)
        twice(&out, rows, in: items, cwd)
        return out
    }
}

/// Under a folded run of calls: its newest picture, and the page to try.
struct RunPages: View {
    let calls: [TItem]
    let pages: PagesOfRun?
    let session: AgentSession
    /// Its last picture, small.
    var glimpse = true
    /// The page stands here in the chat, live, in the picture's place.
    @State private var here = false
    @Environment(\.readingWidth) private var width
    /// Something outside started this chat: nothing in it opens by itself (JobTriggerForm.swift).
    @Environment(\.fromOutside) private var fromOutside

    var body: some View {
        let given = fromOutside ? nil : pages?.given
        // What the answer shows itself isn't shown twice.
        let twice = fromOutside ? [] : pages?.again ?? []
        let all = pictures(calls.filter { !twice.contains($0.id) }), path = all.last?.path
        if !here, glimpse { small(all) }
        if let given { GivenPage(page: given, asOf: pages?.asOf, chat: session.id, instead: all.isEmpty && glimpse ? small(pictures(calls)) : nil) }
        if let pages, let page = pages.offer, (pages.line || here) && given == nil {
            PageLine(page: page, here: $here) { page.open(picture: pages.ofPicture == nil ? nil : path) }
            if here {
                let ref = page.ref(), place = FilePlace(chat: session.id, item: calls.first?.id ?? "", file: ref.id)
                if page.file.isEmpty { WidgetInReply(ref: ref, place: place, pointer: false) }
                else { WebInReply(page: LivePages.shared.page(place, ref, ref.pageURL), width: width) }
            }
        }
    }
}

private extension RunPages {
    func pictures(_ calls: [TItem]) -> [(path: String, name: String)] {
        calls.flatMap { c in Attachments.paths(c).map { (path: $0, name: PageShots.picture(c).map { ($0 as NSString).lastPathComponent } ?? "Picture") } }
    }
    func small(_ all: [(path: String, name: String)]) -> ToolPicture? {
        all.last.map { ToolPicture(path: $0.path, of: all.count, name: $0.name, all: all, page: pages?.ofPicture, beside: pages?.ofPicture == nil ? pages?.offer : nil) }
    }
}

/// A page the agent has open, by its name: a click opens it beside the chat, to try while the agent goes on testing it.
struct PageLine: View {
    let page: SeenPage
    @Binding var here: Bool
    let open: () -> Void
    @State private var hovering = false
    @State private var over = false
    /// Its server had gone by the time of the click.
    @State private var gone = false

    var body: some View {
        if gone || here || page.there {
            HStack(spacing: 0) {
                Button { act(open) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "globe").font(.system(size: 11)).foregroundStyle(Theme.text3)
                        Text(gone ? page.name + " isn't running any more" : page.name).font(.system(size: 12.5)).foregroundStyle(over && !gone ? Theme.text1 : Theme.text2).lineLimit(1).truncationMode(.middle)
                    }
                    .padding(.horizontal, 7).frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(over && !gone ? Theme.hover : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(gone).onHover { over = $0 }
                .help("Try the page beside the chat: " + (page.file.isEmpty ? page.address : Paths.tilde(page.file)))
                .accessibilityLabel("Open the page " + page.name)
                if !gone {
                    WordButton(title: here ? "Fold" : "Here", help: here ? "Fold the page away" : "Try it here in the chat") { act { withAnimation(.snappy(duration: 0.18)) { here.toggle() } } }
                        .opacity(hovering || here || FileOnPage.allShown ? 1 : 0).allowsHitTesting(hovering || here || FileOnPage.allShown)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 5)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
        }
    }

    private func act(_ then: () -> Void) { if here || page.there { then() } else { gone = true } }
}
