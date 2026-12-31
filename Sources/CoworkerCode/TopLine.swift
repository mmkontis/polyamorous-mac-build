import SwiftUI
import AppKit

// The window's top line. The page and the side panel are one sheet up to the window's top edge, so the window buttons,
// the list button and the arrows, a chat's title, the panel's tabs and the panel's button all stand on one line: the
// window buttons' own. What a page or the panel holds starts under it, Theme.topLine down.

/// What the window's own buttons take from a page's top line: at its left the window buttons, the list button and the
/// arrows while the list is hidden, at its right the side panel's button while the panel is closed.
struct TopLineRoom: Equatable {
    var left: CGFloat = 0
    var right: CGFloat = 0
}

private struct TopLineRoomKey: EnvironmentKey { static let defaultValue = TopLineRoom() }
extension EnvironmentValues {
    var topLineRoom: TopLineRoom {
        get { self[TopLineRoomKey.self] }
        set { self[TopLineRoomKey.self] = newValue }
    }
}

/// A row that stands on the top line: Theme.topLine high, its words and buttons in the middle of the window buttons' line.
/// In two sheets with a gap (Look.divide .apart) the line is the sheet's own, and they stand in its middle.
struct TopLine: ViewModifier {
    @ObservedObject private var look = Look.shared
    func body(content: Content) -> some View {
        content
            .frame(height: look.divide.joined ? WindowTopBar.line : Theme.topLine)
            .frame(height: Theme.topLine, alignment: .top)
    }
}

/// The header of a page that has one of its own (a full-page file, a fan-out), put on the window's top line: clear of the
/// window's buttons, and as high as they are. `inset` is its own margin at both sides, `middle` how far down its first
/// line's middle is.
struct PageTopLine: ViewModifier {
    var on = true
    let inset: CGFloat
    let middle: CGFloat
    @Environment(\.topLineRoom) private var room
    @ObservedObject private var look = Look.shared
    func body(content: Content) -> some View {
        content
            .padding(.leading, on ? max(0, room.left - inset) : 0).padding(.trailing, on ? max(0, room.right - inset + 4) : 0)
            .padding(.top, on && look.divide.joined ? WindowTopBar.line / 2 - middle : 0)
    }
}

/// Put behind what can be pulled on the window's top line. macOS moves the window by all of that line, and its window server takes
/// such a press before the app hears of it. It leaves out a view that says it wants the mouse and the keyboard for itself, so this one
/// says so. It gets neither: the mouse goes past it, and the Tab key does too.
struct OwnPulls: NSViewRepresentable {
    final class V: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override var acceptsFirstResponder: Bool { true }
        override var canBecomeKeyView: Bool { false }
        override func mouseDown(with event: NSEvent) {}
        override func hitTest(_ p: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> V { V() }
    func updateNSView(_ v: V, context: Context) {}
}

/// The side panel's margins: boxes and the soft fills of rows stand `edge` in, their words and marks `inner` further.
enum PanelInset {
    static let edge: CGFloat = 16, inner: CGFloat = 10
}

/// Opens and closes the side panel, from every page. At the window's top right corner, in the same spot either way: over
/// the page while the panel is closed, at the end of the panel's own line while it is open. On a page that isn't a chat
/// (Accounts, Jobs, the Library) an × after it, in the corner itself, closes the page.
struct SidePanelButton: View {
    /// What it takes of the line it stands on, with a little air before it.
    static let room: CGFloat = 26 + edge + 6
    static let edge: CGFloat = 10
    /// What the × takes more of it, on a page that has one.
    static let cross: CGFloat = 26 + gap
    private static let gap: CGFloat = 2
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: Self.gap) {
            QuietIcon(symbol: "sidebar.right", on: model.showDock, help: model.showDock ? "Hide the right sidebar (⌃⇧B)" : "Show the right sidebar (⌃⇧B)") {
                withAnimation(.snappy(duration: 0.2)) { model.toggleDock() }
            }
            if model.pageCloses { QuietIcon(symbol: "xmark", size: 13, help: "Close this page") { model.closePage() } }
        }
        .padding(.trailing, Self.edge)
        .modifier(TopLine())
    }
}

/// The page's own color, as a chat's page shows it (`chat`) or as every other page does.
struct PageFill: View {
    var chat = false
    var body: some View {
        ZStack {
            Theme.canvas
            if chat { Color(nsColor: .textBackgroundColor).opacity(0.35) }
        }
    }
}

/// What the side panel is filled with: half a step of gray, or as the page (Look.divide).
struct PanelFill: View {
    @ObservedObject private var look = Look.shared
    var body: some View { if look.divide == .tint { Theme.side } else { PageFill(chat: look.divide.joined) } }
}

/// Accounts, Jobs and the other pages that scroll: what goes up fades out under the top line, as in a chat.
struct PageFade: View {
    var body: some View {
        LinearGradient(stops: [.init(color: Theme.canvas, location: 0), .init(color: Theme.canvas, location: 0.6),
                               .init(color: Theme.canvas.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
            .frame(height: Theme.topLine)
            .allowsHitTesting(false)
    }
}

/// A word that is a button: gray, in ink on a soft fill under the pointer. `strong`: in ink always (the one to press).
struct QuietWord: View {
    let title: String
    var size: CGFloat = 12.5
    var strong = false
    var help = ""
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: size, weight: strong ? .medium : .regular)).lineLimit(1)
                .padding(.horizontal, 7).padding(.vertical, 3.5)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering && enabled ? Theme.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(!enabled ? Theme.text3.opacity(0.6) : strong || hovering ? Theme.text1 : Theme.text2)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// The one main button of a page, in ink.
struct InkButton: View {
    let title: String
    var help = ""
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                .padding(.horizontal, 11).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.ink.opacity(hovering ? 0.85 : 1)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.onInk)
        .onHover { hovering = $0 }
        .help(help)
    }
}
