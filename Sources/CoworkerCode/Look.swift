import SwiftUI
import AppKit

// How the app looks (docs/quiet/SPEC.md): one sheet for the chat and its side panel, files on the page, a slim rail, and
// your projects' colors behind the sidebar. View › Look… and Settings › Look hold the choices; each part keeps the version
// from before beside the quiet one, to compare them on real chats.

@MainActor
final class Look: ObservableObject {
    static let shared = Look()

    /// Between the chat and the side panel.
    enum Divide: String, CaseIterable, Identifiable {
        case tint, line, apart
        var id: String { rawValue }
        var title: String { switch self { case .tint: return "Half a step"; case .line: return "One line"; case .apart: return "Apart" } }
        /// One sheet up to the window's edges, or two rounded ones with a gap (as until build 48).
        var joined: Bool { self != .apart }
    }
    /// Files and widgets in replies.
    enum Files: String, CaseIterable, Identifiable {
        case page, card
        var id: String { rawValue }
        var title: String { self == .page ? "On the page" : "In a card" }
    }
    /// The rail and the list beside it.
    enum Bar: String, CaseIterable, Identifiable {
        /// One flat column with the projects as folders in it (Column.swift), the rail with the list beside it, or both as until build 48.
        case column, slim, full
        var id: String { rawValue }
        var title: String { switch self { case .column: return "Column"; case .slim: return "Slim"; case .full: return "Full" } }
    }
    /// What is behind the sidebar. Drawn: the brand's own colors (docs/brand), the shown project's color or all of theirs (ProjectLight.swift), all of theirs always,
    /// the page's own white, dark. Then gray, and three that let what is behind the window through.
    enum Behind: String, CaseIterable, Identifiable {
        case solid, brand, projects, mesh, page, ink, plain, gray, fluid, system
        var id: String { rawValue }
        var title: String {
            switch self {
            case .solid: return "Solid"
            case .brand: return AppInfo.name
            case .projects: return "Project"; case .mesh: return "All projects"; case .page: return "Page"; case .ink: return "Ink"
            case .plain: return "Gray"; case .gray: return "Gray glass"; case .fluid: return "Fluid"; case .system: return "System"
            }
        }
        var help: String {
            switch self {
            case .solid: return "One flat color, a step from the page"
            case .brand: return "The app's own colors, pale by day and plum at night"
            case .projects: return "The color of the project you look at, and all of them blended over all chats"
            case .mesh: return "The colors of all your projects, blended"
            case .page: return "The page goes on, one white sheet"
            case .ink: return "Dark, in light mode too"
            case .plain: return "One gray"
            case .gray: return "Gray over a light blur of what is behind the window"
            case .fluid: return "Clear glass"
            case .system: return "The Mac's own sidebar, as until build 48"
            }
        }
        /// It lets what is behind the window through, its own way.
        var clear: Bool { self == .gray || self == .fluid }
        /// It is made of the projects' colors.
        var colored: Bool { self == .projects || self == .mesh }
        /// It has colors of its own, so no project's goes over it.
        var tinted: Bool { colored || self == .brand || self == .solid }
    }

    @Published var divide: Divide { didSet { keep("divide", divide.rawValue) } }
    @Published var files: Files { didSet { keep("files", files.rawValue) } }
    @Published var bar: Bar { didSet { keep("layout", bar.rawValue) } }
    @Published var behind: Behind { didSet { keep("ground", behind.rawValue) } }
    /// Gray glass: how much gray (0 to 1) over how much blur (points, 0 to 40).
    @Published var gray: Double { didSet { keep("gray", gray) } }
    @Published var blur: Double { didSet { keep("blur", blur) } }
    /// The projects' colors behind the sidebar: how strong, 0 to 1.
    @Published var color: Double { didSet { keep("color", color) } }
    /// The open chat's project color over the sidebar.
    @Published var projectColor: Bool { didSet { keep("projectColor", projectColor) } }

    static let grayStart = 0.86, blurStart = 12.0, colorStart = 0.5, behindStart = Behind.solid

    private init() {
        let d = UserDefaults.standard
        func pick<T: RawRepresentable>(_ k: String, _ none: T) -> T where T.RawValue == String { d.string(forKey: "look." + k).flatMap(T.init(rawValue:)) ?? none }
        divide = pick("divide", .tint)
        files = pick("files", .page)
        // Keys of their own: the column was asked for by someone whose saved bar was the full one.
        bar = pick("layout", .column)
        behind = pick("ground", Self.behindStart)
        gray = d.object(forKey: "look.gray") as? Double ?? Self.grayStart
        blur = d.object(forKey: "look.blur") as? Double ?? Self.blurStart
        color = d.object(forKey: "look.color") as? Double ?? Self.colorStart
        projectColor = d.bool(forKey: "look.projectColor")
    }

    private func keep(_ k: String, _ v: Any) { UserDefaults.standard.set(v, forKey: "look." + k) }

    /// Everything as the quiet look has it, or as it was until build 48. The app's icon too, except for the pictures.
    func reset(icon: Bool = false) {
        (divide, files, bar, behind, gray, blur, color, projectColor) = (.tint, .page, .column, Self.behindStart, Self.grayStart, Self.blurStart, Self.colorStart, false)
        projectIcons = .color
        if icon { DockIcon.shared.mark = .pages }
    }
    func before(icon: Bool = false) {
        (divide, files, bar, behind, projectColor) = (.apart, .card, .full, .system, true)
        projectIcons = .color
        if icon { DockIcon.shared.mark = .helmet }
    }
}

extension Theme {
    /// The side panel beside the page: half a step of gray from it.
    static let side = adaptive(light: hex(0xFAFAFA), dark: hex(0x1B1B1D))
    /// The gray behind the sidebar.
    static let behind = adaptive(light: hex(0xEBEBED), dark: hex(0x1E1E20))
    /// The one main button of a page, and the text on it.
    static let ink = text1
    static let onInk = adaptive(light: .white, dark: hex(0x161617))
    /// A soft block on the page: your message, a question, a floating file's place.
    static let soft = adaptive(light: NSColor(white: 0, alpha: 0.045), dark: NSColor(white: 1, alpha: 0.065))
    static let needsYou = adaptive(light: hex(0xE8862E), dark: hex(0xF09A4A))
    static let failed = adaptive(light: hex(0xD93A3A), dark: hex(0xF06060))
    static let done = adaptive(light: hex(0x2E9E5B), dark: hex(0x45B974))
    /// The chat's top line and the side panel's: one height, so they read as one line.
    static let topLine: CGFloat = 44
}

/// The one icon button of the app: 26 by 26, gray, in ink on a soft fill under the pointer.
struct QuietIcon: View {
    let symbol: String
    var size: CGFloat = 14
    var on = false
    /// At rest, where the ground isn't a gray one.
    var color = Theme.text2
    let help: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .regular))
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering && enabled ? Theme.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(!enabled ? Theme.text3.opacity(0.5) : on || hovering ? Theme.text1 : color)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A hairline, standing or lying.
struct Hairline: View {
    var vertical = false
    var body: some View {
        Rectangle().fill(Theme.line).frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

// MARK: - Behind the sidebar

/// What the sidebar sits on. Gray glass is a neutral gray over a light blur of what is behind the window. The system's
/// sidebar material blurs more than that and takes on the desktop picture's color, which read as blue (24 Dec 2026).
struct SidebarBackdrop: View {
    /// In full screen there is only black behind the window: the gray as it is then, not over it.
    var fullScreen = false
    /// The rail and the list together, for what is drawn over just them.
    var width: CGFloat?
    @ObservedObject private var look = Look.shared
    @Environment(\.accessibilityReduceTransparency) private var opaque

    /// Under macOS's clear glass. It is drawn late while the Mac is busy, as it is when the app has just opened, and until then
    /// the windows behind stood sharp in the sidebar (Minas, 27 Dec 2026). With the glass on it this blur changes nothing.
    static let fluidBlur = 30
    /// The gray over the clear glass. At 0.35 a window had another color than full screen, where the gray stands alone, and words were
    /// hard to read over a light page (31 Dec 2026).
    static let fluidGray = 0.75
    /// The blur each look needs from the window server.
    static func blur(_ b: Look.Behind, solid: Bool, gray: Double) -> Int {
        solid ? 0 : b == .gray ? Int(gray.rounded()) : b == .fluid ? fluidBlur : 0
    }

    var body: some View {
        let solid = opaque || fullScreen
        ZStack {
            switch look.behind {
            case .gray where !solid: Theme.behind.opacity(look.gray)
            case .fluid where !solid: FluidGlass().overlay(Theme.behind.opacity(Self.fluidGray))
            case .system where !opaque: VisualEffect(material: .sidebar)
            default: SidebarGround(width: width)
            }
        }
        .background(WindowBlur(radius: Self.blur(look.behind, solid: solid, gray: look.blur), clear: !solid && look.behind.clear))
    }
}

/// Blurs what is behind a see-through window by a radius of our own choosing, as terminals do: the window server's own
/// call, looked up when it is needed, so a macOS without it only shows the gray without a blur.
struct WindowBlur: NSViewRepresentable {
    var radius: Int
    var clear: Bool

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ v: Probe, context: Context) { v.set(radius, clear) }

    final class Probe: NSView {
        private var radius = 0, clear = false
        /// The number of the window that has the blur.
        private var on = 0
        private var seen: NSKeyValueObservation?
        func set(_ r: Int, _ c: Bool) { (radius, clear) = (r, c); apply() }
        // A window that wasn't on the screen yet has no number to set a blur on, and the notice that it shows comes before it has one
        // or, while the app is busy starting, seconds later: the sidebar stood see-through until then (28 Dec 2026). These two
        // come with the window's first picture.
        override func layout() { super.layout(); first() }
        override func viewWillDraw() { super.viewWillDraw(); first() }
        private func first() { if let n = window?.windowNumber, n > 0, n != on { apply() } }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            on = 0
            apply()
            // The moment it comes on the screen: with nothing to lay out or draw, the two above don't come before the first picture.
            seen = window?.observe(\.isVisible) { [weak self] _, _ in MainActor.assumeIsolated { self?.first() } }
            NotificationCenter.default.removeObserver(self)
            // Once more whenever it shows again.
            if let window { NotificationCenter.default.addObserver(self, selector: #selector(shows), name: NSWindow.didChangeOcclusionStateNotification, object: window) }
        }
        @objc private func shows() { apply() }

        private func apply() {
            // Not while the window is being put together: a new background takes away the view that AppKit is just placing the page
            // over, and the page came to lie on the title bar, with the window's three buttons under the glass until the first full
            // screen (31 Dec 2026). On the screen it is whole, and that comes before its first picture.
            guard let w = window, w.isVisible else { return }
            if w.isOpaque == clear { w.isOpaque = !clear }
            let c: NSColor = clear ? .clear : .windowBackgroundColor
            if w.backgroundColor != c { w.backgroundColor = c }
            Self.blur(w, radius)
            on = max(0, w.windowNumber)
        }

        private typealias Connection = @convention(c) () -> UInt32
        private typealias SetBlur = @convention(c) (UInt32, UInt32, Int32) -> Int32
        private static let calls: (Connection, SetBlur)? = {
            let any = UnsafeMutableRawPointer(bitPattern: -2)       // RTLD_DEFAULT
            guard let a = dlsym(any, "CGSMainConnectionID"), let b = dlsym(any, "CGSSetWindowBackgroundBlurRadius") else { return nil }
            return (unsafeBitCast(a, to: Connection.self), unsafeBitCast(b, to: SetBlur.self))
        }()
        static func blur(_ w: NSWindow, _ radius: Int) {
            guard w.windowNumber > 0, let (connection, set) = calls else { return }
            _ = set(connection(), UInt32(w.windowNumber), Int32(radius))
        }
    }
}

/// macOS 26's clear glass where there is one, else the lightest of the older materials.
struct FluidGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        if #available(macOS 26.0, *) {
            let g = NSGlassEffectView()
            g.style = .clear
            g.cornerRadius = 0
            return g
        }
        let v = NSVisualEffectView()
        v.material = .underWindowBackground
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}

extension Theme {
    /// A hairline held under the pointer (the divider between the page and the side panel).
    static let lineHeld = adaptive(light: NSColor(white: 0, alpha: 0.28), dark: NSColor(white: 1, alpha: 0.34))
}

extension Look {
    /// The rail of 48 and the slim list (SlimRail.swift, SlimList.swift), as they are or as one column.
    static var slim: Bool { shared.bar != .full }
    /// The slim list as one flat column (Column.swift).
    static var column: Bool { shared.bar == .column }
}

extension Look {
    /// The projects' icons on the slim rail and in the project switcher: their logos on big tiles, as until build 48 (Minas, 24 Dec
    /// 2026: "the project logos are very small, must do them like before. Like colorful favicon tiles"), or small ones in one gray.
    enum Marks: String, CaseIterable, Identifiable {
        case color, gray
        var id: String { rawValue }
        var title: String { self == .gray ? "Gray" : "Color" }
    }
    /// Not build 49's key: its Quiet wrote gray there, and that was never anyone's choice.
    private static let marksKey = "look.projectTiles"
    var projectIcons: Marks {
        get { UserDefaults.standard.string(forKey: Self.marksKey).flatMap(Marks.init(rawValue:)) ?? .color }
        set {
            objectWillChange.send()
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.marksKey)
        }
    }
}
