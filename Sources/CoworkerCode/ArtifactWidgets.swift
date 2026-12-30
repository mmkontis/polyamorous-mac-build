import SwiftUI
import WebKit
import AVFoundation
import AppKit
import ImageIO
import CoreMedia

// Several files an agent made, shown as one native widget where its reply puts the tag
// (`<artifact kind="…" …/>`, parsed in Artifacts.swift; designs in docs/artifact-ideas/):
//   compare   two videos on one clock, a wipe slider or side by side, and a stats strip for each
//   carousel  one image at a time: arrows, arrow keys, swipe or click, thumbnails and a counter
//   screens   screenshots in drawn phone frames, iPhone or Android, light or dark
//   shorts    a row of 9:16 videos, each with its own play button
//   choose    two to six images with a Pick button each; a pick goes to the session as "I pick <file name>"
// Nothing here blocks the main thread: video facts load through AVFoundation's async loaders, and pictures are
// decoded off the main thread at the size they are drawn.

/// The widgets a tag's `kind` can ask for.
enum ArtifactWidgetKind: String, CaseIterable, Hashable {
    case compare, carousel, screens, shorts, choose, email, linear, deploy, desktop

    var symbol: String {
        switch self {
        case .compare: return "rectangle.split.2x1"
        case .carousel: return "photo.on.rectangle"
        case .screens: return "iphone"
        case .shorts: return "rectangle.portrait.on.rectangle.portrait"
        case .choose: return "hand.point.up.left"
        case .email: return "envelope"
        case .linear: return "checklist"
        case .deploy: return "arrow.up.circle"
        case .desktop: return "display"
        }
    }

    /// What the card's second line calls it.
    var noun: String {
        switch self {
        case .compare: return "Video compare"
        case .carousel: return "Carousel"
        case .screens: return "Phone screens"
        case .shorts: return "Shorts"
        case .choose: return "Choice"
        case .email: return "Email draft"
        case .linear: return "Linear issues"
        case .deploy: return "Deploys"
        case .desktop: return "Remote desktop"
        }
    }
}

extension ArtifactRef {
    /// Every file the card shows (one for a plain card).
    var urls: [URL] { widget == nil ? [url] : paths.map { URL(fileURLWithPath: $0) } }

    /// The card's title: the tag's, else one made from the files.
    var widgetTitle: String {
        if let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        let names = paths.map { URL(fileURLWithPath: $0).lastPathComponent }
        switch widget {
        case .compare?: return names.joined(separator: " and ")
        case .carousel?: return names.count == 1 ? names[0] : "\(names.count) images"
        case .screens?: return names.count == 1 ? "1 screen" : "\(names.count) screens"
        case .shorts?: return names.count == 1 ? "1 short" : "\(names.count) shorts"
        case .choose?: return question ?? "Pick one"
        case .linear?: return "\(issueIds.count) Linear issue\(issueIds.count == 1 ? "" : "s")"
        case .deploy?: return DeployRow.rows(self).first?.title ?? "Deploy"
        case .email?: return (options["subject"]?.trimmingCharacters(in: .whitespaces)).flatMap { $0.isEmpty ? nil : $0 } ?? "Email draft"
        case .desktop?: return isPage ? options["url"] ?? "Page" : "Remote desktop"
        case nil: return url.lastPathComponent
        }
    }

    /// The line under the title: the path for a file; the kind, how many files and their folder for a widget.
    var place: String {
        guard let widget else { return Paths.tilde(path) }
        if widget == .linear { return "Linear · " + issueIds.prefix(4).joined(separator: ", ") + (issueIds.count > 4 ? ", …" : "") }
        if widget == .deploy { return DeployRow.rows(self).map(\.line).joined(separator: "\n") }
        if widget == .desktop { return options["url"].flatMap { URL(string: $0)?.host } ?? "Remote desktop" }
        if widget == .email {
            let to = (options["to"] ?? "").trimmingCharacters(in: .whitespaces)
            return (options["status"].map { $0.capitalized + " · " } ?? "Draft · ") + (to.isEmpty ? "no recipient yet" : "to " + to)
        }
        let folders = Set(paths.map { ($0 as NSString).deletingLastPathComponent })
        let count = widget == .compare ? "2 videos" : (paths.count == 1 ? "1 file" : "\(paths.count) files")
        let base = widget.noun + " · " + count
        return folders.count == 1 ? base + " in " + Paths.tilde(folders.first!) : base
    }

    /// Screens: the frames to draw (iphone, android, or both in turn); anything else is iphone.
    var device: String {
        switch (options["device"] ?? "").trimmingCharacters(in: .whitespaces).lowercased() {
        case "android", "pixel", "galaxy": return "android"
        case "both", "all": return "both"
        default: return "iphone"
        }
    }

    /// Screens: the frame's color, dark unless the tag says light.
    var frameTheme: String { (options["theme"] ?? "").trimmingCharacters(in: .whitespaces).lowercased() == "light" ? "light" : "dark" }

    /// Choose: what the agent asks.
    /// Linear: the issues to show (THE-88|THE-89 or THE-88, THE-89).
    var issueIds: [String] {
        (options["issues"] ?? options["ids"] ?? "").split(whereSeparator: { $0 == "|" || $0 == "," || $0 == " " })
            .map { $0.trimmingCharacters(in: .whitespaces).uppercased() }.filter { $0.range(of: #"^[A-Z][A-Z0-9]*-\d+$"#, options: .regularExpression) != nil }
    }

    var question: String? {
        let q = (options["question"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return q.isEmpty ? nil : q
    }

    /// What the two sides of a comparison are called: Before on the left and After on the right, or the tag's two `titles`
    /// where it compares something else (a photo and a model). They were A and B, which said nothing of which is which.
    var sides: [String] {
        let given = (options["titles"] ?? options["captions"] ?? "").split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return given.count == 2 ? given : Self.beforeAfter
    }
    static let beforeAfter = ["Before", "After"]

    /// Compare: side by side instead of the wipe slider.
    var compareSide: Bool {
        ["side", "side-by-side", "sidebyside", "split"].contains((options["mode"] ?? "").trimmingCharacters(in: .whitespaces).lowercased())
    }
}

enum ArtifactWidgets {
    @MainActor static func showFull(_ ref: ArtifactRef) {
        PictureKeys.shows(ref)
        withAnimation(.snappy(duration: 0.2)) { AppModel.shared.fullArtifact = ref }
    }

    /// Out of the chat into the side panel, next to it: from a card or from its full page.
    /// "uika_front-30deg.png" → "uika front 30deg".
    nonisolated static func fileWords(_ path: String) -> String {
        let base = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return base.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
    }

    @MainActor static func showInPanel(_ ref: ArtifactRef) {
        let m = AppModel.shared
        m.dockArtifactOwner = owner(of: ref)?.id
        PictureKeys.shows(ref)
        withAnimation(.snappy(duration: 0.2)) {
            m.fullArtifact = nil
            m.dockArtifact = ref
            m.dockArtifactTurn += 1
            m.openDock(.artifact)
        }
    }

    @MainActor static func open(_ ref: ArtifactRef) {
        for u in ref.urls where FileManager.default.fileExists(atPath: u.path) { NSWorkspace.shared.open(u) }
    }

    /// The session whose reply holds this widget: the open one if it does, else a side chat of it, else the one it was
    /// put in the side panel from, else the one that changed last. A file no reply holds is the open session's
    /// (`fallback`).
    @MainActor static func owner(of ref: ArtifactRef, in chat: UUID? = nil, fallback: Bool = true) -> AgentSession? {
        let model = AppModel.shared
        // The place it was drawn at says which chat: the text can be in a fork too, and a floating one's rows may be let go of.
        if let chat { return model.sessions.session(chat) }
        var open: UUID?
        if case .session(let id)? = model.selection { open = id }
        if !ref.source.isEmpty {
            // A widget on screen is in a chat whose rows are in memory (the side panel's was, and may have been let go of
            // since); the others are not read for this.
            let holders = model.sessions.sessions.filter { s in
                s.rowsLoaded && s.items.contains { $0.kind == .assistant && $0.text.contains(ref.source) }
            }
            // Never the open chat for want of a better one: "Send the email now" went to whichever agent that was.
            return holders.first(where: { $0.id == open }) ?? holders.first(where: { $0.side && $0.parentId == open })
                ?? model.panelOwner(ref).flatMap { model.sessions.session($0) }
                ?? holders.max(by: { $0.updated < $1.updated })
        }
        return fallback ? model.sessions.session(open) : nil
    }

    /// Sends a message into the widget's session the way an answer's next-step buttons do (SuggestionList).
    @MainActor static func send(_ text: String, for ref: ArtifactRef, in chat: UUID? = nil) -> Bool {
        guard let s = owner(of: ref, in: chat) else { return false }
        let store = AppModel.shared.sessions
        Task { s.side ? await store.ask(s, text) : await store.send(s, text) }
        return true
    }

    /// The option a choose widget's session already picked ("I pick <file name>" after the reply), if any.
    @MainActor static func earlierPick(_ ref: ArtifactRef, in chat: UUID? = nil) -> String? {
        guard !ref.source.isEmpty, let s = owner(of: ref, in: chat, fallback: false),
              let at = s.items.lastIndex(where: { $0.kind == .assistant && $0.text.contains(ref.source) }) else { return nil }
        let names = ref.paths.map { URL(fileURLWithPath: $0).lastPathComponent }
        for it in s.items[(at + 1)...] where it.kind == .user && it.parent == nil {
            let t = it.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.hasPrefix("I pick "), let i = names.firstIndex(of: String(t.dropFirst(7))) { return ref.paths[i] }
        }
        return nil
    }

    /// Offline checks of the tag parsing for the self-test.
    static func selfChecks() -> [(String, Bool)] {
        func files(_ text: String) -> [ArtifactRef] {
            Artifacts.pieces(text).compactMap { if case .file(_, let r) = $0 { return r }; return nil }
        }
        func one(_ tag: String) -> ArtifactRef? { let f = files(tag); return f.count == 1 ? f[0] : nil }
        var out: [(String, Bool)] = []

        let cmp = one(#"<artifact kind="compare" a="/v/before.mp4" b="/v/after.mp4" title="Re-encode"/>"#)
        out.append(("compare reads a and b in order", cmp?.widget == .compare && cmp?.paths == ["/v/before.mp4", "/v/after.mp4"]
                    && cmp?.path == "/v/before.mp4" && cmp?.title == "Re-encode"))
        out.append(("compare opens as a wipe unless mode is side", cmp?.compareSide == false
                    && one(#"<artifact kind="compare" a="/a.mp4" b="/b.mp4" mode="side"/>"#)?.compareSide == true))
        out.append(("compare calls its sides Before and After, the first on the left", cmp?.sides == ["Before", "After"]
                    && one(#"<artifact kind="compare" a="/a.png" b="/b.png" titles="Only one"/>"#)?.sides == ["Before", "After"]))
        out.append(("compare takes two names of its own", one(#"<artifact kind="compare" a="/a.png" b="/b.png" titles="Photo | Model"/>"#)?.sides == ["Photo", "Model"]))
        out.append(("compare says in words which one is smaller", CompareStats.words(1000, 400) == "60% smaller than before"
                    && CompareStats.words(400, 1000) == "150% larger than before" && CompareStats.words(1000, 1001) == "Same size as before"
                    && CompareStats.words(1000, 400, ["Photo", "Model"]) == "Model is 60% smaller than Photo"))
        let car = one(#"<artifact kind="carousel" paths="/f/1.png,/f/2.png, /f/3.png"/>"#)
        out.append(("carousel paths split at commas", car?.widget == .carousel && car?.paths == ["/f/1.png", "/f/2.png", "/f/3.png"]))
        let bar = one("<artifact kind='Carousel' paths='/f/1.png|~/f/2.png|/f/1.png'/>")
        out.append(("kind ignores case; | splits, ~ expands, each file once",
                    bar?.widget == .carousel && bar?.paths == ["/f/1.png", Paths.home + "/f/2.png"]))
        out.append(("a comma inside a file name stays in it", Artifacts.fileList("/x/a, b.png,/x/c.png") == ["/x/a, b.png", "/x/c.png"]
                    && Artifacts.fileList("/x/a, b.png|/x/c.png") == ["/x/a, b.png", "/x/c.png"]))
        out.append(("relative paths in a list are dropped", Artifacts.fileList("rel.png|/abs.png") == ["/abs.png"]))
        let scr = one(#"<artifact kind="screens" paths="/s/1.png|/s/2.png"/>"#)
        out.append(("screens default to iPhone frames in dark", scr?.widget == .screens && scr?.device == "iphone" && scr?.frameTheme == "dark"))
        let scr2 = one(#"<artifact kind="screens" paths="/s/1.png" device="Android" theme="light"/>"#)
        out.append(("screens read device and theme", scr2?.device == "android" && scr2?.frameTheme == "light"
                    && one(#"<artifact kind="screens" paths="/s/1.png" device="both"/>"#)?.device == "both"))
        let odd = one(#"<artifact kind="screens" paths="/s/1.png" device="watch" theme="sepia"/>"#)
        out.append(("unknown device and theme fall back to the defaults", odd?.device == "iphone" && odd?.frameTheme == "dark"))
        let sh = one(#"<artifact kind="shorts" paths="/c/1.mp4|/c/2.mp4|/c/3.mp4"/>"#)
        out.append(("shorts keep every clip in order", sh?.widget == .shorts && sh?.paths == ["/c/1.mp4", "/c/2.mp4", "/c/3.mp4"]))
        let ch = one(#"<artifact kind="choose" paths="/p/a.png,/p/b.png,/p/c.png,/p/d.png,/p/e.png,/p/f.png,/p/g.png" question="Which cover?"/>"#)
        out.append(("choose reads the question, keeps at most six, and is titled by it",
                    ch?.widget == .choose && ch?.question == "Which cover?" && ch?.paths.count == 6 && ch?.name == "Which cover?"))
        out.append(("options keep the extra attributes, not the files",
                    ch?.options["question"] != nil && ch?.options["paths"] == nil && ch?.options["kind"] == nil))
        let plain = one(#"<artifact path="/tmp/a.png" title="A"/>"#)
        out.append(("a plain tag still has no kind", plain?.widget == nil && plain?.paths.isEmpty == true
                    && plain?.path == "/tmp/a.png" && plain?.title == "A" && plain?.id == "/tmp/a.png"))
        let unknown = files(#"<artifact kind="timeline" paths="/t/1.png|/t/2.png" title="T"/>"#)
        out.append(("an unknown kind shows each file as a card", unknown.map(\.path) == ["/t/1.png", "/t/2.png"]
                    && unknown.allSatisfy { $0.widget == nil }))
        let half = files(#"<artifact kind="compare" a="/v/only.mp4" title="Half"/>"#)
        out.append(("a compare with one file is a plain card", half.count == 1 && half.first?.widget == nil && half.first?.title == "Half"))
        let twice = files(#"<artifact kind="carousel" paths="/f/1.png|/f/2.png"/> <artifact kind="carousel" paths="/f/1.png|/f/2.png"/> <artifact path="/f/1.png"/>"#)
        out.append(("a widget named twice shows once; its files can still have cards",
                    twice.count == 2 && twice.first?.widget == .carousel && twice.last?.widget == nil))
        out.append(("a hyphenated attribute doesn't replace the title",
                    one(#"<artifact kind="carousel" paths="/f/1.png" title="T" video-title="V"/>"#)?.title == "T"))
        out.append(("every agent learns the five kinds", ArtifactWidgetKind.allCases.allSatisfy { AgentPrompts.artifacts.contains("kind=\"\($0.rawValue)\"") }
                    && AgentPrompts.artifacts.contains("<artifact path=")))
        out.append(("no long dashes in what agents are told", !AgentPrompts.artifacts.contains("\u{2014}") && !AgentPrompts.artifacts.contains("\u{2013}")))
        return out
    }
}

// MARK: - The card

/// A widget in the reply, in a card like ArtifactCard: its title, and Full page and Open on hover.
struct ArtifactWidgetCard: View {
    let ref: ArtifactRef
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The letter carries its own subject, and a carousel names each picture under it: no header for them.
            if ref.widget != .email && ref.widget != .carousel && ref.widget != .deploy { header }
            ArtifactWidgetBody(ref: ref)
        }
        .overlay(alignment: .topTrailing) {
            if ref.widget == .carousel { icons.padding(6).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous)).padding(8) }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .frame(maxWidth: 720, alignment: .leading)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        .contextMenu {
            if ref.widget != .email && ref.widget != .linear && ref.widget != .deploy { Button("Full Page") { ArtifactWidgets.showFull(ref.asShown()) } }
            if !ref.paths.isEmpty {
            Divider()
            Button(ref.paths.count == 1 ? "Open" : "Open All") { ArtifactWidgets.open(ref) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(ref.urls) }
            Button(ref.paths.count == 1 ? "Copy Path" : "Copy Paths") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(ref.paths.joined(separator: "\n"), forType: .string)
            }
            }
        }
    }

    /// Only the title (where the files are is in its tooltip): the icon and the "Carousel · 7 files in …" line said
    /// what the card already shows.
    var header: some View {
        HStack(spacing: 9) {
            Text(ref.name).font(.callout.weight(.medium)).lineLimit(1)
                .help(ref.place + "\n" + ref.paths.map { Paths.tilde($0) }.joined(separator: "\n"))
            Spacer(minLength: 8)
            icons
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    /// Side panel, full page and open: under the pointer only.
    var icons: some View {
            HStack(spacing: 2) {
                if ref.widget != .email && ref.widget != .linear {
                    WidgetIcon(symbol: "sidebar.right", help: "Show in the side panel, next to the chat") { ArtifactWidgets.showInPanel(ref.asShown()) }
                    WidgetIcon(symbol: "arrow.up.left.and.arrow.down.right", help: "Full page (Esc closes it)") { ArtifactWidgets.showFull(ref.asShown()) }
                }
                WidgetIcon(symbol: "arrow.up.right.square", help: ref.paths.count == 1 ? "Open in its app" : "Open the files in their apps") {
                    ArtifactWidgets.open(ref)
                }
            }
            .opacity(hovering ? 1 : 0)
            .allowsHitTesting(hovering)
    }
}

/// What a widget shows, in the card or full page.
struct ArtifactWidgetBody: View {
    let ref: ArtifactRef
    var full = false
    /// On the chat's page (WidgetsOnPage.swift): nothing behind it, its parts divided by hairlines.
    var quiet = false
    /// The pointer is over it: its controls show.
    var pointer = true

    var body: some View {
        if ref.widget == .email {
            EmailWidget(ref: ref, full: full, quiet: quiet).padding(quiet && full ? 20 : 0)
        } else if ref.widget == .linear {
            LinearWidget(ref: ref, full: full, quiet: quiet).padding(quiet && full ? 20 : 0)
        } else if ref.widget == .deploy {
            DeployWidget(ref: ref, quiet: quiet).padding(quiet && full ? 20 : 0)
        } else if quiet, !full, ref.widget != .desktop {
            QuietWidget(ref: ref, pointer: pointer)
        } else if ref.widget == .desktop {
            DesktopWidget(ref: ref, full: full)
        } else if !ref.paths.contains(where: { FileManager.default.fileExists(atPath: $0) }) {
            WidgetNote(text: KeptFiles.gone(ref.paths.first ?? "", many: ref.paths.count > 1))
        } else {
            switch ref.widget {
            case .compare?: if ref.pictures { PictureCompare(ref: ref) } else { CompareWidget(ref: ref, full: full) }
            case .carousel?: CarouselWidget(ref: ref, full: full)
            case .screens?: ScreensWidget(ref: ref, full: full)
            case .shorts?: ShortsWidget(ref: ref, full: full)
            case .choose?: ChooseWidget(ref: ref, full: full)
            case .email?: EmailWidget(ref: ref, full: full)
            case .linear?: LinearWidget(ref: ref, full: full)
            case .deploy?: DeployWidget(ref: ref)
            case .desktop?: DesktopWidget(ref: ref, full: full)
            case nil: EmptyView()
            }
        }
    }
}

struct WidgetNote: View {
    let text: String
    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
    }
}

struct WidgetIcon: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12)).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary).help(help).accessibilityLabel(help)
    }
}

// MARK: - 1. Compare

/// The time line both videos share; only the controls watch it, so the stage isn't redrawn as it moves.
@MainActor
final class CompareClock: ObservableObject {
    @Published var time: Double = 0
    @Published var duration: Double = 0
}

/// Two players on one clock: they start together with `setRate(_:time:atHostTime:)` at the same host time, and the
/// follower is kept on the lead's time by a slightly faster or slower rate. The longer video leads the clock.
@MainActor
final class CompareModel: ObservableObject {
    let paths: [String]
    let a: AVPlayer
    let b: AVPlayer
    let clock = CompareClock()
    @Published private(set) var playing = false
    @Published private(set) var facts: [MediaFacts?] = [nil, nil]
    /// Whose sound plays: 0 A, 1 B, 2 none.
    @Published private(set) var sound = 0
    private var lead: AVPlayer
    private let watch = WidgetObservers()
    private var started = false
    private var scrubbing = false
    private var lastFix = Date.distantPast

    init(paths: [String]) {
        self.paths = paths
        a = AVPlayer(url: URL(fileURLWithPath: paths[0]))
        b = AVPlayer(url: URL(fileURLWithPath: paths[min(1, paths.count - 1)]))
        lead = a
        for p in [a, b] {
            p.actionAtItemEnd = .pause
            // setRate(_:time:atHostTime:) needs this off; the files are local, so nothing stalls.
            p.automaticallyWaitsToMinimizeStalling = false
        }
        b.isMuted = true
    }

    /// Reads both files' facts (off the main thread) and starts following the clock.
    func load() async {
        guard !started else { return }
        started = true
        async let x = MediaFacts.read(paths[0])
        async let y = MediaFacts.read(paths[min(1, paths.count - 1)])
        let fa = await x, fb = await y
        facts = [fa, fb]
        clock.duration = max(fa.duration, fb.duration)
        lead = fb.duration > fa.duration ? b : a
        watch.every(0.15, on: lead) { [weak self] t in self?.tick(t) }
        for p in [a, b] {
            guard let item = p.currentItem else { continue }
            let isLead = p === lead
            watch.onEnd(item) { [weak self] in if isLead { self?.ended() } }
        }
    }

    func toggle() { playing ? pause() : play() }

    func play() {
        var t = lead.currentTime()
        if clock.duration > 0, t.seconds >= clock.duration - 0.05 { t = .zero }
        start(at: t)
        playing = true
    }

    func pause() {
        a.pause(); b.pause()
        guard playing else { return }
        playing = false
        // Both on the same frame while paused.
        (lead === a ? b : a).seek(to: lead.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func seek(_ s: Double) {
        clock.time = s
        let t = CMTime(seconds: s, preferredTimescale: 600)
        let tol = scrubbing ? CMTime(seconds: 0.03, preferredTimescale: 600) : .zero
        for p in [a, b] { p.seek(to: t, toleranceBefore: tol, toleranceAfter: tol) }
    }

    /// The scrubber is held (true) or let go (false): playback holds while it moves, and goes on from where it stops.
    func scrub(_ on: Bool) {
        scrubbing = on
        if on {
            if playing { a.pause(); b.pause() }
        } else {
            seek(clock.time)
            if playing { start(at: CMTime(seconds: clock.time, preferredTimescale: 600)) }
        }
    }

    func cycleSound() {
        sound = (sound + 1) % 3
        a.isMuted = sound != 0
        b.isMuted = sound != 1
    }

    /// Starts both at `t` on the same host time. A seek blanks a player's picture until the new frame is decoded (the
    /// left video flashed black on every play and resync), so when both already stand at `t` they start from where
    /// they are (time .invalid) with no seek, and otherwise both seek first and start together once there.
    private func start(at t: CMTime) {
        let ready = a.currentItem?.status == .readyToPlay && b.currentItem?.status == .readyToPlay
        guard ready else {
            for p in [a, b] { p.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero) }
            a.play(); b.play()
            return
        }
        let near = abs(a.currentTime().seconds - t.seconds) < 0.03 && abs(b.currentTime().seconds - t.seconds) < 0.03
        if near { startTogether(); return }
        seekGen &+= 1
        let gen = seekGen
        var left = 2
        for p in [a, b] {
            p.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self, gen == self.seekGen else { return }
                    left -= 1
                    if left == 0, self.playing, !self.scrubbing { self.startTogether() }
                }
            }
        }
    }

    private var seekGen = 0

    private func startTogether() {
        let host = CMTimeAdd(CMClockGetTime(CMClockGetHostTimeClock()), CMTime(seconds: 0.06, preferredTimescale: 600))
        a.setRate(1, time: .invalid, atHostTime: host)
        b.setRate(1, time: .invalid, atHostTime: host)
    }

    /// Keeps the follower on the lead's time by running it a little faster or slower (no seek, so no black frame);
    /// only a big jump (over half a second) is fixed with a seek of the follower alone.
    private func tick(_ t: Double) {
        guard t.isFinite else { return }
        if !scrubbing, abs(clock.time - t) > 0.001 { clock.time = min(t, clock.duration) }
        guard playing, !scrubbing else { return }
        let follower = lead === a ? b : a
        let tl = lead.currentTime().seconds, tf = follower.currentTime().seconds
        let dl = facts[lead === a ? 0 : 1]?.duration ?? 0, df = facts[lead === a ? 1 : 0]?.duration ?? 0
        guard tl < dl - 0.2, tf < df - 0.2 else { if follower.rate != 1, follower.rate != 0 { follower.rate = 1 }; return }
        let drift = tf - tl
        if abs(drift) > 0.5 {
            guard Date().timeIntervalSince(lastFix) > 2 else { return }
            lastFix = Date()
            follower.seek(to: lead.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero) { [weak follower] _ in
                DispatchQueue.main.async { follower?.rate = 1 }
            }
            return
        }
        let want: Float = abs(drift) < 0.02 ? 1 : (drift > 0 ? 0.94 : 1.06)
        if abs(follower.rate - want) > 0.001 { follower.rate = want }
    }

    private func ended() {
        a.pause(); b.pause()
        playing = false
    }
}

struct CompareWidget: View {
    let ref: ArtifactRef
    var full: Bool
    @StateObject private var model: CompareModel
    @State private var side: Bool
    @State private var split: CGFloat = 0.5

    init(ref: ArtifactRef, full: Bool) {
        self.ref = ref
        self.full = full
        _model = StateObject(wrappedValue: CompareModel(paths: ref.paths))
        _side = State(initialValue: ref.compareSide)
    }

    var body: some View {
        let names = ref.paths.map { p in
            URL(fileURLWithPath: p).lastPathComponent + (FileManager.default.fileExists(atPath: p) ? "" : " (not on this Mac)")
        }
        VStack(spacing: 0) {
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    CompareStage(a: model.a, b: model.b, side: side, split: split)
                    if !side {
                        WipeHandle().position(x: geo.size.width * split, y: geo.size.height / 2)
                    }
                    Color.white.opacity(0.001)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { v in
                                guard !side else { return }
                                split = min(1, max(0, v.location.x / max(1, geo.size.width)))
                            }
                            .onEnded { v in
                                // Side by side, a click plays or pauses.
                                if side, abs(v.translation.width) < 4, abs(v.translation.height) < 4 { model.toggle() }
                            })
                    // The file names are in the card's title tooltip and the details.
                    SideLabels(sides: ref.sides, width: geo.size.width, split: side ? nil : split)
                }
            }
            .frame(height: full ? nil : 214)
            .frame(maxHeight: full ? .infinity : nil)
            .background(Color.black)
            CompareControls(model: model, clock: model.clock, sides: ref.sides, side: $side)
            CompareStats(facts: model.facts, sides: ref.sides, names: names)
        }
        .task { await model.load() }
        .onDisappear { model.pause() }
    }
}

/// Both videos in one view: A below, B on top and masked to the right of the handle (wipe), or each in its half.
struct CompareStage: NSViewRepresentable {
    let a: AVPlayer
    let b: AVPlayer
    var side: Bool
    var split: CGFloat
    /// On the chat's page nothing is behind the videos: the stage has their shape.
    var clear = false

    func makeNSView(context: Context) -> CompareStageView {
        let v = CompareStageView()
        v.under.player = a
        v.over.player = b
        v.side = side
        v.split = split
        if clear { v.layer?.backgroundColor = NSColor.clear.cgColor }
        return v
    }

    func updateNSView(_ v: CompareStageView, context: Context) {
        v.side = side
        v.split = split
    }
}

final class CompareStageView: NSView {
    let under = AVPlayerLayer()
    let over = AVPlayerLayer()
    private let cut = CALayer()
    var side = false { didSet { if side != oldValue { place() } } }
    var split: CGFloat = 0.5 { didSet { if split != oldValue { place() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let root = CALayer()
        root.backgroundColor = NSColor.black.cgColor
        layer = root
        wantsLayer = true
        for l in [under, over] {
            l.videoGravity = .resizeAspect
            root.addSublayer(l)
        }
        cut.backgroundColor = NSColor.black.cgColor
    }

    required init?(coder: NSCoder) { return nil }

    /// Clicks and drags belong to the SwiftUI layer above.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        place()
    }

    override func layout() {
        super.layout()
        place()
    }

    private func place() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let r = bounds
        if side {
            let w = max(0, (r.width - 2) / 2)
            under.frame = CGRect(x: 0, y: 0, width: w, height: r.height)
            over.frame = CGRect(x: w + 2, y: 0, width: w, height: r.height)
            over.mask = nil
        } else {
            under.frame = r
            over.frame = r
            cut.frame = CGRect(x: r.width * split, y: 0, width: r.width * (1 - split), height: r.height)
            over.mask = cut
        }
        CATransaction.commit()
    }
}

struct WipeHandle: View {
    var body: some View {
        Rectangle().fill(Color.white).frame(width: 2).frame(maxHeight: .infinity)
            .overlay {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                    Image(systemName: "chevron.right")
                }
                .font(.system(size: 7, weight: .heavy)).foregroundStyle(Color.black.opacity(0.85))
                .padding(.horizontal, 7).padding(.vertical, 5)
                .background(Capsule().fill(Color.white))
                .fixedSize()
            }
            .shadow(color: .black.opacity(0.3), radius: 2)
            .allowsHitTesting(false)
    }
}

struct StageLabel: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.white).lineLimit(1).truncationMode(.middle)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.black.opacity(0.55)))
    }
}

/// The names of the two sides, in the upper corners. Under the slider each belongs to its picture and goes with it: "Before"
/// never stands on the picture of after.
struct SideLabels: View {
    let sides: [String]
    let width: CGFloat
    /// Where the slider stands, 0 to 1; nil side by side.
    var split: CGFloat?

    var body: some View {
        let line = width * (split ?? 0.5)
        ZStack(alignment: .top) {
            label(0, .leading, line)
            label(1, .trailing, width - line)
        }
        .frame(width: width)
        .allowsHitTesting(false)
    }

    private func label(_ i: Int, _ edge: Alignment, _ room: CGFloat) -> some View {
        StageLabel(text: sides[i]).frame(maxWidth: max(0, width / 2 - 16), alignment: edge).padding(8)
            .frame(width: width, alignment: edge)
            .mask(alignment: edge) { Rectangle().frame(width: max(0, room)) }
    }
}

/// Whose sound plays. As wide as the longer name, so the bar stays still when it changes.
struct SoundSide: View {
    let sides: [String]
    let sound: Int

    var body: some View {
        ZStack(alignment: .leading) { ForEach(0..<2, id: \.self) { i in Text(short(sides[i])).opacity(sound == i ? 1 : 0).accessibilityHidden(sound != i) } }
            .lineLimit(1).fixedSize()
    }

    private func short(_ s: String) -> String { s.count > 14 ? String(s.prefix(13)) + "…" : s }

    static func help(_ sides: [String]) -> String {
        sides == ArtifactRef.beforeAfter ? "Sound from before, from after, or off" : "Sound from \(sides[0]), from \(sides[1]), or off"
    }
}

struct CompareControls: View {
    @ObservedObject var model: CompareModel
    @ObservedObject var clock: CompareClock
    let sides: [String]
    @Binding var side: Bool

    var body: some View {
        HStack(spacing: 10) {
            Button { model.toggle() } label: {
                Image(systemName: model.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.accentColor))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(model.playing ? "Pause both" : "Play both")
            Slider(value: Binding(get: { min(clock.time, max(clock.duration, 0.01)) }, set: { model.seek($0) }),
                   in: 0...max(clock.duration, 0.01), onEditingChanged: { model.scrub($0) })
                .controlSize(.mini)
            Text(WidgetFormat.clock(clock.time) + " / " + WidgetFormat.clock(clock.duration))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
            Button { model.cycleSound() } label: {
                HStack(spacing: 3) {
                    Image(systemName: model.sound == 2 ? "speaker.slash" : "speaker.wave.2").font(.system(size: 11))
                    SoundSide(sides: sides, sound: model.sound).font(.caption.weight(.semibold))
                }
                .foregroundStyle(.secondary).frame(minWidth: 30, minHeight: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(SoundSide.help(sides))
            Picker("Layout", selection: $side) {
                Text("Slider").tag(false)
                Text("Side by side").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
    }
}

/// Codec, resolution, frame rate, duration, file size and bitrate (file size over duration) of each side.
struct CompareStats: View {
    let facts: [MediaFacts?]
    var sides = ArtifactRef.beforeAfter
    var names: [String] = []
    var quiet = false
    @State private var open = false

    /// One quiet line (the size difference); the table of codecs, sizes and rates opens on a click.
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button { withAnimation(.snappy(duration: 0.2)) { open.toggle() } } label: {
                HStack(spacing: 5) {
                    Text(summary ?? "Details")
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).rotationEffect(.degrees(open ? 180 : 0))
                }
                .foregroundStyle(.secondary).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(open ? "Hide the details" : "Codec, resolution, frame rate, duration, size and bitrate of each")
            if open { table }
        }
        .font((quiet ? Font.system(size: 12) : .caption).monospacedDigit())
        .padding(.horizontal, quiet ? 0 : 12).padding(.top, 1).padding(.bottom, quiet ? 0 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var table: some View {
        VStack(alignment: .leading, spacing: 5) {
            if names.count == 2 {
                Text("\(sides[0])  \(names[0])\n\(sides[1])  \(names[1])").foregroundStyle(Theme.text3).lineLimit(2)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 3) {
                    GridRow {
                        Text("")
                        ForEach(["Codec", "Resolution", "Frame rate", "Duration", "File size", "Bitrate"], id: \.self) { Text($0) }
                    }
                    .foregroundStyle(Theme.text3)
                    ForEach(0..<2, id: \.self) { i in row(i) }
                }
            }
        }
    }

    @ViewBuilder func row(_ i: Int) -> some View {
        GridRow {
            Text(sides[i]).fontWeight(.semibold)
            if let f = facts[i] {
                if f.exists {
                    Text(f.codec.isEmpty ? "unknown" : f.codec)
                    Text(f.width > 0 ? "\(f.width)×\(f.height)" : "no video")
                    Text(f.fps > 0 ? WidgetFormat.fps(f.fps) + " fps" : "")
                    Text(WidgetFormat.seconds(f.duration))
                    Text(WidgetFormat.bytes(f.bytes))
                    Text(f.bitrate > 0 ? WidgetFormat.bitrate(f.bitrate) : "").help("Estimated: file size over duration")
                } else {
                    Text("Not on this Mac (yet)").foregroundStyle(.secondary).gridCellColumns(6)
                }
            } else {
                Text("Reading…").foregroundStyle(Theme.text3).gridCellColumns(6)
            }
        }
    }

    var summary: String? {
        guard let x = facts[0], let y = facts[1], x.exists, y.exists, x.bytes > 0 else { return nil }
        return Self.words(x.bytes, y.bytes, sides)
    }

    /// "60% smaller than before", or with the names the two have.
    nonisolated static func words(_ a: Int64, _ b: Int64, _ sides: [String] = ArtifactRef.beforeAfter) -> String {
        let change = (Double(b) - Double(a)) / Double(a) * 100, plain = sides == ArtifactRef.beforeAfter
        if abs(change) < 0.5 { return plain ? "Same size as before" : "\(sides[1]) is the same size as \(sides[0])" }
        let much = "\(Int(abs(change).rounded()))% \(change < 0 ? "smaller" : "larger") than "
        return plain ? much + "before" : "\(sides[1]) is " + much + sides[0]
    }
}

/// What AVFoundation says about a video (or audio) file. Read off the main thread.
struct MediaFacts: Sendable, Equatable {
    var exists = true
    var codec = ""
    var width = 0
    var height = 0
    var fps = 0.0
    var duration = 0.0
    var bytes: Int64 = 0
    var bitrate: Double { duration > 0 ? Double(bytes) * 8 / duration : 0 }

    static func read(_ path: String) async -> MediaFacts {
        await Task.detached(priority: .utility) { await load(path) }.value
    }

    private static func load(_ path: String) async -> MediaFacts {
        var f = MediaFacts()
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { f.exists = false; return f }
        f.bytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        if let d = try? await asset.load(.duration), d.seconds.isFinite { f.duration = d.seconds }
        if let track = (try? await asset.loadTracks(withMediaType: .video))?.first,
           let v = try? await track.load(.naturalSize, .preferredTransform, .nominalFrameRate, .formatDescriptions) {
            let r = CGRect(origin: .zero, size: v.0).applying(v.1)
            f.width = Int(abs(r.width).rounded())
            f.height = Int(abs(r.height).rounded())
            f.fps = Double(v.2)
            if let fd = v.3.first { f.codec = codecName(CMFormatDescriptionGetMediaSubType(fd)) }
        } else if let track = (try? await asset.loadTracks(withMediaType: .audio))?.first,
                  let fd = (try? await track.load(.formatDescriptions))?.first {
            f.codec = codecName(CMFormatDescriptionGetMediaSubType(fd))
        }
        return f
    }

    static func codecName(_ code: FourCharCode) -> String {
        let s = String(bytes: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xff) }, encoding: .macOSRoman) ?? ""
        switch s {
        case "avc1", "avc3": return "H.264"
        case "hvc1", "hev1": return "HEVC"
        case "av01": return "AV1"
        case "vp09": return "VP9"
        case "apch": return "ProRes 422 HQ"
        case "apcn": return "ProRes 422"
        case "apcs": return "ProRes 422 LT"
        case "apco": return "ProRes Proxy"
        case "ap4h": return "ProRes 4444"
        case "ap4x": return "ProRes 4444 XQ"
        case "mp4v": return "MPEG-4"
        case "jpeg": return "Motion JPEG"
        case "aac ": return "AAC"
        case ".mp3": return "MP3"
        case "lpcm": return "PCM"
        case "alac": return "ALAC"
        default: return s.trimmingCharacters(in: .whitespaces)
        }
    }
}

enum WidgetFormat {
    /// 0:06.00
    static func clock(_ s: Double) -> String {
        let s = s.isFinite ? max(0, s) : 0
        let m = Int(s) / 60
        return String(format: "%d:%05.2f", m, s - Double(m * 60))
    }

    /// 0:04
    static func length(_ s: Double) -> String {
        guard s.isFinite, s > 0 else { return "" }
        let t = Int(s.rounded())
        return String(format: "%d:%02d", t / 60, t % 60)
    }

    static func seconds(_ s: Double) -> String { s < 60 ? String(format: "%.2f s", s) : length(s) }
    static func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

    static func bitrate(_ bps: Double) -> String {
        bps >= 1_000_000 ? String(format: "%.1f Mb/s", bps / 1_000_000) : String(format: "%.0f kb/s", bps / 1000)
    }

    static func fps(_ f: Double) -> String { abs(f - f.rounded()) < 0.02 ? String(Int(f.rounded())) : String(format: "%.2f", f) }
}

// MARK: - 2. Carousel

/// Which picture of several shows, by where the carousel stands: a reply's by its place, the panel's and the page's by the set
/// alone. Opened somewhere else, it goes on at that one.
@MainActor
enum CarouselSpots {
    static var shown: [FilePlace: Int] = [:]
}

extension ArtifactRef {
    /// Beginning at the picture that shows at `place`; in the side panel and over the page there is no place.
    @MainActor func asShown(_ place: FilePlace? = nil) -> ArtifactRef {
        guard widget == .carousel, let i = CarouselSpots.shown[place ?? FilePlace(file: id)], paths.indices.contains(i) else { return self }
        var r = self
        r.options["at"] = String(i)
        return r
    }
}

/// Holds a row of pictures at the one that shows. When its width changed (the panel pulled wider, the chat narrower beside a panel
/// that opens) the scroll view kept its place in points, which is another picture's by then, and said that one was swiped to
/// (27 Dec 2026). While the Mac is busy it can say so without any change of width: only a row being swiped is believed.
struct CarouselHold: ViewModifier {
    let width: CGFloat
    @Binding var shown: Int?
    /// The width the row stands still at: what it says at another one is no swipe.
    final class Still { var width: CGFloat = -1; var turn = 0 }
    @State private var still = Still()

    func body(content: Content) -> some View {
        ScrollViewReader { row in
            content
                .scrollPosition(id: Binding(get: { shown }, set: { n in
                    if let n, still.width == width, ProcessInfo.processInfo.systemUptime - DockSwipe.shared.lastAcross < 2 { shown = n }
                }))
                .onAppear { still.width = width }
                .onChange(of: width) { _, now in
                    let i = shown ?? 0
                    still.width = -1
                    still.turn += 1
                    let turn = still.turn
                    row.scrollTo(i, anchor: .leading)
                    // Once more when the row is laid out at that width.
                    DispatchQueue.main.async {
                        guard turn == still.turn else { return }
                        row.scrollTo(i, anchor: .leading)
                        DispatchQueue.main.async { if turn == still.turn { still.width = now } }
                    }
                }
        }
    }
}

struct CarouselWidget: View {
    let ref: ArtifactRef
    var full: Bool
    @State private var shown: Int?
    /// Which way the last turn went, and the view of the picture that shows (`one`).
    @State private var way = 0
    @State private var now = Now()
    private final class Now { weak var view: NSScrollView? }
    @FocusState private var focused: Bool

    init(ref: ArtifactRef, full: Bool) {
        (self.ref, self.full) = (ref, full)
        // Opened from one of them (ToolPicture): it begins there.
        _shown = State(initialValue: ref.options["at"].flatMap(Int.init) ?? 0)
    }

    private var index: Int { min(max(shown ?? 0, 0), max(0, ref.paths.count - 1)) }

    var body: some View {
        let paths = ref.paths
        VStack(spacing: 0) {
            GeometryReader { geo in
                ZStack {
                    Color(white: 0.06)
                    if full { one(geo.size) } else { row(geo.size) }
                    if paths.count > 1 {
                        HStack {
                            arrow("chevron.left", "Previous (←)") { go(-1) }
                            Spacer()
                            arrow("chevron.right", "Next (→)") { go(1) }
                        }
                        .padding(.horizontal, 10)
                    }
                }
            }
            .frame(height: full ? nil : 232)
            .frame(maxHeight: full ? .infinity : nil)
            strip
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { go(-1); return .handled }
        .onKeyPress(.rightArrow) { go(1); return .handled }
        .pictureKeys(viewer: full, several: paths.count > 1) { go($0) }
        .onChange(of: index, initial: true) { _, i in CarouselSpots.shown[FilePlace(file: ref.id)] = i }
    }

    private func name(_ i: Int) -> some View {
        Text(caption(i)).font(.caption.weight(.semibold)).foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(Color.black.opacity(0.55)))
            .padding(10)
            .allowsHitTesting(false)
    }

    /// In a card: side by side, in a row that scrolls.
    private func row(_ room: CGSize) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 0) {
                ForEach(ref.paths.indices, id: \.self) { i in
                    WidgetImage(path: ref.paths[i], maxPixel: 1440).padding(6)
                    .frame(width: room.width, height: room.height)
                    .overlay(alignment: .topLeading) { name(i) }
                    .id(i)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .modifier(CarouselHold(width: room.width, shown: $shown))
        .simultaneousGesture(DragGesture(minimumDistance: 0).onEnded { v in
            focused = true
            guard ref.paths.count > 1 else { return }
            let dx = v.translation.width
            if abs(dx) > 40 { go(dx < 0 ? 1 : -1) }
            else if abs(dx) < 4, abs(v.translation.height) < 4 { go(v.location.x > room.width / 2 ? 1 : -1) }
        })
    }

    /// In the side panel and over the page only the picture that shows is there, by its number alone. They stood side by side in a row
    /// that scrolls, and which one you saw was for the row to say: another than the one clicked when the Mac was busy as the panel
    /// opened. A click or a pull on the picture, meant to look closer, went on to the next one too: the arrows, the keys, the small
    /// pictures and a swipe do that.
    private func one(_ room: CGSize) -> some View {
        ZoomableImage(path: ref.paths[index], swiped: { go($0) }, from: CGFloat(way) * room.width, made: { now.view = $0 })
            .id(index)
            .transition(.identity)
            .frame(width: room.width, height: room.height)
            .clipped()
            .overlay(alignment: .topLeading) { name(index) }
            .simultaneousGesture(DragGesture(minimumDistance: 0).onEnded { v in
                focused = true
                let dx = v.translation.width
                // Zoomed in, a pull moves around in the picture.
                guard abs(dx) > 40, abs(dx) > abs(v.translation.height), (now.view?.magnification ?? 1) <= 1.01 else { return }
                go(dx < 0 ? 1 : -1)
            })
    }

    var strip: some View {
        HStack(spacing: 10) {
            if ref.paths.count > 1 {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(ref.paths.indices, id: \.self) { i in
                                WidgetImage(path: ref.paths[i], maxPixel: 160, fill: true)
                                    .frame(width: 58, height: 38)
                                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .strokeBorder(i == index ? Color.accentColor : Theme.stroke, lineWidth: i == index ? 2 : 1))
                                    .opacity(i == index ? 1 : 0.65)
                                    .contentShape(Rectangle())
                                    .onTapGesture { focused = true; go(to: i) }
                                    .help(caption(i))
                                    .id(i)
                            }
                        }
                        .padding(.vertical, 2).padding(.horizontal, 1)
                    }
                    // Opened at a later one, that one is in sight here too.
                    .onAppear { proxy.scrollTo(index, anchor: .center) }
                    .onChange(of: index) { _, i in withAnimation(.snappy) { proxy.scrollTo(i, anchor: .center) } }
                }
            } else {
                Spacer(minLength: 0)
            }
            Text("\(index + 1) / \(ref.paths.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
            Text(caption(index))
                .font(.caption).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.middle).frame(maxWidth: 170, alignment: .leading)
                .help(URL(fileURLWithPath: ref.paths[index]).lastPathComponent)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    /// Each picture's name: from titles="Photo|LAM front|…" in the tag, else its file name in words.
    func caption(_ i: Int) -> String {
        let given = (ref.options["titles"] ?? ref.options["captions"] ?? "").split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        if i < given.count, !given[i].isEmpty { return given[i] }
        return ArtifactWidgets.fileWords(ref.paths[i])
    }

    func go(_ step: Int) {
        guard ref.paths.count > 1 else { return }
        go(to: (index + step + ref.paths.count) % ref.paths.count, by: step)
    }

    func go(to i: Int, by step: Int? = nil) {
        guard i != index else { return }
        way = step ?? (i > index ? 1 : -1)
        withAnimation(.snappy(duration: 0.25)) { shown = i }
    }

    func arrow(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .bold)).foregroundStyle(Color.black.opacity(0.8))
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.white.opacity(0.85)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain).help(help)
    }
}

// MARK: - 3. Screens

struct ScreensWidget: View {
    let ref: ArtifactRef
    var full: Bool
    @State private var device: String
    @State private var theme: String

    init(ref: ArtifactRef, full: Bool) {
        self.ref = ref
        self.full = full
        _device = State(initialValue: ref.device)
        _theme = State(initialValue: ref.frameTheme)
    }

    var body: some View {
        let h: CGFloat = full ? 600 : 236
        VStack(spacing: 0) {
            if full { Spacer(minLength: 0) }
            GeometryReader { geo in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 18) {
                        ForEach(ref.paths.indices, id: \.self) { i in
                            let android = device == "android" || (device == "both" && i % 2 == 1)
                            VStack(spacing: 6) {
                                PhoneFrame(path: ref.paths[i], android: android, light: theme == "light", height: h)
                                Text(URL(fileURLWithPath: ref.paths[i]).lastPathComponent)
                                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    .frame(maxWidth: h * 0.5)
                            }
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .frame(minWidth: geo.size.width)
                }
            }
            .frame(height: h + 48)
            if full { Spacer(minLength: 0) }
            HStack(spacing: 10) {
                Picker("Device", selection: $device) {
                    Text("iPhone").tag("iphone")
                    Text("Android").tag("android")
                    Text("Both").tag("both")
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                .help("Phone frames; Both puts them in turn, in the order given")
                Picker("Frame", selection: $theme) {
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                .help("Frame color")
                Spacer()
                Text(ref.paths.count == 1 ? "1 screen" : "\(ref.paths.count) screens").font(.caption).foregroundStyle(Theme.text3)
            }
            .padding(.horizontal, 12).padding(.bottom, 9)
        }
    }
}

/// A screenshot in a drawn phone: a rounded body, the screen at the picture's own shape, and a Dynamic Island
/// (iPhone) or a punch-hole camera (Android). No image assets.
struct PhoneFrame: View {
    let path: String
    let android: Bool
    let light: Bool
    let height: CGFloat
    /// On the chat's page: no shadow under it.
    var flat = false
    @State private var image: CGImage?
    @State private var failed = false

    /// A screen's width by its height: the picture's own within reason, a phone's until it is known.
    static func aspect(_ s: CGSize) -> CGFloat { s.width > 0 && s.height > 0 ? min(0.8, max(0.4, s.width / s.height)) : 9 / 19.5 }
    /// The whole frame's width by its height, at most.
    static func share(_ s: CGSize) -> CGFloat { aspect(s) * 0.94 + 0.06 }

    var body: some View {
        let bezel = (height * (android ? 0.024 : 0.03)).rounded()
        let radius = height * (android ? 0.085 : 0.13)
        let screenH = height - bezel * 2
        let aspect = Self.aspect(image.map { CGSize(width: $0.width, height: $0.height) } ?? .zero)
        let screenW = (screenH * aspect).rounded()
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(light ? Color(white: 0.9) : Color(white: 0.06))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(light ? Color.black.opacity(0.14) : Color.white.opacity(0.12), lineWidth: 1))
                .shadow(color: .black.opacity(flat ? 0 : light ? 0.12 : 0.25), radius: 8, y: 4)
            screen
                .frame(width: screenW, height: screenH)
                .clipShape(RoundedRectangle(cornerRadius: max(2, radius - bezel), style: .continuous))
                .padding(.top, bezel)
            Group {
                if android {
                    Circle().fill(Color.black).frame(width: height * 0.032, height: height * 0.032)
                } else {
                    Capsule().fill(Color.black).frame(width: screenW * 0.3, height: height * 0.036)
                }
            }
            .padding(.top, bezel + height * 0.018)
        }
        .frame(width: screenW + bezel * 2, height: height)
        .task(id: "\(Int(screenH))|\(path)") {
            let img = await WidgetImages.load(path, maxPixel: Int(screenH * 2.2))
            image = img
            failed = img == nil
        }
    }

    @ViewBuilder var screen: some View {
        if let image {
            Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                Color(white: light ? 0.96 : 0.12)
                if failed {
                    Text(FileManager.default.fileExists(atPath: path) ? "Can't show this file" : "Not on this Mac (yet)")
                        .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(6)
                }
            }
        }
    }
}

// MARK: - 4. Shorts

/// One player per clip, made when its tile first shows. Starting one pauses the one playing.
@MainActor
final class ShortsModel: ObservableObject {
    let paths: [String]
    @Published private(set) var playing: Int?
    private var players: [Int: AVPlayer] = [:]
    private let watch = WidgetObservers()

    init(paths: [String]) { self.paths = paths }

    func player(_ i: Int) -> AVPlayer {
        if let p = players[i] { return p }
        let p = AVPlayer(url: URL(fileURLWithPath: paths[i]))
        p.actionAtItemEnd = .pause
        players[i] = p
        if let item = p.currentItem { watch.onEnd(item) { [weak self] in self?.ended(i) } }
        return p
    }

    func toggle(_ i: Int) {
        if playing == i { players[i]?.pause(); playing = nil; return }
        if let j = playing { players[j]?.pause() }
        player(i).play()
        playing = i
    }

    func stop() {
        if let j = playing { players[j]?.pause() }
        playing = nil
    }

    /// At the end: back to the first frame, ready to play again.
    private func ended(_ i: Int) {
        players[i]?.seek(to: .zero)
        if playing == i { playing = nil }
    }
}

struct ShortsWidget: View {
    let ref: ArtifactRef
    var full: Bool
    @StateObject private var model: ShortsModel

    init(ref: ArtifactRef, full: Bool) {
        self.ref = ref
        self.full = full
        _model = StateObject(wrappedValue: ShortsModel(paths: ref.paths))
    }

    var body: some View {
        let h: CGFloat = full ? 540 : 236
        VStack(spacing: 0) {
            if full { Spacer(minLength: 0) }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(ref.paths.indices, id: \.self) { i in ShortTile(model: model, index: i, height: h) }
                }
                .padding(.horizontal, 12).padding(.top, 2).padding(.bottom, 12)
            }
            .frame(height: h + 38)
            if full { Spacer(minLength: 0) }
        }
        .onDisappear { model.stop() }
    }
}

struct ShortTile: View {
    @ObservedObject var model: ShortsModel
    let index: Int
    let height: CGFloat
    @State private var length = ""

    var body: some View {
        let path = model.paths[index]
        let here = FileManager.default.fileExists(atPath: path)
        let width = (height * 9 / 16).rounded()
        let on = model.playing == index
        VStack(alignment: .leading, spacing: 5) {
            ZStack {
                Color.black
                if here {
                    PlayerLayerView(player: model.player(index), gravity: .resizeAspectFill)
                    if !on {
                        Image(systemName: "play.fill").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(Color.black.opacity(0.5)))
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.35)))
                    }
                } else {
                    Text("Not on this Mac (yet)").font(.caption2).foregroundStyle(.white.opacity(0.6))
                        .multilineTextAlignment(.center).padding(8)
                }
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(on ? Color.accentColor : Theme.stroke, lineWidth: on ? 2 : 1))
            .contentShape(Rectangle())
            .onTapGesture { if here { model.toggle(index) } }
            .help(on ? "Pause" : "Play")
            HStack(spacing: 4) {
                Text(URL(fileURLWithPath: path).lastPathComponent).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                Text(length).font(.caption2.monospacedDigit()).foregroundStyle(Theme.text3)
            }
            .frame(width: width)
        }
        .task(id: path) {
            guard here else { return }
            length = WidgetFormat.length(await MediaFacts.read(path).duration)
        }
    }
}

// MARK: - 5. Choose

struct ChooseWidget: View {
    let ref: ArtifactRef
    var full: Bool
    @Environment(\.widgetChat) private var chat
    @State private var picked: String?
    @State private var problem: String?

    var body: some View {
        let paths = ref.paths
        let h: CGFloat = full ? 420 : 188
        VStack(alignment: .leading, spacing: 8) {
            if full { Spacer(minLength: 0) }
            // The question is the card's title unless the tag has a title of its own.
            if ref.title?.trimmingCharacters(in: .whitespaces).isEmpty == false, let q = ref.question {
                Text(q).font(.callout).padding(.horizontal, 12)
            }
            if paths.count <= 3 {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(paths.indices, id: \.self) { i in option(i, height: h).frame(maxWidth: .infinity) }
                }
                .padding(.horizontal, 12)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(paths.indices, id: \.self) { i in option(i, height: h).frame(width: full ? 340 : 196) }
                    }
                    .padding(.horizontal, 12)
                }
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12) }
            if full { Spacer(minLength: 0) }
        }
        .padding(.bottom, 12)
        .onAppear { if picked == nil { picked = ArtifactWidgets.earlierPick(ref, in: chat) } }
    }

    func option(_ i: Int, height: CGFloat) -> some View {
        let path = ref.paths[i]
        let name = URL(fileURLWithPath: path).lastPathComponent
        let mine = picked == path
        let here = FileManager.default.fileExists(atPath: path)
        return VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Color.primary.opacity(0.04)
                WidgetImage(path: path, maxPixel: Int(max(height, 340) * 2)).padding(4)
            }
            .frame(height: height).frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(mine ? Color.accentColor : Theme.stroke, lineWidth: mine ? 2 : 1))
            .opacity(picked != nil && !mine ? 0.5 : 1)
            HStack(spacing: 6) {
                Text(String(UnicodeScalar(UInt8(65 + i)))).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(name).font(.caption).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if mine {
                    Label("Picked", systemImage: "checkmark").font(.caption.weight(.medium)).foregroundStyle(Color.accentColor)
                } else {
                    Button("Pick") { pick(path) }
                        .buttonStyle(.bordered).controlSize(.small)
                        .disabled(picked != nil || !here)
                        .help("Sends \"I pick \(name)\" to the agent")
                }
            }
        }
    }

    func pick(_ path: String) {
        let name = URL(fileURLWithPath: path).lastPathComponent
        if ArtifactWidgets.send("I pick \(name)", for: ref, in: chat) {
            withAnimation(.snappy(duration: 0.2)) { picked = path }
            problem = nil
        } else {
            problem = "Open the chat this came from, then pick."
        }
    }
}

// MARK: - Pictures and video

/// Pictures decoded off the main thread, no bigger than they are drawn, kept for the next time they show.
enum WidgetImages {
    nonisolated(unsafe) private static let cache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        c.countLimit = 160
        // A large picture is some 25 MB drawn: the count alone let them take two gigabytes.
        c.totalCostLimit = 320_000_000
        return c
    }()

    static func cached(_ path: String, _ maxPixel: Int) -> CGImage? { cache.object(forKey: "\(maxPixel)|\(path)" as NSString) }

    static func load(_ path: String, maxPixel: Int) async -> CGImage? {
        if let hit = cached(path, maxPixel) { return hit }
        let img = await Task.detached(priority: .userInitiated) { decode(path, maxPixel) }.value
        if let img { cache.setObject(img, forKey: "\(maxPixel)|\(path)" as NSString, cost: img.bytesPerRow * img.height) }
        return img
    }

    private static func decode(_ path: String, _ maxPixel: Int) -> CGImage? {
        let url = URL(fileURLWithPath: path)
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0 {
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceShouldCacheImmediately: true,
                                         kCGImageSourceThumbnailMaxPixelSize: max(16, maxPixel)]
            if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) { return cg }
        }
        // SVG and anything else ImageIO can't read: AppKit draws it into a bitmap of the size asked for.
        guard let img = NSImage(contentsOf: url), img.size.width > 0, img.size.height > 0 else { return nil }
        let scale = CGFloat(max(16, maxPixel)) / max(img.size.width, img.size.height)
        let w = max(1, Int(img.size.width * scale)), h = max(1, Int(img.size.height * scale))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        img.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }
}

/// One picture, fitted (or filling, for thumbnails), loaded with WidgetImages.
struct WidgetImage: View {
    let path: String
    let maxPixel: Int
    var fill = false
    @State private var image: CGImage?
    @State private var failed = false

    init(path: String, maxPixel: Int, fill: Bool = false) {
        self.path = path
        self.maxPixel = maxPixel
        self.fill = fill
        _image = State(initialValue: WidgetImages.cached(path, maxPixel))
    }

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: fill ? .fill : .fit)
            } else if failed {
                VStack(spacing: 3) {
                    Image(systemName: "photo").font(.system(size: 14)).foregroundStyle(.tertiary)
                    if !fill {
                        Text(FileManager.default.fileExists(atPath: path) ? "Can't show this file" : "Not on this Mac (yet)")
                            .font(.caption2).foregroundStyle(Theme.text3)
                    }
                }
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(maxPixel)|\(path)") {
            let img = await WidgetImages.load(path, maxPixel: maxPixel)
            image = img
            failed = img == nil
        }
    }
}

/// A player's picture, no controls (the widget draws its own).
struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer
    var gravity: AVLayerVideoGravity = .resizeAspect

    func makeNSView(context: Context) -> PlayerLayerHost {
        let v = PlayerLayerHost()
        v.video.player = player
        v.video.videoGravity = gravity
        return v
    }

    func updateNSView(_ v: PlayerLayerHost, context: Context) {
        if v.video.player !== player { v.video.player = player }
        if v.video.videoGravity != gravity { v.video.videoGravity = gravity }
    }
}

final class PlayerLayerHost: NSView {
    let video = AVPlayerLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        video.backgroundColor = NSColor.black.cgColor
        wantsLayer = true
    }

    required init?(coder: NSCoder) { return nil }

    override func makeBackingLayer() -> CALayer { video }

    /// Clicks belong to the SwiftUI tile around it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Player observers that go away with their owner: the end of an item, and a periodic clock.
final class WidgetObservers {
    private var notes: [NSObjectProtocol] = []
    private var times: [(AVPlayer, Any)] = []

    func onEnd(_ item: AVPlayerItem, _ action: @escaping @MainActor () -> Void) {
        notes.append(NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { _ in
            MainActor.assumeIsolated { action() }
        })
    }

    func every(_ seconds: Double, on player: AVPlayer, _ action: @escaping @MainActor (Double) -> Void) {
        let token = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: seconds, preferredTimescale: 600), queue: .main) { t in
            MainActor.assumeIsolated { action(t.seconds) }
        }
        times.append((player, token))
    }

    deinit {
        for n in notes { NotificationCenter.default.removeObserver(n) }
        for (p, t) in times { p.removeTimeObserver(t) }
    }
}

// MARK: - Email draft

/// An email the agent drafted, as a letter (design B, docs/widgets/email.html): the subject, the body (any line can
/// be changed: hover it, click Change, say what it should say), and one line at the foot with every address in full,
/// each one a chip to copy, write to or edit, then Copy, Open in Gmail, Ask for changes and Send (confirmed in place).
/// Changes go to the agent, which owns the draft; the card shows them at once. Only a draft can be sent or changed (MailState).
struct EmailWidget: View {
    let ref: ArtifactRef
    var full = false
    var quiet = false
    @AppStorage(Prefs.textSize) private var textSize = 15.0
    @ObservedObject private var meta = LinkMeta.shared
    @State private var asking: Int?            // the body line being changed
    @State private var askText = ""
    @State private var asked: [Int: String] = [:]
    @State private var askAll = false
    @State private var confirmSend = false
    /// Where it stands by what was said since, or as you left it a moment ago.
    @State private var since: MailState?
    @State private var copied = false
    @State private var edits: [String: String] = [:]   // address as written → as changed
    @State private var editing: String?
    @State private var editText = ""
    @State private var expanded = false
    /// Nothing was sent, and why.
    @State private var problem: String?
    @Environment(\.widgetChat) private var chat
    @Environment(\.widgetPlace) private var place
    @Environment(\.fromOutside) private var fromOutside

    var state: MailState { since ?? MailState(status: ref.options["status"]) }
    private var isDraft: Bool { state == .draft }
    /// Only the word that it has gone out, for a draft further up: no text of its own.
    private var bare: Bool { !isDraft && Self.body(ref).isEmpty }
    /// In place of the buttons.
    private var note: String? { state == .asked ? "Asked to send" : state == .changed ? "Changed further down" : state == .sent && MailState(status: ref.options["status"]) != .sent ? "Sent" : nil }

    private func provider(_ address: String) -> MailProvider? { meta.provider(for: address, asks: !fromOutside) }
    var subject: String { ref.options["subject"]?.trimmingCharacters(in: .whitespaces) ?? "" }

    static func addresses(_ raw: String?) -> [String] {
        (raw ?? "").split(whereSeparator: { $0 == "," || $0 == ";" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    var body: some View {
        Group { if quiet { letter } else { card } }.task(id: ref.source) { await follow() }
    }

    /// A draft on screen: what comes after it in the chat can send it or replace it.
    private func follow() async {
        while !Task.isCancelled {
            let now = MailState.of(ref, in: chat, item: place?.item)
            // Pressed a moment ago, and the message isn't in the chat yet.
            if now != state, !(now == .draft && since == .asked) { since = now; confirmSend = false; asking = nil; askAll = false }
            guard state == .draft || state == .asked || state == .changed else { return }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    /// Looks once more before it asks: a reply can have sent it since.
    private func sendNow() {
        confirmSend = false
        let now = MailState.of(ref, in: chat, item: place?.item)
        guard now == .draft, since != .asked else { if now != .draft { since = now }; return }
        if tell(MailState.request(ref)) { since = .asked }
    }

    /// On the chat's page: who it is for under the subject, the text as the reply's own, then what to do with it.
    var letter: some View {
        let lines = Self.body(ref).components(separatedBy: "\n")
        let cut = full || expanded ? nil : FileFold.cut(lines.count, at: FileFold.lines)
        return VStack(alignment: .leading, spacing: 0) {
            Hairline().padding(.top, 4).padding(.bottom, 11)
            if !subject.isEmpty { Text(subject).font(.system(size: textSize, weight: .semibold)).foregroundStyle(Theme.text1).textSelection(.enabled) }
            FlowLayout(spacing: 12, lineSpacing: 3) {
                group(state == .sent ? "Sent to" : "To", Self.addresses(ref.options["to"]))
                group("Cc", Self.addresses(ref.options["cc"]))
                group("Bcc", Self.addresses(ref.options["bcc"]))
                if let from = ref.options["from"], !from.isEmpty { group("From", [from]) }
            }
            .padding(.top, subject.isEmpty ? 0 : 4)
            if !bare {
                Hairline().padding(.vertical, 11)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(lines.prefix(cut ?? lines.count).enumerated()), id: \.offset) { n, line in bodyLine(n, line) }
                }
            }
            if cut != nil { ShowAll(title: "Show all \(lines.count) lines") { expanded = true }.padding(.top, 4) }
            Hairline().padding(.vertical, 11)
            if askAll { askField("What should change in this email?") { ask("change: \($0)"); askAll = false }.padding(.bottom, 8) }
            words
            if let problem { Text(problem).font(.system(size: 12)).foregroundStyle(Theme.text3).padding(.top, 4) }
        }
    }

    /// Into the chat it came from. Says so when there is none to take it.
    @discardableResult private func tell(_ text: String) -> Bool {
        let ok = ArtifactWidgets.send(text, for: ref, in: chat)
        problem = ok ? nil : "Nothing was sent. Open the chat this came from, then try again."
        return ok
    }

    @ViewBuilder var words: some View {
        FlowLayout(spacing: 4, lineSpacing: 2) {
            if confirmSend {
                InkWord(title: "Send it now") { sendNow() }
                WordButton(title: "Cancel") { confirmSend = false }
            } else {
                if isDraft {
                    InkWord(title: "Send") { confirmSend = true }.padding(.trailing, 4)
                    WordButton(title: "Ask for changes") { askAll = true; askText = "" }
                } else if let note { Text(note).font(.system(size: 12)).foregroundStyle(Theme.text3).frame(height: 26).padding(.trailing, 4) }
                if !bare { WordButton(title: copied ? "Copied" : "Copy", help: "The subject and the text") { copyAll() } }
                if let u = openURL { WordButton(title: Self.opens(ref, u), help: u.absoluteString) { Browsers.open(u) } }
            }
        }
        // A gray word that stands first begins where the text does.
        .padding(.leading, confirmSend || isDraft || note != nil ? 0 : -7)
    }

    func copyAll() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString((subject.isEmpty ? "" : subject + "\n\n") + Self.body(ref), forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
    }

    var card: some View {
        let lines = Self.body(ref).components(separatedBy: "\n")
        let shown = full || expanded ? lines : Array(lines.prefix(14))
        return VStack(alignment: .leading, spacing: 10) {
            if !subject.isEmpty { Text(subject).font(.callout.weight(.semibold)).textSelection(.enabled) }
            if !bare { VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(shown.enumerated()), id: \.offset) { n, line in bodyLine(n, line) }
                if !full, lines.count > 14 {
                    Button(expanded ? "Show less" : "Show all \(lines.count) lines") { withAnimation(.snappy(duration: 0.15)) { expanded.toggle() } }
                        .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary).padding(.top, 2)
                }
            } }
            if askAll { askField("What should change in this email?") { ask("change: \($0)") ; askAll = false } }
            Divider().opacity(0.5)
            envelope
            if let problem { Text(problem).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }

    // MARK: body

    @ViewBuilder func bodyLine(_ n: Int, _ line: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            BodyLineRow(text: line, size: quiet ? textSize : nil, canChange: isDraft && asking != n && !line.trimmingCharacters(in: .whitespaces).isEmpty) {
                asking = n; askText = ""
            }
            if let a = asked[n] {
                HStack(spacing: 5) {
                    Image(systemName: "pencil").font(.system(size: 9))
                    Text("Asked: “\(a)”").lineLimit(1)
                    Button("Undo") { asked[n] = nil }.buttonStyle(.plain).foregroundStyle(Theme.text1)
                }
                .font(.caption).foregroundStyle(.secondary).padding(.leading, 2)
            }
            if asking == n {
                askField("What should this line say instead?") { t in
                    if ask("change the line “\(line.trimmingCharacters(in: .whitespaces).clipped(120))” to: \(t)") { asked[n] = t }
                    asking = nil
                }
            }
        }
    }

    func askField(_ prompt: String, _ done: @escaping (String) -> Void) -> some View {
        HStack(spacing: 6) {
            TextField(prompt, text: $askText).textFieldStyle(.roundedBorder).controlSize(.small)
                .onSubmit { let t = askText.trimmingCharacters(in: .whitespaces); if !t.isEmpty { done(t) }; askText = "" }
            Button("Cancel") { asking = nil; askAll = false; askText = "" }.buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
        }
    }

    @discardableResult func ask(_ what: String) -> Bool { tell("In the email draft “\(subject)”, \(what)") }

    // MARK: envelope and actions

    var envelope: some View {
        HStack(alignment: .center, spacing: 8) {
            FlowLayout(spacing: 5, lineSpacing: 5) {
                group(state == .sent ? "Sent to" : "To", Self.addresses(ref.options["to"]))
                group("cc", Self.addresses(ref.options["cc"]))
                group("bcc", Self.addresses(ref.options["bcc"]))
                if let from = ref.options["from"], !from.isEmpty { group("from", [from]) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actions
        }
    }

    /// A label and its addresses: the label travels with the first one, so a wrap never leaves it alone at a line's end.
    @ViewBuilder func group(_ label: String, _ list: [String]) -> some View {
        if let first = list.first {
            HStack(spacing: 5) {
                Text(label).font(quiet ? .system(size: 12) : .caption).foregroundStyle(quiet ? AnyShapeStyle(Theme.text3) : AnyShapeStyle(.tertiary))
                chip(first)
            }
            ForEach(list.dropFirst(), id: \.self) { chip($0) }
        }
    }

    @ViewBuilder var actions: some View {
        HStack(spacing: 8) {
            if confirmSend {
                Text("Send it now?").font(.caption).foregroundStyle(.secondary)
                Button("Cancel") { confirmSend = false }.buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                Button { sendNow() } label: {
                    Label("Send", systemImage: "paperplane.fill").font(.caption.weight(.semibold))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Capsule().fill(Color.accentColor)).foregroundStyle(.white)
                }.buttonStyle(.plain)
            } else {
                if let note { Label(note, systemImage: state == .changed ? "arrow.down" : "checkmark").font(.caption).foregroundStyle(.secondary) }
                if !bare {
                    Button { copyAll() } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 11)) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Copy the subject and text")
                }
                if let u = openURL {
                    Button { Browsers.open(u) } label: { Text(Self.opens(ref, u)).font(.caption) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help(u.absoluteString)
                }
                if isDraft {
                    Button { askAll = true; askText = "" } label: { Text("Ask for changes").font(.caption) }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                    Button { confirmSend = true } label: {
                        Label("Send", systemImage: "paperplane").font(.caption.weight(.medium))
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(Capsule().strokeBorder(Color.accentColor.opacity(0.6)))
                            .foregroundStyle(Color.accentColor)
                    }.buttonStyle(.plain)
                }
            }
        }
        .fixedSize()
    }

    /// One address, in full: its provider's mark, a click for Copy, Write to and Edit; an edit shows at once and asks
    /// the agent to change the draft.
    @ViewBuilder func chip(_ original: String) -> some View {
        let shown = edits[original] ?? original
        if editing == original {
            TextField("address", text: $editText).textFieldStyle(.roundedBorder).controlSize(.small).frame(width: 220)
                .onSubmit {
                    let t = editText.trimmingCharacters(in: .whitespaces)
                    if !t.isEmpty, t != shown {
                        edits[original] = t
                        ask("change the address \(shown) to \(t).")
                    }
                    editing = nil
                }
                .onExitCommand { editing = nil }
        } else {
            Menu {
                Button("Copy Address") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(shown, forType: .string) }
                if let u = URL(string: "mailto:" + shown) { Button("Write to \(shown)") { NSWorkspace.shared.open(u) } }
                if isDraft { Button("Edit…") { editText = shown; editing = original } }
                if let p = provider(shown) {
                    Divider()
                    Text(p.name)
                }
            } label: {
                HStack(spacing: 4) {
                    if !quiet, let p = provider(shown) {
                        Text(p.mark.letter).font(.system(size: 8.5, weight: .bold)).foregroundStyle(Color(nsColor: p.mark.color))
                            .frame(width: 13, height: 13)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Color(nsColor: p.mark.color).opacity(0.18)))
                    }
                    Text(shown).font(quiet ? .system(size: 12) : .caption).foregroundStyle(quiet ? AnyShapeStyle(Theme.text2) : AnyShapeStyle(.primary.opacity(0.85)))
                    if edits[original] != nil { Circle().fill(Color.accentColor).frame(width: 5, height: 5).help("Changed: the agent was asked to update the draft") }
                }
                .padding(.horizontal, quiet ? 0 : 6).padding(.vertical, 2)
                .background(Capsule().fill(Color.primary.opacity(quiet ? 0 : 0.06)))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help(shown)
        }
    }

    /// What that button says. An agent can name any address as the draft's: one that is no mail app's is said as it is.
    static func opens(_ ref: ArtifactRef, _ u: URL) -> String {
        guard ref.options["url"] != nil else { return "Open inbox" }
        return MailProvider.at(u).map { "Open in " + $0.name } ?? "Open " + (u.host ?? u.absoluteString) + (u.port.map { ":\($0)" } ?? "")
    }

    /// The draft's own link, else the sender's inbox (Gmail by account, Outlook by login hint).
    var openURL: URL? {
        if let u = ref.options["url"].flatMap(URL.init(string:)), u.scheme?.hasPrefix("http") == true { return u }
        guard let from = ref.options["from"], let p = provider(from) else { return nil }
        return p.inboxURL(for: from)
    }

    /// The body: the tag's (with \\n for new lines), else the file it names.
    static func body(_ ref: ArtifactRef) -> String {
        if let b = ref.options["body"], !b.isEmpty {
            return b.replacingOccurrences(of: "\\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !ref.path.isEmpty, let t = try? String(contentsOfFile: ref.path, encoding: .utf8) else { return "" }
        return String(t.prefix(20000)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A line of the letter: the text, and Change at its end under the pointer.
struct BodyLineRow: View {
    let text: String
    /// On the chat's page: the reply's own text size.
    var size: Double? = nil
    let canChange: Bool
    let change: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(MarkdownText.inline(text.isEmpty ? " " : text)).font(size.map { .system(size: $0) } ?? .callout).foregroundStyle(size == nil ? AnyShapeStyle(.primary.opacity(0.88)) : AnyShapeStyle(Theme.text1))
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            if canChange && hovering && size != nil {
                WordButton(title: "Change", help: "Say what this line should be", action: change).frame(height: 0)
            } else if canChange && hovering {
                Button(action: change) { Label("Change", systemImage: "pencil").font(.caption) }
                    .buttonStyle(.plain).foregroundStyle(Theme.text1)
            }
        }
        .padding(.vertical, 1)
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(hovering && canChange ? 0.035 : 0)))
        .onHover { hovering = $0 }
    }
}

/// Lays its children out left to right, wrapping to new lines (address chips).
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    /// Items split into lines that fit the width; each line remembers its height so items sit centered on it.
    private func lines(_ subviews: Subviews, width: CGFloat) -> [(items: [(Int, CGSize)], height: CGFloat)] {
        var out: [(items: [(Int, CGSize)], height: CGFloat)] = [([], 0)]
        var x: CGFloat = 0
        for (i, v) in subviews.enumerated() {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { out.append(([], 0)); x = 0 }
            out[out.count - 1].items.append((i, s))
            out[out.count - 1].height = max(out[out.count - 1].height, s.height)
            x += s.width + spacing
        }
        return out
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ls = lines(subviews, width: proposal.width ?? .infinity)
        let widest = ls.map { l in l.items.reduce(0) { $0 + $1.1.width } + spacing * CGFloat(max(0, l.items.count - 1)) }.max() ?? 0
        let h = ls.reduce(0) { $0 + $1.height } + lineSpacing * CGFloat(max(0, ls.count - 1))
        return CGSize(width: min(widest, proposal.width ?? widest), height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for l in lines(subviews, width: bounds.width) {
            var x = bounds.minX
            for (i, s) in l.items {
                subviews[i].place(at: CGPoint(x: x, y: y + (l.height - s.height) / 2), proposal: ProposedViewSize(s))
                x += s.width + spacing
            }
            y += l.height + lineSpacing
        }
    }
}

// MARK: - Linear issues

/// Issues the agent created or found, as the Tasks tab draws them: a circle that marks one done, the priority's color,
/// sub-tasks under their parent, ▶ to start a session on one, a click to open it in Linear.
struct LinearWidget: View {
    let ref: ArtifactRef
    var full = false
    var quiet = false
    @ObservedObject private var hub = LinearHub.shared

    var body: some View {
        let ids = ref.issueIds
        let known = ids.compactMap { hub.issue($0) }
        let inList = Set(known.map(\.id))
        VStack(alignment: .leading, spacing: 0) {
            ForEach(ids, id: \.self) { id in
                if quiet, id != ids.first { Hairline() }
                if let i = hub.issue(id) {
                    let child = i.parentId.map { inList.contains($0) } ?? false
                    Group { if quiet { IssueOnPage(issue: i) } else { LinearWidgetRow(issue: i) } }
                        .padding(.leading, child ? (quiet ? 24 : 18) : 0)
                } else if quiet {
                    HStack(spacing: 10) {
                        Circle().strokeBorder(Theme.text3.opacity(0.5), lineWidth: 1.2).frame(width: 14, height: 14)
                        Text(id).font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.text3)
                        Spacer()
                    }
                    .frame(height: 32)
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.mini).frame(width: 14)
                        Text(id).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                }
            }
        }
        .padding(.vertical, quiet ? 0 : 4)
        .task(id: ids.joined()) {
            await hub.connect()
            await hub.fetch(ids)
        }
    }
}

struct LinearWidgetRow: View {
    let issue: LinearIssue
    @ObservedObject private var hub = LinearHub.shared
    @State private var hovering = false

    var done: Bool { !issue.open }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Button {
                Task { await hub.set(issue.id, state: done ? "unstarted" : "completed") }
            } label: {
                Image(systemName: done ? "checkmark.circle.fill" : (issue.statusType == "started" ? "circle.lefthalf.filled" : "circle"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(done ? Color.green : issue.priority == 1 ? .red : issue.priority == 2 ? .orange : Color.secondary.opacity(0.7))
            }
            .buttonStyle(.plain)
            .help(done ? "Mark not done" : "Mark done")
            Text(issue.title).font(.callout).lineLimit(2)
                .foregroundStyle(done ? .secondary : .primary).strikethrough(done)
            Spacer(minLength: 6)
            if hovering && !done {
                Button { start() } label: { Image(systemName: "play.fill").font(.system(size: 10)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Start a chat on it")
            }
            Text(issue.id).font(.caption2.monospacedDigit()).foregroundStyle(Theme.text3)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(Color.primary.opacity(hovering ? 0.04 : 0))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { if let u = issue.url.flatMap(URL.init(string:)) { Browsers.open(u) } }
        .help("\(issue.id) · \(issue.status)" + (issue.project.map { " · " + $0 } ?? "") + " · click to open in Linear")
        .contextMenu {
            Button("Start a Chat on It") { start() }
            Button(done ? "Mark Not Done" : "Mark Done") { Task { await hub.set(issue.id, state: done ? "unstarted" : "completed") } }
            if let u = issue.url.flatMap(URL.init(string:)) { Button("Open in Linear") { Browsers.open(u) } }
            Button("Copy \(issue.id)") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(issue.id, forType: .string) }
        }
    }

    /// A session on the issue, in the workspace linked to its project (else the open session's folder).
    @MainActor func start() {
        let model = AppModel.shared
        let ws = model.workspaces.workspaces.first { w in
            guard let p = issue.project else { return false }
            let scope = hub.scope(for: w)
            return hub.projects.first { $0.id == scope }?.name == p
        }
        let cwd = ws?.path ?? model.selectedSession?.cwd
        let s = model.sessions.start(cwd: cwd)
        if let w = ws, !w.instructions.trimmed.isEmpty { s.config.appendSystemPrompt = w.instructions }
        s.title = issue.title.clipped(60)
        model.selection = .session(s.id)
        let prompt = "Work on Linear issue \(issue.id): \(issue.title)\(issue.url.map { "\n\($0)" } ?? "")\n\nRead the issue first (Linear tools in the Humanlike MCP: linear_call_tool get_issue), then do it. When it's done, end with what changed."
        let id = issue.id
        Task {
            await model.sessions.send(s, prompt)
            await hub.set(id, state: "started")
        }
    }
}


/// A picture you can zoom: pinch, or double-click to zoom in and back; drag or scroll to move around (full page).
struct ZoomableImage: NSViewRepresentable {
    let path: String
    /// A click on the empty room around the picture.
    var beside: (() -> Void)? = nil
    /// One of several: two fingers across go to the next (1) or the one before (-1).
    var swiped: ((Int) -> Void)? = nil
    /// It comes in from this far to its right (or left, below 0).
    var from: CGFloat = 0
    /// Its view, once it is there.
    var made: ((Scroll) -> Void)? = nil

    final class Scroll: NSScrollView {
        var beside: (() -> Void)?
        var swiped: ((Int) -> Void)?
        var from: CGFloat = 0
        private var pressed: NSPoint?
        /// How far the fingers went since they came down. One swipe is one picture, so the next begins with the fingers down again.
        private var across: CGFloat = 0, along: CGFloat = 0, done = true
        private static var pushed = 0.0

        override func scrollWheel(with e: NSEvent) {
            guard let swiped, magnification <= 1.01 else { return super.scrollWheel(with: e) }
            let x = e.scrollingDeltaX, y = e.scrollingDeltaY
            if e.phase.isEmpty, e.momentumPhase.isEmpty {
                // A wheel pushed sideways has no beginning and no end.
                guard abs(x) > abs(y), e.timestamp - Self.pushed > 0.4 else { return }
                Self.pushed = e.timestamp
                return swiped(x < 0 ? 1 : -1)
            }
            if e.phase.contains(.began) { (across, along, done) = (0, 0, false) }
            guard !done, e.momentumPhase.isEmpty else { return }
            across += x; along += y
            guard abs(across) > 40, abs(across) > abs(along) * 1.5 else { return }
            done = true
            swiped(across < 0 ? 1 : -1)
        }

        /// Not zoomed in, the picture is as large as its place, whatever size that had a moment ago.
        func fit() {
            guard magnification <= 1.001, let v = documentView, v.frame.size != contentSize else { return }
            v.frame = NSRect(origin: .zero, size: contentSize)
        }
        override func tile() { super.tile(); fit() }
        override func magnify(with e: NSEvent) { super.magnify(with: e); if e.phase.contains(.ended) || e.phase.contains(.cancelled) { fit() } }

        /// It slides in as drawn only: where it is doesn't wait for that.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, from != 0 else { return }
            let far = from
            from = 0
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            wantsLayer = true
            let a = CABasicAnimation(keyPath: "transform.translation.x")
            (a.fromValue, a.toValue, a.duration, a.timingFunction) = (far, 0, 0.22, CAMediaTimingFunction(name: .easeOut))
            layer?.add(a, forKey: "in")
        }

        /// Where the picture itself is, in its view: fitted and in the middle, with room left at two of its sides.
        static func picture(_ size: NSSize, in room: NSRect) -> NSRect {
            guard size.width > 0, size.height > 0 else { return room }
            let k = min(room.width / size.width, room.height / size.height), w = size.width * k, h = size.height * k
            return NSRect(x: room.midX - w / 2, y: room.midY - h / 2, width: w, height: h)
        }

        private func isBeside(_ e: NSEvent) -> Bool {
            guard beside != nil, let v = documentView as? NSImageView, let i = v.image else { return false }
            return !Self.picture(i.size, in: v.bounds).contains(v.convert(e.locationInWindow, from: nil))
        }

        override func mouseDown(with event: NSEvent) {
            // Only a click of its own, not the second of a double-click that opened the picture.
            pressed = event.clickCount == 1 && !event.modifierFlags.contains(.control) && isBeside(event) ? event.locationInWindow : nil
            if event.clickCount == 2 {
                let at = contentView.convert(event.locationInWindow, from: nil)
                if magnification > 1.05 { animator().magnification = 1 } else { setMagnification(2.5, centeredAt: at) }
                return
            }
            super.mouseDown(with: event)
        }

        override func mouseUp(with event: NSEvent) {
            guard let p = pressed else { return super.mouseUp(with: event) }
            pressed = nil
            if hypot(event.locationInWindow.x - p.x, event.locationInWindow.y - p.y) < 4 { beside?() }
        }
    }

    func makeNSView(context: Context) -> Scroll {
        let s = Scroll()
        s.beside = beside
        s.allowsMagnification = true
        s.minMagnification = 1
        s.maxMagnification = 10
        s.hasHorizontalScroller = true
        s.hasVerticalScroller = true
        s.autohidesScrollers = true
        s.drawsBackground = false
        let iv = NSImageView()
        iv.imageScaling = .scaleProportionallyUpOrDown
        iv.image = NSImage(contentsOfFile: path)
        iv.autoresizingMask = [.width, .height]
        s.documentView = iv
        (s.swiped, s.from) = (swiped, from)
        made?(s)
        return s
    }

    func updateNSView(_ s: Scroll, context: Context) {
        s.beside = beside
        s.swiped = swiped
        if let iv = s.documentView as? NSImageView {
            if s.magnification <= 1.001 { iv.frame = NSRect(origin: .zero, size: s.contentSize) }
        }
    }
}


// MARK: - Remote desktop

/// A remote desktop (noVNC and the like) live inside the chat: you see it and can click and type in it, instead of a
/// link to open somewhere else.
struct DesktopWidget: View {
    let ref: ArtifactRef
    var full = false

    var body: some View {
        if let u = ref.options["url"].flatMap({ URL(string: $0) }), u.scheme?.hasPrefix("http") == true {
            // A page fills the panel as a page's file does; its address and the browser are in its ⋮.
            if ref.isPage, full { AddressInPanel(ref: ref, url: u).id(u) }
            else { VStack(alignment: .leading, spacing: 6) {
                DesktopWeb(url: u)
                    .frame(maxWidth: .infinity)
                    .frame(height: full ? nil : 430)
                    .frame(maxHeight: full ? .infinity : 430)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                HStack(spacing: 10) {
                    Image(systemName: "display").font(.system(size: 10)).foregroundStyle(.tertiary)
                    Text(u.host.map { $0 + (u.port.map { ":\($0)" } ?? "") } ?? u.absoluteString)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button { Browsers.open(u) } label: { Image(systemName: "safari").font(.system(size: 11)) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Open in the browser")
                    Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(u.absoluteString, forType: .string) } label: {
                        Image(systemName: "link").font(.system(size: 11))
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Copy the address")
                }
            } }
        } else {
            WidgetNote(text: "No desktop address in the tag.")
        }
    }
}

/// The desktop's page in a web view that takes the mouse and the keys.
struct DesktopWeb: NSViewRepresentable {
    let url: URL
    final class Coordinator { var loaded: URL? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration()
        c.mediaTypesRequiringUserActionForPlayback = []
        let v = WKWebView(frame: .zero, configuration: c)
        v.allowsMagnification = true
        context.coordinator.loaded = url
        v.load(URLRequest(url: url))
        return v
    }

    func updateNSView(_ v: WKWebView, context: Context) {
        guard context.coordinator.loaded != url else { return }
        context.coordinator.loaded = url
        v.load(URLRequest(url: url))
    }
}

enum RemoteDesktop {
    /// Links in a reply that open a remote desktop: noVNC pages (vnc.html, vnc_lite.html, /novnc/), the usual noVNC
    /// and Kasm ports, and E2B desktop streams.
    static func links(in text: String) -> [String] {
        guard let det = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        let ns = text as NSString
        var out: [String] = []
        for m in det.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let u = m.url, let scheme = u.scheme, scheme.hasPrefix("http"), isDesktop(u) else { continue }
            let s = u.absoluteString
            if !out.contains(s) { out.append(s) }
            if out.count >= 3 { break }
        }
        return out
    }

    static func isDesktop(_ u: URL) -> Bool {
        let host = (u.host ?? "").lowercased(), path = u.path.lowercased()
        if path.hasSuffix("vnc.html") || path.hasSuffix("vnc_lite.html") || path.contains("/novnc") || host.contains("novnc") { return true }
        if let p = u.port, [6080, 6901].contains(p) { return true }
        if (host.hasSuffix("e2b.app") || host.hasSuffix("e2b.dev")) && (path.contains("vnc") || path.contains("stream")) { return true }
        return false
    }
}
