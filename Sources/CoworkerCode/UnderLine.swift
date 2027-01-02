import SwiftUI
import AppKit

// The one line of quiet words under a message box: at the left where the chat works (its folder, its branch), at the
// right what works there (the model with its effort, its permissions when it has to ask) and how far it goes by itself.
// Each opens its own small panel. This is the only place that says these things.

struct UnderLine: View {
    @ObservedObject var session: AgentSession
    /// The page's own line answers to the keys; one in the side panel doesn't.
    var keys = true
    @ObservedObject private var workspaces = AppModel.shared.workspaces
    @State private var git: GitInfo?
    // The preview can be longer than the current model. Size the line for the same words the picker shows.
    @State private var aim: ModelChip.Aim?
    static let height: CGFloat = 24
    /// The line's own margin: its first sign stands under the +, its last word ends under the main button.
    static let edge: CGFloat = 9

    var body: some View {
        let project = workspaces.workspace(for: session.cwd), folder = project?.name ?? (session.cwd as NSString).lastPathComponent
        // A project without Git says so in the branch's place, else nobody knows why there is none.
        let place = GitPlace.info(session.cwd), on = Self.branch(git, place), none = place == nil && git == nil && project.map(Self.couldUseGit) == true
        let branch = on ?? (none ? BranchWords.noGit : nil)
        let shown = ModelChip.display(session, aim: aim), model = shown.name, effort = shown.effort
        // How far it goes stands only where it goes on by itself: a chat the app started to answer once has no step to show.
        let cloud = CloudHandoff.shared.place(session), runs = cloud.flatMap { CloudPlace.word(CloudMarks.way(session) == .toCloud ? .readying : $0, waits: CloudHandoff.shared.dawn.contains(session.id)) }
        let mode = PermissionModes.current(session), goes = Goals.on(session), far = Goals.word(session)
        let want = UnderFit.Want(folder: UnderFit.wide(folder), branch: branch.map(UnderFit.wide), model: UnderFit.wide(model), effort: effort.isEmpty ? 0 : UnderFit.wide(effort),
                                 mode: mode.bypass ? 0 : UnderFit.wide(mode.short), far: goes ? UnderFit.wide(far) : 0, cloud: runs.map { UnderFit.wide($0) + (cloud.flatMap { CloudMarks.sign(session, $0) } == nil ? 0 : 5) } ?? 0)
        // Its height is given, so the room is known before anything is laid out and no word is drawn twice.
        GeometryReader { g in
            let fit = UnderFit.fit(g.size.width - Self.edge * 2, want)
            HStack(spacing: 0) {
                FolderChip(session: session, name: folder, wide: fit.folder)
                if let cloud, let runs { PlaceChip(session: session, place: cloud, word: runs, words: fit.cloud) }
                if let branch {
                    BranchChip(session: session, name: branch, worktree: place?.worktree ?? git?.isWorktree ?? false, none: none ? project?.path : nil, wide: fit.branch, info: git, reload: reload)
                }
                Spacer(minLength: 0)
                ModelChip(session: session, logo: fit.logo, effort: fit.effort, keys: keys, aim: $aim)
                if !mode.bypass { ModeChip(session: session).padding(.horizontal, 2) }
                if goes { HowFarChip(session: session, words: fit.far) }
            }
            .padding(.horizontal, Self.edge)
        }
        .frame(height: Self.height)
        .task(id: session.cwd) { await reload() }
        // The agent went to another branch in the middle of its turn: the files under .git say so first.
        .onChange(of: place) { _, _ in Task { await reload() } }
        .onChange(of: session.state.busy) { _, busy in if !busy { Task { await reload() } } }
    }

    /// What git says, and until it has been asked what the files under .git do. On no branch: a worktree's own name.
    static func branch(_ git: GitInfo?, _ place: GitPlace.Info?) -> String? {
        if let git, !git.branch.isEmpty, git.branch != "HEAD" { return BranchWords.short(git.branch, among: git.names) }
        guard let place else { return nil }
        if !place.branch.isEmpty { return BranchWords.short(place.branch) }
        if place.head.isEmpty { return nil }
        return place.worktree ? BranchWords.folder(place.root, main: place.mainRoot) : BranchWords.offName
    }

    /// The Assistant's folder, your home folder and temporary ones are no projects: they stay without a word about it.
    static func couldUseGit(_ w: Workspace) -> Bool {
        !w.isAssistant && (madeUp || !WorkspaceStore.isScratch(w.path + "/") && w.path != Paths.home) && FileManager.default.fileExists(atPath: w.path)
    }
    /// The pictures' own projects are in a temporary folder (BoxShots).
    static var madeUp = false

    private func reload() async {
        // Through the cache, so other views see the new branch too.
        let fresh = await GitInfo.cached(session.cwd, fresh: true)
        if fresh != git { git = fresh }
    }
}

/// How the line shares out its room. Names give way first, the longer one before the shorter ("Hum…"); then the
/// provider's sign, the folder's word, the branch's, the effort, and how far it goes keeps only its sign. Nothing is
/// ever cut through or put on a second line.
struct UnderFit: Equatable {
    struct Want { var folder: CGFloat; var branch: CGFloat?; var model, effort, mode, far: CGFloat; var cloud: CGFloat = 0 }
    /// The room a name gets; nil: only its sign stands there.
    var folder, branch: CGFloat?
    var logo = true, effort = true, far = true, cloud = true

    /// The least a name is shown in: three letters and "…".
    static let least: CGFloat = 34
    static let most: (folder: CGFloat, branch: CGFloat) = (170, 230)
    /// Between the two halves, on top of the room each word keeps around itself.
    static let gap: CGFloat = 6

    static func wide(_ t: String) -> CGFloat { ceil((t as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: FootWord.size)]).width) + 1 }

    static func fit(_ room: CGFloat, _ w: Want) -> UnderFit {
        let sign = FootWord.sign + FootWord.gap, pad = FootWord.pad * 2
        let folder = min(w.folder, most.folder), branch = w.branch.map { min($0, most.branch) }
        /// What is left for the names' words when the rest stands there.
        func left(logo: Bool, effort: Bool, far: Bool, cloud: Bool = false) -> CGFloat {
            room - gap - (pad + (logo ? sign : 0) + w.model + (effort ? w.effort : 0)) - (w.mode > 0 ? pad + w.mode + 4 : 0) - (w.far > 0 ? pad + FootWord.sign + (far ? FootWord.gap + w.far : 0) : 0)
                - (pad + FootWord.sign) - (branch == nil ? 0 : pad + FootWord.sign) - (w.cloud > 0 ? pad + FootWord.sign + (cloud ? FootWord.gap + w.cloud : 0) : 0)
        }
        // Where it runs is told by its sign alone before a name is cut to nothing.
        let none = w.cloud == 0
        for (logo, cloud) in [(true, true), (false, true)] + (none ? [] : [(false, false)]) {
            let r = left(logo: logo, effort: true, far: true, cloud: cloud) - FootWord.gap * (branch == nil ? 1 : 2)
            guard let branch else {
                if r >= min(folder, least) { return UnderFit(folder: min(folder, r), branch: nil, logo: logo, cloud: cloud) }
                continue
            }
            if folder + branch <= r { return UnderFit(folder: folder, branch: branch, logo: logo, cloud: cloud) }
            // The shorter one whole while the other can still be read, else half each.
            let short = min(folder, branch), rest = r - short
            if rest >= least { return folder <= branch ? UnderFit(folder: folder, branch: rest, logo: logo, cloud: cloud) : UnderFit(folder: rest, branch: branch, logo: logo, cloud: cloud) }
            let half = floor(r / 2)
            if half >= least { return UnderFit(folder: min(folder, half), branch: min(branch, half), logo: logo, cloud: cloud) }
        }
        if let branch {
            let r = left(logo: false, effort: true, far: true) - FootWord.gap
            if r >= min(branch, least) { return UnderFit(folder: nil, branch: min(branch, r), logo: false, cloud: none) }
        }
        for (effort, far) in [(true, true), (false, true)] where left(logo: false, effort: effort, far: far) >= 0 { return UnderFit(folder: nil, branch: nil, logo: false, effort: effort, far: far, cloud: none) }
        return UnderFit(folder: nil, branch: nil, logo: false, effort: false, far: false, cloud: none)
    }
}

/// A word under the message box: a small gray sign, the word, and a soft fill under the pointer or while its panel is open.
struct FootWord: View {
    static let size: CGFloat = 12, sign: CGFloat = 14, gap: CGFloat = 4, pad: CGFloat = 6
    var logo: Provider? = nil
    var symbol = ""
    /// One that moves, in its place.
    var mark: PageWork? = nil
    let text: String
    /// The room its words get, no more than that (nil: none). As wide as they are when it isn't said.
    var wide: CGFloat? = .infinity
    /// ⌄ at its end, where nothing else says that it opens something.
    var chevron = false
    var open = false
    /// On a soft fill of its own.
    var soft = false
    var help = ""
    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Self.gap) {
                if let logo { ProviderLogo(provider: logo, size: 12, color: hovering || open ? Theme.text1 : Theme.text2).frame(width: Self.sign) }
                else if let mark { LiveMark(page: mark, size: LiveMark.small).frame(width: Self.sign + 5, height: 14) }
                else if !symbol.isEmpty { Image(systemName: symbol).font(.system(size: 11.5)).frame(width: Self.sign) }
                if let wide {
                    if wide == .infinity { Text(text).lineLimit(1).fixedSize() }
                    else { Text(text).lineLimit(1).truncationMode(.tail).frame(width: wide, alignment: .leading) }
                }
                if chevron { Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .semibold)) }
            }
            .font(.system(size: Self.size))
            .foregroundStyle(hovering || open || soft ? Theme.text1 : Theme.text2)
            .padding(.horizontal, Self.pad).frame(height: soft ? 20 : UnderLine.height)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering || open ? Theme.hover : .clear))
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(soft ? Theme.soft : .clear))
            .frame(height: UnderLine.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(label)
    }
}

/// The project's folder: a click shows that project's chats, or picks another folder until the chat has started.
struct FolderChip: View {
    @ObservedObject var session: AgentSession
    let name: String
    let wide: CGFloat?

    var body: some View {
        let w = AppModel.shared.workspaces.workspace(for: session.cwd), started = session.engineId != nil
        FootWord(symbol: "folder", text: name, wide: wide,
                 help: name + "\n" + Paths.tilde(session.cwd) + "\n" + (!started ? "Click to choose another folder" : w == nil || w?.isAssistant == true ? "Click to show it in Finder" : "Click to show its chats"),
                 label: "Folder: " + name) {
            if !started { pick() }
            else if let w, !w.isAssistant { show(w) }
            else { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: session.cwd) }
        }
    }

    private func show(_ w: Workspace) {
        let m = AppModel.shared
        withAnimation(.snappy(duration: 0.2)) {
            m.projectFocus = w.id
            m.railPage = .chats
            m.showSidebar = true
        }
    }

    private func pick() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.directoryURL = URL(fileURLWithPath: session.cwd)
        if p.runModal() == .OK, let u = p.url {
            session.cwd = u.path
            UserDefaults.standard.set(u.path, forKey: Prefs.defaultFolder)
            AppModel.shared.sessions.save()
            // A folder outside every workspace gets one, so the session shows under it.
            Task { await AppModel.shared.workspaces.ensure(for: u.path) }
        }
    }
}
