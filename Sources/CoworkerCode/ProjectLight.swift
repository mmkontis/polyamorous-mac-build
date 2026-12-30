import SwiftUI
import AppKit

// The sidebar in the colors of your projects (Minas, 24 Dec 2026: "another design … either solid or … something different",
// "a gradient mesh with multi-colors"). One project shown alone: its own color, solid. All of them: one soft, still picture of
// all their colors. Pale in light mode, deep in dark, and every color equally light, so the words on it read as on the gray.

/// The color each project is known by: the one you gave it, else its logo's, else its own by its name (ProjectColor.own). Gray is
/// none. For a black one the logo's counts: the app itself once gave black to every project with Humanlike in its name.
@MainActor
final class ProjectLight: ObservableObject {
    static let shared = ProjectLight()
    /// A picture is ready.
    @Published private(set) var version = 0

    /// None for a black, white or gray one: over it the sidebar stays gray.
    func color(of w: Workspace) -> OKLab? {
        let picked = ProjectColor(rawValue: w.color ?? ""), plain = picked == .black
        if picked == .gray { return nil }
        if let picked, !plain { return Self.lab(NSColor(picked.color)) }
        let icons = ProjectIcons.shared
        guard icons.hasCustom(w) || w.symbol == nil, let img = icons.icon(for: w) else {
            // In the full bar a project without a color has a gray tile, and so has none here.
            return plain || !Look.slim ? nil : Self.lab(NSColor(ProjectColor.own(w.name)))
        }
        if let kept = logos[w.id], kept.from === img { return kept.color }
        var ask = CGRect(x: 0, y: 0, width: 32, height: 32)
        let color = img.cgImage(forProposedRect: &ask, context: nil, hints: nil).flatMap(OKLab.main(of:))
        logos[w.id] = (img, color)
        return color
    }
    /// ProjectIcons hands out the same picture until its file changes, so the picture itself says whether what is kept still holds.
    private var logos: [UUID: (from: NSImage, color: OKLab?)] = [:]

    private static func lab(_ c: NSColor) -> OKLab? {
        c.usingColorSpace(.sRGB).map { OKLab(red: $0.redComponent, green: $0.greenComponent, blue: $0.blueComponent) }
    }

    // MARK: how light and how strong

    /// `strength`: Look › Color, 0 to 1. At 0 it is all but gray. In light mode it also gets darker past the middle: this pale,
    /// a screen has no stronger blue, red or orange to show.
    nonisolated static func tone(dark: Bool, strength: Double) -> (l: Double, chroma: Double) {
        dark ? (0.212 + 0.038 * strength, 0.012 + 0.046 * strength) : (0.968 - 0.03 * strength - 0.026 * max(0, strength - 0.5), 0.008 + 0.062 * strength)
    }

    /// All of them together, and what lies between them: nearly white, or as dark as the page. So it can carry more color.
    nonisolated static func blend(dark: Bool, strength: Double) -> (l: Double, chroma: Double, paper: OKLab) {
        dark ? (0.25 + 0.05 * strength, 0.014 + 0.056 * strength, OKLab(l: 0.212, chroma: 0.006, hue: 285))
            : (0.957 - 0.016 * strength - 0.03 * max(0, strength - 0.5), 0.012 + 0.07 * strength, OKLab(l: 0.984, chroma: 0.002, hue: 80))
    }

    /// One project's own, solid.
    static func solid(_ c: OKLab, dark: Bool, strength: Double) -> OKLab {
        let t = tone(dark: dark, strength: strength)
        // A logo of a faint color gives a faint one.
        return ColorMesh.tone(c.hue, l: t.l, chroma: t.chroma * min(1, c.chroma / 0.09))
    }

    // MARK: all of them in one picture

    struct Wish: Hashable {
        /// In degrees, in steps of 4: a logo read again gives the same picture.
        var hues: [Int]
        var dark: Bool
        /// In steps of 5 %.
        var strength: Int

        init(_ colors: [OKLab], dark: Bool, strength: Double) {
            hues = Array(Set(colors.map { Int(($0.hue / 4).rounded()) * 4 % 360 })).sorted()
            self.dark = dark
            self.strength = Int((strength * 20).rounded())
        }

        func picture() -> CGImage? {
            let t = ProjectLight.blend(dark: dark, strength: Double(strength) / 20)
            return ColorMesh.picture(hues.map(Double.init), l: t.l, chroma: t.chroma, paper: t.paper)
        }
    }
    private var made: [Wish: CGImage] = [:], under: Set<Wish> = [], last: [Wish] = []

    /// The picture, or the nearest there is while it is worked out, off the main thread.
    func picture(_ w: Wish) -> CGImage? {
        if let p = made[w] { return p }
        // The first of its mode at once, which takes 4 ms: the window opened gray, and the colors came a moment later.
        if !last.contains(where: { $0.dark == w.dark }), let p = w.picture() {
            keep(w, p)
            return p
        }
        if under.insert(w).inserted {
            Task.detached(priority: .userInitiated) {
                let p = w.picture()
                await MainActor.run {
                    let me = ProjectLight.shared
                    me.under.remove(w)
                    guard let p else { return }
                    me.keep(w, p)
                    me.version &+= 1
                }
            }
        }
        return Self.nearest(w, in: last).flatMap { made[$0] }
    }

    private func keep(_ w: Wish, _ p: CGImage) {
        made[w] = p
        last.append(w)
        if last.count > 8 { made[last.removeFirst()] = nil }
    }

    /// Of the same mode, the same projects first, then as strong as can be. The last one made was often the small window's in
    /// Look, at full strength: the sidebar flashed while you moved the slider.
    static func nearest(_ w: Wish, in all: [Wish]) -> Wish? {
        func far(_ x: Wish) -> (Int, Int) { (x.hues == w.hues ? 0 : 1, abs(x.strength - w.strength)) }
        return all.filter { $0.dark == w.dark }.min { far($0) < far($1) }
    }
}

/// What the sidebar stands on when it is drawn, not seen through: the rail and the list, and the list over the page.
struct SidebarGround: View {
    /// How wide the rail and the list are: the picture stays as it is while the list slides. The whole window without it.
    var width: CGFloat?
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var workspaces: WorkspaceStore
    @ObservedObject private var look = Look.shared
    @ObservedObject private var icons = ProjectIcons.shared
    @ObservedObject private var meta = LinkMeta.shared
    @ObservedObject private var light = ProjectLight.shared
    /// A project hidden or shown again leaves or joins the others' colors at once.
    @AppStorage(RailProjects.hiddenKey) private var hiddenRaw = ""
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        switch look.behind {
        // Two sheets with a gap need something to lie on.
        case .page: if look.divide.joined { Theme.canvas } else { Theme.behind }
        case .ink: Theme.inkGround
        case .solid: Theme.solid
        case .brand: BrandGround(width: width)
        case .projects:
            // What the list shows: Jobs and the other pages are every project's.
            let one = model.railPage == .chats ? workspaces.workspaces.first { $0.id == model.projectFocus } : nil
            ZStack { if let one { solid(one) } else { mesh } }.animation(.easeInOut(duration: 0.25), value: one?.id)
        case .mesh: mesh
        default: Theme.behind
        }
    }

    private func solid(_ w: Workspace) -> some View {
        let _ = (icons.version, meta.version)
        let c = light.color(of: w).map { ProjectLight.solid($0, dark: scheme == .dark, strength: look.color).rgb }
        return ZStack { if let c { Color(.sRGB, red: c.red, green: c.green, blue: c.blue) } else { Theme.behind } }
            .animation(.easeInOut(duration: 0.25), value: w.id)
    }

    private var mesh: some View {
        let _ = (icons.version, meta.version, light.version, hiddenRaw)
        let colors = Self.shown(workspaces).compactMap { light.color(of: $0) }
        return GeometryReader { all in
            // No project with a color: the gray.
            if !colors.isEmpty, let p = light.picture(.init(colors, dark: scheme == .dark, strength: look.color)) {
                Image(decorative: p, scale: 1).resizable().interpolation(.high).frame(width: width ?? all.size.width, height: all.size.height)
            } else { Theme.behind }
        }
        .background(Theme.behind)
    }

    /// The projects whose colors are in it: those on the rail.
    static func shown(_ store: WorkspaceStore) -> [Workspace] {
        let hidden = Set(RailProjects.hidden(store).map(\.id))
        return store.workspaces.filter { !$0.isAssistant && !$0.isArchived && !hidden.contains($0.id) }
    }
}

extension Theme {
    /// Ink: dark in light mode too, a step darker than the page in dark mode.
    static let inkGround = adaptive(light: hex(0x1C1C1F), dark: hex(0x0C0C0D))
}

private struct WindowSchemeKey: EnvironmentKey { static let defaultValue: ColorScheme? = nil }
extension EnvironmentValues {
    /// The window's own light or dark, where the sidebar has another (Look.behind .ink): what opens from it is a window of its own.
    var windowScheme: ColorScheme? { get { self[WindowSchemeKey.self] } set { self[WindowSchemeKey.self] = newValue } }
}

/// The sidebar's content in the dark on ink.
struct OnInk: ViewModifier {
    var on = true
    @ObservedObject private var look = Look.shared
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.environment(\.windowScheme, scheme).environment(\.colorScheme, on && look.behind == .ink ? .dark : scheme)
    }
}

/// A popover or a sheet opened from the sidebar: in the window's own light or dark again.
struct AsWindow: ViewModifier {
    @Environment(\.windowScheme) private var window
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View { content.environment(\.colorScheme, window ?? scheme) }
}
