import AppKit
import SwiftUI
import UniformTypeIdentifiers

// A project's look (Minas, 11 Dec 2026: custom icons, "icon libraries so we can set an icon from the ready ones",
// "and also choose colors"). What its tile shows, first found:
//   1. an image you chose (or dropped on its rail icon, or an agent set with set_project_icon)
//   2. a symbol from the library, on its color
//   3. its website's favicon (or one in its folder)
//   4. its initials, on its color
// Its color is the one you gave it, else one of its own.
// Icon and Color… (its menus on the rail and in the Chats list) picks any of them.

enum ProjectSymbols {
    /// The ready icons: SF Symbols that read well small, grouped loosely by what projects are about.
    static let library = [
        "bolt.fill", "star.fill", "heart.fill", "flame.fill", "sparkles", "wand.and.stars", "lightbulb.fill", "atom",
        "brain.head.profile", "cpu", "server.rack", "terminal.fill", "chevron.left.forwardslash.chevron.right", "hammer.fill",
        "wrench.and.screwdriver.fill", "gearshape.fill", "globe", "network", "cloud.fill", "lock.fill", "key.fill", "shield.fill",
        "building.2.fill", "briefcase.fill", "chart.bar.fill", "chart.line.uptrend.xyaxis", "dollarsign.circle.fill", "eurosign.circle.fill",
        "cart.fill", "creditcard.fill", "person.2.fill", "person.crop.circle.fill", "graduationcap.fill", "book.fill", "newspaper.fill",
        "doc.text.fill", "folder.fill", "envelope.fill", "message.fill", "phone.fill", "mic.fill", "headphones", "music.note",
        "camera.fill", "video.fill", "film.fill", "photo.fill", "paintbrush.fill", "paintpalette.fill", "gamecontroller.fill",
        "theatermasks.fill", "trophy.fill", "flag.fill", "map.fill", "house.fill", "car.fill", "airplane", "leaf.fill",
        "pawprint.fill", "fork.knife", "cup.and.saucer.fill", "cross.case.fill", "scalemass.fill", "testtube.2",
    ]
}

extension ProjectColor {
    /// The color of a project that has no logo and that you gave none, by its name, so it is the same one every time. All of one
    /// lightness, on which two small white letters are read well (4.5 to 1): beside real logos they are one family, in light and
    /// dark (Minas, 24 Dec 2026: "like colorful favicon tiles or logo tiles").
    static func own(_ name: String) -> Color { Color(nsColor: Theme.hex(tones[place(name)])) }
    nonisolated static func place(_ name: String) -> Int {
        Int(name.lowercased().utf8.reduce(0xcbf2_9ce4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 } % 9)
    }
    nonisolated static let tones: [UInt32] = [0xD2453C, 0xC2560B, 0x9A6D0A, 0x2A864A, 0x168380, 0x2A79C3, 0x5B6BD6, 0x8B5CC7, 0xC24A86]

    /// What is drawn on it: white, but not on yellow, nor on black in dark mode, which is white there. Two small letters are dark
    /// on green and orange too, where white ones are hard to read.
    func ink(letters: Bool = false) -> Color {
        switch self {
        case .black: return Theme.adaptive(light: .white, dark: .black)
        case .yellow: return Color(white: 0.1)
        case .green, .orange: return letters ? Color(white: 0.1) : .white
        default: return .white
        }
    }
}

/// A project's square tile at any size: the rail, the drag picture, the picker's preview.
struct ProjectIconTile: View {
    let workspace: Workspace
    var side: CGFloat = 34
    @ObservedObject private var icons = ProjectIcons.shared
    @ObservedObject private var meta = LinkMeta.shared

    var corner: CGFloat { side * 0.29 }

    /// What a symbol or two letters stand on, and their color. The full sidebar has them faint, as until build 48.
    private func paint(letters: Bool) -> (ground: Color, ink: Color) {
        let picked = ProjectColor(rawValue: workspace.color ?? "")
        if Look.slim { return (picked?.color ?? ProjectColor.own(workspace.name), picked?.ink(letters: letters) ?? .white) }
        if letters { return (picked?.color.opacity(0.3) ?? Color.primary.opacity(0.07), Theme.text1) }
        return (picked?.color ?? Color.primary.opacity(0.12), picked == nil ? Theme.text1 : .white)
    }

    /// Behind a logo: the color you picked (a logo with see-through parts shows it, Minas 25 Dec 2026), else a faint gray.
    private var logoGround: Color { ProjectColor(rawValue: workspace.color ?? "")?.color ?? Color.primary.opacity(0.07) }

    var body: some View {
        let _ = (icons.version, meta.version)
        ZStack {
            if icons.hasCustom(workspace), let img = icons.icon(for: workspace) {
                logoGround
                Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else if let sym = workspace.symbol {
                let p = paint(letters: false)
                p.ground
                Image(systemName: sym).font(.system(size: side * 0.46, weight: .semibold)).foregroundStyle(p.ink)
            } else if let img = icons.icon(for: workspace) {
                logoGround
                Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else {
                let p = paint(letters: true)
                p.ground
                Text(RailProjectButton.initials(workspace.name)).font(.system(size: side * 0.35, weight: .semibold)).foregroundStyle(p.ink)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

/// Icon and Color…: the color dots, the library of ready icons, your own image, or back to the website's.
struct ProjectIconPicker: View {
    let workspaceId: UUID
    var done: () -> Void
    @EnvironmentObject var workspaces: WorkspaceStore
    @ObservedObject private var icons = ProjectIcons.shared
    @State private var hovered: String?

    var body: some View {
        if let w = workspaces.workspaces.first(where: { $0.id == workspaceId }) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    ProjectIconTile(workspace: w, side: 56)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(w.name).font(.headline)
                        Text("Its icon on the rail and beside its name").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Color").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    HStack(spacing: 9) {
                        colorDot(nil, w)
                        ForEach(ProjectColor.allCases, id: \.self) { c in colorDot(c, w) }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Icon").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 8), count: 11), spacing: 8) {
                        ForEach(ProjectSymbols.library, id: \.self) { sym in symbolCell(sym, w) }
                    }
                }
                HStack(spacing: 10) {
                    Button("Choose Image…") { ProjectIcons.choose(for: w) }
                    Button("Use Website Icon") { ProjectStyle.useWebsite(w) }
                        .disabled(w.symbol == nil && !icons.hasCustom(w))
                    Spacer()
                    Button("Done", action: done).keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 470)
        }
    }

    /// The first is no color of yours: its own then, or none on the full sidebar.
    func colorDot(_ c: ProjectColor?, _ w: Workspace) -> some View {
        let on = (c?.rawValue) == w.color, own = Look.slim ? ProjectColor.own(w.name) : nil
        return Button { ProjectStyle.setColor(w, c) } label: {
            ZStack {
                if let fill = c?.color ?? own { Circle().fill(fill) } else { Circle().strokeBorder(Color.secondary.opacity(0.6), lineWidth: 1.2) }
                if on { Circle().strokeBorder(Color.primary, lineWidth: 2).padding(-4) }
            }
            .frame(width: 20, height: 20)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(c?.rawValue.capitalized ?? (own == nil ? "No color" : "Its own color"))
    }

    func symbolCell(_ sym: String, _ w: Workspace) -> some View {
        let on = w.symbol == sym && !icons.hasCustom(w)
        return Button { ProjectStyle.setSymbol(w, sym) } label: {
            Image(systemName: sym).font(.system(size: 15))
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(on ? Theme.accent.opacity(0.22) : hovered == sym ? Theme.hover : Color.primary.opacity(0.05)))
                .overlay { if on { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.accent, lineWidth: 1.5) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? sym : (hovered == sym ? nil : hovered) }
        .help(sym)
    }
}

/// The changes the picker, the menus and set_project_icon make.
@MainActor
enum ProjectStyle {
    /// A library symbol: it replaces your own image (one or the other).
    static func setSymbol(_ w: Workspace, _ sym: String?) {
        if sym != nil, ProjectIcons.shared.hasCustom(w) { ProjectIcons.shared.clearCustom(w) }
        AppModel.shared.workspaces.update(w.id) { $0.icon = sym.map { "sym:" + $0 } }
        ProjectIcons.shared.reloadCustom()
    }

    static func setColor(_ w: Workspace, _ c: ProjectColor?) {
        AppModel.shared.workspaces.update(w.id) { $0.color = c?.rawValue }
    }

    /// Back to the website's favicon (or the initials).
    static func useWebsite(_ w: Workspace) {
        ProjectIcons.shared.clearCustom(w)
        AppModel.shared.workspaces.update(w.id) { $0.icon = nil }
    }

    /// Opens Icon and Color… for a project.
    static func pick(_ w: Workspace) { AppModel.shared.iconPickerFor = w.id }

    /// Icon and Color as a submenu of a project's menu (Minas, 25 Dec 2026): a logo of your own or the website's, then the
    /// ready icons and the colors right in it. A pick shows on the rail at once and leaves the menu open.
    static func submenu(_ w: Workspace) -> MenuEntry {
        .submenu("Icon and Color", "paintpalette", [
            .item("Choose Logo…", "photo.badge.plus") { ProjectIcons.choose(for: w) },
            .item("Use Website Icon", "globe", disabled: w.symbol == nil && !ProjectIcons.shared.hasCustom(w)) { useWebsite(w) },
            .divider,
            .view(AnyView(ProjectStyleInline(workspaceId: w.id))),
        ])
    }
}

/// The ready icons and the colors inside the Icon and Color submenu. It watches the project, so a pick is marked at once.
struct ProjectStyleInline: View {
    let workspaceId: UUID
    @ObservedObject private var store = AppModel.shared.workspaces
    @ObservedObject private var icons = ProjectIcons.shared
    @State private var hovered: String?
    static let cell: CGFloat = 26, gap: CGFloat = 5, columns = 8
    /// As wide as the grid, for the submenu's width (FloatingMenu adds its margins).
    static var width: CGFloat { CGFloat(columns) * cell + CGFloat(columns - 1) * gap }

    var body: some View {
        if let w = store.workspaces.first(where: { $0.id == workspaceId }) {
            VStack(alignment: .leading, spacing: 6) {
                label("Icon")
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.cell), spacing: Self.gap), count: Self.columns), spacing: Self.gap) {
                    ForEach(ProjectSymbols.library, id: \.self) { symbol($0, w) }
                }
                label("Color, also behind a logo").padding(.top, 6)
                HStack(spacing: 7) {
                    dot(nil, w)
                    ForEach(ProjectColor.allCases, id: \.self) { dot($0, w) }
                }
                .padding(.bottom, 2)
            }
            .frame(width: Self.width, alignment: .leading)
        }
    }

    private func label(_ t: String) -> some View {
        Text(t).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.text3)
    }

    private func symbol(_ sym: String, _ w: Workspace) -> some View {
        let on = w.symbol == sym && !icons.hasCustom(w)
        return Button { ProjectStyle.setSymbol(w, sym) } label: {
            Image(systemName: sym).font(.system(size: 12.5))
                .frame(width: Self.cell, height: Self.cell)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(on ? Theme.accent.opacity(0.22) : hovered == sym ? Color.primary.opacity(0.09) : Color.clear))
                .overlay { if on { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.accent, lineWidth: 1.5) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(on || hovered == sym ? Color.primary : Color.secondary)
        .onHover { hovered = $0 ? sym : (hovered == sym ? nil : hovered) }
        .help(sym)
    }

    /// The first is none of yours: its own color then (behind a logo, none).
    private func dot(_ c: ProjectColor?, _ w: Workspace) -> some View {
        let on = c?.rawValue == w.color, own = Look.slim ? ProjectColor.own(w.name) : nil
        return Button { ProjectStyle.setColor(w, c) } label: {
            ZStack {
                if let fill = c?.color ?? own { Circle().fill(fill) } else { Circle().strokeBorder(Color.secondary.opacity(0.6), lineWidth: 1.2) }
                if c == nil { Image(systemName: "arrow.uturn.backward").font(.system(size: 7.5, weight: .bold)).foregroundStyle(.white) }
                if on { Circle().strokeBorder(Color.primary, lineWidth: 1.8).padding(-3.5) }
            }
            .frame(width: 17, height: 17)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(c?.rawValue.capitalized ?? "Its own color")
    }
}

extension Workspace {
    /// The library symbol it shows, if one was picked.
    var symbol: String? {
        guard let i = icon, i.hasPrefix("sym:") else { return nil }
        let s = String(i.dropFirst(4))
        return s.isEmpty ? nil : s
    }
}

/// The rail's last item: + adds a workspace (the same panel as Add workspace in the Chats list).
struct RailAddProject: View {
    @EnvironmentObject var workspaces: WorkspaceStore
    @State private var open = false
    @State private var hovering = false

    var body: some View {
        Button { open.toggle() } label: {
            Image(systemName: "plus").font(.system(size: 14, weight: .medium))
                .frame(width: RailProjects.side, height: RailProjects.side)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Theme.text3.opacity(hovering || open ? 0.8 : 0.45), style: StrokeStyle(lineWidth: 1.2, dash: [3, 3])))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(hovering || open ? Theme.text1 : Theme.text3)
        .frame(width: RailView.width)
        .onHover { hovering = $0 }
        .help("Add a project: a new one, or a folder already on this Mac")
        .task { await workspaces.loadRecent() }
        .popover(isPresented: $open, arrowEdge: .trailing) { AddWorkspacePanel { open = false }.modifier(AsWindow()) }
    }
}
