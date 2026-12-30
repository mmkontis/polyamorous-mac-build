import SwiftUI
import AppKit

// View › Look…: a small panel that floats over your chats, to try how the app looks on them (Look.swift). Settings has
// the same lines. Everything acts at once, in every open window.

/// One of a few looks for a part of the app.
protocol LookChoice: CaseIterable, Identifiable, Equatable where AllCases == [Self] { var title: String { get } }
extension Look.Divide: LookChoice {}
extension Look.Files: LookChoice {}
extension Look.Bar: LookChoice {}
extension Look.Marks: LookChoice {}

/// The choices, one line each, and the two ways to set them all.
struct LookRows: View {
    @ObservedObject private var look = Look.shared

    var body: some View {
        LookRow(title: "Side panel") { LookPick(picked: $look.divide) }
        LookRow(title: "Files") { LookPick(picked: $look.files) }
        LookRow(title: "Sidebar") { LookPick(picked: $look.bar) }
        LookRow(title: "Project icons") { LookPick(picked: $look.projectIcons) }
        LookRow(title: "Behind the sidebar") { Text(look.behind.title).font(.system(size: 12.5)).foregroundStyle(Theme.text2).padding(.trailing, 8) }
        BehindPick()
        // How strong the projects' colors are, or how gray and how blurred Gray glass is. They keep their place, so nothing jumps.
        Group {
            if look.behind.colored {
                LookSlide(title: "Color", value: $look.color, range: 0...1, shown: "\(Int((look.color * 100).rounded()))%")
            } else {
                LookSlide(title: "Gray", value: $look.gray, range: 0...1, shown: "\(Int((look.gray * 100).rounded()))%").lookOff(look.behind != .gray)
            }
            LookSlide(title: "Blur", value: $look.blur, range: 0...40, shown: "\(Int(look.blur.rounded()))").lookOff(look.behind != .gray)
        }
        LookRow(title: "App icon") { DockIconPick() }
        LookRow(title: "Project color") {
            Toggle("Project color", isOn: $look.projectColor).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                .help(look.behind.tinted ? "The sidebar has colors of its own already" : "The color you gave the open chat's project, over the sidebar")
        }
        .lookOff(look.behind.tinted)
    }
}

/// Every choice at once.
struct LookFoot: View {
    var body: some View {
        HStack(spacing: 4) {
            QuietWord(title: "Quiet", help: "Everything as it is now") { Look.shared.reset(icon: true) }
            QuietWord(title: "As before", help: "Everything as it was until build 48") { Look.shared.before(icon: true); RailWay.kept.set() }
            Spacer(minLength: 0)
        }
    }
}

struct LookRow<Choice: View>: View {
    let title: String
    @ViewBuilder var choice: Choice
    var body: some View {
        HStack(spacing: 12) {
            Text(title).font(.system(size: 13))
            Spacer(minLength: 8)
            choice
        }
        .frame(minHeight: 26)
    }
}

/// The looks as words, the picked one in ink on a soft fill.
struct LookPick<T: LookChoice>: View {
    @Binding var picked: T
    var body: some View {
        HStack(spacing: 0) {
            ForEach(T.allCases) { c in LookWord(title: c.title, on: c == picked) { picked = c } }
        }
    }
}

struct LookWord: View {
    let title: String
    let on: Bool
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12.5)).lineLimit(1).fixedSize()
                .foregroundStyle(on || hovering ? Theme.text1 : Theme.text2)
                .padding(.horizontal, 8).frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(on ? Theme.rowSelected : hovering ? Theme.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private extension View {
    /// What has no effect on the picked look.
    func lookOff(_ off: Bool) -> some View { disabled(off).opacity(off ? 0.35 : 1) }
}

/// What is behind the sidebar, each as a small window.
struct BehindPick: View {
    @ObservedObject private var look = Look.shared
    var body: some View {
        HStack(spacing: 0) {
            ForEach(Look.Behind.allCases) { b in
                if b != Look.Behind.allCases.first { Spacer(minLength: 2) }
                BehindTile(behind: b, on: look.behind == b) { look.behind = b }
            }
        }
        .padding(.top, 2).padding(.bottom, 4)
    }
}

/// The sidebar in the look it stands for, the page beside it.
struct BehindTile: View {
    let behind: Look.Behind
    let on: Bool
    let action: () -> Void
    @ObservedObject private var look = Look.shared
    @ObservedObject private var light = ProjectLight.shared
    /// Another project opened beside the panel changes the first tile too.
    @ObservedObject private var model = AppModel.shared
    @ObservedObject private var store = AppModel.shared.workspaces
    @AppStorage(RailProjects.hiddenKey) private var hiddenRaw = ""
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false
    /// Ten of them in the panel's 364 points.
    static let size = CGSize(width: 28, height: 24), bar: CGFloat = 13

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Button(action: action) {
            HStack(spacing: 0) {
                ground.frame(width: Self.bar, height: Self.size.height).clipped()
                Hairline(vertical: true)
                Theme.canvas
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Theme.text1.opacity(hovering && !on ? 0.3 : 0.14)))
            .padding(3)
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(on ? Theme.text1 : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(behind.title + ": " + behind.help)
        .accessibilityLabel(behind.title)
        .accessibilityHint(behind.help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The projects' real colors, a little stronger than on the sidebar: it is this small. Four to show what it is when none has one.
    @ViewBuilder private var ground: some View {
        let _ = hiddenRaw
        let dark = scheme == .dark, real = SidebarGround.shown(store).compactMap { light.color(of: $0) }
        let colors = real.isEmpty ? [255.0, 145, 72, 10].map { OKLab(l: 0.6, chroma: 0.15, hue: $0) } : real
        switch behind {
        case .solid: Theme.solid
        case .brand: BrandGround()
        case .projects:
            // One without a color is gray here as on the sidebar.
            let one = store.workspaces.first { $0.id == model.projectFocus }
            if let c = (one == nil ? colors.first : one.flatMap { light.color(of: $0) }).map({ ProjectLight.solid($0, dark: dark, strength: 1).rgb }) { Color(.sRGB, red: c.red, green: c.green, blue: c.blue) }
            else { Theme.behind }
        case .mesh:
            let _ = light.version
            if !colors.isEmpty, let p = light.picture(.init(colors, dark: dark, strength: 1)) {
                Image(decorative: p, scale: 1).resizable()
            } else { Theme.behind }
        case .page: Theme.canvas
        case .ink: Theme.inkGround
        case .plain: Theme.behind
        case .gray: glass(0.55)
        case .fluid: glass(0.15)
        case .system: LinearGradient(colors: [Color(nsColor: Theme.hex(dark ? 0x2C3440 : 0xDDE5F0)), Theme.behind], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    /// Something lies behind it: a slanted edge, seen more or less.
    private func glass(_ gray: Double) -> some View {
        Theme.behind.overlay {
            LinearGradient(stops: [.init(color: Theme.text1.opacity(0.34), location: 0.42), .init(color: Theme.text1.opacity(0.06), location: 0.58)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .opacity(1 - gray)
        }
    }
}

struct LookSlide: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let shown: String
    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 12.5)).foregroundStyle(Theme.text2).frame(width: 36, alignment: .leading)
            Slider(value: $value, in: range).controlSize(.mini).accessibilityLabel(title)
            Text(shown).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.text3).frame(width: 34, alignment: .trailing)
        }
        .padding(.leading, 14)
        .frame(minHeight: 24)
    }
}

/// The lines in the floating panel.
struct LookPanelView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LookRows()
            Hairline().padding(.vertical, 6)
            LookFoot().padding(.leading, -7)
        }
        .padding(.horizontal, 18).padding(.top, 34).padding(.bottom, 12)
        .frame(width: 400)
        .background(Theme.canvas)
    }
}

/// The panel itself: over the app's windows, moved by its background, closed with Esc.
@MainActor
final class LookPanel: NSPanel {
    private(set) static var open: LookPanel?

    static func show() {
        if let p = open { p.makeKeyAndOrderFront(nil); return }
        let p = LookPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 320), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        p.title = "Look"
        p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true
        p.isFloatingPanel = true
        p.hidesOnDeactivate = true
        p.isReleasedWhenClosed = false
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true
        let host = NSHostingView(rootView: LookPanelView())
        host.safeAreaRegions = []       // its lines leave room for the title bar themselves
        p.contentView = host
        p.setContentSize(host.fittingSize)
        // Beside the window's text, where what it changes stays in view; after that, where you left it.
        if !p.setFrameUsingName(Self.spot), let main = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) && $0.frame.width > 600 }) {
            p.setFrameTopLeftPoint(NSPoint(x: main.frame.maxX - p.frame.width - 28, y: main.frame.maxY - 60))
        }
        p.setContentSize(host.fittingSize)
        p.setFrameAutosaveName(Self.spot)
        open = p
        p.makeKeyAndOrderFront(nil)
    }
    private static let spot = "CoworkerCodeLook"

    override var canBecomeKey: Bool { true }
    /// Esc.
    override func cancelOperation(_ sender: Any?) { close() }
    override func close() { super.close(); LookPanel.open = nil }
}
