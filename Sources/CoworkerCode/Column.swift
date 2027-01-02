import SwiftUI
import AppKit

// The sidebar as one flat column (Look.Bar.column; Minas, 25 Dec 2026, with a picture of Codex: "redesigned just like Codex … have
// a button to show also the projects, or another button to toggle mode which on left screen edge touch then it shows and then it
// auto hides"). One solid ground. New chat first, then what is pinned, then each project as a folder with its latest chats.
// The pages (Assistant, Library, Activity, Needs you, Jobs) stand in one line at the foot, just over the gear: dragged there or
// away, or removed with a right-click. It is the slim bar's list (SlimList.swift) and rail (SlimRail.swift), drawn this way.
//
// The projects' rail is away until it is asked for: the pointer at the window's left edge brings it out over the list, and it
// goes again when the pointer leaves it (RootView.edgePeek). The pin at its foot keeps it there, or lets it go (RailKeep).

extension Theme {
    /// The column's ground: flat, with nothing seen through it.
    static let solid = adaptive(light: hex(0xF4F4F5), dark: hex(0x202023))
    /// Its rows: a touch quieter than the one that is open.
    static let row = adaptive(light: hex(0x2C2C2E), dark: hex(0xDADADA))
}

extension Slim {
    /// The column of icons before a row's words.
    @MainActor static var inset: CGFloat { Look.column ? 26 : 0 }
    @MainActor static var font: CGFloat { Look.column ? 13.5 : 13 }
    /// A part's name, and the room over it.
    @MainActor static var name: Font { Look.column ? .system(size: 13.5) : .system(size: 11, weight: .medium) }
    @MainActor static var over: CGFloat { Look.column ? 18 : 12 }
}

extension SlimPlaces {
    /// Every page at the foot, in the order they were asked for.
    static let atFoot: [NavItem] = [.chats, .assistant, .library, .activity, .needsYou, .jobs]
    /// Where the pages are before anything is moved.
    @MainActor static var start: SlimPlaces { Look.column ? SlimPlaces(rail: atFoot) : SlimPlaces() }
    /// As saved. The column doesn't take over the places the full bar had: there the pages were rows over the chats.
    @MainActor static func read(_ raw: String, nav: String, list: String, unpinned: String) -> SlimPlaces {
        raw.isEmpty && Look.column ? start : SlimPlaces(raw, nav: nav, list: list, unpinned: unpinned)
    }
}

// MARK: - The rail's three ways

/// Where the projects' rail is: kept beside the list, out only while the pointer is at the window's left edge, or away.
enum RailWay: CaseIterable {
    case kept, edge, away

    @MainActor static var now: RailWay { AppModel.shared.showRail ? .kept : AppModel.shared.railAtEdge ? .edge : .away }

    @MainActor func set() {
        let m = AppModel.shared
        withAnimation(.snappy(duration: 0.2)) {
            m.railOut = false
            if self != .kept { m.railAtEdge = self == .edge }
            m.showRail = self == .kept
        }
    }

    var title: String {
        switch self {
        case .kept: return "Keep Projects Beside the List"
        case .edge: return "Show Projects at the Left Edge"
        case .away: return "Hide Projects"
        }
    }

    /// All three, the present one ticked.
    @MainActor static var menu: [MenuEntry] {
        let now = now
        return allCases.map { w in .item(w.title, w == now ? "checkmark" : w == .kept ? "pin" : w == .edge ? "sidebar.squares.left" : "eye.slash") { w.set() } }
    }
}

/// At the rail's foot: keeps the rail that came out at the edge, or lets a kept one hide itself.
struct RailKeep: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        RailButton(symbol: model.showRail ? "pin.slash" : "pin", size: 13, faint: true,
                   help: model.showRail ? "Hide the projects by themselves: they come out when the pointer is at the window's left edge" : "Keep the projects beside the list (⌃⌘R)") {
            (model.showRail ? RailWay.edge : .kept).set()
        }
        .equatable()
        .accessibilityLabel(model.showRail ? "Let the projects hide" : "Keep the projects here")
    }
}

// MARK: - Its rows

/// A title that fades out where it is cut.
struct ColumnTitle: View {
    let words: Text
    var body: some View {
        words.lineLimit(1).fixedSize(horizontal: true, vertical: false)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .mask(HStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 18) })
    }
}

/// The list goes out softly over the foot, on the flat ground only.
struct ColumnFade: View {
    @ObservedObject private var look = Look.shared
    var body: some View {
        if look.bar == .column, look.behind == .solid {
            LinearGradient(colors: [Theme.solid.opacity(0), Theme.solid], startPoint: .top, endPoint: .bottom).frame(height: 20)
                // Not over the line between the list and the page.
                .padding(.trailing, 1).allowsHitTesting(false)
        }
    }
}

/// How many of a project's chats show before "Show more".
@MainActor
final class ColumnFold: ObservableObject {
    static let shared = ColumnFold()
    nonisolated static let few = 5
    /// The projects that show all their chats, until the app is closed.
    @Published var open: Set<UUID> = []

    /// The projects whose Recent is hidden (RecentName), kept for the next launch.
    nonisolated static let recentKey = "recentHidden"
    @Published private(set) var recentHidden = ColumnFold.readRecent()

    nonisolated static func readRecent(_ d: UserDefaults = .standard) -> Set<UUID> { Set((d.stringArray(forKey: recentKey) ?? []).compactMap(UUID.init(uuidString:))) }

    func hideRecent(_ id: UUID, _ hide: Bool) {
        guard hide != recentHidden.contains(id) else { return }
        if hide { recentHidden.insert(id) } else { recentHidden.remove(id) }
        if recentHidden.isEmpty { UserDefaults.standard.removeObject(forKey: Self.recentKey) }
        else { UserDefaults.standard.set(recentHidden.map(\.uuidString).sorted(), forKey: Self.recentKey) }
    }

    /// With Recent hidden: the chat that is open (or one under it is) and those that wait for you show all the same.
    static func stays(_ s: AgentSession) -> Bool { RowMarks.shared.isOnPath(s.id) || s.state == .waiting || s.hasOpenQuestion }

    func toggle(_ id: UUID) { withAnimation(.snappy(duration: 0.2)) { if open.remove(id) == nil { open.insert(id) } } }

    /// The first few, and any other that `counts`: it works or waits for you. One more than a few isn't worth a fold.
    nonisolated static func first<T>(_ all: [T], counts: (T) -> Bool) -> [T] {
        all.count <= few + 1 ? all : all.prefix(few) + all.dropFirst(few).filter(counts)
    }
}

/// "Show more" under a project's chats, and "Show less" once they are all there.
struct ColumnMore: View {
    let project: Workspace
    let hidden: Int
    var body: some View {
        SlimRow(title: hidden > 0 ? "Show more" : "Show less", faint: true, inset: Slim.inset, time: hidden > 0 ? "\(hidden)" : nil,
                tip: { hidden > 0 ? "\(hidden) more chats in \(project.name)" : "Only the latest chats of \(project.name)" },
                action: { ColumnFold.shared.toggle(project.id) }) { EmptyView() }
    }
}

/// The first row: a new chat in the project shown, and under the pointer a new employee at its right.
struct ColumnNewChat: View {
    let focus: Workspace?
    @State private var starting = false
    var body: some View {
        SlimRow(title: "New chat", icon: "square.and.pencil", tip: { "New chat (⌘N). Right-click for one of the CLIs, and for the model" },
                buttons: [SlimRowButton(symbol: SlimHire.sign, help: "New employee. " + SlimHire.help) { HireDesk.shared.open(focus) }],
                action: { AppModel.shared.newSession(workspace: focus) }) { EmptyView() }
            .rightClickMenu { NewChatMenu.entries(focus) { starting = true } }
            .modifier(StartsOn(open: $starting))
    }
}

/// New chat's right-click: each CLI by name, a new employee, and what new chats start on.
@MainActor
enum NewChatMenu {
    static func entries(_ focus: Workspace?, starts: @escaping () -> Void) -> [MenuEntry] {
        [(Provider.claude, "plus"), (.codex, "chevron.left.forwardslash.chevron.right"), (.antigravity, "sparkle")].map { p, sign in
            .item("New \(p.name) Chat", sign) { AppModel.shared.newSession(p, workspace: focus) }
        } + [.divider, .item("New Employee", SlimHire.sign) { HireDesk.shared.open(focus) }, .item("New Chats Start On…", "slider.horizontal.3", action: starts)]
    }
}

/// A project's sign before its name: its logo, or a folder where it has none.
struct ColumnSign: View {
    let project: Workspace
    @ObservedObject private var look = Look.shared
    @ObservedObject private var icons = ProjectIcons.shared
    @ObservedObject private var meta = LinkMeta.shared

    var body: some View {
        let _ = (icons.version, meta.version)
        Group {
            if look.projectIcons == .color, icons.hasCustom(project) || project.symbol == nil && icons.icon(for: project) != nil {
                ProjectIconTile(workspace: project, side: 17)
            } else {
                Image(systemName: project.symbol ?? "folder").font(.system(size: 13)).foregroundStyle(Theme.text2)
            }
        }
        .frame(width: 18, height: 18)
    }
}

/// Sort and Main Chats Only behind the sign beside Search, as in the full bar's head.
struct ColumnSort: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var order = SidebarOrder.shared

    var body: some View {
        let sort = SidebarSort.current
        PanelIconMenu(symbol: "line.3.horizontal.decrease", size: 14, help: "Sorted by \(sort.title)" + (model.hideSubSessions ? ", main chats only" : "")) {
            Picker("Sort By", selection: Binding(get: { SidebarSort.current }, set: { m in withAnimation(.snappy(duration: 0.2)) { order.setMode(m) } })) {
                ForEach(SidebarSort.allCases) { m in Text(m.title).tag(m) }
            }
            .pickerStyle(.inline)
            Divider()
            Toggle("Main Chats Only", isOn: Binding(get: { model.hideSubSessions }, set: { on in withAnimation(.snappy(duration: 0.2)) { model.foldAll(on) } }))
        }
    }
}

// MARK: - The foot

/// The pages in one line, and under them the CLI you use with its limits, and the gear. While the rail is beside the list, or out over it, the pages and
/// the gear are at its foot instead.
struct ColumnFoot: View {
    let rail: Bool
    @EnvironmentObject var model: AppModel
    @ObservedObject private var drag = NavDragState.shared
    @SavedPlaces private var places

    var body: some View {
        let coming = drag.dragging.map { $0 != .chats && !places.foot.contains($0) } ?? false
        VStack(spacing: 0) {
            SleepPill().padding(.horizontal, Slim.side)
            if !rail, !places.foot.isEmpty || coming || model.railPage != .chats {
                HStack(spacing: 0) {
                    SlimPageButtons(across: true).layoutPriority(1)
                    // The room after them takes a page dragged down from the list.
                    Text(coming ? "Drop here" : "").font(.system(size: 12)).foregroundStyle(Theme.text2).lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28)
                        .overlay { if coming { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.text2.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3])).padding(.horizontal, 4) } }
                        .contentShape(Rectangle())
                        .onDrop(of: [.text], delegate: NavEndDrop(dragging: $drag.dragging) { places = places.toRail($0) })
                }
                .padding(.horizontal, Slim.side - 2)
                .frame(height: 32)
                // The same pages are on the rail that came out: once is enough. The line keeps its room, so nothing jumps.
                .opacity(model.railOut ? 0 : 1)
                .transition(.opacity)
            }
            UploadStrip().padding(.horizontal, Slim.side)
            HStack(spacing: 0) {
                AccountStrip(chat: model.selectedSession)
                Color.clear.frame(width: 4, height: 1)
                RailUpdateButton(side: 26)
                if !rail { YouButton(gear: true, room: 30, on: SettingsTab(model.selection) != nil).opacity(model.railOut ? 0 : 1) }
            }
            .padding(.horizontal, Slim.side)
            .frame(height: 40)
        }
        .padding(.top, 4).padding(.bottom, 6)
        .contentShape(Rectangle())
        // Pages removed from here come back with a right-click beside them.
        .contextMenu { SlimPins() }
        .animation(.easeOut(duration: 0.15), value: model.railOut)
    }
}

// MARK: - Checks

@MainActor
enum ColumnTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let look = Look.shared, bar = look.bar, m = AppModel.shared, kept = (m.showRail, m.railAtEdge, m.railOut)
        defer { look.bar = bar; (m.showRail, m.railAtEdge, m.railOut) = kept }
        look.bar = .column
        let p = SlimPlaces.read("", nav: "library,chats", list: "assistantOnRail,library,activity,needsYou,jobs", unpinned: "jobs")
        check("column: every page is at the foot, also where the full bar had them over the chats", p.foot == [.assistant, .library, .activity, .needsYou, .jobs] && p.list.isEmpty && p.off.isEmpty, "\(p)")
        let q = SlimPlaces.read(p.toList(.jobs).unpin(.activity).raw, nav: "", list: "", unpinned: "")
        check("column: a page dragged up and one removed stay so", q.list == [.jobs] && q.off == [.activity] && q.foot == [.assistant, .library, .needsYou], "\(q)")
        let none = NavItem.allCases.reduce(p) { $0.unpin($1) }
        check("column: with all of them removed, that is kept too", SlimPlaces.read(none.raw, nav: "", list: "", unpinned: "").foot.isEmpty && !none.raw.isEmpty, none.raw)
        look.bar = .slim
        check("column: the slim bar keeps its own start", SlimPlaces.start == SlimPlaces() && Look.slim && !Look.column && Slim.inset == 0 && Slim.row == 28, "")
        look.bar = .column
        check("column: it is the slim list, with room for an icon", Look.slim && Look.column && Slim.inset == 26 && Slim.row == 31, "")

        let few = ColumnFold.first(Array(1...12)) { $0 == 9 }
        check("column: a project shows its first chats and any that works or waits", few == [1, 2, 3, 4, 5, 9], "\(few)")
        check("column: nothing is folded for one chat", ColumnFold.first(Array(1...6)) { _ in false }.count == 6 && ColumnFold.first(Array(1...7)) { _ in false }.count == 5 && ColumnFold.first([Int]()) { _ in true }.isEmpty, "")

        for w in RailWay.allCases { w.set(); check("projects: \(w) is set and read back", RailWay.now == w && m.railHides == (w == .edge), "\(RailWay.now)") }
        RailWay.edge.set(); m.toggleRail()
        check("projects: their button keeps them", RailWay.now == .kept, "\(RailWay.now)")
        m.toggleRail()
        check("projects: and lets them go back to the edge", RailWay.now == .edge, "\(RailWay.now)")
        RailWay.away.set(); m.toggleRail(); m.toggleRail()
        check("projects: or away, where they were", RailWay.now == .away, "\(RailWay.now)")
        check("projects: the three ways are in the menu, one ticked", RailWay.menu.count == 3, "")
    }
}
